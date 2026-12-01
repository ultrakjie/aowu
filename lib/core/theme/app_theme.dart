import 'package:flutter/material.dart';

import 'app_motion.dart';

/// 黑金配色（2026-11 改版）。
///
/// ## 配色分层
///
/// - **底**：近黑 `#0B0B0E`，不纯黑 —— 纯黑上金色会「发光发糊」，
///   略抬一点亮度后卡片与背景才有层次。
/// - **面**：`#16161A` / `#1E1E24` 两级，卡片与输入框各占一级。
/// - **金**：`#D4AF37` 主金只给「可点的主操作 / 选中态 / 关键数值」，
///   高亮金 `#F3D27A` 给文字与滑块拇指。金色面积一大就变俗，所以
///   边框只用到 30% 不透明度的暗金。
/// - **字**：象牙白 `#F4F0E6`（不用纯白，纯白配金色偏冷且刺眼）。
///
/// ## 为什么不保留浅色主题
///
/// 本应用是「一手拿设备、一手拿手机」的近距离使用场景，且大量界面是
/// 强度/波形这类发光曲线 —— 深色底能让曲线与状态色自己说话。
/// 更重要的是：每个自定义绘制组件（波形图、日志着色、状态点）都要出两套
/// 配色，而第二套没有真机验收就等于没测过。所以这里**只维护一套**。
///
/// ## 语义色仍然是三种「不好」
///
/// 连接失败（红）/ 安全层介入（橙）/ 未连接（灰）不能合并成一个红色，
/// 否则用户分不清「操作失败」与「保护生效」。只是把它们的明度提到
/// 深色底上能读的水平。
abstract final class AppColors {
  // ------------------------------------------------------------ 基底
  static const Color background = Color(0xFF0B0B0E);
  static const Color surface = Color(0xFF16161A);
  static const Color surfaceAlt = Color(0xFF1E1E24);
  static const Color surfaceRaised = Color(0xFF26262D);
  static const Color border = Color(0xFF33312A);
  static const Color borderStrong = Color(0xFF4A4638);

  /// 金底上的文字（近黑）。
  static const Color ink = Color(0xFF0B0B0E);
  static const Color textPrimary = Color(0xFFF4F0E6);
  static const Color textSecondary = Color(0xFFA8A59A);
  static const Color textMuted = Color(0xFF76746C);

  // ------------------------------------------------------------ 金
  static const Color gold = Color(0xFFD4AF37);
  static const Color goldBright = Color(0xFFF3D27A);
  static const Color goldDim = Color(0xFF8A6F22);

  /// 品牌主色（历史字段名，保留给所有既有的 `AppColors.seed` 引用）。
  static const Color seed = gold;

  // ------------------------------------------------------------ 语义
  static const Color danger = Color(0xFFF2706A);
  static const Color dangerFill = Color(0xFF3A211F);

  /// 安全层介入 / 需要留意。刻意比主金更橙，避免与「可点的主操作」混淆。
  static const Color warn = Color(0xFFE8903A);
  static const Color warnFill = Color(0xFF3A2718);

  static const Color success = Color(0xFF5FD3A6);
  static const Color successFill = Color(0xFF17372C);

  static const Color neutral = Color(0xFF8B8A82);
  static const Color neutralFill = Color(0xFF232327);

  /// 信息 / 进行中 / 主操作 —— 黑金主题里统一由金色承载。
  static const Color info = gold;
  static const Color infoFill = Color(0xFF332A14);

  // ------------------------------------------------------------ 图表
  static const Color channelA = gold;
  static const Color channelB = Color(0xFF63C7A0);
  static const Color freq = Color(0xFFB79BE0);
  static const Color grid = border;

  /// 等宽字体族，用于 HEX、帧计数等对齐显示。
  static const String mono = 'monospace';
}

/// 应用主题：唯一一套黑金配色。
abstract final class AppTheme {
  static ThemeData get dark => _build();

