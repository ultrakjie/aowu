import 'package:dglab/core/llm/llm_endpoints.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('normalizeBaseUrl', () {
    test('去掉尾部斜杠（用户手敲时可能不止一个）', () {
      expect(
        LlmEndpoints.normalizeBaseUrl('https://api.openai.com/v1/'),
        'https://api.openai.com/v1',
      );
      expect(
        LlmEndpoints.normalizeBaseUrl('https://api.openai.com/v1///'),
        'https://api.openai.com/v1',
      );
    });

    test('去掉首尾空白', () {
      expect(
        LlmEndpoints.normalizeBaseUrl('  https://api.x.ai/v1\n'),
        'https://api.x.ai/v1',
      );
    });

    test('幂等：规范化两次结果相同', () {
      const raw = '  https://generativelanguage.googleapis.com/v1beta/openai/  ';
      final once = LlmEndpoints.normalizeBaseUrl(raw);
      expect(once, 'https://generativelanguage.googleapis.com/v1beta/openai');
      expect(LlmEndpoints.normalizeBaseUrl(once), once);
    });

    test('剥离误粘进来的完整 endpoint', () {
      // 这是很常见的事故：用户从文档里复制了整行 URL。
      // 不处理的话会拼出 .../v1/chat/completions/chat/completions，
      // 而服务商只回 404，排查成本远高于这里两行代码。
      expect(
        LlmEndpoints.normalizeBaseUrl(
          'https://api.openai.com/v1/chat/completions',
        ),
        'https://api.openai.com/v1',
      );
      expect(
        LlmEndpoints.normalizeBaseUrl('https://api.anthropic.com/v1/messages'),
        'https://api.anthropic.com/v1',
      );
      expect(
        LlmEndpoints.normalizeBaseUrl('https://api.openai.com/v1/models/'),
        'https://api.openai.com/v1',
      );
    });

    test('不擅自补 /v1 —— 智谱是 /v4、火山方舟是 /v3、百度是 /v2', () {
      expect(
        LlmEndpoints.normalizeBaseUrl('https://open.bigmodel.cn/api/paas/v4'),
        'https://open.bigmodel.cn/api/paas/v4',
      );
    });

    test('空串与纯空白归一为空串', () {
      expect(LlmEndpoints.normalizeBaseUrl(''), '');
      expect(LlmEndpoints.normalizeBaseUrl('   '), '');
    });
  });

  group('端点拼接', () {
    test('标准 /v1 形态', () {
      expect(
        LlmEndpoints.chatCompletions('https://api.deepseek.com/v1'),
        'https://api.deepseek.com/v1/chat/completions',
      );
    });

    test('小米 MiMo', () {
      expect(
        LlmEndpoints.chatCompletions('https://api.xiaomimimo.com/v1'),
        'https://api.xiaomimimo.com/v1/chat/completions',
      );
    });

    test('智谱的两段路径 + v4 版本段', () {
      expect(
        LlmEndpoints.chatCompletions('https://open.bigmodel.cn/api/paas/v4'),
        'https://open.bigmodel.cn/api/paas/v4/chat/completions',
      );
    });

    test('Gemini 尾斜杠不会产生双斜杠', () {
      expect(
        LlmEndpoints.chatCompletions(
          'https://generativelanguage.googleapis.com/v1beta/openai/',
        ),
        'https://generativelanguage.googleapis.com/v1beta/openai/chat/completions',
      );
    });

    test('Groq 中间的 /openai 段必须保留', () {
      expect(
        LlmEndpoints.chatCompletions('https://api.groq.com/openai/v1'),
        'https://api.groq.com/openai/v1/chat/completions',
      );
    });

    test('models 端点', () {
      expect(
        LlmEndpoints.models('https://api.moonshot.cn/v1'),
        'https://api.moonshot.cn/v1/models',
      );
    });

    test('baseUrl 为空时返回空串，不产出半截 URL', () {
      expect(LlmEndpoints.chatCompletions(''), '');
      expect(LlmEndpoints.models(''), '');
      expect(LlmEndpoints.anthropicMessages('  '), '');
    });

    test('输入完整 endpoint 也能得到正确结果（双重保险）', () {
      expect(
        LlmEndpoints.chatCompletions('https://api.deepseek.com/v1/chat/completions'),
        'https://api.deepseek.com/v1/chat/completions',
      );
    });
  });

  group('hostOf', () {
    test('取出主机名，不含路径与端口以外内容', () {
      expect(
        LlmEndpoints.hostOf('https://open.bigmodel.cn/api/paas/v4'),
        'open.bigmodel.cn',
      );
    });

    test('本地地址', () {
      expect(LlmEndpoints.hostOf('http://localhost:11434/v1'), 'localhost');
      expect(
        LlmEndpoints.hostOf('http://10.0.2.2:11434/v1'),
        '10.0.2.2',
      );
    });

    test('非法地址返回 null', () {
      expect(LlmEndpoints.hostOf(''), isNull);
      expect(LlmEndpoints.hostOf('not a url'), isNull);
    });
  });

  group('isPlausibleBaseUrl', () {
    test('合法的 http / https', () {
      expect(LlmEndpoints.isPlausibleBaseUrl('https://api.openai.com/v1'), isTrue);
      expect(LlmEndpoints.isPlausibleBaseUrl('http://localhost:11434/v1'), isTrue);
    });

    test('缺 scheme 视为不可用', () {
      expect(LlmEndpoints.isPlausibleBaseUrl('api.openai.com/v1'), isFalse);
    });

    test('非 http(s) scheme 不可用', () {
      expect(LlmEndpoints.isPlausibleBaseUrl('ftp://api.openai.com/v1'), isFalse);
    });

    test('空串不可用', () {
      expect(LlmEndpoints.isPlausibleBaseUrl(''), isFalse);
    });
  });

  group('isInsecureRemote', () {
    test('明文 HTTP 发往远程 = 危险（密钥可被旁路嗅探）', () {
      expect(LlmEndpoints.isInsecureRemote('http://api.example.com/v1'), isTrue);
    });

    test('HTTPS 不危险', () {
      expect(LlmEndpoints.isInsecureRemote('https://api.example.com/v1'), isFalse);
    });

    test('回环地址不算危险：报文不出网卡', () {
      expect(LlmEndpoints.isInsecureRemote('http://localhost:11434/v1'), isFalse);
      expect(LlmEndpoints.isInsecureRemote('http://127.0.0.1:8000/v1'), isFalse);
      expect(LlmEndpoints.isInsecureRemote('http://[::1]:8000/v1'), isFalse);
    });

    test('10.0.2.2（Android 模拟器指向宿主机的别名）不算危险', () {
      expect(LlmEndpoints.isInsecureRemote('http://10.0.2.2:11434/v1'), isFalse);
    });
  });

  group('API Key 处理', () {
    test('去首尾空白 —— 粘贴时带的换行是最常见的 401 假象来源', () {
      expect(LlmEndpoints.normalizeApiKey('  sk-abc123\n'), 'sk-abc123');
    });

    test('前缀不符会被提示', () {
      expect(LlmEndpoints.looksLikeWrongKeyFormat('tp-xxx', 'sk-'), isTrue);
      expect(LlmEndpoints.looksLikeWrongKeyFormat('sk-xxx', 'sk-'), isFalse);
    });

    test('空 Key 不判为格式错误（那是「未填写」，不是「填错」）', () {
      expect(LlmEndpoints.looksLikeWrongKeyFormat('', 'sk-'), isFalse);
      expect(LlmEndpoints.looksLikeWrongKeyFormat('   ', 'sk-'), isFalse);
    });

    test('无预期前缀的服务商不做判断', () {
      expect(LlmEndpoints.looksLikeWrongKeyFormat('anything', null), isFalse);
    });
  });
}
