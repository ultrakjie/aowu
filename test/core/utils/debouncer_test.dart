import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dglab/core/utils/debouncer.dart';

void main() {
  group('Debouncer', () {
    test('静默满 delay 之后才执行', () {
      fakeAsync((async) {
        final debouncer = Debouncer(delay: const Duration(milliseconds: 250));
        var executed = 0;

        debouncer.run(() => executed += 1);
        async.elapse(const Duration(milliseconds: 249));
        expect(executed, 0, reason: '未满 delay 不应执行');

        async.elapse(const Duration(milliseconds: 1));
        expect(executed, 1);
      });
    });

    test('连续调用只执行最后一次（尾部防抖）', () {
      fakeAsync((async) {
        final debouncer = Debouncer(delay: const Duration(milliseconds: 250));
        final executed = <int>[];

        debouncer.run(() => executed.add(1));
        async.elapse(const Duration(milliseconds: 100));
        debouncer.run(() => executed.add(2));
        async.elapse(const Duration(milliseconds: 249));
        expect(executed, isEmpty);

        async.elapse(const Duration(milliseconds: 1));
        expect(executed, <int>[2], reason: '只有最后一次的参数应当被执行');
      });
    });

    test('isPending 反映是否有待执行的调用', () {
      fakeAsync((async) {
        final debouncer = Debouncer(delay: const Duration(milliseconds: 100));
        expect(debouncer.isPending, isFalse);

        debouncer.run(() {});
        expect(debouncer.isPending, isTrue);

        async.elapse(const Duration(milliseconds: 100));
        expect(debouncer.isPending, isFalse);
      });
    });

    test('cancel 之后不再执行', () {
      fakeAsync((async) {
        final debouncer = Debouncer(delay: const Duration(milliseconds: 100));
        var executed = 0;

        debouncer.run(() => executed += 1);
        debouncer.cancel();
        async.elapse(const Duration(seconds: 1));

        expect(executed, 0);
        expect(debouncer.isPending, isFalse);
      });
    });

    test('flush 取消待执行项并报告确实取消了', () {
      fakeAsync((async) {
        final debouncer = Debouncer(delay: const Duration(milliseconds: 100));
        var executed = 0;

        expect(debouncer.flush(), isFalse, reason: '没有待执行项时应返回 false');

        debouncer.run(() => executed += 1);
        expect(debouncer.flush(), isTrue);
        async.elapse(const Duration(seconds: 1));

        // flush 的语义是「取消」，具体值由调用方自己读取（例如直接读输入框内容）。
        expect(executed, 0);
      });
    });

    test('dispose 等价于 cancel', () {
      fakeAsync((async) {
        final debouncer = Debouncer(delay: const Duration(milliseconds: 100));
        var executed = 0;

        debouncer.run(() => executed += 1);
        debouncer.dispose();
        async.elapse(const Duration(seconds: 1));

        expect(executed, 0);
      });
    });
  });
}
