import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/error/result.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('Result 构造与判定', () {
    test('ok 态', () {
      const result = Result<int>.ok(42);
      expect(result.isOk, isTrue);
      expect(result.isErr, isFalse);
      expect(result.valueOrNull, 42);
      expect(result.failureOrNull, isNull);
    });

    test('err 态', () {
      const result = Result<int>.err(BleFailure('设备未连接'));
      expect(result.isOk, isFalse);
      expect(result.isErr, isTrue);
      expect(result.valueOrNull, isNull);
      expect(result.failureOrNull?.message, '设备未连接');
    });
  });

  group('fold', () {
    test('成功分支', () {
      expect(const Result<int>.ok(2).fold((f) => '失败：${f.message}', (v) => '成功：$v'), '成功：2');
    });

    test('失败分支', () {
      expect(
        const Result<int>.err(LlmFailure('密钥无效')).fold((f) => '失败：${f.message}', (v) => '成功：$v'),
        '失败：密钥无效',
      );
    });
  });

  group('map / flatMap', () {
    test('map 只变换成功值', () {
      expect(const Result<int>.ok(3).map((v) => v * 2).valueOrNull, 6);
      expect(const Result<int>.err(BleFailure('x')).map((v) => v * 2).failureOrNull?.message, 'x');
    });

    test('flatMap 串联成功路径', () {
      Result<int> parse(String raw) => raw.isEmpty ? const Result.err(ProtocolFailure('空输入')) : Result.ok(int.parse(raw));

      expect(parse('7').flatMap((v) => Result.ok(v + 1)).valueOrNull, 8);
      expect(parse('').flatMap((v) => Result.ok(v + 1)).failureOrNull?.message, '空输入');
    });

    test('flatMap 中后段失败会短路', () {
      final result = const Result<int>.ok(7).flatMap<int>((_) => const Result.err(SafetyFailure('被安全策略拦截')));
      expect(result.isErr, isTrue);
      expect(result.failureOrNull, isA<SafetyFailure>());
    });
  });

  group('requireValue', () {
    test('成功时返回原值', () {
      expect(const Result<String>.ok('ok').requireValue, 'ok');
    });

    test('失败时抛 StateError', () {
      expect(() => const Result<String>.err(BleFailure('断线')).requireValue, throwsA(isA<StateError>()));
    });
  });

  group('AppFailure 分类可用 switch 穷举', () {
    test('sealed 类型可被穷举匹配', () {
      String describe(AppFailure failure) => switch (failure) {
            BleFailure(:final kind) => '蓝牙/${kind.name}',
            ProtocolFailure(:final expectedLength) => '协议/期望长度 $expectedLength',
            LlmFailure(:final statusCode) => '模型/HTTP $statusCode',
            StorageFailure(:final key) => '存储/$key',
            SafetyFailure(:final kind) => '安全/${kind.name}',
          };

      expect(describe(const BleFailure('x', kind: BleFailureKind.disconnected)), '蓝牙/disconnected');
      expect(describe(const ProtocolFailure('x', expectedLength: 20)), '协议/期望长度 20');
      expect(describe(const LlmFailure('x', statusCode: 401)), '模型/HTTP 401');
      expect(describe(const StorageFailure('x', key: 'llm_apikey_p1')), '存储/llm_apikey_p1');
      expect(describe(const SafetyFailure('x', kind: SafetyFailureKind.clamped)), '安全/clamped');
    });

    test('cause 保留原始异常供日志使用', () {
      final failure = BleFailure('写入失败', cause: StateError('底层原因'));
      expect(failure.cause, isA<StateError>());
    });
  });
}
