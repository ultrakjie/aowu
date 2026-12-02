import 'package:dglab/core/ble/ble_transport.dart';
import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/llm/tool_registry.dart';
import 'package:dglab/features/waveform/domain/output_plan.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/device_link_providers.dart';
import 'package:dglab/providers/output_plan.dart';
import 'package:dglab/providers/tool_ports.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 输出计划（2026-11）：解析校验 + 按时间轴自动执行。
///
/// 这是「模型在用户不说话时持续下发指令」的实现层 —— 它一旦跑错，
/// 用户看到的是「设备自己在动」或「说好每 30 秒一次结果只动了一次」，
/// 所以解析与调度两条路径都要有回归。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const maxTotalMs = 10 * 60 * 1000;

  group('OutputPlan.parse', () {
    test('steps 按时刻稳定排序，同刻保持提交顺序', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '先加强再播',
          'total_seconds': 60,
          'steps': <dynamic>[
            <String, dynamic>{'at_seconds': 30, 'action': 'stop_waveform', 'channel': 'a'},
            <String, dynamic>{'at_seconds': 0, 'action': 'set_strength', 'channel': 'a', 'mode': 'set', 'value': 20},
            <String, dynamic>{'at_seconds': 0, 'action': 'set_strength', 'channel': 'b', 'mode': 'set', 'value': 10},
          ],
        },
        maxTotalMs: maxTotalMs,
      );

      final plan = result.valueOrNull!;
      expect(plan.steps.map((s) => s.atMs), <int>[0, 0, 30000]);
      expect(plan.steps[0].channel, 'a', reason: '同为 0s 时保持提交顺序');
      expect(plan.steps[1].channel, 'b');
    });

    test('repeat + action 展开成等间隔步骤', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '每 30 秒加强',
          'total_seconds': 120,
          'repeat': <String, dynamic>{'interval_seconds': 30, 'count': 4},
          'action': <String, dynamic>{
            'action': 'set_strength',
            'channel': 'a',
            'mode': 'increase',
            'value': 5,
          },
        },
        maxTotalMs: maxTotalMs,
      );

      final plan = result.valueOrNull!;
      expect(plan.steps, hasLength(4));
      expect(plan.steps.map((s) => s.atMs), <int>[0, 30000, 60000, 90000]);
      expect(plan.steps.every((s) => s.mode == 'increase' && s.value == 5), isTrue);
    });

    test('计划总时长超过「单次最长输出」时拒绝', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '太长',
          'total_seconds': 3600,
          'repeat': <String, dynamic>{'interval_seconds': 60, 'count': 2},
          'action': <String, dynamic>{'action': 'stop_waveform'},
        },
        maxTotalMs: maxTotalMs,
      );

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('超过单次最长输出上限'));
    });

    test('动作时刻落在总时长之外时拒绝（否则永远不会被执行）', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '越界',
          'total_seconds': 10,
          'steps': <dynamic>[
            <String, dynamic>{'at_seconds': 20, 'action': 'stop_waveform'},
          ],
        },
        maxTotalMs: maxTotalMs,
      );

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('超出了计划总时长'));
    });

    test('缺 name / total_seconds / 两种写法都没给时各自报错', () {
      expect(
        OutputPlan.parse(<String, dynamic>{'total_seconds': 10}, maxTotalMs: maxTotalMs).isErr,
        isTrue,
      );
      expect(
        OutputPlan.parse(<String, dynamic>{'name': 'x'}, maxTotalMs: maxTotalMs).isErr,
        isTrue,
      );
      expect(
        OutputPlan.parse(<String, dynamic>{'name': 'x', 'total_seconds': 10}, maxTotalMs: maxTotalMs).isErr,
        isTrue,
      );
    });

    test('play_waveform 步骤需要 waveform', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '缺波形',
          'total_seconds': 30,
          'steps': <dynamic>[
            <String, dynamic>{'at_seconds': 0, 'action': 'play_waveform'},
          ],
        },
        maxTotalMs: maxTotalMs,
      );

      expect(result.isErr, isTrue);
    });

    test('步数上限生效', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '太多步',
          'total_seconds': 600,
          'repeat': <String, dynamic>{'interval_seconds': 1, 'count': 61},
          'action': <String, dynamic>{'action': 'stop_waveform'},
        },
        maxTotalMs: maxTotalMs,
      );

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('60'));
    });

    test('hold_seconds 转成毫秒，0 视为播一遍', () {
      final result = OutputPlan.parse(
        <String, dynamic>{
          'name': '带时长',
          'total_seconds': 60,
          'steps': <dynamic>[
            <String, dynamic>{
              'at_seconds': 0,
              'action': 'play_waveform',
              'hold_seconds': 30,
              'waveform': <String, dynamic>{'kind': 'spec', 'name': 'w'},
            },
          ],
        },
        maxTotalMs: maxTotalMs,
      );

      expect(result.valueOrNull!.steps.first.holdMs, 30000);
    });
  });

  group('OutputPlanController', () {
    late _RecordingDevicePort device;
    late _RecordingWavePort wave;

    ProviderContainer makeContainer(FakeAsync async, DateTime base) {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      return ProviderContainer.test(
        overrides: [
          bleTransportProvider.overrideWithValue(FakeBleTransport()),
          planClockProvider.overrideWithValue(() => base.add(async.elapsed)),
          toolContextProvider.overrideWithValue(
            ToolContext(device: device, wave: wave),
          ),
          deviceLinkProvider.overrideWithValue(
            const DeviceLinkSummary(status: ConnectionStatus.connected, bfConfigured: true),
          ),
        ],
      );
    }

    setUp(() {
      device = _RecordingDevicePort();
      wave = _RecordingWavePort();
    });

    test('按时间轴依次执行，跑完自动停止', () {
      fakeAsync((async) {
        final base = DateTime(2026, 11, 27, 12);
        final container = makeContainer(async, base);
        addTearDown(container.dispose);

        final plan = OutputPlan.parse(
          <String, dynamic>{
            'name': '三步',
            'total_seconds': 2,
            'repeat': <String, dynamic>{'interval_seconds': 1, 'count': 2},
            'action': <String, dynamic>{
              'action': 'set_strength',
              'channel': 'a',
              'mode': 'increase',
              'value': 5,
            },
          },
          maxTotalMs: maxTotalMs,
        ).valueOrNull!;

        OutputPlanStart? started;
        container.read(outputPlanProvider.notifier).start(plan).then((value) => started = value);
        async.flushMicrotasks();

        expect(started?.isOk, isTrue);
        expect(device.strengths, hasLength(1), reason: 'at_seconds=0 的那一步立即执行');
        expect(container.read(outputPlanProvider).isRunning, isTrue);

        async.elapse(const Duration(milliseconds: 1100));
        expect(device.strengths, hasLength(2), reason: '1s 时执行第二步');

        async.elapse(const Duration(milliseconds: 1100));
        expect(container.read(outputPlanProvider).isRunning, isFalse, reason: '总时长到点自动结束');
        expect(device.stops, isNotEmpty, reason: '结束时停止波形');
        expect(container.read(outputPlanProvider).lastNote, contains('执行完毕'));
      });
    });

    test('急停后计划中止，不再继续下发', () {
      fakeAsync((async) {
        final base = DateTime(2026, 11, 27, 12);
        final container = makeContainer(async, base);
        addTearDown(container.dispose);

        final plan = OutputPlan.parse(
          <String, dynamic>{
            'name': '急停测试',
            'total_seconds': 5,
            'repeat': <String, dynamic>{'interval_seconds': 1, 'count': 4},
            'action': <String, dynamic>{'action': 'set_strength', 'channel': 'a', 'mode': 'set', 'value': 10},
          },
          maxTotalMs: maxTotalMs,
        ).valueOrNull!;

        container.read(outputPlanProvider.notifier).start(plan);
        async.flushMicrotasks();
        expect(device.strengths, hasLength(1));

        container.read(bleConnectionManagerProvider).safety.emergencyStop(reason: '测试');
        async.elapse(const Duration(milliseconds: 1200));

        expect(device.strengths, hasLength(1), reason: '急停后不该再有新动作');
        expect(container.read(outputPlanProvider).isRunning, isFalse);
        expect(container.read(outputPlanProvider).lastNote, contains('急停'));
      });
    });

    test('cancel 立即结束并停止波形', () {
      fakeAsync((async) {
        final base = DateTime(2026, 11, 27, 12);
        final container = makeContainer(async, base);
        addTearDown(container.dispose);

        final plan = OutputPlan.parse(
          <String, dynamic>{
            'name': '待取消',
            'total_seconds': 10,
            'repeat': <String, dynamic>{'interval_seconds': 5, 'count': 2},
            'action': <String, dynamic>{'action': 'set_strength', 'channel': 'a', 'mode': 'set', 'value': 10},
          },
          maxTotalMs: maxTotalMs,
        ).valueOrNull!;

        container.read(outputPlanProvider.notifier).start(plan);
        async.flushMicrotasks();

        container.read(outputPlanProvider.notifier).cancel(reason: '用户取消');
        async.flushMicrotasks();

        expect(container.read(outputPlanProvider).isRunning, isFalse);
        expect(device.stops, isNotEmpty);

        async.elapse(const Duration(seconds: 6));
        expect(device.strengths, hasLength(1), reason: '取消后定时器已停，不会执行第二步');
      });
    });

    // 对话页「暂停」会同时冻结计划：否则用户点了暂停，下一个 step 又把强度加上去。
    test('暂停期间不执行动作，恢复后按已走时长接着走', () {
      fakeAsync((async) {
        final base = DateTime(2026, 11, 27, 12);
        final container = makeContainer(async, base);
        addTearDown(container.dispose);

        final plan = OutputPlan.parse(
          <String, dynamic>{
            'name': '每秒一次',
            'total_seconds': 6,
            'repeat': <String, dynamic>{'interval_seconds': 1, 'count': 4},
            'action': <String, dynamic>{
              'action': 'set_strength',
              'channel': 'a',
              'mode': 'set',
              'value': 10,
            },
          },
          maxTotalMs: maxTotalMs,
        ).valueOrNull!;

        final controller = container.read(outputPlanProvider.notifier);
        controller.start(plan);
        async.flushMicrotasks();
        expect(device.strengths, hasLength(1), reason: '0s 立刻执行第 1 步');

        async.elapse(const Duration(milliseconds: 1100));
        expect(device.strengths, hasLength(2), reason: '1s 执行第 2 步');

        controller.pause();
        async.elapse(const Duration(seconds: 3));
        expect(device.strengths, hasLength(2), reason: '暂停期间不该有任何动作');

        controller.resume();
        async.elapse(const Duration(milliseconds: 1100));
        expect(device.strengths, hasLength(3), reason: '恢复后从 1.1s 继续，2s 那一步该执行了');
      });
    });
  });
}

