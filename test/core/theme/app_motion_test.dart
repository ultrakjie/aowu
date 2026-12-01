import 'package:dglab/core/theme/app_motion.dart';
import 'package:flutter_test/flutter_test.dart';

/// 动效时长与错峰的纯函数回归（黑金改版 2026-11）。
void main() {
  group('AppMotion.stagger', () {
    test('第 0 项不延迟', () {
      expect(AppMotion.stagger(0), Duration.zero);
    });

    test('按固定步长递增', () {
      expect(AppMotion.stagger(1),
          const Duration(milliseconds: AppMotion.staggerStepMs));
      expect(AppMotion.stagger(3),
          const Duration(milliseconds: AppMotion.staggerStepMs * 3));
    });

    test('长列表封顶，底部不会等好几秒', () {
      for (var i = 20; i < 100; i++) {
        expect(
          AppMotion.stagger(i).inMilliseconds,
          lessThanOrEqualTo(AppMotion.staggerMaxMs),
        );
      }
      expect(AppMotion.stagger(50),
          const Duration(milliseconds: AppMotion.staggerMaxMs));
    });

    test('负下标按 0 处理', () {
      expect(AppMotion.stagger(-1), Duration.zero);
    });
  });
}
