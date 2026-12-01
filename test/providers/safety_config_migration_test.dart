import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 安全配置迁移（2026-11-28）。
///
/// 把「单次最长输出」的默认值从 10 分钟改成 60 分钟后，**已安装用户读到的
/// 仍是 prefs 里存的 10 分钟** —— 只改代码默认值对他们完全无效，
/// 表现为「更新了还是只有十分钟」。这里守住迁移规则：
/// 旧 schema + 恰好等于旧默认 → 抬到 60；其余（用户主动选过的值）不动。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const storageKey = 'app.safetyConfig';

  /// 旧版（无 schemaVersion）的一份配置：除总时长外全是默认值。
  Map<String, dynamic> legacyJson({int totalMs = 600000}) => <String, dynamic>{
        'hardMaxStrengthA': 50,
        'hardMaxStrengthB': 50,
        'maxRampPer100ms': 10,
        'maxSessionDurationMs': 30000,
        'maxSessionTotalDurationMs': totalMs,
        'aiPolicy': 'auto',
        'confirmThreshold': 30,
        'allowAiModifySoftLimit': false,
      };

  Future<ProviderContainer> loadWith(Map<String, dynamic> json) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final container = ProviderContainer.test();
    addTearDown(container.dispose);
    await container.read(prefsStoreProvider).writeJsonMap(storageKey, json);
    await container.read(safetyConfigProvider.notifier).ensureLoaded();
    return container;
  }

  test('旧版 prefs 的 10 分钟被迁移到 60 分钟', () async {
    final container = await loadWith(legacyJson());

    expect(
      container.read(safetyConfigProvider).maxSessionTotalDuration,
      const Duration(minutes: 60),
    );
  });

  test('旧版里用户主动选过的 5 分钟不被改动', () async {
    final container = await loadWith(legacyJson(totalMs: 5 * 60 * 1000));

    expect(
      container.read(safetyConfigProvider).maxSessionTotalDuration,
      const Duration(minutes: 5),
      reason: '只有「恰好是旧默认」才迁移，其它值视为用户意图',
    );
  });

  test('已标记新 schema 的 10 分钟保留（那是用户自己选的）', () async {
    final container = await loadWith(<String, dynamic>{
      ...legacyJson(),
      'schemaVersion': SafetyConfig.schemaVersion,
    });

    expect(
      container.read(safetyConfigProvider).maxSessionTotalDuration,
      const Duration(minutes: 10),
      reason: '迁移只跑一次，之后完全尊重用户选择',
    );
  });

  test('迁移后回写带 schemaVersion，重启不会被再次迁移', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final container = ProviderContainer.test();
    addTearDown(container.dispose);

    final store = container.read(prefsStoreProvider);
    await store.writeJsonMap(storageKey, legacyJson());
    await container.read(safetyConfigProvider.notifier).ensureLoaded();
    // 让回写的 Future 有机会完成。
    await Future<void>.delayed(Duration.zero);

    final written = await store.readJsonMap(storageKey);
    expect(written?['schemaVersion'], SafetyConfig.schemaVersion);
    expect(written?['maxSessionTotalDurationMs'], 3600000);
  });
}
