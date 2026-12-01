import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/logging/log_entry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final epoch = DateTime(2026, 9, 23, 12);
  var step = 0;
  DateTime clock() => epoch.add(Duration(milliseconds: step++));

  setUp(() => step = 0);

  group('LogLevel', () {
    test('严重程度递增，可用 isAtLeast 比较', () {
      expect(LogLevel.debug.isAtLeast(LogLevel.debug), isTrue);
      expect(LogLevel.debug.isAtLeast(LogLevel.info), isFalse);
      expect(LogLevel.warn.isAtLeast(LogLevel.info), isTrue);
      expect(LogLevel.error.isAtLeast(LogLevel.warn), isTrue);
    });

    test('未知名称返回 null 而不是抛错', () {
      expect(LogLevel.fromName('warn'), LogLevel.warn);
      expect(LogLevel.fromName('trace'), isNull);
      expect(LogLevel.fromName(null), isNull);
    });
  });

  group('LogEntry', () {
    test('timeText 补齐到毫秒', () {
      final entry = LogEntry(
        at: DateTime(2026, 9, 23, 9, 8, 7, 42),
        level: LogLevel.warn,
        tag: 'BLE',
        message: '断开',
      );
      expect(entry.timeText, '09:08:07.042');
    });

    test('formatted 含等级、标签、正文与附加信息', () {
      final entry = LogEntry(
        at: DateTime(2026, 9, 23, 9, 8, 7, 42),
        level: LogLevel.warn,
        tag: 'BLE',
        message: '断开',
        detail: 'AA:BB',
      );
      expect(entry.formatted, '09:08:07.042 W/BLE  断开 | AA:BB');
    });

    test('值相等（Riverpod 3.x 依赖它过滤通知）', () {
      final at = DateTime(2026, 9, 23, 12);
      final a = LogEntry(at: at, level: LogLevel.info, tag: 'T', message: 'm');
      final b = LogEntry(at: at, level: LogLevel.info, tag: 'T', message: 'm');

      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a == LogEntry(at: at, level: LogLevel.info, tag: 'T', message: 'other'), isFalse);
      expect(a == LogEntry(at: at, level: LogLevel.warn, tag: 'T', message: 'm'), isFalse);
    });
  });

  group('AppLogger 环形缓冲', () {
    test('超出容量时丢弃最旧的，并累计丢弃数', () {
      final logger = AppLogger(capacity: 3, clock: clock);
      for (var i = 1; i <= 5; i++) {
        logger.info('T', 'msg$i');
      }
      expect(logger.length, 3);
      expect(logger.droppedCount, 2);
      expect(logger.recent.first.message, 'msg5');
      expect(logger.recent.last.message, 'msg3');
    });

    test('低于 minLevel 的日志直接丢弃，且不占容量', () {
      final logger = AppLogger(capacity: 10, minLevel: LogLevel.warn, clock: clock);
      logger.debug('T', 'debug');
      logger.info('T', 'info');
      logger.error('T', 'error');

      expect(logger.length, 1);
      expect(logger.recent.single.message, 'error');
      // 关键：它不是「被容量挤掉」的，所以丢弃计数不应增加 ——
      // 否则帧日志会把 500 条容量冲干净，真出问题时现场全没了。
      expect(logger.droppedCount, 0);
    });

    test('运行中提高 minLevel 立即生效', () {
      final logger = AppLogger(clock: clock);
      logger.debug('T', 'before');
      logger.minLevel = LogLevel.error;
      logger.debug('T', 'after');
      expect(logger.recent.map((e) => e.message), ['before']);
    });
  });

  group('AppLogger 日志流与筛选', () {
    test('日志流同步送达订阅者', () async {
      final logger = AppLogger(clock: clock);
      final received = <LogEntry>[];
      final sub = logger.entries.listen(received.add);

      logger.warn('SAFETY', '急停');

      expect(received.single.message, '急停');
      await sub.cancel();
    });

    test('无订阅者时事件被丢弃，但缓冲仍然记录', () async {
      final logger = AppLogger(clock: clock);
      logger.info('T', 'x');
      final received = <LogEntry>[];
      final sub = logger.entries.listen(received.add);

      expect(logger.length, 1);
      expect(received, isEmpty);
      await sub.cancel();
    });

    test('byTag 支持 limit，最新在前', () {
      final logger = AppLogger(clock: clock);
      logger.info('BLE', 'b1');
      logger.info('SAFETY', 's1');
      logger.info('BLE', 'b2');

      expect(logger.byTag('BLE').map((e) => e.message), ['b2', 'b1']);
      expect(logger.byTag('BLE', limit: 1).map((e) => e.message), ['b2']);
      expect(logger.byTag('LLM'), isEmpty);
    });

    test('atLeast 按级别阈值筛选', () {
      final logger = AppLogger(clock: clock);
      logger.debug('T', 'd');
      logger.warn('T', 'w');
      logger.error('T', 'e');

      expect(logger.atLeast(LogLevel.warn).map((e) => e.message), ['e', 'w']);
    });

    test('tags 去重且按首次出现顺序', () {
      final logger = AppLogger(clock: clock);
      logger.info('BLE', 'a');
      logger.info('SAFETY', 'b');
      logger.info('BLE', 'c');

      expect(logger.tags, ['BLE', 'SAFETY']);
    });
  });

  group('AppLogger 生命周期', () {
    test('clear 清空缓冲与丢弃计数', () {
      final logger = AppLogger(capacity: 2, clock: clock);
      for (var i = 0; i < 4; i++) {
        logger.info('T', 'm$i');
      }
      expect(logger.droppedCount, greaterThan(0));

      logger.clear();

      expect(logger.length, 0);
      expect(logger.droppedCount, 0);
      expect(logger.tags, isEmpty);
    });

    test('dispose 后写入被忽略且流被关闭', () async {
      final logger = AppLogger(clock: clock);
      await logger.dispose();

      logger.error('T', '不该被记录');

      expect(logger.isDisposed, isTrue);
      expect(logger.length, 0);
      expect(await logger.entries.isEmpty, isTrue);
    });
  });
}
