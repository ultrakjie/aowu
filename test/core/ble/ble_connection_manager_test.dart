import 'dart:async';
import 'dart:typed_data';

import 'package:dglab/core/ble/ble_connection_manager.dart';
import 'package:dglab/core/ble/ble_transport.dart';
import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/ble/safety_guard.dart';
import 'package:dglab/core/ble/strength_handshake.dart';
import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/error/result.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/core/utils/hex.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

final _epoch = DateTime(2026, 9, 23, 12);
const _deviceId = 'AA:BB:CC:DD:EE:01';

/// 永远写入失败的会话：用于验证「软上限写不进去就不许开工」。
class _AlwaysFailingSession extends FakeCoyoteSession {
  _AlwaysFailingSession({required super.deviceId});

  @override
  Future<Result<void>> write(Uint8List frame) async =>
      const Result.err(BleFailure('模拟写入失败', kind: BleFailureKind.writeFailed));
}

class _FailingTransport extends FakeBleTransport {
  @override
  Future<Result<CoyoteSession>> connect(String deviceId) async =>
      Result.ok(_AlwaysFailingSession(deviceId: deviceId));
}

/// 一组绑定到同一虚拟时间的协作者。
class _Harness {
  _Harness(
    FakeAsync async, {
    SafetyConfig config = const SafetyConfig(),
    int maxConsecutiveWriteFailures = 10,
    FakeBleTransport? transportOverride,
    BFConfig bfConfig = const BFConfig(),
  })  : _now = async.getClock(_epoch).now,
        transport = transportOverride ?? FakeBleTransport() {
    logger = AppLogger(clock: _now);
    safety = SafetyGuard(config: config, logger: logger, clock: _now);
    handshake = StrengthHandshake(safety: safety, logger: logger);
    manager = BleConnectionManager(
      transport: transport,
      safety: safety,
      handshake: handshake,
      logger: logger,
      clock: _now,
      bfProvider: () => bfConfig,
      maxConsecutiveWriteFailures: maxConsecutiveWriteFailures,
    );
  }

  final DateTime Function() _now;

  /// 声明为假实现的类型：测试要断言写入帧与会话状态，这些是假实现独有的接口。
  final FakeBleTransport transport;

  late final AppLogger logger;
  late final SafetyGuard safety;
  late final StrengthHandshake handshake;
  late final BleConnectionManager manager;

  /// 连接并推进微任务，让固定动作序列在虚拟时间内跑完。
  Result<void> connectSync(FakeAsync async) {
    Result<void>? captured;
    manager.connect(_deviceId).then((result) => captured = result);
    async.flushMicrotasks();
    return captured!;
  }

  String get zeroFrameHex => HexUtil.toHex(CoyoteFrameCodec.encodeB0(B0Payload.zeroStrength));

  String get idleFrameHex => HexUtil.toHex(CoyoteFrameCodec.encodeB0(const B0Payload()));

  String get bfFrameHex => HexUtil.toHex(CoyoteFrameCodec.encodeBF(const BFConfig()));

  void dispose() => unawaited(manager.dispose());
}

