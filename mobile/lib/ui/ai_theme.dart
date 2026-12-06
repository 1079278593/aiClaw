import 'package:flutter/material.dart';

import '../src/app_controller.dart';
import 'ai_theme_colors.g.dart';

export 'ai_theme_colors.g.dart' show AiRadius, AiSpace, AiFont;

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
  static const padding = EdgeInsets.fromLTRB(AiSpace.snug, AiSpace.snug, AiSpace.snug, AiSpace.snug);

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

/// 首页顶栏标题的**唯一**来源。
///
/// 会话 / 心得 / 文档三个首页用的是 `AppBar`，字号来自
/// `appBarTheme.titleTextStyle`（`AiFont.title` = 18，w600）。人物首页因为
/// 顶栏里还要放「排序 + 新建」，所以是自绘的一行——但它当时写的是
/// `titleMedium`（16），于是四个首页并排切换时，只有「人物」两个字小两号、
/// 也轻一点。这正是「字体好像不对」的来源：不是字体家族错了，是字号档错了。
///
/// 自绘顶栏不要再自己挑 `textTheme` 的哪一档，直接用这个，和 `AppBar` 对齐。
abstract final class AiPageTitle {
  /// 顶栏高度。和 `AppBar(toolbarHeight: 48)` 一致，页面之间不会跳。
  static const height = 48.0;

  /// 标题文字样式。取值与 `appBarTheme.titleTextStyle` 相同。
  static TextStyle of(ThemeData theme) => TextStyle(
        fontFamily: theme.appBarTheme.titleTextStyle?.fontFamily,
        fontSize: AiFont.title,
        fontWeight: FontWeight.w600,
        color: theme.colorScheme.onSurface,
      );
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
    required this.diffAddBg,
    required this.diffAddLine,
    required this.diffAddText,
    required this.diffDelBg,
    required this.diffDelLine,
    required this.diffDelText,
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

  /// 改动对比里「新增」那一行的底色（`--diff-add-bg`）。
  final Color diffAddBg;

  /// 新增行左侧那道竖线（`--diff-add-line`）。
  final Color diffAddLine;

  /// 新增行的文字色（`--diff-add-text`）。比正文稍深，保证压在自己底色上仍可读。
  final Color diffAddText;

  /// 改动对比里「删除」那一行的底色。
  final Color diffDelBg;

  /// 删除行左侧那道竖线。
  final Color diffDelLine;

  /// 删除行的文字色。
  final Color diffDelText;

  /// 正文的阅读行高。
  ///
  /// design/01 二·2 要求中文正文行高 1.5～1.7。M3 默认的 `bodyMedium` 是 1.43，
  /// 长回答（模型输出动辄十几段）读起来会「挤成一块」。凡是展示大段正文的地方
  /// 都用这个值，不要在各自页面里再写一个 1.4 / 1.6。
  static const double bodyHeight = 1.65;

  /// 说明文字的阅读行高。比正文略松，因为字号更小。
  static const double captionHeight = 1.5;

  /// 主题里没有挂扩展时的兜底。测试常用裸 `MaterialApp`，不该因此崩。
  static final fallback = () {
    final colors = aiTokenColors('khaki');
    return AiTokens(
      muted: colors.muted,
      success: colors.success,
      successSoft: colors.successSoft,
      warning: colors.warning,
      warningSoft: colors.warningSoft,
      diffAddBg: colors.diffAddBg,
      diffAddLine: colors.diffAddLine,
      diffAddText: colors.diffAddText,
      diffDelBg: colors.diffDelBg,
      diffDelLine: colors.diffDelLine,
      diffDelText: colors.diffDelText,
    );
  }();

  static AiTokens of(BuildContext context) =>
      Theme.of(context).extension<AiTokens>() ?? fallback;

  @override
  AiTokens copyWith({
    Color? muted,
    Color? success,
    Color? successSoft,
    Color? warning,
    Color? warningSoft,
    Color? diffAddBg,
    Color? diffAddLine,
    Color? diffAddText,
    Color? diffDelBg,
    Color? diffDelLine,
    Color? diffDelText,
  }) {
    return AiTokens(
      muted: muted ?? this.muted,
      success: success ?? this.success,
      successSoft: successSoft ?? this.successSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      diffAddBg: diffAddBg ?? this.diffAddBg,
      diffAddLine: diffAddLine ?? this.diffAddLine,
      diffAddText: diffAddText ?? this.diffAddText,
      diffDelBg: diffDelBg ?? this.diffDelBg,
      diffDelLine: diffDelLine ?? this.diffDelLine,
      diffDelText: diffDelText ?? this.diffDelText,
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
      diffAddBg: Color.lerp(diffAddBg, other.diffAddBg, t)!,
      diffAddLine: Color.lerp(diffAddLine, other.diffAddLine, t)!,
      diffAddText: Color.lerp(diffAddText, other.diffAddText, t)!,
      diffDelBg: Color.lerp(diffDelBg, other.diffDelBg, t)!,
      diffDelLine: Color.lerp(diffDelLine, other.diffDelLine, t)!,
      diffDelText: Color.lerp(diffDelText, other.diffDelText, t)!,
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
  final scheme = aiColorScheme(controller.themeId);
  final colors = aiTokenColors(controller.themeId);
  final tokens = AiTokens(
    muted: colors.muted,
    success: colors.success,
    successSoft: colors.successSoft,
    warning: colors.warning,
    warningSoft: colors.warningSoft,
    diffAddBg: colors.diffAddBg,
    diffAddLine: colors.diffAddLine,
    diffAddText: colors.diffAddText,
    diffDelBg: colors.diffDelBg,
    diffDelLine: colors.diffDelLine,
    diffDelText: colors.diffDelText,
  );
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
        fontSize: AiFont.headline,
        height: 1.3,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleLarge: TextStyle(
        fontFamily: family,
        fontSize: AiFont.title,
        height: 1.35,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleMedium: TextStyle(
        fontFamily: family,
        fontSize: AiFont.lg,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      titleSmall: TextStyle(
        fontFamily: family,
        fontSize: AiFont.md,
        height: 1.4,
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
      bodyLarge: TextStyle(
        fontFamily: family,
        fontSize: AiFont.lg,
        height: 1.55,
        color: scheme.onSurface,
      ),
      bodyMedium: TextStyle(
        fontFamily: family,
        fontSize: AiFont.base,
        height: 1.55,
        color: scheme.onSurface,
      ),
      bodySmall: TextStyle(
        fontFamily: family,
        fontSize: AiFont.sm,
        height: 1.5,
        color: scheme.onSurfaceVariant,
      ),
      labelLarge: TextStyle(
        fontFamily: family,
        fontSize: AiFont.md,
        height: 1.4,
        fontWeight: FontWeight.w500,
        color: scheme.onSurface,
      ),
      labelMedium: TextStyle(
        fontFamily: family,
        fontSize: AiFont.xs,
        height: 1.4,
        fontWeight: FontWeight.w500,
        color: mutedColor,
      ),
      labelSmall: TextStyle(
        fontFamily: family,
        fontSize: AiFont.caption,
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
        fontSize: AiFont.title,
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
        fontSize: AiFont.base,
        height: 1.35,
        color: scheme.onSurface,
      ),
      subtitleTextStyle: TextStyle(
        fontFamily: family,
        fontSize: AiFont.xs,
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
      contentPadding: const EdgeInsets.symmetric(horizontal: AiSpace.snug, vertical: AiSpace.snug),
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
        fontSize: AiFont.sm,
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
          fontSize: AiFont.caption,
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
        fontSize: AiFont.sm,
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
