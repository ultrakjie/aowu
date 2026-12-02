import 'package:dglab/core/llm/tool_names.dart';
import 'package:dglab/core/llm/tool_registry.dart';
import 'package:flutter_test/flutter_test.dart';

/// [ToolRegistry] 的单测：白名单三道门、schema 形状、端口委托、失败收敛。
///
/// 端口用本文件里的 fake 实现 —— 工具定义与注册中心不依赖任何
/// Flutter / 设备代码，正是 docs/03 §4 要求的可测性。
void main() {
  late ToolRegistry registry;
  late _FakeDevicePort device;
  late _FakeWavePort wave;

  setUp(() {
    registry = ToolRegistry.defaultRegistry();
    device = _FakeDevicePort();
    wave = _FakeWavePort();
  });

  ToolContext ctx() => ToolContext(device: device, wave: wave);

  group('注册表', () {
    test('默认注册全部 13 个工具', () {
      for (final name in ToolNames.all) {
        expect(registry.contains(name), isTrue, reason: '缺少工具 $name');
      }
      expect(registry.byName(ToolNames.setSoftLimit), isNotNull);
    });

    test('schemasFor 输出 OpenAI 兼容形状', () {
      final schemas = registry.schemasFor(ToolNames.all.toSet());
      expect(schemas, hasLength(ToolNames.all.length));
      for (final schema in schemas) {
        expect(schema['type'], 'function');
        final function = schema['function'] as Map<String, dynamic>;
        expect(function['name'], isNotNull);
        expect(function['description'], isNotNull);
        expect(function['strict'], isTrue);
        expect((function['parameters'] as Map<String, dynamic>)['type'], 'object');
      }
    });

    test('schemasFor 按白名单过滤：未授权的 set_soft_limit 不下发', () {
      final without = registry.schemasFor(
        (ToolNames.all.toSet()..remove(ToolNames.setSoftLimit)),
      );
      final names = <String>[
        for (final schema in without) (schema['function'] as Map<String, dynamic>)['name'] as String,
      ];
      expect(names, isNot(contains(ToolNames.setSoftLimit)));
      expect(names, hasLength(ToolNames.all.length - 1));
    });
  });

  group('dispatch 白名单（第三道门）', () {
    test('白名单外的工具返回 forbidden，不触达端口', () async {
      final result = await registry.dispatch(
        ToolNames.deviceGetStatus,
        <String, dynamic>{},
        ctx(),
        allowed: <String>{},
      );
      expect(result, isA<ToolFail>());
      expect((result as ToolFail).code, 'forbidden');
      expect(device.calls, isEmpty);
    });

    test('未知工具返回 unknown_tool 并带可用清单提示', () async {
      final result = await registry.dispatch(
        'make_coffee',
        <String, dynamic>{},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect((result as ToolFail).code, 'unknown_tool');
      expect(result.hint, contains(ToolNames.playWaveform));
    });
  });

  group('端口委托', () {
    test('device_get_status → device.status()', () async {
      final result = await registry.dispatch(
        ToolNames.deviceGetStatus,
        <String, dynamic>{},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(device.calls, <String>['status']);
      expect(result.toJson()['ok'], isTrue);
      expect(result.toJson()['connected'], isTrue);
    });

    test('set_strength 参数原样透传', () async {
      await registry.dispatch(
        ToolNames.setStrength,
        <String, dynamic>{'channel': 'a', 'mode': 'set', 'value': 42},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(device.lastStrength, <String>['a', 'set', '42']);
    });

    test('play_waveform 取 args["waveform"] 子对象', () async {
      final waveform = <String, dynamic>{
        'kind': 'spec',
        'name': '测试波',
        'seed': 7,
        'duration_ms': 2000,
        'channels': <String, dynamic>{},
      };
      await registry.dispatch(
        ToolNames.playWaveform,
        <String, dynamic>{'waveform': waveform},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.lastSpec, same(waveform));
    });

    test('play_waveform 没有 waveform 子对象时整个 args 兜底传入', () async {
      await registry.dispatch(
        ToolNames.playWaveform,
        <String, dynamic>{'kind': 'spec', 'name': '兜底', 'seed': 1, 'duration_ms': 2000, 'channels': <String, dynamic>{}},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.lastSpec?['name'], '兜底');
    });

    test('list_saved_waveforms → wave.savedList()', () async {
      final result = await registry.dispatch(
        ToolNames.listSavedWaveforms,
        <String, dynamic>{},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.calls, <String>['savedList']);
      final json = result.toJson();
      expect(json['ok'], isTrue);
      expect((json['items'] as List<dynamic>).single['id'], 'saved_1');
    });

    test('play_saved_waveform → wave.playSaved()，hold_seconds 被解析成 Duration', () async {
      final result = await registry.dispatch(
        ToolNames.playSavedWaveform,
        <String, dynamic>{'waveform_id': 'saved_1', 'hold_seconds': 180},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.calls, <String>['playSaved']);
      expect(wave.lastHold, const Duration(seconds: 180));
      expect(result.toJson()['ok'], isTrue);
    });

    test('list_builtin_waveforms → wave.builtinList()', () async {
      final result = await registry.dispatch(
        ToolNames.listBuiltinWaveforms,
        <String, dynamic>{},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.calls, <String>['builtinList']);
      final json = result.toJson();
      expect(json['ok'], isTrue);
      expect(json['items'], isA<List<dynamic>>());
    });

    // 2026-11 长时输出：hold_seconds 把「波形多长」与「输出多久」解耦。
    test('play_waveform 的 hold_seconds 解析成 holdFor 传给端口', () async {
      await registry.dispatch(
        ToolNames.playWaveform,
        <String, dynamic>{
          'hold_seconds': 300,
          'waveform': <String, dynamic>{
            'kind': 'spec',
            'name': '五分钟渐强',
            'seed': 3,
            'duration_ms': 6000,
            'channels': <String, dynamic>{},
          },
        },
        ctx(),
        allowed: ToolNames.all.toSet(),
      );

      expect(wave.lastHold, const Duration(seconds: 300), reason: '「五分钟」应成为 300s 授权');
    });

    test('hold_seconds 缺省或 0 时不做长时授权（只播一遍）', () async {
      final waveform = <String, dynamic>{
        'kind': 'spec',
        'name': '单遍',
        'seed': 1,
        'duration_ms': 2000,
        'channels': <String, dynamic>{},
      };

      await registry.dispatch(
        ToolNames.playWaveform,
        <String, dynamic>{'waveform': waveform},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.lastHold, isNull, reason: '未传 hold_seconds');

      await registry.dispatch(
        ToolNames.playWaveform,
        <String, dynamic>{'hold_seconds': 0, 'waveform': waveform},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.lastHold, isNull, reason: '0 表示不额外持续，而不是「零秒授权」');
    });

    test('renew_playback 把 seconds 透传给端口', () async {
      final result = await registry.dispatch(
        ToolNames.renewPlayback,
        <String, dynamic>{'seconds': 120},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );

      expect(wave.calls, contains('renewPlayback'));
      expect(wave.lastHold, const Duration(seconds: 120));
      expect(result.toJson()['ok'], isTrue);
    });

    test('renew_playback 不传 seconds 时按默认租约续期', () async {
      await registry.dispatch(
        ToolNames.renewPlayback,
        <String, dynamic>{},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect(wave.lastHold, isNull, reason: 'null 交给端口按配置租约续期');
    });
  });

  group('失败收敛', () {
    test('handler 抛异常 → tool_crashed，不掀翻调用方', () async {
      device.throwOnStatus = true;
      final result = await registry.dispatch(
        ToolNames.deviceGetStatus,
        <String, dynamic>{},
        ctx(),
        allowed: ToolNames.all.toSet(),
      );
      expect((result as ToolFail).code, 'tool_crashed');
    });

    test('ToolOk.toJson → {"ok":true, ...payload}', () {
      final json = ToolResult.ok(<String, dynamic>{'applied': true}).toJson();
      expect(json, <String, dynamic>{'ok': true, 'applied': true});
    });

    test('ToolFail.toJson 带 error/message/hint', () {
      final json = ToolResult.fail('out_of_range', '超了', hint: '降低').toJson();
      expect(json['ok'], isFalse);
      expect(json['error'], 'out_of_range');
      expect(json['message'], '超了');
      expect(json['hint'], '降低');
    });
  });
}

class _FakeDevicePort implements DeviceControlPort {
  final List<String> calls = <String>[];
  List<String>? lastStrength;
  bool throwOnStatus = false;

  @override
  ToolResult status() {
    if (throwOnStatus) throw StateError('boom');
    calls.add('status');
    return ToolResult.ok(<String, dynamic>{'connected': true});
  }

  @override
  Future<ToolResult> setStrength({
    required String channel,
    required String mode,
    required int value,
  }) async {
    calls.add('setStrength');
    lastStrength = <String>[channel, mode, '$value'];
    return ToolResult.ok(<String, dynamic>{'applied': true});
  }

  @override
  Future<ToolResult> stopWaveform({required String channel}) async {
    calls.add('stopWaveform');
    return ToolResult.ok(<String, dynamic>{'stopped': true});
  }

  @override
  Future<ToolResult> emergencyStop() async {
    calls.add('emergencyStop');
    return ToolResult.ok(<String, dynamic>{'stopped': true});
  }

  @override
  Future<ToolResult> setSoftLimit({
    required String channel,
    required int value,
    required String reason,
  }) async {
    calls.add('setSoftLimit');
    return ToolResult.ok(<String, dynamic>{'applied': true});
  }
}

class _FakeWavePort implements WaveformControlPort {
  final List<String> calls = <String>[];
  Map<String, dynamic>? lastSpec;

  /// 最近一次申请的持续时长（`hold_seconds` 的解析结果）。
  Duration? lastHold;

  @override
  ToolResult builtinList() {
    calls.add('builtinList');
    return ToolResult.ok(<String, dynamic>{
      'items': <Map<String, dynamic>>[
        <String, dynamic>{'name': '呼吸', 'duration_ms': 1400, 'style': '柔和绵长'},
      ],
    });
  }

  @override
  Future<ToolResult> playSpec(Map<String, dynamic> waveformJson, {Duration? holdFor}) async {
    calls.add('playSpec');
    lastSpec = waveformJson;
    lastHold = holdFor;
    return ToolResult.ok(<String, dynamic>{'waveformId': 'wf_1', 'name': '测试波'});
  }

  @override
  ToolResult savedList() {
    calls.add('savedList');
    return ToolResult.ok(<String, dynamic>{
      'count': 1,
      'items': <Map<String, dynamic>>[
        <String, dynamic>{'id': 'saved_1', 'name': '我捏的', 'frames': 20},
      ],
    });
  }

  @override
  Future<ToolResult> playSaved({required String waveformId, Duration? holdFor}) async {
    calls.add('playSaved');
    lastHold = holdFor;
    return ToolResult.ok(<String, dynamic>{'waveformId': waveformId, 'name': '我捏的'});
  }

  @override
  Future<ToolResult> playRaw(Map<String, dynamic> args, {Duration? holdFor}) async {
    calls.add('playRaw');
    lastSpec = args;
    lastHold = holdFor;
    return ToolResult.ok(<String, dynamic>{'waveformId': 'wf_2'});
  }

  @override
  Future<ToolResult> renewPlayback({Duration? request}) async {
    calls.add('renewPlayback');
    lastHold = request;
    return ToolResult.ok(<String, dynamic>{'granted_seconds': request?.inSeconds ?? 30});
  }
}