void main() {
  group('连接与固定动作序列', () {
    test('成功：写 BF → 写归零帧 → 启动 100ms 循环', () {
      fakeAsync((async) {
        final h = _Harness(async);

        final result = h.connectSync(async);

        expect(result.isOk, isTrue);
        expect(h.manager.status, ConnectionStatus.connected);
        expect(h.manager.connectedDeviceId, _deviceId);
        expect(h.manager.bfConfigured, isTrue);
        expect(h.manager.isTickLoopRunning, isTrue);
        expect(h.safety.isSoftLimitKnown, isTrue);

        // 顺序不可换：BF 必须先写，否则归零帧可能被设备旧的软上限截断。
        expect(h.transport.allWrittenHex, [h.bfFrameHex, h.zeroFrameHex]);

        h.dispose();
      });
    });

    test('失败：连接无响应时返回失败并排入重连', () {
      fakeAsync((async) {
        final h = _Harness(
          async,
          transportOverride: FakeBleTransport()
            ..connectFailure = const BleFailure('设备无响应', kind: BleFailureKind.connectFailed),
        );

        final result = h.connectSync(async);

        expect(result.isErr, isTrue);
        expect(result.failureOrNull?.message, '设备无响应');
        expect(h.manager.status, ConnectionStatus.reconnecting);
        expect(h.transport.sessions, isEmpty);

        h.dispose();
      });
    });

    test('软上限写不进去 → 判定连接失败（不带着未知软上限开工）', () {
      fakeAsync((async) {
        final h = _Harness(async, transportOverride: _FailingTransport());

        final result = h.connectSync(async);

        expect(result.isErr, isTrue);
        expect(result.failureOrNull, isA<BleFailure>());
        expect(h.manager.bfConfigured, isFalse);
        expect(h.manager.isTickLoopRunning, isFalse);
        expect(h.manager.status, ConnectionStatus.reconnecting);

        h.dispose();
      });
    });

    test('已有连接时再次连接会先拆掉旧会话', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);

        h.connectSync(async);

        expect(h.transport.sessions.length, 2);
        expect(h.transport.sessions.first.disposed, isTrue);
        expect(h.manager.status, ConnectionStatus.connected);

        h.dispose();
      });
    });
  });

  group('100ms 帧循环', () {
    test('持续写入：空闲时写双通道静音帧，而不是停止写入', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        final baseline = h.transport.allWrittenFrames.length;

        async.elapse(const Duration(milliseconds: 500));

        expect(h.transport.allWrittenFrames.length, baseline + 5);
        expect(
          h.transport.allWrittenHex.skip(baseline).every((hex) => hex == h.idleFrameHex),
          isTrue,
        );

        h.dispose();
      });
    });

    test('写入失败会累计计数', () {
      fakeAsync((async) {
        final h = _Harness(async, maxConsecutiveWriteFailures: 100);
        h.connectSync(async);
        h.transport.lastSession.writeFailure =
            const BleFailure('模拟写入失败', kind: BleFailureKind.writeFailed);

        async.elapse(const Duration(milliseconds: 300));

        expect(h.manager.writeFailures, 3);
        expect(h.manager.status, ConnectionStatus.connected);

        h.dispose();
      });
    });

    test('连续写入失败达到阈值 → 判定连接失效并重连', () {
      fakeAsync((async) {
        final h = _Harness(async, maxConsecutiveWriteFailures: 2);
        h.connectSync(async);
        h.transport.lastSession.writeFailure =
            const BleFailure('模拟写入失败', kind: BleFailureKind.writeFailed);

        async.elapse(const Duration(milliseconds: 200));

        expect(h.manager.writeFailures, 2);
        expect(h.manager.status, ConnectionStatus.reconnecting);
        expect(h.manager.bfConfigured, isFalse);

        h.dispose();
      });
    });

    test('logOutgoingFrames 打开后才记录每一帧的 HEX', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        expect(h.logger.byTag('PROTOCOL').where((e) => e.message == 'TX'), isEmpty);

        h.manager.logOutgoingFrames = true;
        async.elapse(const Duration(milliseconds: 100));

        expect(h.logger.byTag('PROTOCOL').where((e) => e.message == 'TX').length, 1);

        h.dispose();
      });
    });
  });

  group('自动重连', () {
    test('断线后 1s 重连，且重连后必须重新写入 BF 软上限', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        expect(h.transport.sessions.length, 1);

        h.transport.lastSession.emitDisconnected();
        async.flushMicrotasks();

        expect(h.manager.status, ConnectionStatus.reconnecting);
        expect(h.manager.bfConfigured, isFalse, reason: 'BF 是设备侧状态，断线后必须当作未知');
        expect(h.manager.isTickLoopRunning, isFalse);

        async.elapse(const Duration(seconds: 1));

        expect(h.manager.status, ConnectionStatus.connected);
        expect(h.manager.bfConfigured, isTrue);
        expect(h.transport.sessions.length, 2);

        // 这是 P2 最容易漏掉的一条：BF 写入即生效且无返回，设备不记忆，
        // 所以每次重连都必须重写。少了它，用户设定的强度上限会悄悄失效。
        final second = h.transport.lastSession;
        expect(second.writtenFrames.length, 2);
        expect(HexUtil.toHex(second.writtenFrames[0]), h.bfFrameHex);
        expect(HexUtil.toHex(second.writtenFrames[1]), h.zeroFrameHex);

        h.dispose();
      });
    });

    test('退避序列 1/2/4/8s，用尽后进入 failed', () {
      fakeAsync((async) {
        final h = _Harness(
          async,
          transportOverride: FakeBleTransport()
            ..connectFailure = const BleFailure('一直失败', kind: BleFailureKind.connectFailed),
        );
        h.connectSync(async);

        var guard = 0;
        while (h.manager.status != ConnectionStatus.failed && guard++ < 20) {
          async.elapse(const Duration(seconds: 9));
        }

        expect(h.manager.status, ConnectionStatus.failed);
        expect(h.manager.reconnectAttempt, BleConnectionManager.defaultReconnectDelays.length);

        h.dispose();
      });
    });

    test('关闭自动重连后断线不再重试', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        h.manager.setAutoReconnect(false);

        h.transport.lastSession.emitDisconnected();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 30));

        expect(h.manager.status, ConnectionStatus.idle);
        expect(h.transport.sessions.length, 1);

        h.dispose();
      });
    });

    test('主动 disconnect 不会触发自动重连', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);

        unawaited(h.manager.disconnect());
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 30));

        expect(h.manager.status, ConnectionStatus.idle);
        expect(h.transport.sessions.length, 1);
        expect(h.manager.bfConfigured, isFalse);

        h.dispose();
      });
    });
  });

  group('数据上行', () {
    test('B1 回报同时驱动握手与对外流', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        final updates = <B1Message>[];
        final sub = h.manager.strengthUpdates.listen(updates.add);

        h.transport.lastSession
            .emitNotificationHex(HexUtil.toHex(Uint8List.fromList(<int>[0xB1, 3, 25, 40])));
        async.flushMicrotasks();

        expect(updates.single.sequence, 3);
        expect(updates.single.strengthA, 25);
        expect(h.handshake.actual(ChannelId.a), 25);
        expect(h.handshake.actual(ChannelId.b), 40);
        expect(h.manager.lastB1?.strengthA, 25);
        unawaited(sub.cancel());

        h.dispose();
      });
    });

    test('非 B1 通知不会污染强度状态', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);

        h.transport.lastSession
            .emitNotificationHex(HexUtil.toHex(Uint8List.fromList(<int>[0xAA, 1, 2, 3])));
        async.flushMicrotasks();

        expect(h.manager.lastB1, isNull);
        expect(h.handshake.actual(ChannelId.a), 0);

        h.dispose();
      });
    });

    test('电量回报进入 batteryLevel 并对外广播', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        final levels = <int>[];
        final sub = h.manager.batteryUpdates.listen(levels.add);

        h.transport.lastSession.emitBattery(77);
        async.flushMicrotasks();

        expect(h.manager.batteryLevel, 77);
        expect(levels, [77]);
        unawaited(sub.cancel());

        h.dispose();
      });
    });

    test('状态变更会推送到 statusChanges', () {
      fakeAsync((async) {
        final h = _Harness(async);
        final seen = <ConnectionStatus>[];
        final sub = h.manager.statusChanges.listen(seen.add);

        h.connectSync(async);

        expect(seen, [ConnectionStatus.connecting, ConnectionStatus.connected]);
        unawaited(sub.cancel());

        h.dispose();
      });
    });
  });

  group('紧急停止', () {
    test('立即写出归零帧，且之后每一帧都是归零帧', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        final baseline = h.transport.allWrittenFrames.length;

        unawaited(h.manager.emergencyStop(reason: '测试'));
        async.flushMicrotasks();

        expect(h.safety.isEmergencyStopped, isTrue);
        expect(h.transport.allWrittenFrames.length, baseline + 1);
        expect(h.transport.allWrittenHex.last, h.zeroFrameHex);

        async.elapse(const Duration(milliseconds: 300));

        expect(
          h.transport.allWrittenHex.skip(baseline).every((hex) => hex == h.zeroFrameHex),
          isTrue,
          reason: '急停是单点保证：即使合成器仍有意图，写出的每一帧也必须是归零帧',
        );

        h.dispose();
      });
    });

    test('解除急停后从 0 重新开始，不恢复急停前的强度', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);
        h.handshake.setTarget(ChannelId.a, 30);
        async.elapse(const Duration(milliseconds: 200));

        unawaited(h.manager.emergencyStop(reason: '测试'));
        async.flushMicrotasks();
        expect(h.handshake.desired(ChannelId.a), 0, reason: '急停必须清空目标');

        unawaited(h.manager.resumeFromEmergencyStop());
        async.flushMicrotasks();

        expect(h.safety.isEmergencyStopped, isFalse);
        expect(h.handshake.desired(ChannelId.a), 0);

        async.elapse(const Duration(milliseconds: 200));
        expect(h.transport.allWrittenHex.last, h.idleFrameHex);

        h.dispose();
      });
    });

    test('会话超时自动急停', () {
      fakeAsync((async) {
        final h = _Harness(async, config: const SafetyConfig(maxSessionDuration: Duration(seconds: 2)));
        h.connectSync(async);
        h.safety.beginSession();

        async.elapse(const Duration(milliseconds: 1900));
        expect(h.safety.isEmergencyStopped, isFalse);

        async.elapse(const Duration(milliseconds: 200));

        expect(h.safety.isEmergencyStopped, isTrue);
        expect(h.transport.allWrittenHex.last, h.zeroFrameHex);

        h.dispose();
      });
    });
  });

  group('软上限写入', () {
    test('applyBfConfig 同时同步 SafetyGuard 的有效上限', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);

        Result<void>? captured;
        h.manager.applyBfConfig(BFConfig.fromUserCap(30)).then((r) => captured = r);
        async.flushMicrotasks();

        expect(captured!.isOk, isTrue);
        expect(h.manager.bfConfig.softLimitA, 30);
        expect(h.safety.effectiveCap(ChannelId.a), 30);
        expect(h.transport.allWrittenHex.last, HexUtil.toHex(CoyoteFrameCodec.encodeBF(BFConfig.fromUserCap(30))));

        h.dispose();
      });
    });

    test('未连接时写入软上限返回失败', () {
      fakeAsync((async) {
        final h = _Harness(async);

        Result<void>? captured;
        h.manager.applyBfConfig(const BFConfig()).then((r) => captured = r);
        async.flushMicrotasks();

        expect(captured!.isErr, isTrue);
        expect(captured!.failureOrNull, isA<BleFailure>());

        h.dispose();
      });
    });
  });

  group('扫描', () {
    test('状态在扫描期间为 scanning，超时后回到 idle', () {
      fakeAsync((async) {
        final h = _Harness(async);

        unawaited(h.manager.startScan(timeout: const Duration(seconds: 3)));
        async.flushMicrotasks();
        expect(h.manager.status, ConnectionStatus.scanning);

        async.elapse(const Duration(seconds: 3));

        expect(h.manager.status, ConnectionStatus.idle);
        expect(h.transport.isScanning, isFalse);

        h.dispose();
      });
    });

    test('已连接时拒绝扫描', () {
      fakeAsync((async) {
        final h = _Harness(async);
        h.connectSync(async);

        Result<void>? captured;
        h.manager.startScan().then((r) => captured = r);
        async.flushMicrotasks();

        expect(captured!.isErr, isTrue);
        expect(h.manager.status, ConnectionStatus.connected);

        h.dispose();
      });
    });
  });
}
