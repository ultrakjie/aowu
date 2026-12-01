import 'package:dglab/core/llm/llm_provider.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final testedAt = DateTime(2026, 9, 23, 16, 0);

  LlmProvider buildProvider({
    String id = 'p1',
    String name = 'DeepSeek',
    String baseUrl = 'https://api.deepseek.com/v1',
    String apiKeyRef = 'llm_key_p1',
    bool enabled = true,
    bool requiresApiKey = true,
    bool openAiCompatible = true,
    String? presetId,
    String? note,
  }) {
    return LlmProvider(
      id: id,
      name: name,
      baseUrl: baseUrl,
      apiKeyRef: apiKeyRef,
      enabled: enabled,
      requiresApiKey: requiresApiKey,
      openAiCompatible: openAiCompatible,
      presetId: presetId,
      note: note,
    );
  }

  group('可配置状态判定', () {
    test('配置齐备 → 可用', () {
      final provider = buildProvider();
      expect(provider.isConfigured, isTrue);
      expect(provider.isUsable, isTrue);
      expect(provider.needsApiKeyInput, isFalse);
    });

    test('缺密钥 → 不可用，且需要用户去填', () {
      final provider = buildProvider(apiKeyRef: '');
      expect(provider.hasApiKey, isFalse);
      expect(provider.isConfigured, isFalse);
      expect(provider.isUsable, isFalse);
      expect(provider.needsApiKeyInput, isTrue);
    });

    test('被禁用 → 不可用，但不等于需要填密钥', () {
      final provider = buildProvider(enabled: false);
      expect(provider.isConfigured, isTrue);
      expect(provider.isUsable, isFalse);
      expect(provider.needsApiKeyInput, isFalse);
    });

    test('本地服务不需要密钥即可用', () {
      final provider = buildProvider(
        name: 'Ollama',
        baseUrl: 'http://localhost:11434/v1',
        apiKeyRef: '',
        requiresApiKey: false,
      );
      expect(provider.isConfigured, isTrue);
      expect(provider.isUsable, isTrue);
      expect(provider.needsApiKeyInput, isFalse);
    });

    test('不兼容 OpenAI 协议的服务商不可用于对话', () {
      final provider = buildProvider(openAiCompatible: false);
      expect(provider.isUsable, isFalse);
    });
  });

  group('端点派生', () {
    test('对话与模型端点由 baseUrl 派生', () {
      final provider = buildProvider();
      expect(
        provider.chatCompletionsUrl,
        'https://api.deepseek.com/v1/chat/completions',
      );
      expect(provider.modelsUrl, 'https://api.deepseek.com/v1/models');
    });

    test('host 只取主机名，便于日志脱敏展示', () {
      expect(
        buildProvider(baseUrl: 'https://open.bigmodel.cn/api/paas/v4').host,
        'open.bigmodel.cn',
      );
    });

    test('明文 HTTP 远程地址会被标记为不安全传输', () {
      expect(
        buildProvider(baseUrl: 'http://api.example.com/v1').usesInsecureTransport,
        isTrue,
      );
      expect(
        buildProvider(baseUrl: 'http://localhost:11434/v1').usesInsecureTransport,
        isFalse,
      );
    });

    test('baseUrl 合法性校验', () {
      expect(buildProvider().hasValidBaseUrl, isTrue);
      expect(buildProvider(baseUrl: '').hasValidBaseUrl, isFalse);
      expect(buildProvider(baseUrl: 'api.deepseek.com').hasValidBaseUrl, isFalse);
    });
  });

  group('安全性：对象内不含密钥明文', () {
    test('toJson 里只有密钥的「引用名」，没有密钥本体', () {
      final provider = buildProvider(apiKeyRef: 'llm_key_p1');
      final json = provider.toJson();
      expect(json['apiKeyRef'], 'llm_key_p1');
      // 这个对象可以被安全落盘 / 导出：它没有承载任何秘密。
      expect(json.containsKey('apiKey'), isFalse);
      expect(json.containsKey('apiKeyValue'), isFalse);
    });

    test('toString 不打印 apiKeyRef 的内容，只报告是否已配置', () {
      final text = buildProvider(apiKeyRef: 'llm_key_p1').toString();
      expect(text.contains('llm_key_p1'), isFalse);
      expect(text.contains('configured: true'), isTrue);
    });
  });

  group('copyWith', () {
    test('常规字段覆盖', () {
      final provider = buildProvider().copyWith(name: '新名字', enabled: false);
      expect(provider.name, '新名字');
      expect(provider.enabled, isFalse);
      expect(provider.baseUrl, 'https://api.deepseek.com/v1');
    });

    test('baseUrl 入口即规范化', () {
      final provider = buildProvider().copyWith(
        baseUrl: ' https://api.openai.com/v1/ ',
      );
      expect(provider.baseUrl, 'https://api.openai.com/v1');
    });

    test('可空字段能真正置为 null（哨兵机制）', () {
      final provider = buildProvider(note: '备注').copyWith(note: null);
      expect(provider.note, isNull);
    });

    test('未传的字段保持原值', () {
      final origin = buildProvider(note: '保留我');
      final copy = origin.copyWith(name: '只改名字');
      expect(copy.note, '保留我');
      expect(copy.id, origin.id);
      expect(copy.apiKeyRef, origin.apiKeyRef);
    });
  });

  group('测试结果管理', () {
    test('withTestResult 成对写入状态与时间', () {
      final provider = buildProvider().withTestResult(
        TestStatus.ok,
        at: testedAt,
      );
      expect(provider.lastTestStatus, TestStatus.ok);
      expect(provider.lastTestedAt, testedAt);
    });

    test('clearedTestResult 清空两者', () {
      final provider = buildProvider()
          .withTestResult(TestStatus.ok, at: testedAt)
          .clearedTestResult();
      expect(provider.lastTestStatus, isNull);
      expect(provider.lastTestedAt, isNull);
    });

    test('换密钥必须作废旧测试结果 —— 否则会显示属于上一把密钥的「连通正常」', () {
      final provider = buildProvider()
          .withTestResult(TestStatus.ok, at: testedAt)
          .withApiKeyRef('llm_key_new');
      expect(provider.apiKeyRef, 'llm_key_new');
      expect(provider.lastTestStatus, isNull);
      expect(provider.lastTestedAt, isNull);
    });
  });

  group('测试状态枚举', () {
    test('isFailure', () {
      expect(TestStatus.ok.isFailure, isFalse);
      expect(TestStatus.unauthorized.isFailure, isTrue);
      expect(TestStatus.unreachable.isFailure, isTrue);
      expect(TestStatus.modelNotFound.isFailure, isTrue);
    });

    test('fromName 还原；未知值返回 null 而不是抛错', () {
      expect(TestStatus.fromName('ok'), TestStatus.ok);
      expect(TestStatus.fromName('unauthorized'), TestStatus.unauthorized);
      expect(TestStatus.fromName('已经不是枚举了'), isNull);
      expect(TestStatus.fromName(null), isNull);
    });

    test('每个状态都有面向用户的中文说明', () {
      for (final status in TestStatus.values) {
        expect(status.label, isNotEmpty);
      }
    });
  });

  group('序列化往返', () {
    test('完整往返（含测试结果）', () {
      final origin = buildProvider(presetId: 'deepseek', note: '备用')
          .withTestResult(TestStatus.ok, at: testedAt);
      final restored = LlmProvider.fromJson(origin.toJson());
      expect(restored, origin);
    });

    test('未测过的服务商往返后仍为未测试', () {
      final origin = buildProvider();
      final restored = LlmProvider.fromJson(origin.toJson());
      expect(restored.lastTestStatus, isNull);
      expect(restored.lastTestedAt, isNull);
      expect(restored, origin);
    });

    test('fromJson 会规范化 baseUrl', () {
      final restored = LlmProvider.fromJson(<String, dynamic>{
        'id': 'p9',
        'name': 'X',
        'baseUrl': ' https://api.x.ai/v1/ ',
      });
      expect(restored.baseUrl, 'https://api.x.ai/v1');
    });

    test('字段缺失或类型错误时不抛异常，回落到默认值', () {
      final restored = LlmProvider.fromJson(<String, dynamic>{
        'id': 'p9',
        'name': 'X',
        'baseUrl': 'https://api.x.ai/v1',
        'enabled': 'yes',
        'requiresApiKey': 1,
        'lastTestStatus': 123,
      });
      expect(restored.enabled, isTrue);
      expect(restored.requiresApiKey, isTrue);
      expect(restored.lastTestStatus, isNull);
      expect(restored.presetId, isNull);
    });

    test('坏掉的 note 字段不会拖垮整份配置的加载', () {
      final restored = LlmProvider.fromJson(<String, dynamic>{
        'id': 'p9',
        'name': 'X',
        'baseUrl': 'https://api.x.ai/v1',
        'note': <String>['不该是列表'],
      });
      expect(restored.note, isNull);
      expect(restored.id, 'p9');
    });
  });

  group('值相等（Riverpod 3.x 依赖它过滤通知）', () {
    test('内容相同的两个实例相等', () {
      expect(buildProvider(), buildProvider());
      expect(buildProvider().hashCode, buildProvider().hashCode);
    });

    test('任一字段不同即不等', () {
      expect(buildProvider(), isNot(buildProvider(name: 'Kimi')));
      expect(buildProvider(), isNot(buildProvider(baseUrl: 'https://api.moonshot.cn/v1')));
      expect(buildProvider(), isNot(buildProvider(enabled: false)));
      expect(buildProvider(), isNot(buildProvider(apiKeyRef: 'other')));
    });
  });
}
