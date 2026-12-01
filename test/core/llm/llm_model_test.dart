import 'package:dglab/core/llm/llm_model.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  LlmModel buildModel({
    String id = 'm1',
    String providerId = 'p1',
    String modelName = 'deepseek-chat',
    String? displayName,
    double temperature = LlmModel.defaultTemperature,
    int maxTokens = LlmModel.defaultMaxTokens,
    double topP = LlmModel.defaultTopP,
    bool supportsTools = true,
    int contextWindow = 0,
    bool isDefault = false,
  }) {
    return LlmModel(
      id: id,
      providerId: providerId,
      modelName: modelName,
      displayName: displayName,
      temperature: temperature,
      maxTokens: maxTokens,
      topP: topP,
      supportsTools: supportsTools,
      contextWindow: contextWindow,
      isDefault: isDefault,
    );
  }

  group('默认值', () {
    test('温度默认 0.8（偏发散），因为玩法是自由生成波形', () {
      expect(buildModel().temperature, 0.8);
    });

    test('topP 默认 0，语义为「不发送该参数」而不是发送 0', () {
      expect(buildModel().topP, 0.0);
      expect(buildModel().sendsTopP, isFalse);
    });

    test('topP 大于 0 时才需要发送', () {
      expect(buildModel(topP: 0.9).sendsTopP, isTrue);
    });

    test('默认假定支持工具调用（本应用强依赖它）', () {
      expect(buildModel().supportsTools, isTrue);
    });
  });

  group('展示名', () {
    test('有别名用别名', () {
      expect(buildModel(displayName: '通用对话').label, '通用对话');
    });

    test('无别名回落到真实模型名', () {
      expect(buildModel().label, 'deepseek-chat');
    });
  });

  group('上下文窗口', () {
    test('已知时直接使用', () {
      expect(buildModel(contextWindow: 1048576).effectiveContextWindow, 1048576);
    });

    test('未知（0）时按 maxTokens × 8 保守估计', () {
      expect(
        buildModel(maxTokens: 2048, contextWindow: 0).effectiveContextWindow,
        16384,
      );
    });
  });

  group('clamped', () {
    test('温度越界被夹紧 —— 否则服务商直接 400', () {
      expect(buildModel(temperature: 5.0).clamped().temperature, 2.0);
      expect(buildModel(temperature: -1.0).clamped().temperature, 0.0);
    });

    test('maxTokens 越界被夹紧', () {
      expect(buildModel(maxTokens: 0).clamped().maxTokens, 1);
      expect(buildModel(maxTokens: 99999999).clamped().maxTokens, 200000);
    });

    test('topP 越界被夹紧', () {
      expect(buildModel(topP: 3.0).clamped().topP, 1.0);
      expect(buildModel(topP: -0.5).clamped().topP, 0.0);
    });

    test('负数上下文窗口归零', () {
      expect(buildModel(contextWindow: -100).clamped().contextWindow, 0);
    });

    test('合法值不被改动', () {
      final model = buildModel(
        temperature: 0.5,
        maxTokens: 4096,
        topP: 0.7,
        contextWindow: 128000,
      );
      expect(model.clamped(), model);
    });
  });

  group('种子模型 id', () {
    test('确定性规则：同服务商 + 同模型名 → 同 id', () {
      expect(
        LlmModel.seedId('p1', 'mimo-v2.6-pro'),
        'seed:p1:mimo-v2.6-pro',
      );
      expect(
        LlmModel.seedId('p1', 'mimo-v2.6-pro'),
        LlmModel.seedId('p1', 'mimo-v2.6-pro'),
      );
    });

    test('不同服务商下的同名模型得到不同 id', () {
      expect(
        LlmModel.seedId('p1', 'gpt-4o'),
        isNot(LlmModel.seedId('p2', 'gpt-4o')),
      );
    });
  });

  group('copyWith', () {
    test('常规覆盖', () {
      final model = buildModel().copyWith(temperature: 1.2, maxTokens: 8192);
      expect(model.temperature, 1.2);
      expect(model.maxTokens, 8192);
      expect(model.modelName, 'deepseek-chat');
    });

    test('别名可以真正清空（哨兵机制）', () {
      final model = buildModel(displayName: '别名').copyWith(displayName: null);
      expect(model.displayName, isNull);
      expect(model.label, 'deepseek-chat');
    });

    test('未传字段保持原值', () {
      final origin = buildModel(displayName: '保留', contextWindow: 4096);
      final copy = origin.copyWith(temperature: 0.1);
      expect(copy.displayName, '保留');
      expect(copy.contextWindow, 4096);
    });
  });

  group('序列化往返', () {
    test('完整往返', () {
      final origin = buildModel(
        displayName: '主力模型',
        temperature: 0.9,
        maxTokens: 4096,
        topP: 0.8,
        supportsTools: false,
        contextWindow: 200000,
        isDefault: true,
      );
      expect(LlmModel.fromJson(origin.toJson()), origin);
    });

    test('JSON 里把 temperature 写成整数 1 也能读回 1.0', () {
      final restored = LlmModel.fromJson(<String, dynamic>{
        'id': 'm1',
        'providerId': 'p1',
        'modelName': 'x',
        'temperature': 1,
      });
      expect(restored.temperature, 1.0);
    });

    test('字段缺失时回落到默认值', () {
      final restored = LlmModel.fromJson(<String, dynamic>{
        'id': 'm1',
        'providerId': 'p1',
        'modelName': 'x',
      });
      expect(restored.temperature, LlmModel.defaultTemperature);
      expect(restored.maxTokens, LlmModel.defaultMaxTokens);
      expect(restored.supportsTools, isTrue);
      expect(restored.isDefault, isFalse);
    });

    test('modelName 缺失时回落为空串而不是抛错', () {
      final restored = LlmModel.fromJson(<String, dynamic>{'id': 'm1'});
      expect(restored.modelName, '');
      expect(restored.providerId, '');
    });
  });

  group('值相等（Riverpod 3.x 依赖它过滤通知）', () {
    test('内容相同即相等', () {
      expect(buildModel(), buildModel());
      expect(buildModel().hashCode, buildModel().hashCode);
    });

    test('任一字段不同即不等', () {
      expect(buildModel(), isNot(buildModel(modelName: 'other')));
      expect(buildModel(), isNot(buildModel(temperature: 0.1)));
      expect(buildModel(), isNot(buildModel(supportsTools: false)));
      expect(buildModel(), isNot(buildModel(isDefault: true)));
    });
  });
}
