import 'package:dglab/core/protocol/b0_frame_composer.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/waveform/domain/wave_player.dart';
import 'package:flutter_test/flutter_test.dart';

/// [WavePlayer] 的行为契约。
///
/// 最要紧的一条是**位置只在 `onFrameSent` 里推进**：被安全归零抢占时帧并没有
/// 用上波形的意图，若那时也前进，波形就会「凭空跳过一段」——
/// 这种 bug 在真机上表现为「偶尔少半秒」，没有测试根本查不出来。
void main() {
  final t0 = DateTime(2026, 9, 23, 20);

  WavePattern patternOf(int frameCount, {int strength = 50, String id = 'p1'}) => WavePattern(
        id: id,
        name: '测试波形',
        source: WavePatternSource.ai,
        frames: List<WaveFrame>.unmodifiable(<WaveFrame>[
          for (var i = 0; i < frameCount; i++)
            WaveFrame(
              a: ChannelBuffer.uniform(freq: 10 + i % 20, strength: strength),
              b: ChannelBuffer.uniform(freq: 30, strength: strength ~/ 2),
            ),
        ]),
      );

  group('位置推进与结束', () {
    test('30 帧：tick 0..29 各返回 1 帧，tick 30 返回 null 且 isFinished', () {
      final pattern = patternOf(30);
      final player = WavePlayer(pattern: pattern, loopCount: 1);

      for (var tick = 0; tick < 30; tick++) {
        final intent = player.contribute(tick, t0);
        expect(intent, isNotNull, reason: 'tick $tick 应当有意图');
        expect(intent!.wave, pattern.frames[tick], reason: 'tick $tick 应当是第 $tick 帧');
        expect(intent.strength, isNull, reason: '波形源不碰强度字段');
        player.onFrameSent(tick);
      }

      expect(player.isFinished, isTrue);
      expect(player.position, 30);
      expect(player.loopsDone, 1);
      expect(player.progress, 1.0);
      expect(player.contribute(30, t0), isNull, reason: '播完之后不再贡献意图');
    });

    test('loopCount=2 播两遍：第二遍仍从第 0 帧开始', () {
      final pattern = patternOf(3);
      final player = WavePlayer(pattern: pattern, loopCount: 2);

      for (var tick = 0; tick < 6; tick++) {
        expect(player.contribute(tick, t0)!.wave, pattern.frames[tick % 3]);
        player.onFrameSent(tick);
      }

      expect(player.loopsDone, 2);
      expect(player.isFinished, isTrue);
    });

    test('loopCount=0 表示无限循环，永不 isFinished', () {
      final pattern = patternOf(5);
      final player = WavePlayer(pattern: pattern, loopCount: 0);

      expect(player.isInfinite, isTrue);
      for (var tick = 0; tick < 12; tick++) {
        expect(player.contribute(tick, t0)!.wave, pattern.frames[tick % 5]);
        player.onFrameSent(tick);
      }

      expect(player.loopsDone, 2);
      expect(player.isFinished, isFalse, reason: '无限循环只能靠安全层的会话超时兜底');
    });

    test('空波形不贡献任何意图（不崩、不进 play 分支）', () {
      final player = WavePlayer(pattern: patternOf(0));
      expect(player.isEmpty, isTrue);
      expect(player.contribute(0, t0), isNull);
      expect(player.progress, 1);
    });
  });

  group('停止与抢占', () {
    test('stop：立即结束并停止贡献', () {
      final player = WavePlayer(pattern: patternOf(4));
      player.onFrameSent(0);
      expect(player.position, 1);

      player.stop();
      expect(player.isFinished, isTrue);
      expect(player.wasPreempted, isFalse);
      expect(player.contribute(1, t0), isNull);
    });

    test('stop 对已结束的播放器是幂等的', () {
      final player = WavePlayer(pattern: patternOf(1));
      player.onFrameSent(0);
      expect(player.isFinished, isTrue);

      player.stop();
      player.stop();
      expect(player.isFinished, isTrue);
    });

    test('preempt：与 stop 在状态上可区分（一个是被顶掉，一个是放完了）', () {
      final player = WavePlayer(pattern: patternOf(9));
      player.preempt();

      expect(player.isFinished, isTrue);
      expect(player.wasPreempted, isTrue);
      expect(player.contribute(0, t0), isNull);
    });

    test('restart：回到起点，清掉结束/抢占标记', () {
      final pattern = patternOf(3);
      final player = WavePlayer(pattern: pattern, loopCount: 1);

      for (var tick = 0; tick < 3; tick++) {
        player.onFrameSent(tick);
      }
      expect(player.isFinished, isTrue);

      player.restart();
      expect(player.position, 0);
      expect(player.loopsDone, 0);
      expect(player.isFinished, isFalse);
      expect(player.wasPreempted, isFalse);
      expect(player.contribute(0, t0)!.wave, pattern.frames[0]);
    });
  });

  // 2026-11-28 对话页「暂停」按钮：暂停必须保留位置，继续要接得上。
  group('暂停与继续', () {
    test('暂停期间不贡献意图，位置停在原处；继续后接着播', () {
      final pattern = patternOf(10);
      final player = WavePlayer(pattern: pattern, loopCount: 1);

      for (var tick = 0; tick < 3; tick++) {
        player.contribute(tick, t0);
        player.onFrameSent(tick);
      }
      expect(player.position, 3);

      player.pause();
      expect(player.isPaused, isTrue);
      expect(player.contribute(3, t0), isNull, reason: '暂停期间不产出波形');
      expect(player.position, 3, reason: '暂停不推进位置');

      player.resume();
      expect(player.isPaused, isFalse);
      final intent = player.contribute(4, t0);
      expect(intent?.wave, pattern.frames[3], reason: '继续后是第 3 帧，不是从头');
    });

    test('已结束的播放器不会被 pause 拉回可播状态', () {
      final pattern = patternOf(2);
      final player = WavePlayer(pattern: pattern, loopCount: 1);
      player.contribute(0, t0);
      player.onFrameSent(0);
      player.contribute(1, t0);
      player.onFrameSent(1);
      expect(player.isFinished, isTrue);

      player.pause();
      expect(player.isPaused, isFalse);
    });

    test('restart 清掉暂停标记并回到起点', () {
      final pattern = patternOf(4);
      final player = WavePlayer(pattern: pattern, loopCount: 1);
      player.pause();
      expect(player.isPaused, isTrue);

      player.restart();
      expect(player.isPaused, isFalse);
      expect(player.position, 0);
    });
  });

  group('单通道独立停止', () {
    test('停 A 通道：A 静音、B 不受影响', () {
      final pattern = patternOf(4, strength: 60);
      final player = WavePlayer(pattern: pattern);

      player.stopChannel(ChannelId.a);

      final intent = player.contribute(0, t0);
      expect(intent!.wave!.a.isSilenced, isTrue, reason: 'A 通道整组作废 → 实际不出力');
      expect(intent.wave!.a.peakStrength, 0);
      expect(intent.wave!.b, pattern.frames[0].b, reason: 'B 通道必须原样保留');
      expect(player.stoppedChannels, <ChannelId>{ChannelId.a});
      expect(player.isChannelActive(ChannelId.a), isFalse);
      expect(player.isChannelActive(ChannelId.b), isTrue);
    });

    test('恢复 A 通道后恢复原样', () {
      final pattern = patternOf(4, strength: 60);
      final player = WavePlayer(pattern: pattern);

      player.stopChannel(ChannelId.a);
      player.resumeChannel(ChannelId.a);

      expect(player.stoppedChannels, isEmpty);
      expect(player.contribute(0, t0)!.wave, pattern.frames[0]);
    });

    test('两通道都停 → 不再贡献意图（但不等于 finished）', () {
      final player = WavePlayer(pattern: patternOf(4));
      player.stopChannel(ChannelId.a);
      player.stopChannel(ChannelId.b);

      expect(player.contribute(0, t0), isNull);
      expect(player.isFinished, isFalse, reason: '全静音是「暂时不出力」，还能恢复');
    });

    test('构造函数可带入初始停用通道', () {
      final player = WavePlayer(
        pattern: patternOf(4),
        stoppedChannels: <ChannelId>{ChannelId.b},
      );
      expect(player.isChannelActive(ChannelId.b), isFalse);
      expect(player.contribute(0, t0)!.wave!.b.isSilenced, isTrue);
    });
  });

  group('进度回调', () {
    test('每次位置变化都同步通知一次（用于推进进度条）', () {
      final calls = <int>[];
      final player = WavePlayer(
        pattern: patternOf(3),
        onProgress: (p) => calls.add(p.position),
      );

      player.onFrameSent(0);
      player.onFrameSent(1);
      player.onFrameSent(2);

      expect(calls, <int>[1, 2, 3], reason: '回调必须与帧发送同步，晚一个微任务就会与体感错位');
    });

    test('停止与重播也会通知', () {
      var count = 0;
      final player = WavePlayer(pattern: patternOf(3), onProgress: (_) => count += 1);

      player.stop();
      expect(count, 1);
      player.restart();
      expect(count, 2);
    });

    test('progress 按当前帧数折算', () {
      final player = WavePlayer(pattern: patternOf(4));
      expect(player.progress, 0);
      player.onFrameSent(0);
      expect(player.progress, closeTo(0.25, 1e-9));
    });
  });

  group('与 B0FrameComposer 协作', () {
    test('注册后逐 tick 写出波形帧，并推进播放位置', () {
      final composer = B0FrameComposer();
      final pattern = patternOf(3, strength: 40);
      final player = WavePlayer(pattern: pattern);
      composer.register(player);

      for (var tick = 0; tick < 3; tick++) {
        final payload = composer.compose(tick, t0.add(Duration(milliseconds: 100 * tick)));
        expect(payload, isNotNull);
        expect(payload!.wave, pattern.frames[tick]);
        expect(payload.modifiesStrength, isFalse, reason: '波形源不占用强度字段');
        expect(payload, B0Payload(wave: pattern.frames[tick]));
      }

      expect(player.isFinished, isTrue);
      expect(composer.framesSent, 3);
    });

    test('安全覆盖期间位置不推进（帧并没有真的用上波形的意图）', () {
      final composer = B0FrameComposer();
      final pattern = patternOf(5);
      final player = WavePlayer(pattern: pattern);
      composer.register(player);

      composer.requestOverride(B0Payload.zeroStrength, ticks: 3);

      for (var tick = 0; tick < 3; tick++) {
        final payload = composer.compose(tick, t0.add(Duration(milliseconds: 100 * tick)));
        expect(payload, B0Payload.zeroStrength);
      }
      expect(player.position, 0, reason: '被抢占了 3 个 tick，波形位置一秒都不该前进');

      // 覆盖结束后立刻从第 0 帧恢复
      final resumed = composer.compose(3, t0.add(const Duration(milliseconds: 300)));
      expect(resumed!.wave, pattern.frames[0]);
      expect(player.position, 1);
    });

    test('previewCompose 不消耗状态（设备页「下一帧是什么」靠它）', () {
      final composer = B0FrameComposer();
      final pattern = patternOf(2);
      final player = WavePlayer(pattern: pattern);
      composer.register(player);

      composer.previewCompose(0, t0);
      composer.previewCompose(0, t0);
      expect(player.position, 0);
      expect(composer.framesSent, 0);

      composer.compose(0, t0);
      expect(player.position, 1);
    });

    test('注销后不再贡献意图', () {
      final composer = B0FrameComposer();
      final player = WavePlayer(pattern: patternOf(4));
      composer.register(player);
      composer.unregister(player);

      final payload = composer.compose(0, t0);
      expect(player.position, 0);
      expect(payload, const B0Payload(), reason: '无任何意图时只会发一条静默保活帧');
      expect(payload!.wave, WaveFrame.muted);
    });
  });

  group('WavePlaybackState', () {
    test('idle 与 of() 的字段映射', () {
      final pattern = patternOf(5, id: 'w9');
      final player = WavePlayer(pattern: pattern, loopCount: 3);

      final state = WavePlaybackState.of(player, revision: 4);
      expect(state.patternId, 'w9');
      expect(state.name, '测试波形');
      expect(state.frameCount, 5);
      expect(state.position, 0);
      expect(state.loopCount, 3);
      expect(state.isFinished, isFalse);
      expect(state.hasPattern, isTrue);
      expect(state.isPlaying, isTrue);
      expect(state.revision, 4);

      expect(WavePlaybackState.idle.hasPattern, isFalse);
      expect(WavePlaybackState.idle.isPlaying, isFalse);
    });

    test('进度与已播时长', () {
      final player = WavePlayer(pattern: patternOf(4));
      player.onFrameSent(0);
      player.onFrameSent(1);

      final state = WavePlaybackState.of(player, revision: 2);
      expect(state.progress, closeTo(0.5, 1e-9));
      expect(state.elapsed, const Duration(milliseconds: 200));
    });

    test('stoppedChannels 的相等与哈希与插入顺序无关（否则 Riverpod 会误判变化）', () {
      const ordered = WavePlaybackState(
        patternId: 'p',
        stoppedChannels: <ChannelId>{ChannelId.a, ChannelId.b},
      );
      const reversed = WavePlaybackState(
        patternId: 'p',
        stoppedChannels: <ChannelId>{ChannelId.b, ChannelId.a},
      );

      expect(ordered, reversed);
      expect(ordered.hashCode, reversed.hashCode);
      expect(ordered.stoppedChannelKeys, <String>['a', 'b']);
    });

    test('revision 变化即使其余字段相同也视为不同状态', () {
      const a = WavePlaybackState(patternId: 'p', revision: 1);
      const b = WavePlaybackState(patternId: 'p', revision: 2);
      expect(a, isNot(b));
    });
  });
}
