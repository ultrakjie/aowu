import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/llm/tool_names.dart';
import 'package:dglab/features/settings/domain/chat_role.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const base = ChatRole(
    id: 'r1',
    name: '测试角色',
    systemPrompt: '你是测试。',
    avatarEmoji: '🧪',
    greeting: '你好',
    enabledTools: <String>{ToolNames.deviceGetStatus},
  );

  group('值相等（Riverpod 3.x 靠它过滤通知）', () {
    test('同内容相等、同 hash', () {
      const other = ChatRole(
        id: 'r1',
        name: '测试角色',
        systemPrompt: '你是测试。',
        avatarEmoji: '🧪',
        greeting: '你好',
        enabledTools: <String>{ToolNames.deviceGetStatus},
      );

      expect(other, base);
      expect(other.hashCode, base.hashCode);
    });

    test('⚠️ enabledTools 是 Set，集合内容不同必须判不相等', () {
      final other = base.copyWith(enabledTools: <String>{ToolNames.setStrength});

      expect(other, isNot(base));
    });

    test('⚠️ 集合顺序不影响判等（{a,b} 与 {b,a} 是同一个白名单）', () {
      final left = base.copyWith(
        enabledTools: <String>{ToolNames.setStrength, ToolNames.stopWaveform},
      );
      final right = base.copyWith(
        enabledTools: <String>{ToolNames.stopWaveform, ToolNames.setStrength},
      );

      expect(left, right);
      // hash 也必须一致，否则放进 Set/Map 会出现「明明相等却查不到」。
      expect(left.hashCode, right.hashCode);
    });

    test('名字变了就不相等', () {
      expect(base.copyWith(name: '别的'), isNot(base));
    });

    test('策略变了就不相等', () {
      expect(base.copyWith(strengthPolicy: AiStrengthPolicy.confirmAll), isNot(base));
    });

    test('toString 不泄漏系统提示词全文', () {
      expect(base.toString(), isNot(contains('你是测试')));
    });
  });

  group('工具白名单语义', () {
    test('空集 = 全部禁用（而不是全部允许）', () {
      const role = ChatRole(id: 'r', name: 'n', systemPrompt: 'p');

      expect(role.enabledTools, isEmpty);
      expect(role.allows(ToolNames.setStrength), isFalse);
      expect(role.allows(ToolNames.playWaveform), isFalse);
    });

    test('⚠️ 急停永远允许 —— 白名单里没有也允许', () {
      const role = ChatRole(id: 'r', name: 'n', systemPrompt: 'p');

      expect(role.enabledTools.contains(ToolNames.emergencyStop), isFalse);
      expect(role.allows(ToolNames.emergencyStop), isTrue);
      expect(role.effectiveTools, contains(ToolNames.emergencyStop));
    });

    test('⚠️ copyWith 改白名单也关不掉急停', () {
      final role = base.copyWith(enabledTools: <String>{ToolNames.playWaveform});

      expect(role.allows(ToolNames.emergencyStop), isTrue);
    });

    test('⚠️ fromJson 读进来同样补上急停（旧数据里没有它）', () {
      final role = ChatRole.fromJson(<String, dynamic>{
        'id': 'r1',
        'name': '旧角色',
        'systemPrompt': 'p',
        'enabledTools': <String>[ToolNames.deviceGetStatus],
      });

      expect(role.allows(ToolNames.emergencyStop), isTrue);
    });

    test('effectiveTools 过滤掉未知工具名（旧版本的残留）', () {
      final role = base.copyWith(
        enabledTools: <String>{ToolNames.deviceGetStatus, 'a_tool_that_never_existed'},
      );

      expect(role.effectiveTools, contains(ToolNames.deviceGetStatus));
      expect(role.effectiveTools, isNot(contains('a_tool_that_never_existed')));
      // 但「允许吗」这个问题对未知工具应当返回 false（不能凭空放行）。
      expect(role.allows('a_tool_that_never_existed'), isFalse);
    });
  });

  group('copyWith 哨兵', () {
    test('能真正清空可空字段', () {
      final cleared = base.copyWith(avatarEmoji: null, greeting: null);

      expect(cleared.avatarEmoji, isNull);
      expect(cleared.greeting, isNull);
      expect(cleared.name, base.name);
    });

    test('不传则保持原值', () {
      expect(base.copyWith(name: '新名').avatarEmoji, '🧪');
      expect(base.copyWith(name: '新名').modelId, isNull);
    });
  });

  group('JSON 往返', () {
    test('完整往返', () {
      final role = base.copyWith(
        modelId: 'm1',
        strengthPolicy: AiStrengthPolicy.confirmOver,
        isBuiltin: true,
        createdAt: DateTime.utc(2026, 9, 24, 10),
        enabledTools: <String>{ToolNames.deviceGetStatus, ToolNames.setStrength},
      );

      final restored = ChatRole.fromJson(role.toJson());

      expect(restored, role);
      expect(restored.strengthPolicy, AiStrengthPolicy.confirmOver);
      expect(restored.createdAt, DateTime.utc(2026, 9, 24, 10));
    });

    test('未知策略名 → 回落 inherit（不是抛错）', () {
      final role = ChatRole.fromJson(<String, dynamic>{
        'id': 'r',
        'name': 'n',
        'systemPrompt': 'p',
        'strengthPolicy': '这是将来的某个新策略',
      });

      expect(role.strengthPolicy, AiStrengthPolicy.inherit);
    });

    test('枚举名不因排序变化而漂移（存的是 name 不是 index）', () {
      final json = ChatRole.fromJson(<String, dynamic>{
        'id': 'r',
        'name': 'n',
        'systemPrompt': 'p',
        'strengthPolicy': 'auto',
      }).toJson();

      expect(json['strengthPolicy'], 'auto');
    });

    test('displayName 带 emoji 前缀', () {
      expect(base.displayName, '🧪 测试角色');
      expect(base.copyWith(avatarEmoji: null).displayName, '测试角色');
    });
  });

  group('内置角色', () {
    test('四个内置角色 id 唯一、都标记 isBuiltin', () {
      expect(BuiltinRoles.all, hasLength(4));
      expect({for (final role in BuiltinRoles.all) role.id}, hasLength(4));
      expect(BuiltinRoles.all.every((role) => role.isBuiltin), isTrue);
    });

    test('⚠️ 每个内置角色都能急停（含只有状态查询的「设备管家」）', () {
      for (final role in BuiltinRoles.all) {
        expect(
          role.allows(ToolNames.emergencyStop),
          isTrue,
          reason: '${role.name} 不能急停 = 用户喊「停」时它只会道歉',
        );
      }
    });

    test('set_soft_limit 不在任何内置角色里', () {
      for (final role in BuiltinRoles.all) {
        expect(role.enabledTools, isNot(contains(ToolNames.setSoftLimit)));
      }
    });

    test('「陪练搭档」是除 set_soft_limit 外的 10 个工具', () {
      expect(BuiltinRoles.companion.enabledTools, hasLength(12));
      expect(BuiltinRoles.companion.enabledTools.contains(ToolNames.setStrength), isTrue);
    });

    test('「波形设计师」不含 set_strength（它只设计波形）', () {
      expect(BuiltinRoles.designer.enabledTools, isNot(contains(ToolNames.setStrength)));
      expect(BuiltinRoles.designer.enabledTools, contains(ToolNames.playWaveform));
    });

    test('「激情陪练」拥有全部编排能力（除改软上限），且能调强度', () {
      final tools = BuiltinRoles.intense.enabledTools;
      expect(tools, hasLength(12));
      expect(tools, isNot(contains(ToolNames.setSoftLimit)));
      expect(tools, contains(ToolNames.setStrength), reason: '它要能主动加码');
      expect(tools, contains(ToolNames.scheduleOutputPlan), reason: '按时间编排休息与突袭靠计划');
      expect(tools, contains(ToolNames.renewPlayback), reason: '长局要能续期');
    });

    test('「激情陪练」的提示词写清了长局、休息、突袭与内容边界', () {
      final prompt = BuiltinRoles.intense.systemPrompt;
      expect(prompt, contains('hold_seconds'), reason: '长时输出靠它，不靠反复重放');
      expect(prompt, contains('schedule_output_plan'), reason: '节奏必须写成计划');
      expect(prompt, contains('休息'));
      expect(prompt, contains('突袭'));
      expect(prompt, contains('不是性暗示'), reason: '防止「激情」被理解成色情内容');
      expect(prompt, contains('maxAllowedStrength'), reason: '强度要按上限比例算，不能写死绝对值');
    });

    test('「设备管家」不含任何写设备的工具', () {
      expect(BuiltinRoles.keeper.enabledTools, hasLength(2));
      expect(BuiltinRoles.keeper.enabledTools, contains(ToolNames.deviceGetStatus));
      expect(BuiltinRoles.keeper.enabledTools, isNot(contains(ToolNames.setStrength)));
    });

    test('每个角色的提示词都写了安全规则（急停优先、不反问）', () {
      for (final role in BuiltinRoles.all) {
        expect(role.systemPrompt, contains('emergency_stop'));
        expect(role.systemPrompt, contains('不要先询问确认'));
      }
    });

    test('seeded 只补时间戳，白名单不变', () {
      final at = DateTime.utc(2026, 9, 24);
      final seeded = BuiltinRoles.seeded(at: at);

      expect(seeded, hasLength(4));
      expect(seeded.first.createdAt, at);
      expect(seeded.first.enabledTools, BuiltinRoles.designer.enabledTools);
    });

    test('copyName 加「 副本」后缀', () {
      expect(BuiltinRoles.copyName('波形设计师'), '波形设计师 副本');
    });
  });

  group('ToolNames', () {
    test('13 个工具、名字唯一、顺序与 docs/03 §5 一致', () {
      expect(ToolNames.all, hasLength(13));
      expect(ToolNames.all.toSet(), hasLength(13));
      expect(ToolNames.all.first, 'device_get_status');
      expect(ToolNames.all.last, 'emergency_stop');
    });

    test('mandatory 只有急停', () {
      expect(ToolNames.mandatory, <String>[ToolNames.emergencyStop]);
      expect(ToolNames.isKnown(ToolNames.setSoftLimit), isTrue);
      expect(ToolNames.isKnown('nope'), isFalse);
    });

    test('withMandatoryTools 对空集也补急停', () {
      expect(ToolNames.withMandatoryTools(const <String>[]), <String>{
        ToolNames.emergencyStop,
      });
    });
  });
}
