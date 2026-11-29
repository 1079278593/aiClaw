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

/// 列表里的卡片行：聊天 / 人物 / 心得 / 文档四个首页共用一套。
///
/// 这些页面以前各写各的：聊天内边距 12/12/4/12、间距 8，人物 12/12/10/12、
/// 间距 8、列表顶部 4，文档行 12/10/8/10、间距 2，心得文件夹又自带一层
/// 展开位的 20 宽空槽。结果同一屏里卡片高低、留白、贴边全不一样，
/// 换页就像换了一个 App。这里把「内边距、间距、最小高度」收成一份，
/// 新页面只能引用，不要写裸值。
///
/// 最小高度 64 的来历：名字 `titleSmall` + 摘要 `bodySmall` 两行约 39，
/// 加上下各 12 的内边距正好 63，取到 8 点网格的 64。信息更少的一行卡片
/// （文件夹、文档目录）也补到 64，这样相邻两张卡不会一高一矮。
abstract final class AiCardRow {
  /// 卡片内边距。左右 12 让图标与页面留白对齐；上下 12 是 8 点网格上最松的一档。
  static const padding = EdgeInsets.fromLTRB(12, 12, 12, 12);

  /// 卡片之间的间距。
  static const gap = AiSpace.s1;

  /// 列表容器的内边距：左右 16、顶部 8、底部 24。
  static const listPadding = EdgeInsets.fromLTRB(AiSpace.s2, AiSpace.s1, AiSpace.s2, AiSpace.s3);

  /// 卡片最小高度（含内边距）。
  static const minHeight = 64.0;

