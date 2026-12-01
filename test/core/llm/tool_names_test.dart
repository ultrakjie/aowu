import 'package:dglab/core/llm/tool_names.dart';
import 'package:flutter_test/flutter_test.dart';

/// 工具名常量表。
///
/// 这份表的价值全在「**没有漏项**」上：工具名会同时出现在 JSON Schema、
/// 工具注册、角色白名单、日志与测试断言里，少一个中文名就会在界面上
/// 显示成裸的 `play_waveform_raw`，而那种界面看起来像是没做完。
void main() {
  group('ToolNames 常量表', () {
    test('all 有 11 个工具，且顺序与 docs/03 §5 一致', () {
      expect(ToolNames.all, hasLength(11));
      expect(ToolNames.all.first, ToolNames.deviceGetStatus);
      expect(ToolNames.all.last, ToolNames.emergencyStop);
    });

    test('没有重复项', () {
      expect(ToolNames.all.toSet(), hasLength(ToolNames.all.length));
    });

    test('isKnown 只认表里的名字', () {
      for (final name in ToolNames.all) {
        expect(ToolNames.isKnown(name), isTrue, reason: name);
      }
      expect(ToolNames.isKnown('play_builtin_waveform'), isFalse, reason: '文档里出现过这个名字，但它不存在');
      expect(ToolNames.isKnown(''), isFalse);
    });

    test('工具名一律是 snake_case（模型侧的约定）', () {
      final pattern = RegExp(r'^[a-z][a-z0-9_]*$');
      for (final name in ToolNames.all) {
        expect(pattern.hasMatch(name), isTrue, reason: '不合规的工具名：$name');
      }
    });

    group('mandatory', () {
      test('只有急停，且它是 all 的子集', () {
        expect(ToolNames.mandatory, <String>[ToolNames.emergencyStop]);
        expect(ToolNames.all.toSet().containsAll(ToolNames.mandatory), isTrue);
      });

      test('withMandatoryTools 会把急停补进任意白名单（含空集）', () {
        expect(ToolNames.withMandatoryTools(const <String>[]), <String>{ToolNames.emergencyStop});
        expect(
          ToolNames.withMandatoryTools(<String>[ToolNames.setStrength]),
          <String>{ToolNames.setStrength, ToolNames.emergencyStop},
        );
      });

      test('已经是全集时不重复添加', () {
        final full = ToolNames.withMandatoryTools(ToolNames.all);
        expect(full, hasLength(ToolNames.all.length));
      });
    });

    group('面向用户的文案', () {
      test('每个工具都有中文名与说明', () {
        for (final name in ToolNames.all) {
          expect(ToolNames.labels[name], isNotNull, reason: '缺中文名：$name');
          expect(ToolNames.labels[name]!.trim(), isNotEmpty, reason: '中文名为空：$name');
          expect(ToolNames.descriptions[name], isNotNull, reason: '缺说明：$name');
          expect(ToolNames.descriptions[name]!.trim(), isNotEmpty, reason: '说明为空：$name');
        }
      });

      test('文案表里没有多余的键（改了工具名却忘了改文案会在这里露出来）', () {
        expect(ToolNames.labels.keys.toSet(), ToolNames.all.toSet());
        expect(ToolNames.descriptions.keys.toSet(), ToolNames.all.toSet());
      });

      test('高权限工具必须在 all 里，且带 ⚠️ 提醒', () {
        for (final name in ToolNames.highPrivilege) {
          expect(ToolNames.all, contains(name));
          expect(ToolNames.isHighPrivilege(name), isTrue);
          expect(ToolNames.descriptions[name], contains('⚠️'), reason: '高权限工具必须有视觉警告');
        }
        expect(ToolNames.isHighPrivilege(ToolNames.setStrength), isFalse);
      });
    });
  });
}
