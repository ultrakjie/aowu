import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/waveform/domain/wave_spec.dart';
import 'package:flutter_test/flutter_test.dart';

/// [WaveSpec] 及三个子值对象（`CurveSpec` / `RhythmSpec` / `ChannelSpec`）的解析与校验。
///
/// 这一层的输入**全部来自大模型**，因此测试的重点不是「正常路径能跑通」，
/// 而是「模型乱填时不会把系统带坏」：
/// - 该拒的必须拒（返回 `err`，让工具层把原因回填给模型重试）
/// - 能容错的必须容错（字符串包 JSON、紧凑字段名 `f`/`s`、缺失字段回落默认）
void main() {
  /// 一份最小的合法 spec 轨 JSON。
  Map<String, dynamic> specJson({
    Object? aChannel = const {
      'silent': false,
      'strength': {'type': 'plateau', 'value': 40},
      'freq': {'type': 'plateau', 'value': 10},
    },
    Object? bChannel = const {'silent': true},
    Object? durationMs = 1000,
    Object? name = '测试波形',
    Object? seed = 3,
  }) =>
      <String, dynamic>{
        'name': name,
        'seed': seed,
        'duration_ms': durationMs,
        'channels': <String, dynamic>{'a': aChannel, 'b': bChannel},
      };

  group('frameCount 与 duration', () {
    test('450ms 向上取整为 5 帧', () {
      final spec = WaveSpec(kind: WaveSpecKind.spec, name: 'x', durationMs: 450);
      expect(spec.frameCount, 5, reason: 'ceil(4.5) = 5');
      expect(spec.duration, const Duration(milliseconds: 500));
    });

    test('不足一帧时至少 1 帧', () {
      expect(WaveSpec(kind: WaveSpecKind.spec, name: 'x', durationMs: 40).frameCount, 1);
      expect(WaveSpec(kind: WaveSpecKind.spec, name: 'x', durationMs: 100).frameCount, 1);
    });

    test('超过 30 秒时被夹到帧数上限', () {
      final spec = WaveSpec(kind: WaveSpecKind.spec, name: 'x', durationMs: 999999);
      expect(spec.frameCount, WaveSpecLimits.maxFrames);
      expect(WaveSpecLimits.maxFrames, 300);
      expect(WaveSpecLimits.maxRawSegments, 1200);
    });
  });

  group('解析：LLM 容错（2026-10-09 真机 invalid_args 修复）', () {
    test('曲线 type 别名能被识别', () {
      // 模型常写 random/linear/constant 而不是 random_walk/ramp/plateau。
      final result = WaveSpec.parse(const {
        'name': '别名测试',
        'duration_ms': 1000,
        'channels': {
          'a': {
            'silent': false,
            'strength': {'type': 'random', 'min': 10, 'max': 50},
            'freq': {'type': 'constant', 'value': 100},
          },
          'b': {'silent': true},
        },
      });
      expect(result.isOk, isTrue, reason: 'random/constant 应作为别名被接受');
      final spec = result.valueOrNull!;
      expect(spec.channels[ChannelId.a]!.strength!.type, CurveType.randomWalk);
      expect(spec.channels[ChannelId.a]!.freq!.type, CurveType.plateau);
    });

    test('通道键名变体（channelA / B）能被归一', () {
      final result = WaveSpec.parse(const {
        'name': '键名测试',
        'duration_ms': 1000,
        'channels': {
          'channelA': {
            'silent': false,
            'strength': {'type': 'plateau', 'value': 40},
            'freq': {'type': 'plateau', 'value': 10},
          },
          'B': {'silent': true},
        },
      });
      expect(result.isOk, isTrue, reason: 'channelA/B 应被归一为 a/b');
      final spec = result.valueOrNull!;
      expect(spec.channels[ChannelId.a]!.silent, isFalse);
      expect(spec.channels[ChannelId.b]!.silent, isTrue);
    });

    test('缺 channels 但顶层有 strength/freq 时包装为 A 通道', () {
      final result = WaveSpec.parse(const {
        'name': '偷懒写法',
        'duration_ms': 1000,
        'strength': {'type': 'ramp', 'from': 10, 'to': 50},
        'freq': {'type': 'plateau', 'value': 100},
      });
      expect(result.isOk, isTrue, reason: '单通道偷懒写法应被接受');
      final spec = result.valueOrNull!;
      final aStrengthType = spec.channels[ChannelId.a]?.strength?.type;
      // ignore: avoid_print
      print('DEBUG2 aIsNull=${spec.channels[ChannelId.a] == null} strengthType=$aStrengthType runtimeType=${aStrengthType.runtimeType}');
      expect(aStrengthType, CurveType.ramp);
      // fallback 只包装 A 通道；B 缺省即静音（channelSpec 对缺失通道回落 silentChannel）。
      expect(spec.channels[ChannelId.b]?.silent ?? true, isTrue);
    });

    test('失败时 err 携带具体原因（供模型自纠）', () {
      final result = WaveSpec.parse(const {
        'name': '坏参数',
        'duration_ms': 1000,
        'channels': {
          'a': {'silent': false},
          'b': {'silent': true},
        },
      });
      expect(result.isOk, isFalse);
      final message = result.fold((failure) => failure.message, (_) => '');
      expect(message, contains('strength'), reason: '错误信息应指明缺什么，而不是笼统的无法解析');
    });
  });

  group('解析：spec 轨', () {
    test('合法 JSON 解析成功且可往返', () {
      final result = WaveSpec.parse(specJson());
      expect(result.isOk, isTrue);

      final spec = result.valueOrNull!;
      expect(spec.kind, WaveSpecKind.spec);
      expect(spec.name, '测试波形');
      expect(spec.seed, 3);
      expect(spec.durationMs, 1000);
      expect(spec.channelSpec(ChannelId.a).strength, CurveSpec.plateau(40));
      expect(spec.channelSpec(ChannelId.b).silent, isTrue);

      final again = WaveSpec.parse(spec.toJson());
      expect(again.isOk, isTrue);
      expect(again.valueOrNull, spec, reason: 'toJson → parse 必须回到同一个值对象');
    });

    test('被当作字符串塞进来的 JSON 也能解析（实测里模型经常这么干）', () {
      final encoded = WaveSpec.parse(specJson()).valueOrNull!.toJson();
      final result = WaveSpec.parse(
        '{"kind":"spec","name":"测试波形","seed":3,"duration_ms":1000,'
        '"channels":{"a":{"silent":false,"strength":{"type":"plateau","value":40},'
        '"freq":{"type":"plateau","value":10}},"b":{"silent":true}}}',
      );
      expect(result.isOk, isTrue);
      expect(result.valueOrNull!.toJson(), encoded);
    });

    test('完全不是 JSON 对象时返回错误而不是抛异常', () {
      final result = WaveSpec.parse('这不是 JSON');
      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('JSON'));
    });

    test('两通道都静音 → 拒绝（波形不会有任何输出）', () {
      final result = WaveSpec.parse(
        specJson(aChannel: const {'silent': true}),
      );
      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('静音'));
    });

    test('duration 越界被夹到合法区间，而不是拒绝（模型乱给数字是常态）', () {
      final big = WaveSpec.parse(specJson(durationMs: 99999));
      expect(big.isOk, isTrue);
      expect(big.valueOrNull!.durationMs, WaveSpecLimits.maxDurationMs);

      final small = WaveSpec.parse(specJson(durationMs: 1));
      expect(small.isOk, isTrue);
      expect(small.valueOrNull!.durationMs, WaveSpecLimits.minDurationMs);

      // 手工构造（绕开解析夹紧）时，issues 才是唯一能拦下越界时长的地方
      const outOfRange = WaveSpec(kind: WaveSpecKind.spec, name: 'x', durationMs: 99999);
      expect(outOfRange.issues().join(), contains('duration_ms'));
    });

    test('通道缺 strength 包络 → 拒绝', () {
      final result = WaveSpec.parse(
        specJson(aChannel: const {
          'silent': false,
          'freq': {'type': 'plateau', 'value': 10},
        }),
      );
      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('strength'));
    });
  });

  group('解析：raw 轨', () {
    test('没有 kind 但带 segments 时自动判定为 raw', () {
      final result = WaveSpec.parse(<String, dynamic>{
        'name': '怪异波形',
        'channels': <String, dynamic>{
          'a': <String, dynamic>{
            'segments': <Object>[
              {'f': 30, 's': 20},
              {'f': 31, 's': 40},
            ],
          },
        },
      });

      expect(result.isOk, isTrue);
      final spec = result.valueOrNull!;
      expect(spec.kind, WaveSpecKind.raw);
      expect(spec.rawOf(ChannelId.a).length, 2);
      expect(spec.rawOf(ChannelId.a).first, const WaveSegment(freq: 30, strength: 20));
      // 2 段 = 50ms，被夹到时长下限 100ms
      expect(spec.durationMs, WaveSpecLimits.minDurationMs);
    });

    test('紧凑字段名 f/s 与全称 freq/strength 都接受', () {
      final result = WaveSpec.parse(<String, dynamic>{
        'channels': <String, dynamic>{
          'a': <String, dynamic>{
            'segments': <Object>[
              {'f': 30, 's': 20},
              {'freq': 31, 'strength': 40},
            ],
          },
        },
      });

      final segments = result.valueOrNull!.rawOf(ChannelId.a);
      expect(segments[0], const WaveSegment(freq: 30, strength: 20));
      expect(segments[1], const WaveSegment(freq: 31, strength: 40));
    });

    test('时长由最长通道的段数推导', () {
      final result = WaveSpec.parse(<String, dynamic>{
        'channels': <String, dynamic>{
          'a': <String, dynamic>{
            'segments': <Object>[
              for (var i = 0; i < 6; i++) {'f': 10 + i, 's': 50},
            ],
          },
        },
      });

      expect(result.valueOrNull!.rawOf(ChannelId.a).length, 6);
      expect(result.valueOrNull!.durationMs, 150, reason: '6 段 × 25ms');
    });

    test('段数超过 1200 时被截断（防 token 滥用）', () {
      final result = WaveSpec.parse(<String, dynamic>{
        'channels': <String, dynamic>{
          'a': <String, dynamic>{
            'segments': <Object>[
              for (var i = 0; i < 1300; i++) {'f': 30, 's': 50},
            ],
          },
        },
      });

      expect(result.valueOrNull!.rawOf(ChannelId.a).length, WaveSpecLimits.maxRawSegments);
    });

    test('raw 轨没有任何 segments → 拒绝', () {
      final result = WaveSpec.parse(<String, dynamic>{
        'kind': 'raw',
        'channels': <String, dynamic>{'a': <String, dynamic>{'silent': true}},
      });
      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('segments'));
    });

    test('raw 轨的 issues 恒为空（解析时已按段校验）', () {
      final spec = WaveSpec(
        kind: WaveSpecKind.raw,
        name: 'x',
        rawSegments: <ChannelId, List<WaveSegment>>{
          ChannelId.a: const <WaveSegment>[WaveSegment(freq: 999, strength: 999)],
        },
      );
      expect(spec.issues(), isEmpty, reason: '越界段是协议允许的「作废」手段，不是参数错误');
    });
  });

  group('CurveSpec', () {
    test('describe 覆盖全部原语', () {
      expect(CurveSpec.plateau(40).describe(), '恒定 40');
      expect(CurveSpec.ramp(from: 0, to: 80).describe(), '0 → 80');
      expect(CurveSpec.ramp(from: 0, to: 80, jitter: 5).describe(), contains('±5'));
      expect(
        CurveSpec.sine(center: 50, amplitude: 50, periodMs: 900).describe(),
        contains('中心 50'),
      );
      expect(CurveSpec.chaotic(min: 0, max: 100).describe(), contains('逐段随机'));
      expect(CurveSpec.keyframes(const <int>[1, 2, 3]).describe(), contains('3 帧'));
    });

    test('issues 逐个原语校验取值域与必填参数', () {
      expect(CurveSpec.plateau(150).issues(lower: 0, upper: 100), isNotEmpty);
      expect(
        const CurveSpec(type: CurveType.plateau).issues(lower: 0, upper: 100),
        contains('plateau 缺少 value'),
      );

      expect(CurveSpec.ramp(from: 0, to: 100).issues(lower: 0, upper: 100), isEmpty);
      expect(
        const CurveSpec(type: CurveType.ramp, from: 0).issues(lower: 0, upper: 100),
        contains('ramp 需要 from 与 to'),
      );

      expect(
        CurveSpec.pulse(low: 0, high: 100, periodMs: 50).issues(lower: 0, upper: 100),
        contains('pulse 的 period_ms 至少为 100'),
      );
      expect(
        CurveSpec.pulse(low: 0, high: 100, periodMs: 500, duty: 1.5)
            .issues(lower: 0, upper: 100),
        contains('pulse 的 duty 必须落在 0~1 开区间'),
      );

      expect(
        CurveSpec.sine(center: 50, amplitude: -1, periodMs: 500).issues(lower: 0, upper: 100),
        contains('sine 的 amplitude 不能为负'),
      );
      expect(
        CurveSpec.sine(center: 100, amplitude: 50, periodMs: 500).issues(lower: 0, upper: 100),
        isEmpty,
        reason: '中心±振幅越界不算错误 —— 合成器会把采样结果夹回取值域',
      );
      expect(
        CurveSpec.sine(center: 200, amplitude: 50, periodMs: 500).issues(lower: 0, upper: 100).join(),
        contains('center'),
        reason: '但中心本身越界是错误，只有振幅不做域校验',
      );

      expect(
        CurveSpec.randomWalk(min: 70, max: 10).issues(lower: 0, upper: 100),
        contains('min 不能大于 max'),
      );

      expect(
        CurveSpec.keyframes(const <int>[1, 101]).issues(lower: 0, upper: 100),
        contains('keyframes 含越界值 101（允许 0~100）'),
      );

      expect(
        CurveSpec(type: CurveType.plateau, value: 10, jitter: -1).issues(lower: 0, upper: 100),
        contains('jitter 不能为负'),
      );
    });

    test('keyframes 数量超过上限时被拦下', () {
      final tooMany = List<int>.filled(WaveSpecLimits.maxKeyframes + 1, 10);
      expect(
        CurveSpec.keyframes(tooMany).issues(lower: 0, upper: 100).join(),
        contains('超过上限'),
      );
    });

    test('fromJson 忽略未知 type 返回 null', () {
      expect(CurveSpec.fromJson(const <String, dynamic>{'type': '未知原语'}), isNull);
      expect(CurveSpec.fromJson('不是对象'), isNull);
      expect(CurveSpec.fromJson(const <String, dynamic>{'type': 'random_walk'})!.type,
          CurveType.randomWalk);
    });

    test('toJson 只写与默认值不同的字段（省 token）', () {
      expect(CurveSpec.plateau(40).toJson(), <String, dynamic>{'type': 'plateau', 'value': 40});
      expect(
        CurveSpec.pulse(low: 0, high: 100, periodMs: 500).toJson().containsKey('duty'),
        isFalse,
        reason: 'duty 等于默认 0.5 时不写',
      );
      expect(
        CurveSpec.randomWalk(min: 0, max: 100).toJson().keys,
        containsAll(<String>['type', 'min', 'max', 'step', 'hold_ms']),
      );
    });

    test('值相等覆盖 values 列表', () {
      expect(
        CurveSpec.keyframes(const <int>[1, 2, 3]),
        CurveSpec.keyframes(const <int>[1, 2, 3]),
      );
      expect(
        CurveSpec.keyframes(const <int>[1, 2, 3]),
        isNot(CurveSpec.keyframes(const <int>[1, 2, 4])),
      );
      expect(
        CurveSpec.keyframes(const <int>[1, 2, 3]).hashCode,
        CurveSpec.keyframes(const <int>[1, 2, 3]).hashCode,
      );
    });
  });

  group('RhythmSpec', () {
    test('continuous 恒为爆发段，silence 恒不爆发', () {
      expect(RhythmSpec.continuous.isBurstingAt(0), isTrue);
      expect(RhythmSpec.continuous.isBurstingAt(99999), isTrue);
      expect(const RhythmSpec(type: RhythmType.silence).isBurstingAt(0), isFalse);
    });

    test('burst 按 burst/gap 交替（周期 1000ms）', () {
      final rhythm = const RhythmSpec(type: RhythmType.burst, burstMs: 400, gapMs: 600);
      expect(rhythm.isBurstingAt(0), isTrue);
      expect(rhythm.isBurstingAt(399), isTrue);
      expect(rhythm.isBurstingAt(400), isFalse);
      expect(rhythm.isBurstingAt(999), isFalse);
      expect(rhythm.isBurstingAt(1000), isTrue, reason: '第二个周期的开头');
    });

    test('burst 的时长下限是 100ms', () {
      expect(
        const RhythmSpec(type: RhythmType.burst, burstMs: 50, gapMs: 50).issues(),
        hasLength(2),
      );
      expect(
        const RhythmSpec(type: RhythmType.burst, burstMs: 400, gapMs: 600).issues(),
        isEmpty,
      );
    });

    test('toJson 只在 burst 时写出时长', () {
      expect(RhythmSpec.continuous.toJson(), <String, dynamic>{'type': 'continuous'});
      expect(
        const RhythmSpec(type: RhythmType.burst).toJson().keys,
        containsAll(<String>['type', 'burst_ms', 'gap_ms']),
      );
    });
  });

  group('ChannelSpec', () {
    test('静音通道无需 strength/freq', () {
      expect(ChannelSpec.silentChannel.issues(), isEmpty);
    });

    test('非静音通道缺 strength 或 freq 各有提示', () {
      const both = ChannelSpec();
      expect(both.issues().length, 2);

      const onlyStrength = ChannelSpec(strength: CurveSpec(type: CurveType.plateau, value: 30));
      expect(onlyStrength.issues().join(), contains('freq'));

      const complete = ChannelSpec(
        strength: CurveSpec(type: CurveType.plateau, value: 30),
        freq: CurveSpec(type: CurveType.plateau, value: 10),
      );
      expect(complete.issues(), isEmpty);
    });

    test('issues 的取值域随参数变化（强度 0–100、频率 10–240）', () {
      const outOfRange = ChannelSpec(
        strength: CurveSpec(type: CurveType.plateau, value: 150),
        freq: CurveSpec(type: CurveType.plateau, value: 5),
      );
      expect(outOfRange.issues().join(), contains('strength'));
      expect(outOfRange.issues().join(), contains('freq'));
    });

    test('fromJson：silent 短路，非静音解析三条曲线', () {
      expect(
        ChannelSpec.fromJson(const <String, dynamic>{'silent': true}),
        ChannelSpec.silentChannel,
      );

      final parsed = ChannelSpec.fromJson(const <String, dynamic>{
        'silent': false,
        'strength': <String, dynamic>{'type': 'ramp', 'from': 0, 'to': 80},
        'freq': <String, dynamic>{'type': 'plateau', 'value': 30},
        'rhythm': <String, dynamic>{'type': 'burst', 'burst_ms': 300, 'gap_ms': 700},
      });
      expect(parsed.silent, isFalse);
      expect(parsed.strength!.type, CurveType.ramp);
      expect(parsed.rhythm.type, RhythmType.burst);
      expect(parsed.rhythm.burstMs, 300);
    });

    test('fromJson 传入 null 时回落为静音通道', () {
      expect(ChannelSpec.fromJson(null), ChannelSpec.silentChannel);
    });
  });

  group('WaveSpec 不变量', () {
    test('channelSpec / rawOf 对缺失通道返回安全默认值', () {
      const spec = WaveSpec(kind: WaveSpecKind.spec, name: 'x');
      expect(spec.channelSpec(ChannelId.a), ChannelSpec.silentChannel);
      expect(spec.rawOf(ChannelId.b), isEmpty);
    });

    test('copyWith 只改指定字段', () {
      final spec = WaveSpec(
        kind: WaveSpecKind.spec,
        name: '甲',
        seed: 1,
        durationMs: 500,
        channels: <ChannelId, ChannelSpec>{
          ChannelId.a: ChannelSpec(strength: CurveSpec.plateau(30)),
        },
      );
      final renamed = spec.copyWith(name: '乙');
      expect(renamed.name, '乙');
      expect(renamed.seed, 1);
      expect(renamed.durationMs, 500);
      expect(renamed.kind, WaveSpecKind.spec);
    });

    test('值相等：通道与 raw 段逐项比较', () {
      const a = WaveSpec(kind: WaveSpecKind.spec, name: 'x', seed: 1, durationMs: 500);
      const b = WaveSpec(kind: WaveSpecKind.spec, name: 'x', seed: 1, durationMs: 500);
      expect(a, b);
      expect(a.hashCode, b.hashCode);

      expect(a, isNot(b.copyWith(seed: 2)));
      expect(a, isNot(b.copyWith(name: 'y')));

      final raw1 = WaveSpec(
        kind: WaveSpecKind.raw,
        name: 'x',
        rawSegments: <ChannelId, List<WaveSegment>>{
          ChannelId.a: const <WaveSegment>[WaveSegment(freq: 10, strength: 10)],
        },
      );
      final raw2 = WaveSpec(
        kind: WaveSpecKind.raw,
        name: 'x',
        rawSegments: <ChannelId, List<WaveSegment>>{
          ChannelId.a: const <WaveSegment>[WaveSegment(freq: 10, strength: 10)],
        },
      );
      expect(raw1, raw2);
      expect(
        raw1,
        isNot(
          raw2.copyWith(
            rawSegments: <ChannelId, List<WaveSegment>>{
              ChannelId.a: const <WaveSegment>[WaveSegment(freq: 10, strength: 11)],
            },
          ),
        ),
      );
    });
  });
}
