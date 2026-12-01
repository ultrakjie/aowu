import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/protocol/b0_frame_composer.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/wave_player.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 波形模块的 provider 层。
///
/// 两条最容易写错、也最贵的约束在这里被钉住：
/// 1. **播放状态在 app 级**（不随页面销毁而停），注册/注销必须成对 ——
///    漏一次注销，合成器里就会留着一个永不产出意图的僵尸源，
///    表现为「后来的波形点了没反应」。
/// 2. **断线即停，且不自动续播** —— 中断期间的设备状态是未知的，
///    自动恢复等于把旧意图强加给一个可能已被别的 App 接管的设备。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeBleTransport fake;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    fake = FakeBleTransport();
    container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(fake)],
    );
  });

  WavePattern patternOf(int frameCount, {String id = 'w1', String name = '甲'}) => WavePattern(
        id: id,
        name: name,
        source: WavePatternSource.ai,
        frames: List<WaveFrame>.unmodifiable(<WaveFrame>[
          for (var i = 0; i < frameCount; i++)
            WaveFrame(
              a: ChannelBuffer.uniform(freq: 10, strength: 40),
              b: ChannelBuffer.uniform(freq: 30, strength: 20),
            ),
        ]),
      );

  B0ComposerSources sources() => B0ComposerSources(container);

  group('内置波形 provider', () {
    test('每个内置波形只合成一次，帧数与数据表一致', () {
      final patterns = container.read(builtinWaveformPatternsProvider);

      expect(patterns.length, BuiltinWaveform.values.length);
      expect(patterns[BuiltinWaveform.breathe]!.frameCount, 12);
      expect(patterns[BuiltinWaveform.tide]!.frameCount, 23);
      expect(patterns[BuiltinWaveform.breathe]!.source, WavePatternSource.builtin);
    });

    test('重复读取拿到同一个实例（不重复分配）', () {
      final first = container.read(builtinWaveformPatternsProvider);
      final second = container.read(builtinWaveformPatternsProvider);
      expect(identical(first, second), isTrue);
    });
  });

  group('波形库（P3 为内存态）', () {
    test('添加、重命名、删除、清空', () {
      final notifier = container.read(waveformLibraryProvider.notifier);

      notifier.add(patternOf(3, id: 'w1', name: '甲'));
      expect(container.read(waveformLibraryProvider).single.name, '甲');

      notifier.rename('w1', '乙');
      expect(container.read(waveformLibraryProvider).single.name, '乙');
      expect(notifier.byId('w1')!.name, '乙');

      notifier.remove('w1');
      expect(container.read(waveformLibraryProvider), isEmpty);

      notifier.add(patternOf(3, id: 'w2'));
      notifier.clear();
      expect(container.read(waveformLibraryProvider), isEmpty);
    });

    test('同 id 重复添加会覆盖，且最新的一条排在最前', () {
      final notifier = container.read(waveformLibraryProvider.notifier);

      notifier.add(patternOf(3, id: 'w1', name: '甲'));
      notifier.add(patternOf(5, id: 'w2', name: '乙'));
      notifier.add(patternOf(7, id: 'w1', name: '甲·改'));

      final list = container.read(waveformLibraryProvider);
      expect(list.length, 2);
      expect(list.first.name, '甲·改');
      expect(list.first.frameCount, 7);
    });

    test('删除不存在的 id 不改变状态（也不通知）', () {
      final notifier = container.read(waveformLibraryProvider.notifier);
      notifier.add(patternOf(3, id: 'w1'));
      final before = container.read(waveformLibraryProvider);

      notifier.remove('不存在');
      expect(container.read(waveformLibraryProvider), before);
      expect(notifier.byId('不存在'), isNull);
    });
  });

  group('播放控制', () {
    test('play：注册播放器并进入播放中状态', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(5, id: 'w1', name: '甲'), loopCount: 2);

      final state = container.read(wavePlaybackProvider);
      expect(state.patternId, 'w1');
      expect(state.name, '甲');
      expect(state.frameCount, 5);
      expect(state.loopCount, 2);
      expect(state.isPlaying, isTrue);
      expect(state.isFinished, isFalse);

      expect(notifier.player, isNotNull);
      expect(sources().composer.sources, contains(notifier.player));
      expect(container.read(bleConnectionManagerProvider).safety.isSessionActive, isTrue,
          reason: '会话计时从播放开始，30s 超时是无限循环波形的唯一兜底');
    });

    test('play 空波形是 no-op', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(0));

      expect(notifier.player, isNull);
      expect(container.read(wavePlaybackProvider).hasPattern, isFalse);
      expect(sources().composer.sources, isEmpty);
    });

    test('后启动者抢占前者：旧播放器被顶掉并注销', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(3, id: 'w1'), loopCount: 0);
      final first = notifier.player!;

      notifier.play(patternOf(4, id: 'w2'), loopCount: 1);

      expect(first.wasPreempted, isTrue);
      expect(first.isFinished, isTrue);
      expect(sources().composer.sources, isNot(contains(first)));
      expect(sources().composer.sources, contains(notifier.player));
      expect(container.read(wavePlaybackProvider).patternId, 'w2');
      expect(container.read(wavePlaybackProvider).frameCount, 4);
    });

    test('stop：注销、结束会话、状态回落', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(8, id: 'w1'));

      notifier.stop();

      final state = container.read(wavePlaybackProvider);
      expect(state.patternId, isNull);
      expect(state.isFinished, isTrue);
      expect(state.isPlaying, isFalse);
      expect(state.position, 8, reason: '停止后进度视为走完，界面不会卡在中途');
      expect(notifier.player, isNull);
      expect(sources().composer.sources, isEmpty);
      expect(container.read(bleConnectionManagerProvider).safety.isSessionActive, isFalse);
    });

    test('未播放时 stop 是安全的 no-op', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.stop();
      expect(container.read(wavePlaybackProvider).hasPattern, isFalse);
    });

    test('restart：回到起点并重新开始会话计时', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(3, id: 'w1'));
      final player = notifier.player!;
      player.onFrameSent(0);
      player.onFrameSent(1);

      notifier.restart();

      expect(player.position, 0);
      expect(player.isFinished, isFalse);
      expect(container.read(wavePlaybackProvider).position, 0);
      expect(container.read(bleConnectionManagerProvider).safety.isSessionActive, isTrue);
    });

    test('播完后自动注销并结束会话（不留僵尸源）', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(2, id: 'w1'));
      final player = notifier.player!;

      player.onFrameSent(0);
      player.onFrameSent(1); // 播完 → onProgress → 自动 detach

      expect(player.isFinished, isTrue);
      expect(notifier.player, isNull);
      expect(sources().composer.sources, isEmpty);
      expect(container.read(wavePlaybackProvider).isFinished, isTrue);
      expect(container.read(bleConnectionManagerProvider).safety.isSessionActive, isFalse);
    });
  });

  group('单通道开关', () {
    test('stopChannel / resumeChannel 只影响指定通道', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(6, id: 'w1'));

      expect(container.read(isChannelPlayingProvider(ChannelId.a)), isTrue);
      expect(container.read(isChannelPlayingProvider(ChannelId.b)), isTrue);

      notifier.stopChannel(ChannelId.a);
      expect(container.read(wavePlaybackProvider).stoppedChannels, contains(ChannelId.a));
      expect(container.read(isChannelPlayingProvider(ChannelId.a)), isFalse);
      expect(
        container.read(isChannelPlayingProvider(ChannelId.b)),
        isTrue,
        reason: '停一个通道不能连带停掉另一个 —— 单通道驱动是常用玩法',
      );

      notifier.resumeChannel(ChannelId.a);
      expect(container.read(isChannelPlayingProvider(ChannelId.a)), isTrue);
    });

    test('未播放时切换通道不抛异常', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.stopChannel(ChannelId.a);
      notifier.resumeChannel(ChannelId.b);
      expect(container.read(wavePlaybackProvider).stoppedChannels, isEmpty);
    });
  });

  group('isPatternPlayingProvider', () {
    test('只对正在播的那条返回 true', () {
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(4, id: 'w1'));

      expect(container.read(isPatternPlayingProvider('w1')), isTrue);
      expect(container.read(isPatternPlayingProvider('w2')), isFalse);

      notifier.stop();
      expect(container.read(isPatternPlayingProvider('w1')), isFalse);
    });
  });

  group('断线', () {
    Future<void> connect() async {
      container.read(deviceRuntimeProvider);
      await container.read(deviceRuntimeProvider.notifier).connect(
            FakeBleTransport.defaultDevices.first.id,
            deviceName: FakeBleTransport.defaultDevices.first.name,
          );
    }

    test('断线即停，且不自动续播', () async {
      await connect();
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(50, id: 'w1'), loopCount: 0);
      expect(container.read(wavePlaybackProvider).isPlaying, isTrue);

      await container.read(deviceRuntimeProvider.notifier).disconnect();
      await pumpEventQueue();

      expect(container.read(wavePlaybackProvider).isPlaying, isFalse);
      expect(container.read(wavePlaybackProvider).patternId, isNull);
      expect(notifier.player, isNull);
      expect(
        sources().composer.sources.whereType<WavePlayer>(),
        isEmpty,
        reason: '合成器里还会有握手源，这里只关心波形源有没有被注销干净',
      );
    });

    test('重连成功后不会自己恢复播放（旧意图不复活）', () async {
      await connect();
      final notifier = container.read(wavePlaybackProvider.notifier);
      notifier.play(patternOf(50, id: 'w1'), loopCount: 0);

      await container.read(deviceRuntimeProvider.notifier).disconnect();
      await pumpEventQueue();
      await connect();
      await pumpEventQueue();

      expect(
        container.read(wavePlaybackProvider).hasPattern,
        isFalse,
        reason: '中断期间的设备状态未知，「刚才在播」不等于「现在该继续出」',
      );
      expect(sources().composer.sources.whereType<WavePlayer>(), isEmpty);
    });
  });
}

/// 只是给「取合成器」这件事一个短名字，避免每处都写一长串链式读取。
class B0ComposerSources {
  const B0ComposerSources(this.container);

  final ProviderContainer container;

  B0FrameComposer get composer => container.read(bleConnectionManagerProvider).composer;
}