class _RecordingDevicePort implements DeviceControlPort {
  final List<List<String>> strengths = <List<String>>[];
  final List<String> stops = <String>[];

  @override
  ToolResult status() => ToolResult.ok(<String, dynamic>{'connected': true});

  @override
  Future<ToolResult> setStrength({
    required String channel,
    required String mode,
    required int value,
  }) async {
    strengths.add(<String>[channel, mode, '$value']);
    return ToolResult.ok(<String, dynamic>{'applied': true});
  }

  @override
  Future<ToolResult> stopWaveform({required String channel}) async {
    stops.add(channel);
    return ToolResult.ok(<String, dynamic>{'stopped': true});
  }

  @override
  Future<ToolResult> emergencyStop() async => ToolResult.ok(<String, dynamic>{'stopped': true});

  @override
  Future<ToolResult> setSoftLimit({
    required String channel,
    required int value,
    required String reason,
  }) async =>
      ToolResult.ok(<String, dynamic>{'applied': true});
}

class _RecordingWavePort implements WaveformControlPort {
  final List<Duration?> holds = <Duration?>[];

  @override
  ToolResult builtinList() => ToolResult.ok(<String, dynamic>{'items': <Object>[]});

  @override
  Future<ToolResult> playSpec(Map<String, dynamic> waveformJson, {Duration? holdFor}) async {
    holds.add(holdFor);
    return ToolResult.ok(<String, dynamic>{'waveformId': 'wf_plan'});
  }

  @override
  Future<ToolResult> playRaw(Map<String, dynamic> args, {Duration? holdFor}) async =>
      ToolResult.ok(<String, dynamic>{'waveformId': 'wf_plan_raw'});

  @override
  Future<ToolResult> renewPlayback({Duration? request}) async =>
      ToolResult.ok(<String, dynamic>{'granted_seconds': request?.inSeconds ?? 30});

  @override
  ToolResult savedList() => ToolResult.ok(<String, dynamic>{
        'count': 0,
        'items': const <Object>[],
      });

  @override
  Future<ToolResult> playSaved({required String waveformId, Duration? holdFor}) async =>
      ToolResult.fail('waveform_not_found', 'fake: 没有保存的波形');
}