  static ThemeData _build() {
    final scheme = ColorScheme.dark(
      primary: AppColors.gold,
      onPrimary: AppColors.ink,
      primaryContainer: AppColors.goldDim,
      onPrimaryContainer: AppColors.goldBright,
      secondary: AppColors.goldBright,
      onSecondary: AppColors.ink,
      tertiary: AppColors.channelB,
      onTertiary: AppColors.ink,
      error: AppColors.danger,
      onError: AppColors.ink,
      surface: AppColors.surface,
      onSurface: AppColors.textPrimary,
      surfaceTint: Colors.transparent,
      outline: AppColors.border,
      outlineVariant: AppColors.border,
    );

    final baseText = ThemeData(brightness: Brightness.dark, useMaterial3: true)
        .textTheme
        .apply(
          bodyColor: AppColors.textPrimary,
          displayColor: AppColors.textPrimary,
          decorationColor: AppColors.textSecondary,
        );

    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: AppColors.background,
      canvasColor: AppColors.background,
      dividerColor: AppColors.border,
      textTheme: baseText,
      // 所有平台统一一套转场：不要 Android 滑、iOS 推，观感会散。
      pageTransitionsTheme: PageTransitionsTheme(
        builders: <TargetPlatform, PageTransitionsBuilder>{
          for (final platform in TargetPlatform.values)
            platform: const GoldPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.background,
        foregroundColor: AppColors.textPrimary,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: const TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w600,
          color: AppColors.textPrimary,
          letterSpacing: 0.2,
        ),
        iconTheme: const IconThemeData(color: AppColors.goldBright, size: 22),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 64,
        indicatorColor: AppColors.gold.withValues(alpha: 0.14),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: AppColors.gold.withValues(alpha: 0.28)),
        ),
        iconTheme: WidgetStateProperty.resolveWith<IconThemeData?>((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 23,
            color: selected ? AppColors.goldBright : AppColors.textSecondary,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith<TextStyle?>((states) {
          final selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? AppColors.goldBright : AppColors.textSecondary,
          );
        }),
      ),
      cardTheme: CardThemeData(
        color: AppColors.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: AppColors.gold.withValues(alpha: 0.14)),
        ),
      ),
      listTileTheme: const ListTileThemeData(
        dense: true,
        iconColor: AppColors.textSecondary,
        textColor: AppColors.textPrimary,
      ),
      dividerTheme: const DividerThemeData(
        thickness: 0.5,
        space: 1,
        color: AppColors.border,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: AppColors.surfaceRaised,
        contentTextStyle: const TextStyle(fontSize: 13, color: AppColors.textPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: AppColors.borderStrong),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.borderStrong),
        ),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: AppColors.surfaceAlt,
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
        hintStyle: const TextStyle(fontSize: 12, color: AppColors.textMuted),
        labelStyle: const TextStyle(color: AppColors.textSecondary),
        border: _inputBorder(AppColors.border),
        enabledBorder: _inputBorder(AppColors.border),
        focusedBorder: _inputBorder(AppColors.gold),
        errorBorder: _inputBorder(AppColors.danger),
        focusedErrorBorder: _inputBorder(AppColors.danger),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.gold,
          foregroundColor: AppColors.ink,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: AppColors.goldBright),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(foregroundColor: AppColors.textSecondary),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: AppColors.gold,
        foregroundColor: AppColors.ink,
        elevation: 2,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith<Color?>((states) =>
            states.contains(WidgetState.selected) ? AppColors.ink : AppColors.textSecondary),
        trackColor: WidgetStateProperty.resolveWith<Color?>((states) =>
            states.contains(WidgetState.selected) ? AppColors.gold : AppColors.surfaceRaised),
        trackOutlineColor: WidgetStateProperty.resolveWith<Color?>(
          (_) => AppColors.border,
        ),
      ),
      sliderTheme: const SliderThemeData(
        activeTrackColor: AppColors.gold,
        inactiveTrackColor: AppColors.surfaceRaised,
        thumbColor: AppColors.goldBright,
        overlayColor: Color(0x33D4AF37),
        valueIndicatorColor: AppColors.gold,
        valueIndicatorTextStyle: TextStyle(fontSize: 12, color: AppColors.ink),
      ),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.gold,
        linearTrackColor: AppColors.surfaceRaised,
        circularTrackColor: AppColors.surfaceRaised,
      ),
      chipTheme: ChipThemeData(
        backgroundColor: AppColors.surfaceAlt,
        selectedColor: AppColors.gold.withValues(alpha: 0.2),
        labelStyle: const TextStyle(fontSize: 12, color: AppColors.textPrimary),
        side: const BorderSide(color: AppColors.border),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: AppColors.surfaceRaised,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.borderStrong),
        ),
        textStyle: const TextStyle(fontSize: 12, color: AppColors.textPrimary),
      ),
      textSelectionTheme: const TextSelectionThemeData(
        cursorColor: AppColors.gold,
        selectionColor: Color(0x55D4AF37),
        selectionHandleColor: AppColors.gold,
      ),
      iconTheme: const IconThemeData(color: AppColors.textSecondary),
    );
  }

  static OutlineInputBorder _inputBorder(Color color) => OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: color, width: color == AppColors.gold ? 1.4 : 1),
      );
}
