import 'package:flutter/material.dart';

import '../src/app_controller.dart';

/// 圆角：全 App 一套（design/01 第四节第 1 条）。
///
/// 以前各页面直接写 8 / 12 / 14 / 16，同一屏里能出现四种圆角。这里收成四档，
/// 新代码只引用名字，不再写裸值。
abstract final class AiRadius {
  /// 小元素：标签、输入框、头像底。
  static const small = 8.0;

  /// 按钮。
  static const button = 10.0;

  /// 卡片、列表容器。
  static const card = 14.0;

  /// 弹窗、抽屉。
  static const sheet = 20.0;
}

/// 间距：8 点网格（design/01 第三节第 1 条）。
///
/// 不要出现 10 / 15 / 18 这种随手值；觉得挤的时候通常是网格用错了，不是值太小。
abstract final class AiSpace {
  static const s1 = 8.0;
  static const s2 = 16.0;
  static const s3 = 24.0;
  static const s4 = 32.0;
}

/// [ColorScheme] 没有槽位、但两端都需要的那几个角色（design/02 角色槽位表里
/// 标了「无」的行）。
///
/// 不塞进 `ColorScheme` 的理由是它只接受固定字段；用一个 [ThemeExtension]
/// 挂上去，取值仍然是「按角色命名」，不回到裸色号。
@immutable
class AiTokens extends ThemeExtension<AiTokens> {
  const AiTokens({
    required this.muted,
    required this.success,
    required this.successSoft,
    required this.warning,
    required this.warningSoft,
  });

  /// 辅助文字：时间戳、单位、提示（`--muted`）。
  final Color muted;

  /// 成功（`--success`）。
  final Color success;

  /// 成功的浅底（`--success-soft`）。
  final Color successSoft;

  /// 警告（`--warning`）。
  final Color warning;

  /// 警告的浅底。
  final Color warningSoft;

  /// 主题里没有挂扩展时的兜底。测试常用裸 `MaterialApp`，不该因此崩。
  static const fallback = AiTokens(
    muted: Color(0xFF85877F),
    success: Color(0xFF4C9B72),
    successSoft: Color(0xFFDDF1E5),
    warning: Color(0xFFB8860B),
    warningSoft: Color(0xFFFDF3D8),
  );

  static AiTokens of(BuildContext context) =>
      Theme.of(context).extension<AiTokens>() ?? fallback;

  @override
  AiTokens copyWith({
    Color? muted,
    Color? success,
    Color? successSoft,
    Color? warning,
    Color? warningSoft,
  }) {
    return AiTokens(
      muted: muted ?? this.muted,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
    );
  }

  @override
  AiTokens lerp(ThemeExtension<AiTokens>? other, double t) {
    if (other is! AiTokens) return this;
    return AiTokens(
      muted: Color.lerp(muted, other.muted, t)!,
      success: Color.lerp(success, other.success, t)!,
      successSoft: Color.lerp(successSoft, other.successSoft, t)!,
      warning: Color.lerp(warning, other.warning, t)!,
      warningSoft: Color.lerp(warningSoft, other.warningSoft, t)!,
    );
  }
}

