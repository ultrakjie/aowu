import 'package:dglab/core/protocol/tick_scheduler.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

/// 与 `fake_async` 虚拟时间绑定的注入时钟。
///
/// ## 为什么不能手写一个 `now` 变量
///
/// 早期版本用 `var now = epoch;` 手工维护注入时钟，测试里写
/// `now = epoch.add(350ms); async.elapse(350ms);` 期望「350ms 过去，触发 3 次」。
/// 但 `now` 在 `elapse` 之前就已经跳到 +350ms，而计时器是在虚拟时间 +100ms 才跑的 ——
/// 于是 `clock()` 比 `scheduledAt` 超前 250ms，调度器**正确地**判定迟到、
/// 跳过索引，测试却断言不跳。测试实际上在验证一个现实中不存在的场景。
///
/// 正确做法是让注入时钟始终等于虚拟时间（`async.elapsed`），
/// 需要模拟「主线程阻塞导致时钟超前」时，显式加上 [offset]。
class _FakeClock {
  _FakeClock(this.epoch, this.async);

  final DateTime epoch;
  final FakeAsync async;

  /// 虚拟时间之外的额外偏移，用于模拟主线程阻塞 / 挂起。
  Duration offset = Duration.zero;

  DateTime call() => epoch.add(async.elapsed + offset);
}

void main() {
  final epoch = DateTime(2026, 9, 23, 12);

  test('默认周期为 100ms', () {
    final scheduler = TickScheduler(onTick: (_, _) {});
    expect(scheduler.period, const Duration(milliseconds: 100));
  });

  test('周期必须为正', () {
    expect(() => TickScheduler(onTick: (_, _) {}, period: Duration.zero), throwsA(isA<ArgumentError>()));
  });

  test('按 100ms 周期稳定触发，索引从 1 开始单调递增', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      final ticks = <int>[];
      final scheduledAt = <DateTime>[];
      final scheduler = TickScheduler(
        onTick: (index, at) {
          ticks.add(index);
          scheduledAt.add(at);
        },
        clock: clock.call,
      );

      scheduler.start();
      async.elapse(const Duration(milliseconds: 350));
      scheduler.stop();

      expect(ticks, [1, 2, 3]);
      expect(scheduledAt, [
        epoch.add(const Duration(milliseconds: 100)),
        epoch.add(const Duration(milliseconds: 200)),
        epoch.add(const Duration(milliseconds: 300)),
      ]);
      expect(scheduler.droppedTicks, 0);
      expect(scheduler.jitterMs, 0);
    });
  });

  test('理想情况下无抖动', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      final jitters = <double>[];
      late TickScheduler scheduler;
      scheduler = TickScheduler(
        onTick: (_, _) => jitters.add(scheduler.jitterMs),
        clock: clock.call,
      );

      scheduler.start();
      async.elapse(const Duration(seconds: 1));
      scheduler.stop();

      expect(jitters.length, 10);
      expect(jitters, everyElement(0.0));
    });
  });

  test('时钟跳跃造成迟到时累计 droppedTicks 并跳过索引，而不是补发', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      final ticks = <int>[];
      final jitters = <double>[];
      late TickScheduler scheduler;
      scheduler = TickScheduler(
        onTick: (index, _) {
          ticks.add(index);
          jitters.add(scheduler.jitterMs);
        },
        clock: clock.call,
      );

      scheduler.start();
      async.elapse(const Duration(milliseconds: 100));

      // 模拟主线程被长时间阻塞（例如 BLE 栈卡住 300ms）：
      // 计时器在虚拟时间上照常走，但真实时钟已经超前了 300ms。
      clock.offset = const Duration(milliseconds: 300);
      async.elapse(const Duration(milliseconds: 100));

      scheduler.stop();

      expect(ticks.first, 1);
      expect(scheduler.droppedTicks, greaterThanOrEqualTo(1), reason: '错过的 tick 应被计入');
      expect(jitters.any((j) => j > 100), isTrue, reason: '迟到超过一个周期应被记录');
      expect(ticks.contains(3), isFalse, reason: '被跳过的索引不应补发');
      expect(ticks, isNot(contains(4)));
    });
  });

  test('stop 之后不再触发', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      var count = 0;
      final scheduler = TickScheduler(onTick: (_, _) => count++, clock: clock.call);

      scheduler.start();
      async.elapse(const Duration(milliseconds: 250));
      expect(count, 2);

      scheduler.stop();
      async.elapse(const Duration(seconds: 1));
      expect(count, 2, reason: '停止后不应继续触发');
      expect(scheduler.isRunning, isFalse);
    });
  });

  test('重复 start 不会产生双份触发', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      var count = 0;
      final scheduler = TickScheduler(onTick: (_, _) => count++, clock: clock.call);

      scheduler.start();
      scheduler.start();
      async.elapse(const Duration(milliseconds: 300));
      scheduler.stop();

      expect(count, 3);
    });
  });

  test('realign 把纪元重置到当前时刻，避免后台返回后一次性跳过大量 tick', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      final ticks = <int>[];
      final scheduler = TickScheduler(onTick: (index, _) => ticks.add(index), clock: clock.call);

      scheduler.start();
      async.elapse(const Duration(milliseconds: 100));
      expect(ticks, [1]);

      // 模拟 App 切后台 30 秒后返回
      clock.offset = const Duration(seconds: 30);
      scheduler.realign();
      async.elapse(const Duration(milliseconds: 100));
      scheduler.stop();

      expect(scheduler.droppedTicks, 0, reason: 'realign 之后不应再计入历史迟到');
      expect(ticks.last, 2, reason: '全局索引跨 realign 保持单调');
    });
  });

  test('elapsed 反映自纪元以来的真实耗时', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      final scheduler = TickScheduler(onTick: (_, _) {}, clock: clock.call);
      expect(scheduler.elapsed, Duration.zero, reason: '未 start 时无纪元');

      scheduler.start();
      async.elapse(const Duration(milliseconds: 450));

      expect(scheduler.elapsed, const Duration(milliseconds: 450));
      scheduler.stop();
    });
  });

  test('onTick 收到的 scheduledAt 严格等间隔，与真实触发时刻无关', () {
    fakeAsync((async) {
      final clock = _FakeClock(epoch, async);
      final scheduled = <DateTime>[];
      final scheduler = TickScheduler(onTick: (_, at) => scheduled.add(at), clock: clock.call);

      scheduler.start();
      // 每次只推进 80ms，模拟计时器提前/滞后
      for (var i = 0; i < 5; i++) {
        async.elapse(const Duration(milliseconds: 80));
      }
      scheduler.stop();

      expect(scheduled, isNotEmpty);
      for (var i = 0; i < scheduled.length; i++) {
        expect(
          scheduled[i].difference(epoch),
          Duration(milliseconds: 100 * (i + 1)),
          reason: '第 ${i + 1} 个 tick 的目标时刻必须是绝对对齐的',
        );
      }
    });
  });
}
