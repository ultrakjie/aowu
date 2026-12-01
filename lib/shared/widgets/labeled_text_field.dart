import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_theme.dart';

/// 带标签（+ 可选辅助说明 / 错误）的输入框。复用点 ≥10。
///
/// [errorText] 由调用方传入而不是用 `Form`：本应用的校验几乎都是
/// 「立即夹紧到合法区间」而不是「报错让用户改」（例如软上限），
/// 走 `Form` 的 `validator` 会把这些场景变成「先报错、再自动改」的两步操作。
class LabeledTextField extends StatelessWidget {
  const LabeledTextField({
    super.key,
    required this.label,
    required this.controller,
    this.helper,
    this.hint,
    this.errorText,
    this.obscure = false,
    this.keyboardType,
    this.inputFormatters,
    this.suffix,
    this.prefixText,
    this.enabled = true,
    this.maxLines = 1,
    this.minLines,
    this.onChanged,
    this.onSubmitted,
    this.autofocus = false,
    this.monospace = false,
  });

  final String label;
  final TextEditingController controller;
  final String? helper;
  final String? hint;
  final String? errorText;
  final bool obscure;
  final TextInputType? keyboardType;
  final List<TextInputFormatter>? inputFormatters;

  /// 尾部按钮（如「眼睛」显隐切换、单位）。
  final Widget? suffix;

  final String? prefixText;
  final bool enabled;
  final int maxLines;
  final int? minLines;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final bool autofocus;
  final bool monospace;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textPrimary),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          obscureText: obscure,
          enabled: enabled,
          keyboardType: keyboardType,
          inputFormatters: inputFormatters,
          maxLines: obscure ? 1 : maxLines,
          minLines: obscure ? 1 : minLines,
          onChanged: onChanged,
          onSubmitted: onSubmitted,
          autofocus: autofocus,
          style: TextStyle(fontSize: 13, fontFamily: monospace ? AppColors.mono : null),
          decoration: InputDecoration(
            hintText: hint,
            errorText: errorText,
            prefixText: prefixText,
            suffixIcon: suffix,
            hintStyle: const TextStyle(fontSize: 12),
          ),
        ),
        if (helper != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              helper!,
              style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
            ),
          ),
      ],
    );
  }
}

/// 常用输入格式器：只允许非负整数。
final List<TextInputFormatter> digitsOnly = <TextInputFormatter>[
  FilteringTextInputFormatter.digitsOnly,
];

/// 常用输入格式器：只允许有符号整数（强度 ± 输入）。
final List<TextInputFormatter> signedDigitsOnly = <TextInputFormatter>[
  FilteringTextInputFormatter.allow(RegExp(r'^-?\d*')),
];
