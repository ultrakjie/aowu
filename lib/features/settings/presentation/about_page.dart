import 'package:flutter/material.dart';

import '../../../core/llm/provider_presets.dart';
import '../../../core/theme/app_theme.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/section_card.dart';

/// 应用版本。与 `pubspec.yaml` 的 `version:` 保持一致。
///
/// 没有引入 `package_info_plus`：那是一个只为读一个字符串的运行时插件依赖，
/// 且 P6 发布流程里构建号本来就要人工核对 —— 真正需要动态读取（关于页分享、
/// 崩溃上报）时再换。
const String appVersion = '1.0.0+1';

/// 关于页：版本、预置目录核对日期、数据安全说明。
///
/// 静态页（无 Riverpod）：它不读任何运行状态，引入 ConsumerWidget
/// 只会让「关于页也参与 provider 生命周期」这一误解成立。
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    return AppScaffold(
      title: '关于',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          SectionCard(
            title: 'AOWU',
            subtitle: '大模型驱动的郊野脉冲主机控制器。对话中由模型自主生成波形与强度，'
                '经蓝牙下发给设备；所有输出被三层安全防线夹住。',
            children: <Widget>[
              const InfoRow(label: '版本', value: appVersion),
              const InfoRow(label: '预置服务商目录核对日期', value: ProviderPresets.verifiedAt),
              InfoRow(
                label: '预置服务商数量',
                value: '${ProviderPresets.all.length} 家',
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '数据与隐私',
            children: <Widget>[
              Text(
                '· API 密钥只保存在本机加密存储（Keychain / EncryptedSharedPreferences），'
                '不进日志、不进导出文件、不上传任何服务器。\n'
                '· 对话与角色数据只存在本机应用目录，卸载即清除。\n'
                '· 对话内容会发送给你配置的大模型服务商 —— 发给谁、发什么，'
                '由你在「设置 → 服务商」里决定。',
                style: const TextStyle(fontSize: 12, height: 1.8, color: AppColors.neutral),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '安全模型',
            tone: SectionTone.warn,
            children: <Widget>[
              Text(
                '· 强度上限在设置页配置一次，AI、手动滑条、设备物理滚轮都无法突破。\n'
                '· 每次波形播放有授权时长，到期未续期自动归零；单次连续输出另有总时长上限。\n'
                '· 断线即停、切后台归零、急停不随重连自动解除。\n'
                '· emergency_stop 工具在任何角色、任何策略下都可直接执行。',
                style: const TextStyle(fontSize: 12, height: 1.8, color: AppColors.neutral),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