/// 三套主题的 `ColorScheme`。
///
/// 色值全部取自 Web 端 `tokens.css` / `product.css`，两端共用同一份角色表
/// （design/02）。**只填 8 个必填槽位是不够的**：M3 会把没填的槽位回退到
/// `primary` / `surface`，于是分割线变成正文色、卡片变成页面底色、选中态变成
/// 纯主色——这正是 design/02 里记的那两个 bug。这里把会用到的角色都填满。
ThemeData aiTheme(AppController controller) {
  final scheme = switch (controller.themeId) {
    // 「明亮」= 规范基准（design/01 的起步配方）。
    'daylight' => const ColorScheme(
        brightness: Brightness.light,
        primary: Color(0xFF2457E6),
        onPrimary: Colors.white,
        primaryContainer: Color(0xFFEEF3FF),
        onPrimaryContainer: Color(0xFF1E49C9),
        secondary: Color(0xFF4F9A69),
        onSecondary: Colors.white,
        secondaryContainer: Color(0xFFEDF8F0),
        onSecondaryContainer: Color(0xFF2A5C3F),
        tertiary: Color(0xFF4F7CFF),
        onTertiary: Colors.white,
        error: Color(0xFFD15252),
        onError: Colors.white,
        errorContainer: Color(0xFFFFF0F0),
        onErrorContainer: Color(0xFFA02B2B),
        surface: Color(0xFFF7F8FA),
        onSurface: Color(0xFF1F2937),
        onSurfaceVariant: Color(0xFF4B5563),
        surfaceDim: Color(0xFFEDEFF2),
        surfaceBright: Colors.white,
        surfaceContainerLowest: Colors.white,
        surfaceContainerLow: Colors.white,
        surfaceContainer: Colors.white,
        surfaceContainerHigh: Colors.white,
        surfaceContainerHighest: Color(0xFFF4F6F8),
        outline: Color(0xFFD1D5DB),
        outlineVariant: Color(0xFFE6E8EB),
        inverseSurface: Color(0xFF1F2937),
        onInverseSurface: Color(0xFFF7F8FA),
        inversePrimary: Color(0xFF9CB8FF),
      ),
    // 「墨灰」= 暗色变体。暗色下「更亮 = 更靠前」，卡片靠比背景亮浮起。
    'monochrome' => const ColorScheme(
        brightness: Brightness.dark,
        primary: Color(0xFFE6E6E6),
        onPrimary: Color(0xFF202020),
        primaryContainer: Color(0xFF333333),
        onPrimaryContainer: Color(0xFFF2F2F2),
        secondary: Color(0xFFA7C39C),
        onSecondary: Color(0xFF202020),
        secondaryContainer: Color(0xFF2D382B),
        onSecondaryContainer: Color(0xFFC9DEC1),
        tertiary: Color(0xFFBFBFBF),
        onTertiary: Color(0xFF202020),
        error: Color(0xFFE08A8A),
        onError: Color(0xFF202020),
        errorContainer: Color(0xFF432D2D),
        onErrorContainer: Color(0xFFF3C9C9),
        surface: Color(0xFF202020),
        onSurface: Color(0xFFF2F2F2),
        onSurfaceVariant: Color(0xFFB8B8B8),
        surfaceDim: Color(0xFF181818),
        surfaceBright: Color(0xFF383838),
        surfaceContainerLowest: Color(0xFF1A1A1A),
        surfaceContainerLow: Color(0xFF2C2C2C),
        surfaceContainer: Color(0xFF282828),
        surfaceContainerHigh: Color(0xFF303030),
        surfaceContainerHighest: Color(0xFF323232),
        outline: Color(0xFF626262),
        outlineVariant: Color(0xFF4A4A4A),
        inverseSurface: Color(0xFFF2F2F2),
        onInverseSurface: Color(0xFF202020),
        inversePrimary: Color(0xFF4A4A4A),
      ),
    // 「卡其」= 默认风格化主题。
    _ => const ColorScheme(
        brightness: Brightness.light,
        primary: Color(0xFFD9772B),
        onPrimary: Colors.white,
        primaryContainer: Color(0xFFFBE9D7),
        onPrimaryContainer: Color(0xFF8A4A12),
        secondary: Color(0xFF4C9B72),
        onSecondary: Colors.white,
        secondaryContainer: Color(0xFFDDF1E5),
        onSecondaryContainer: Color(0xFF27583E),
        tertiary: Color(0xFFB8860B),
        onTertiary: Colors.white,
        error: Color(0xFFAD5E58),
        onError: Colors.white,
        errorContainer: Color(0xFFF2DFDC),
        onErrorContainer: Color(0xFF7A322D),
        surface: Color(0xFFEEE8D5),
        onSurface: Color(0xFF414750),
        onSurfaceVariant: Color(0xFF626975),
        surfaceDim: Color(0xFFE4DECB),
        surfaceBright: Color(0xFFFFFBF2),
        surfaceContainerLowest: Color(0xFFF9F3E3),
        // 卡其的页面底色本身就偏浅，卡片必须再亮一档才看得出层次。
        surfaceContainerLow: Color(0xFFF9F3E3),
        surfaceContainer: Color(0xFFF5EFDD),
        surfaceContainerHigh: Color(0xFFFFFBF2),
        surfaceContainerHighest: Color(0xFFE4DECB),
        outline: Color(0xFFAAA590),
        outlineVariant: Color(0xFFC3BEAD),
        inverseSurface: Color(0xFF414750),
        onInverseSurface: Color(0xFFEEE8D5),
        inversePrimary: Color(0xFFFBE9D7),
      ),
  };
  final tokens = switch (controller.themeId) {
    'daylight' => const AiTokens(
        muted: Color(0xFF9CA3AF),
        success: Color(0xFF4F9A69),
        successSoft: Color(0xFFEDF8F0),
        warning: Color(0xFFC27C12),
        warningSoft: Color(0xFFFFF3D6),
      ),
    'monochrome' => const AiTokens(
        muted: Color(0xFF7D7D7D),
        success: Color(0xFFA7C39C),
        successSoft: Color(0xFF2D382B),
        warning: Color(0xFFC7A652),
        warningSoft: Color(0xFF453B24),
      ),
    _ => const AiTokens(
        muted: Color(0xFF85877F),
        success: Color(0xFF4C9B72),
        successSoft: Color(0xFFDDF1E5),
        warning: Color(0xFFB8860B),
        warningSoft: Color(0xFFFDF3D8),
      ),
  };
  final family = controller.serif ? 'Georgia' : null;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: family,
    scaffoldBackgroundColor: scheme.surface,
    extensions: [tokens],
    // AppBar 不再自带一块与页面不同的底色：层级交给内容和留白，
    // 滚动时也不要突然浮起一层 tint。
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
    ),
    // 分割线统一用最浅的那一档（`--border`），不要用 outline 那种「看起来像正文」的灰。
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 1,
      space: 1,
    ),
  );
}

Widget applyFontSize(BuildContext context, AppController controller, Widget? child) {
  final media = MediaQuery.of(context);
  final system = media.textScaler.scale(16) / 16;
  return MediaQuery(
    data: media.copyWith(textScaler: TextScaler.linear(system * controller.fontSize / 16)),
    child: child ?? const SizedBox.shrink(),
  );
}

bool isTablet(BuildContext context) => MediaQuery.sizeOf(context).shortestSide >= 600;

bool isWideTablet(BuildContext context) => isTablet(context) && MediaQuery.sizeOf(context).width >= 1000;
