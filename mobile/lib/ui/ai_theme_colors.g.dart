// 由 design/generate-tokens.mjs 从 design/tokens.json 生成。不要手改。
import 'package:flutter/material.dart';

/// 圆角四档。小元素 / 按钮 / 卡片 / 弹窗。
abstract final class AiRadius {
  /// 进度条、骨架条：比「小元素」更钝的一档，避免矮条变成胶囊。
  static const hairline = 2.0;
  static const small = 4.0;
  static const button = 8.0;
  static const card = 12.0;
  static const sheet = 20.0;
}

/// 间距四档：8 点网格。
abstract final class AiSpace {
  /// 四档间距的一半，仍由 space.tight 算出，不单独写死。
  static const half = 4.0;
  static const s1 = 8.0;
  /// 8 与 16 的中间档，对应 Web 的 --space-3。
  static const snug = 12.0;
  static const s2 = 16.0;
  static const s3 = 24.0;
  static const s4 = 32.0;
}

/// 字号阶梯。组件用这些名字，不写裸字号。
abstract final class AiFont {
  static const caption = 11.0;
  static const xs = 12.0;
  static const sm = 13.0;
  static const md = 14.0;
  static const base = 15.0;
  static const lg = 16.0;
  static const icon = 16.0;
  static const lead = 17.0;
  static const iconLarge = 22.0;
  static const title = 18.0;
  static const xl = 20.0;
  static const headline = 22.0;
  static const display = 26.0;
}

const _khakiScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFFD9772B),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFFBE9D7),
    onPrimaryContainer: Color(0xFF8A4A12),
    secondary: Color(0xFF4C9B72),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFDDF1E5),
    onSecondaryContainer: Color(0xFF27583E),
    tertiary: Color(0xFFB8860B),
    onTertiary: Color(0xFFFFFFFF),
    error: Color(0xFFAD5E58),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFF2DFDC),
    onErrorContainer: Color(0xFF7A322D),
    surface: Color(0xFFEEE8D5),
    onSurface: Color(0xFF414750),
    onSurfaceVariant: Color(0xFF626975),
    surfaceDim: Color(0xFFE4DECB),
    surfaceBright: Color(0xFFFFFBF2),
    surfaceContainerLowest: Color(0xFFF9F3E3),
    surfaceContainerLow: Color(0xFFF9F3E3),
    surfaceContainer: Color(0xFFF5EFDD),
    surfaceContainerHigh: Color(0xFFFFFBF2),
    surfaceContainerHighest: Color(0xFFE4DECB),
    outline: Color(0xFFAAA590),
    outlineVariant: Color(0xFFC3BEAD),
    inverseSurface: Color(0xFF414750),
    onInverseSurface: Color(0xFFEEE8D5),
    inversePrimary: Color(0xFFFBE9D7),
);

const _daylightScheme = ColorScheme(
    brightness: Brightness.light,
    primary: Color(0xFF2457E6),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFEEF3FF),
    onPrimaryContainer: Color(0xFF1E49C9),
    secondary: Color(0xFF4F9A69),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFEDF8F0),
    onSecondaryContainer: Color(0xFF2A5C3F),
    tertiary: Color(0xFF4F7CFF),
    onTertiary: Color(0xFFFFFFFF),
    error: Color(0xFFD15252),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFFF0F0),
    onErrorContainer: Color(0xFFA02B2B),
    surface: Color(0xFFF7F8FA),
    onSurface: Color(0xFF1F2937),
    onSurfaceVariant: Color(0xFF4B5563),
    surfaceDim: Color(0xFFEDEFF2),
    surfaceBright: Color(0xFFFFFFFF),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFFFFFFF),
    surfaceContainer: Color(0xFFFFFFFF),
    surfaceContainerHigh: Color(0xFFFFFFFF),
    surfaceContainerHighest: Color(0xFFF4F6F8),
    outline: Color(0xFFD1D5DB),
    outlineVariant: Color(0xFFE6E8EB),
    inverseSurface: Color(0xFF1F2937),
    onInverseSurface: Color(0xFFF7F8FA),
    inversePrimary: Color(0xFF9CB8FF),
);

const _monochromeScheme = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFFE6E6E6),
    onPrimary: Color(0xFF202020),
    primaryContainer: Color(0xFF3A3A3A),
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
    surface: Color(0xFF1B1B1B),
    onSurface: Color(0xFFF2F2F2),
    onSurfaceVariant: Color(0xFFB8B8B8),
    surfaceDim: Color(0xFF151515),
    surfaceBright: Color(0xFF414141),
    surfaceContainerLowest: Color(0xFF161616),
    surfaceContainerLow: Color(0xFF242424),
    surfaceContainer: Color(0xFF2B2B2B),
    surfaceContainerHigh: Color(0xFF343434),
    surfaceContainerHighest: Color(0xFF3B3B3B),
    outline: Color(0xFF757575),
    outlineVariant: Color(0xFF4B4B4B),
    inverseSurface: Color(0xFFF2F2F2),
    onInverseSurface: Color(0xFF202020),
    inversePrimary: Color(0xFF4A4A4A),
);

const _khakiTokens = (
    muted: Color(0xFF6E6F68),
    success: Color(0xFF4C9B72),
    successSoft: Color(0xFFDDF1E5),
    warning: Color(0xFFB8860B),
    warningSoft: Color(0xFFFDF3D8),
    diffAddBg: Color(0xFFE7F1E4),
    diffAddLine: Color(0xFFB9D8B4),
    diffAddText: Color(0xFF2F5A3A),
    diffDelBg: Color(0xFFF6E5E2),
    diffDelLine: Color(0xFFDDB8B2),
    diffDelText: Color(0xFF7A3B34),
);

const _daylightTokens = (
    muted: Color(0xFF6B7280),
    success: Color(0xFF4F9A69),
    successSoft: Color(0xFFEDF8F0),
    warning: Color(0xFFC27C12),
    warningSoft: Color(0xFFFFF3D6),
    diffAddBg: Color(0xFFEDF8F0),
    diffAddLine: Color(0xFFB9DDC6),
    diffAddText: Color(0xFF245C3A),
    diffDelBg: Color(0xFFFDF0F0),
    diffDelLine: Color(0xFFF0C4C4),
    diffDelText: Color(0xFF8F2F2F),
);

const _monochromeTokens = (
    muted: Color(0xFFA6A6A6),
    success: Color(0xFFA7C39C),
    successSoft: Color(0xFF2D382B),
    warning: Color(0xFFC7A652),
    warningSoft: Color(0xFF453B24),
    diffAddBg: Color(0xFF23342A),
    diffAddLine: Color(0xFF3C5A47),
    diffAddText: Color(0xFFB7D9C2),
    diffDelBg: Color(0xFF38292A),
    diffDelLine: Color(0xFF5C4143),
    diffDelText: Color(0xFFE7B4B4),
);

ColorScheme aiColorScheme(String themeId) => switch (themeId) {
      'daylight' => _daylightScheme,
      'monochrome' => _monochromeScheme,
      _ => _khakiScheme,
    };

({Color muted, Color success, Color successSoft, Color warning, Color warningSoft, Color diffAddBg, Color diffAddLine, Color diffAddText, Color diffDelBg, Color diffDelLine, Color diffDelText}) aiTokenColors(String themeId) => switch (themeId) {
      'daylight' => _daylightTokens,
      'monochrome' => _monochromeTokens,
      _ => _khakiTokens,
    };
