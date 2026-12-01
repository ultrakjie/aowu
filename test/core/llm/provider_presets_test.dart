import 'package:dglab/core/llm/llm_endpoints.dart';
import 'package:dglab/core/llm/provider_presets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('目录结构', () {
    test('id 唯一（永不复用，避免「已添加」判定错乱）', () {
      final ids = ProviderPresets.all.map((p) => p.id).toList();
      expect(ids.toSet().length, ids.length);
    });

    test('名称非空', () {
      for (final preset in ProviderPresets.all) {
        expect(preset.name.trim(), isNotEmpty, reason: preset.id);
      }
    });

    test('覆盖约定的主流服务商清单', () {
      // 这份清单即「预置范围」的可执行规格：删掉任何一个都会让本测试失败。
      const required = <String>{
        // 国内
        'xiaomi-mimo',
        'deepseek',
        'dashscope-qwen',
        'zhipu-glm',
        'moonshot-kimi',
        'minimax',
        'volcengine-ark',
        'siliconflow',
        'stepfun',
        'tencent-hunyuan',
        'baidu-qianfan',
        'xfyun-spark',
        'baichuan',
        // 国际
        'openai',
        'openrouter',
        'anthropic',
        'google-gemini',
        'xai-grok',
        'groq',
        'mistral',
        'together',
        // 本地 / 自建
        'ollama-local',
        'lmstudio-local',
        'vllm-self',
      };
      final actual = ProviderPresets.all.map((p) => p.id).toSet();
      expect(actual, containsAll(required));
    });

    test('每个分组都非空', () {
      for (final group in ProviderPresetGroup.values) {
        expect(ProviderPresets.byGroup(group), isNotEmpty, reason: group.label);
      }
    });

    test('推荐项非空，且都带有注意事项', () {
      expect(ProviderPresets.recommended, isNotEmpty);
      for (final preset in ProviderPresets.recommended) {
        expect(preset.note, isNotNull, reason: preset.id);
      }
    });
  });

  group('用户明确要求：小米 MiMo', () {
    test('在预置目录中，属国内分组且为推荐项', () {
      final mimo = ProviderPresets.byId('xiaomi-mimo');
      expect(mimo, isNotNull, reason: '小米 MiMo 必须包含在预置服务商中');
      expect(mimo!.name, contains('MiMo'));
      expect(mimo.group, ProviderPresetGroup.cn);
      expect(mimo.recommended, isTrue);
    });

    test('端点与 Key 前缀符合官方文档', () {
      final mimo = ProviderPresets.byId('xiaomi-mimo')!;
      expect(mimo.baseUrl, 'https://api.xiaomimimo.com/v1');
      expect(mimo.apiKeyPrefix, 'sk-');
      expect(mimo.openAiCompatible, isTrue);
      expect(mimo.requiresApiKey, isTrue);
    });

    test('预置 V2.6 三款模型', () {
      final names = ProviderPresets.byId('xiaomi-mimo')!
          .seedModels
          .map((model) => model.modelName)
          .toList();
      expect(
        names,
        containsAll(<String>[
          'mimo-v2.6-pro',
          'mimo-v2.6-flash',
          'mimo-v2.6-pro-ultraspeed',
        ]),
      );
    });

    test('注意事项点明了 Token Plan 的另一套 baseUrl（否则订阅用户会一直 401）', () {
      final note = ProviderPresets.byId('xiaomi-mimo')!.note!;
      expect(note, contains('token-plan-cn.xiaomimimo.com'));
      // 旧版 V2.5 个人版的下线时间，提示用户不要再用旧模型名。
      expect(note, contains('2026-10-21'));
    });
  });

  group('端点正确性（回归保护）', () {
    test('端点精确匹配官方文档 —— 改动本表前请重新核对官方文档', () {
      const expected = <String, String>{
        'xiaomi-mimo': 'https://api.xiaomimimo.com/v1',
        'deepseek': 'https://api.deepseek.com/v1',
        'dashscope-qwen': 'https://dashscope.aliyuncs.com/compatible-mode/v1',
        'zhipu-glm': 'https://open.bigmodel.cn/api/paas/v4',
        'moonshot-kimi': 'https://api.moonshot.cn/v1',
        'minimax': 'https://api.minimaxi.com/v1',
        'volcengine-ark': 'https://ark.cn-beijing.volces.com/api/v3',
        'siliconflow': 'https://api.siliconflow.cn/v1',
        'stepfun': 'https://api.stepfun.com/v1',
        'tencent-hunyuan': 'https://api.hunyuan.cloud.tencent.com/v1',
        'baidu-qianfan': 'https://qianfan.baidubce.com/v2',
        'xfyun-spark': 'https://spark-api-open.xf-yun.com/v1',
        'baichuan': 'https://api.baichuan-ai.com/v1',
        'openai': 'https://api.openai.com/v1',
        'openrouter': 'https://openrouter.ai/api/v1',
        'anthropic': 'https://api.anthropic.com/v1',
        'google-gemini':
            'https://generativelanguage.googleapis.com/v1beta/openai',
        'xai-grok': 'https://api.x.ai/v1',
        'groq': 'https://api.groq.com/openai/v1',
        'mistral': 'https://api.mistral.ai/v1',
        'together': 'https://api.together.xyz/v1',
        'ollama-local': 'http://localhost:11434/v1',
        'lmstudio-local': 'http://localhost:1234/v1',
        'vllm-self': 'http://localhost:8000/v1',
      };

      for (final entry in expected.entries) {
        final preset = ProviderPresets.byId(entry.key);
        expect(preset, isNotNull, reason: '缺少服务商 ${entry.key}');
        expect(
          preset!.baseUrl,
          entry.value,
          reason: '${entry.key} 的 baseUrl 与官方文档不符',
        );
      }
    });

    test('每个 baseUrl 都已是规范形态（无尾斜杠 / 无多余空白 / 未误粘 endpoint）', () {
      for (final preset in ProviderPresets.all) {
        expect(
          LlmEndpoints.normalizeBaseUrl(preset.baseUrl),
          preset.baseUrl,
          reason: '${preset.id} 的 baseUrl 需要先规范化再入库',
        );
      }
    });

    test('每个 baseUrl 都能通过合法性校验', () {
      for (final preset in ProviderPresets.all) {
        expect(
          LlmEndpoints.isPlausibleBaseUrl(preset.baseUrl),
          isTrue,
          reason: preset.id,
        );
      }
    });

    test('非本地服务商一律 HTTPS —— 否则 API Key 会明文出网', () {
      for (final preset in ProviderPresets.all) {
        if (preset.group == ProviderPresetGroup.local) continue;
        expect(
          preset.baseUrl.startsWith('https://'),
          isTrue,
          reason: '${preset.id} 使用了非 HTTPS 地址',
        );
        expect(
          LlmEndpoints.isInsecureRemote(preset.baseUrl),
          isFalse,
          reason: '${preset.id} 会让密钥以可被旁路嗅探的方式出网',
        );
      }
    });

    test('本地服务商都落在回环地址上（不会被误判为明文远程）', () {
      for (final preset in ProviderPresets.byGroup(ProviderPresetGroup.local)) {
        expect(
          LlmEndpoints.isInsecureRemote(preset.baseUrl),
          isFalse,
          reason: preset.id,
        );
      }
    });

    test('能拼出正确的对话端点', () {
      expect(
        LlmEndpoints.chatCompletions(
          ProviderPresets.byId('xiaomi-mimo')!.baseUrl,
        ),
        'https://api.xiaomimimo.com/v1/chat/completions',
      );
      expect(
        LlmEndpoints.chatCompletions(ProviderPresets.byId('zhipu-glm')!.baseUrl),
        'https://open.bigmodel.cn/api/paas/v4/chat/completions',
      );
    });
  });

  group('字段一致性', () {
    test('不需要密钥的条目不应声明 Key 前缀', () {
      for (final preset in ProviderPresets.all) {
        if (preset.requiresApiKey) continue;
        expect(preset.apiKeyPrefix, isNull, reason: preset.id);
      }
    });

    test('需要密钥的条目都应给出 Key 申请入口', () {
      for (final preset in ProviderPresets.all) {
        if (!preset.requiresApiKey) continue;
        expect(preset.consoleUrl, isNotNull, reason: '${preset.id} 缺少申请入口');
      }
    });

    test('种子模型名格式干净（不含空白，无首尾空格）', () {
      for (final preset in ProviderPresets.all) {
        for (final model in preset.seedModels) {
          expect(
            model.modelName,
            model.modelName.trim(),
            reason: '${preset.id}/${model.modelName} 首尾有空白',
          );
          expect(
            model.modelName.contains(RegExp(r'\s')),
            isFalse,
            reason: '${preset.id}/${model.modelName} 含空白字符',
          );
        }
      }
    });

    test('种子模型上下文窗口非负', () {
      for (final preset in ProviderPresets.all) {
        for (final model in preset.seedModels) {
          expect(model.contextWindow >= 0, isTrue, reason: preset.id);
        }
      }
    });

    test('同一服务商内的种子模型名不重复', () {
      for (final preset in ProviderPresets.all) {
        final names = preset.seedModels.map((m) => m.modelName).toList();
        expect(names.toSet().length, names.length, reason: preset.id);
      }
    });
  });

  group('toProvider', () {
    test('携带 presetId，便于设置页显示「已添加」与官方入口', () {
      final provider = ProviderPresets.byId('zhipu-glm')!.toProvider(id: 'u1');
      expect(provider.presetId, 'zhipu-glm');
      expect(provider.id, 'u1');
      expect(provider.baseUrl, 'https://open.bigmodel.cn/api/paas/v4');
    });

    test('云端服务商生成后仍需填密钥才能用', () {
      final provider = ProviderPresets.byId('deepseek')!.toProvider(id: 'u1');
      expect(provider.isUsable, isFalse);
      expect(provider.needsApiKeyInput, isTrue);
    });

    test('本地服务商生成后即可用，不要求填密钥', () {
      final provider = ProviderPresets.byId('ollama-local')!.toProvider(id: 'u2');
      expect(provider.isUsable, isTrue);
      expect(provider.needsApiKeyInput, isFalse);
    });

    test('允许覆盖名称与地址（用户改用中转后仍记得来源）', () {
      final provider = ProviderPresets.byId('openai')!.toProvider(
        id: 'u3',
        name: '公司中转',
        baseUrl: 'https://gateway.corp.example/v1',
      );
      expect(provider.name, '公司中转');
      expect(provider.baseUrl, 'https://gateway.corp.example/v1');
      expect(provider.presetId, 'openai');
    });
  });

  group('toSeedModels', () {
    test('幂等：重复导入不会产生重复项', () {
      final preset = ProviderPresets.byId('xiaomi-mimo')!;
      expect(preset.toSeedModels('p1'), preset.toSeedModels('p1'));
    });

    test('id 按确定性规则生成且互不重复', () {
      final models = ProviderPresets.byId('xiaomi-mimo')!.toSeedModels('p1');
      expect(models.map((m) => m.id).toSet().length, models.length);
      expect(models.first.id, 'seed:p1:mimo-v2.6-pro');
    });

    test('都正确挂到目标服务商下', () {
      for (final model in ProviderPresets.byId('deepseek')!.toSeedModels('p7')) {
        expect(model.providerId, 'p7');
      }
    });

    test('没有种子模型的服务商返回空列表而不是 null', () {
      final openai = ProviderPresets.byId('openai')!;
      expect(openai.hasSeedModels, isFalse);
      expect(openai.toSeedModels('p1'), isEmpty);
    });
  });

  group('查询辅助', () {
    test('byId 未命中返回 null（预置被移除是正常情况，不该抛错）', () {
      expect(ProviderPresets.byId('不存在的服务商'), isNull);
    });

    test('byGroup 保持目录里的原始顺序', () {
      final grouped = ProviderPresets.byGroup(ProviderPresetGroup.cn)
          .map((p) => p.id)
          .toList();
      final expected = [
        for (final preset in ProviderPresets.all)
          if (grouped.contains(preset.id)) preset.id,
      ];
      expect(grouped, expected);
    });

    test('isAlreadyAdded 按 presetId 判定', () {
      final added = ProviderPresets.byId('deepseek')!.toProvider(id: 'u1');
      expect(ProviderPresets.isAlreadyAdded('deepseek', [added]), isTrue);
      expect(ProviderPresets.isAlreadyAdded('openai', [added]), isFalse);
    });

    test('预置之间按 id 相等（预置是共享常量，不会被复制出多份）', () {
      expect(
        ProviderPresets.byId('deepseek'),
        ProviderPresets.byId('deepseek'),
      );
      expect(
        ProviderPresets.byId('deepseek'),
        isNot(ProviderPresets.byId('openai')),
      );
    });

    test('核对日期已填写，设置页应把它展示给用户', () {
      expect(ProviderPresets.verifiedAt, isNotEmpty);
    });
  });
}