  /// 卡片底色、圆角之外的那层「最小高度 + 内边距」外壳。
  ///
  /// 直接用这个包住内容，不要在页面里再拼一遍 `ConstrainedBox` + `Padding`。
  static Widget frame({required Widget child}) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: minHeight),
      child: Padding(padding: padding, child: child),
    );
  }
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

  /// 正文的阅读行高。
  ///
  /// design/01 二·2 要求中文正文行高 1.5～1.7。M3 默认的 `bodyMedium` 是 1.43，
  /// 长回答（模型输出动辄十几段）读起来会「挤成一块」。凡是展示大段正文的地方
  /// 都用这个值，不要在各自页面里再写一个 1.4 / 1.6。
  static const double bodyHeight = 1.65;

  /// 说明文字的阅读行高。比正文略松，因为字号更小。
  static const double captionHeight = 1.5;

  /// 主题里没有挂扩展时的兜底。测试常用裸 `MaterialApp`，不该因此崩。
  static const fallback = AiTokens(
    muted: Color(0xFF6E6F68),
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
        // 选中态要明显盖过卡片底色（#242424，对比 1.35），
        // 否则 segment 选中/未选中看起来一样。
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
        // 灰阶是照对比度排的，不是随手挑的灰。
        //
        // 原来五档挤在 #202020~#323232（相邻两档亮度差最小只有 0.0023），
        // 卡片、气泡、输入框背景和页面底色几乎一个色，整个界面糊成一块。
        // 现在相邻两档的对比稳定在 1.05~1.14 之间：近看能分出层次，
        // 又不会亮到抢正文。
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
        // 分割线在暗色里最容易「看不见」。outline 抬到 3.7:1，
        // 用来分栏、做选中框；outlineVariant 仍然很轻，只当装饰线。
        outline: Color(0xFF757575),
        outlineVariant: Color(0xFF4B4B4B),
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
        // 辅助文字按「压在最亮容器上也不低于 4.5:1」定值。
        // 原来 daylight 用 #9CA3AF，压在 #FFFFFF 上只有 2.54:1，
        // 时间戳、说明行这类小字基本看不清。
        muted: Color(0xFF6B7280),
        success: Color(0xFF4F9A69),
        successSoft: Color(0xFFEDF8F0),
        warning: Color(0xFFC27C12),
        warningSoft: Color(0xFFFFF3D6),
      ),
    'monochrome' => const AiTokens(
        // 同上：原来 #7D7D7D 压在卡片 #2C2C2C 上只有 3.39:1。
        // 灰阶重排后最亮容器到 #3B3B3B，这里取 #A6A6A6 保证 4.60:1。
        muted: Color(0xFFA6A6A6),
        success: Color(0xFFA7C39C),
        successSoft: Color(0xFF2D382B),
        warning: Color(0xFFC7A652),
        warningSoft: Color(0xFF453B24),
      ),
    _ => const AiTokens(
        // 卡其底色偏亮偏暖，原来的 #85877F 在 #FFFBF2 上只有 2.97:1。
        muted: Color(0xFF6E6F68),
        success: Color(0xFF4C9B72),
        successSoft: Color(0xFFDDF1E5),
        warning: Color(0xFFB8860B),
        warningSoft: Color(0xFFFDF3D8),
      ),
  };
  final family = controller.serif ? 'Georgia' : null;
  final mutedColor = tokens.muted;
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamily: family,
    scaffoldBackgroundColor: scheme.surface,
    extensions: [tokens],
    // 排版阶梯。M3 默认 bodyMedium 只有 14，中文在手机上偏小；design/01
    // 要求正文 15～16。这里统一抬高一级，页面里就不用再逐个 `fontSize: 15`。
    textTheme: TextTheme(
      displaySmall: TextStyle(fontFamily: family, fontWeight: FontWeight.w700),
      headlineSmall: TextStyle(
        fontFamily: family,
        fontSize: 22,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleLarge: TextStyle(
        fontFamily: family,
        fontSize: 18,
        height: 1.35,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleMedium: TextStyle(
        fontFamily: family,
        fontSize: 16,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleSmall: TextStyle(
        fontFamily: family,
        fontSize: 14,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      bodyLarge: TextStyle(
        fontFamily: family,
        fontSize: 16,
        height: 1.55,
        color: scheme.onSurface,
      ),
      bodyMedium: TextStyle(
        fontFamily: family,
        fontSize: 15,
        height: 1.55,
        color: scheme.onSurface,
      ),
      bodySmall: TextStyle(
        fontFamily: family,
        fontSize: 13,
        height: 1.5,
        color: scheme.onSurfaceVariant,
      ),
      labelLarge: TextStyle(
        fontFamily: family,
        fontSize: 14,
        height: 1.4,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      labelMedium: TextStyle(
        fontFamily: family,
        fontSize: 12,
        height: 1.4,
        fontWeight: FontWeight.w500,
        color: mutedColor,
      ),
      labelSmall: TextStyle(
        fontFamily: family,
        fontSize: 11,
        height: 1.4,
        fontWeight: FontWeight.w500,
        letterSpacing: 0.2,
        color: mutedColor,
      ),
    ),
    // AppBar 不再自带一块与页面不同的底色：层级交给内容和留白，
    // 滚动时也不要突然浮起一层 tint。
    appBarTheme: AppBarTheme(
      backgroundColor: scheme.surface,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: family,
        fontSize: 18,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    // 分割线统一用最浅的那一档（`--border`），不要用 outline 那种「看起来像正文」的灰。
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    // 卡片：白底、圆角 14、默认不加阴影（design/03 卡片一节）。
    // 以前各页面用的是默认 Card（带 elevation 和 12 圆角），和页面底色差
    // 几乎看不出来，层级全靠阴影。
    cardTheme: CardThemeData(
      color: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AiRadius.card),
      ),
    ),
    // 列表行：默认 16 的左右内边距在窄屏上等于白丢 32，收成 16/16 但压紧
    // 垂直节奏；行与行之间靠留白分组，不画线。
    listTileTheme: ListTileThemeData(
      iconColor: scheme.onSurfaceVariant,
      textColor: scheme.onSurface,
      contentPadding: const EdgeInsets.symmetric(horizontal: AiSpace.s2),
      minVerticalPadding: 10,
      titleTextStyle: TextStyle(
        fontFamily: family,
        fontSize: 15,
        height: 1.35,
        color: scheme.onSurface,
      ),
      subtitleTextStyle: TextStyle(
        fontFamily: family,
        fontSize: 12,
        height: 1.4,
        color: AiTokens.fallback.muted,
      ),
      selectedTileColor: scheme.primaryContainer,
      selectedColor: scheme.onPrimaryContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AiRadius.button),
      ),
    ),
    // 输入框统一描边风格：默认灰边、聚焦主色边（design/03 输入框一节）。
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AiRadius.small),
        borderSide: BorderSide(color: scheme.outline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AiRadius.small),
        borderSide: BorderSide(color: scheme.outline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AiRadius.small),
        borderSide: BorderSide(color: scheme.primary, width: 1.6),
      ),
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    ),
    // 弹窗：圆角 20，和卡片区分开（design/01 四·1）。
    dialogTheme: DialogThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AiRadius.sheet),
      ),
    ),
    // 底部弹层同理。
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AiRadius.sheet)),
      ),
    ),
    // 一屏只有主按钮用主色，其余都退后。
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: AiSpace.s2),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AiRadius.button),
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: AiSpace.s2),
        side: BorderSide(color: scheme.outline),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AiRadius.button),
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: AiSpace.s1),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AiRadius.small),
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: scheme.inverseSurface,
      contentTextStyle: TextStyle(
        fontFamily: family,
        fontSize: 13,
        color: scheme.onInverseSurface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AiRadius.button),
      ),
    ),
    // 分段按钮：默认给它太厚的高度，统一压紧一档。
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AiRadius.small),
        ),
      ),
    ),
    // 底栏：不浮起、不加 tint，选中项用 secondaryContainer 而不是整块主色。
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainerLowest,
      surfaceTintColor: Colors.transparent,
      indicatorColor: scheme.secondaryContainer,
      elevation: 0,
      height: 64,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontFamily: family,
          fontSize: 11,
          fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
          color: selected ? scheme.onSurface : AiTokens.fallback.muted,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected ? scheme.onSecondaryContainer : AiTokens.fallback.muted,
        );
      }),
    ),
    chipTheme: ChipThemeData(
      side: BorderSide(color: scheme.outlineVariant),
      backgroundColor: scheme.surfaceContainerLow,
      selectedColor: scheme.primaryContainer,
      labelStyle: TextStyle(
        fontFamily: family,
        fontSize: 13,
        color: scheme.onSurface,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AiRadius.small),
      ),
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

/// 无边框输入框的 decoration。
///
/// 主题里把 `enabledBorder` / `focusedBorder` 全设成了描边（普通表单项要这样），
/// 而「整页就是一张纸」的编辑区（档案正文、心得正文、文档编辑）不该有框。
/// **只写 `border: InputBorder.none` 已经不管用了**：主题的
/// `enabledBorder` / `focusedBorder` 优先级更高，会把它盖掉，于是编辑区
/// 凭空多出一个框。三处都要显式置空。
InputDecoration aiBorderlessInput({
  String? hintText,
  EdgeInsetsGeometry? contentPadding = EdgeInsets.zero,
}) {
  return InputDecoration(
    hintText: hintText,
    border: InputBorder.none,
    enabledBorder: InputBorder.none,
    focusedBorder: InputBorder.none,
    disabledBorder: InputBorder.none,
    isDense: true,
    contentPadding: contentPadding,
  );
}
