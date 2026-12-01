import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/waveform_synthesizer.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 波形库持久化（2026-10-08）：序列化往返 + 仓储读写 + 控制器灌入。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  WavePattern fixture() =>
      WaveformSynthesizer.fromBuiltin(BuiltinWaveform.values.first).pattern.copyWith(
            id: 'wave_test1',
            name: '持久化测试波',
            source: WavePatternSource.ai,
            seed: 7,
            createdAt: DateTime.parse('2026-10-08T12:00:00.000'),
          );

  group('WavePattern 序列化', () {
    test('toJson → fromJson 往返无损', () {
      final original = fixture();
      final restored = WavePattern.fromJson(original.toJson());
      expect(restored, isNotNull);
      expect(restored, original, reason: 'WavePattern 实现了值相等，往返后应完全一致');
      expect(restored!.frames.length, original.frames.length);
      expect(restored.source, WavePatternSource.ai);
      expect(restored.createdAt, original.createdAt);
    });

    test('脏数据返回 null 而不是抛异常', () {
      expect(WavePattern.fromJson(<String, dynamic>{}), isNull, reason: '缺 id/name');
      expect(WavePattern.fromJson(<String, dynamic>{'id': 'x', 'name': 'y'}), isNull,
          reason: '缺 frames');
      expect(
        WavePattern.fromJson(<String, dynamic>{
          'id': 'x',
          'name': 'y',
          'frames': <dynamic>['垃圾', 42],
        }),
        isNull,
        reason: '帧数据非法',
      );
      expect(WavePattern.fromJson('不是对象'), isNull);
    });
  });

  group('WaveformRepository', () {
    late ProviderContainer container;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      container = ProviderContainer.test();
    });

    tearDown(() => container.dispose());

    test('upsert → all 往返；remove 生效', () async {
      final repo = container.read(waveformRepositoryProvider);
      final original = fixture();

      final saved = await repo.upsert(original);
      saved.fold((failure) => fail('保存失败：${failure.message}'), (_) {});

      final loaded = await repo.all(refresh: true);
      expect(loaded, hasLength(1));
      expect(loaded.first, original, reason: '读盘回来的应与写入的值相等');

      final removed = await repo.remove(original.id);
      removed.fold((failure) => fail('删除失败：${failure.message}'), (_) {});
      expect(await repo.all(refresh: true), isEmpty);
    });

    test('控制器 ensureLoaded 灌入 + add 落盘', () async {
      final repo = container.read(waveformRepositoryProvider);
      final original = fixture();
      await repo.upsert(original);

      // 模拟重启：新 container（新控制器实例）从仓储灌入。
      final controller = container.read(waveformLibraryProvider);
      expect(controller, isEmpty, reason: 'build 时是空的，等 ensureLoaded');
      await container.read(waveformLibraryProvider.notifier).ensureLoaded();
      expect(container.read(waveformLibraryProvider), contains(original));

      // 新增一条 → await 落盘完成后仓储里能读回。
      final extra = original.copyWith(id: 'wave_extra', name: '新保存的');
      await container.read(waveformLibraryProvider.notifier).add(extra);
      final onDisk = await repo.all(refresh: true);
      expect(onDisk.map((p) => p.id), contains('wave_extra'));
    });
  });
}
