#!/usr/bin/env node
/**
 * 把 design/tokens.json 写进 Web 与 Flutter。
 * 改颜色、圆角、间距只改 tokens.json，然后运行：
 *   node design/generate-tokens.mjs
 */
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const spec = JSON.parse(readFileSync(join(root, "design/tokens.json"), "utf8"));

const { tight, normal, section, block } = spec.space;
const webSpace = {
  1: tight / 2,
  2: tight,
  3: (tight + normal) / 2,
  4: normal,
  5: (normal + section) / 2,
  6: section,
  8: block,
  10: block + tight,
};

function cssBlock(selector, vars, indent) {
  const body = Object.entries(vars)
    .map(([key, value]) => `${indent}  ${key}: ${value};`)
    .join("\n");
  return `${indent}${selector} {\n${body}\n${indent}}`;
}

function hexToDart(hex) {
  const raw = hex.replace("#", "");
  return `Color(0xFF${raw.toUpperCase()})`;
}

const themeOrder = [
  ["khaki", ":root", "卡其（默认）"],
  ["daylight", 'html[data-theme="daylight"]', "明亮"],
  ["monochrome", 'html[data-theme="monochrome"]', "墨灰"],
];

const cssPath = join(root, "server/src/server/public/styles/tokens.css");
const css = readFileSync(cssPath, "utf8");
function themeCss(id) {
  const shadow = id === "monochrome" ? spec.shadow.dark : spec.shadow.light;
  return {
    ...spec.themes[id].css,
    "--shadow-sm": shadow.sm,
    "--shadow-md": shadow.md,
    "--shadow-lg": shadow.lg,
  };
}

const colorBlocks = themeOrder
  .map(([id, selector]) => cssBlock(selector, themeCss(id), "    "))
  .join("\n\n");
const colorMark = /\/\* BEGIN generated colors \*\/[\s\S]*\/\* END generated colors \*\//;
if (!colorMark.test(css)) throw new Error("tokens.css 缺少 generated colors 标记");
const cssNext = css.replace(
  colorMark,
  `/* BEGIN generated colors */\n${colorBlocks}\n    /* END generated colors */`,
);
writeFileSync(cssPath, cssNext);

const productPath = join(root, "server/src/server/public/styles/product.css");
const product = readFileSync(productPath, "utf8");
const metrics = [
  ...Object.entries(webSpace).map(([step, value]) => `  --space-${step}: ${value}px;`),
  `  --radius-hairline: ${spec.radius.hairline}px;`,
  `  --radius-sm: ${spec.radius.sm}px;`,
  `  --radius-md: ${spec.radius.md}px;`,
  `  --radius-lg: ${spec.radius.lg}px;`,
  `  --radius-xl: ${spec.radius.xl}px;`,
  `  --radius-full: ${spec.radius.full}px;`,
  ...Object.entries(spec.font).map(([name, value]) => `  --font-${name}: ${value}px;`),
  `  --md-font-size: var(--font-base);`,
  `  --text-xs: var(--font-xs);`,
  `  --text-sm: var(--font-sm);`,
  `  --text-base: var(--font-base);`,
  `  --text-lg: var(--font-lg);`,
  `  --text-xl: var(--font-xl);`,
  `  --text-2xl: var(--font-display);`,
].join("\n");
const metricMark = /\/\* BEGIN generated metrics \*\/[\s\S]*\/\* END generated metrics \*\//;
if (!metricMark.test(product)) throw new Error("product.css 缺少 generated metrics 标记");
const productNext = product.replace(
  metricMark,
  `/* BEGIN generated metrics */\n${metrics}\n  /* END generated metrics */`,
);
writeFileSync(productPath, productNext);

function schemeLiteral(name, flutter) {
  const lines = Object.entries(flutter.colorScheme)
    .map(([key, value]) => `    ${key}: ${key === "brightness" ? `Brightness.${value}` : hexToDart(value)},`)
    .join("\n");
  return `const ${name} = ColorScheme(\n${lines}\n);`;
}

function tokensLiteral(name, flutter) {
  const lines = Object.entries(flutter.tokens)
    .map(([key, value]) => `    ${key}: ${hexToDart(value)},`)
    .join("\n");
  return `const ${name} = (\n${lines}\n);`;
}

const dart = `// 由 design/generate-tokens.mjs 从 design/tokens.json 生成。不要手改。
import 'package:flutter/material.dart';

/// 圆角四档。小元素 / 按钮 / 卡片 / 弹窗。
abstract final class AiRadius {
  /// 进度条、骨架条：比「小元素」更钝的一档，避免矮条变成胶囊。
  static const hairline = ${spec.radius.hairline}.0;
  static const small = ${spec.radius.sm}.0;
  static const button = ${spec.radius.md}.0;
  static const card = ${spec.radius.lg}.0;
  static const sheet = ${spec.radius.xl}.0;
}

/// 间距四档：8 点网格。
abstract final class AiSpace {
  /// 四档间距的一半，仍由 space.tight 算出，不单独写死。
  static const half = ${tight / 2}.0;
  static const s1 = ${tight}.0;
  /// 8 与 16 的中间档，对应 Web 的 --space-3。
  static const snug = ${(tight + normal) / 2}.0;
  static const s2 = ${normal}.0;
  static const s3 = ${section}.0;
  static const s4 = ${block}.0;
}

/// 字号阶梯。组件用这些名字，不写裸字号。
abstract final class AiFont {
${Object.entries(spec.font).map(([name, value]) => `  static const ${name} = ${value}.0;`).join("\n")}
}

${schemeLiteral("_khakiScheme", spec.themes.khaki.flutter)}

${schemeLiteral("_daylightScheme", spec.themes.daylight.flutter)}

${schemeLiteral("_monochromeScheme", spec.themes.monochrome.flutter)}

${tokensLiteral("_khakiTokens", spec.themes.khaki.flutter)}

${tokensLiteral("_daylightTokens", spec.themes.daylight.flutter)}

${tokensLiteral("_monochromeTokens", spec.themes.monochrome.flutter)}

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
`;

writeFileSync(join(root, "mobile/lib/ui/ai_theme_colors.g.dart"), dart);
console.log("generated tokens.css colors, product.css metrics, ai_theme_colors.g.dart");
