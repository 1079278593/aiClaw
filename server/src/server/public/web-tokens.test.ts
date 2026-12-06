import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

/**
 * Web 端样式系统的守卫测试。
 *
 * 这些断言盯的不是某个页面，而是「三套主题共用一套 token」这件事本身。
 * 起因是 2026-11 的一次实测：
 *
 * 1. `tokens.css` 和 `product.css` 各定义一遍颜色。后者后加载，所以改前者不生效
 *    （daylight 冲突 15 个、monochrome 5 个）。这属于「改了一处、另一处没变」。
 * 2. 有 12 个 CSS 变量只被引用、从未被定义，其中 `--line` 用了 15 次、
 *    `--surface-2` 用了 12 次。它们靠 `var(--x, #ddd)` 的浅色兜底活着，
 *    到了墨灰主题就是浅色边框压在深色底上。
 * 3. 三套主题的辅助文字对比度只有 2.5~3.5:1，低于正文级的 4.5:1。
 * 4. 浏览器默认按钮是「近白底 + 黑字」，而全局 `button` 没重置 `color`/`background`，
 *    于是暗色主题下若干按钮直接变成黑字压深底。
 *
 * 全都是肉眼在显示器上「看着还行」就会放过的问题，所以用公式钉死。
 */

const styles = (name: string): string =>
  readFileSync(new URL(`./styles/${name}`, import.meta.url), "utf8");

const FILES = ["tokens.css", "base.css", "layout.css", "chat.css", "overlays.css", "product.css", "shell.css"];
const css = Object.fromEntries(FILES.map((name) => [name, styles(name)])) as Record<string, string>;

const stripComments = (source: string): string => source.replace(/\/\*[\s\S]*?\*\//g, "");

/** 把某个选择器的变量定义收集成对象。 */
function varsIn(source: string, selector: string): Record<string, string> {
  const out: Record<string, string> = {};
  const clean = stripComments(source);
  const re = /([^{}]+)\{([^{}]*)\}/g;
  let match: RegExpExecArray | null;
  while ((match = re.exec(clean))) {
    if (match[1].trim().replace(/\s+/g, " ") !== selector) continue;
    const body = match[2];
    const varRe = /(--[a-z0-9-]+)\s*:\s*([^;]+);/g;
    let v: RegExpExecArray | null;
    while ((v = varRe.exec(body))) out[v[1]] = v[2].trim();
  }
  return out;
}

/** 相对亮度，WCAG 2.1 定义。 */
function luminance(hex: string): number {
  const value = hex.replace("#", "");
  const full = value.length === 3 ? [...value].map((c) => c + c).join("") : value;
  const channel = (raw: string): number => {
    const c = Number.parseInt(raw, 16) / 255;
    return c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4;
  };
  return (
    0.2126 * channel(full.slice(0, 2)) +
    0.7152 * channel(full.slice(2, 4)) +
    0.0722 * channel(full.slice(4, 6))
  );
}

function contrast(a: string, b: string): number {
  const la = luminance(a);
  const lb = luminance(b);
  const hi = Math.max(la, lb);
  const lo = Math.min(la, lb);
  return (hi + 0.05) / (lo + 0.05);
}

const THEMES: Array<{ name: string; selector: string }> = [
  { name: "卡其", selector: ":root" },
  { name: "明亮", selector: 'html[data-theme="daylight"]' },
  { name: "墨灰", selector: 'html[data-theme="monochrome"]' },
];

/** 三套主题合并后的变量表（模拟浏览器层叠：tokens → product → shell）。 */
function themeVars(selector: string): Record<string, string> {
  return ["tokens.css", "product.css", "shell.css"].reduce<Record<string, string>>(
    (acc, file) => ({ ...acc, ...varsIn(css[file], selector) }),
    {},
  );
}

describe("Web 主题 token", () => {
  it("颜色只有 tokens.css 一个来源，其他文件不得重复定义", () => {
    // 同一套主题选择器在多个文件里重复定义颜色 = 后面的静默覆盖前面的。
    // 这正是「改了 tokens.css 却不生效」的成因。
    const colorVars = /^--(bg|bg2|bg3|bg4|border|border-strong|text|text1|text2|muted|accent|accent-hover|accent-soft|accent-text|danger|success)\w*$/;
    for (const { name, selector } of THEMES) {
      const owners = new Map<string, string[]>();
      for (const file of ["tokens.css", "product.css", "shell.css"]) {
        for (const key of Object.keys(varsIn(css[file], selector))) {
          if (!colorVars.test(key)) continue;
          owners.set(key, [...(owners.get(key) ?? []), file]);
        }
      }
      const dupes = [...owners.entries()]
        .filter(([, files]) => files.length > 1)
        .map(([key, files]) => `${key} 出现在 ${files.join(" / ")}`);
      expect(dupes, `${name}主题有重复定义的颜色变量`).toEqual([]);
    }
  });

  it("用到的 CSS 变量都有定义", () => {
    // `var(--line, #ddd)` 这种写法不会报错，只会悄悄用浅色兜底。
    // 在暗色主题下，兜底值就是 bug 本身。
    const defined = new Set<string>();
    const used = new Map<string, number>();
    for (const file of FILES) {
      // 先剥注释再统计：说明文字里出现的 var(--xxx) 不该被当成真实引用。
      const source = stripComments(css[file]);
      for (const m of source.matchAll(/(--[a-z0-9-]+)\s*:/g)) defined.add(m[1]);
      for (const m of source.matchAll(/var\(\s*(--[a-z0-9-]+)/g)) {
        used.set(m[1], (used.get(m[1]) ?? 0) + 1);
      }
    }
    const missing = [...used.entries()].filter(([key]) => !defined.has(key));
    expect(missing, "存在只被引用、从未定义的变量").toEqual([]);
  });

  it("改动对比的增删配色在三套主题下都读得清", () => {
    // 行底色压在自己那套文字色上必须达到正文级对比度，否则「高亮」等于把字糊掉。
    for (const { name, selector } of THEMES) {
      const vars = themeVars(selector);
      const pairs: Array<[string, string, string]> = [
        ["--diff-add-text", "--diff-add-bg", "新增"],
        ["--diff-del-text", "--diff-del-bg", "删除"],
      ];
      for (const [text, bg, label] of pairs) {
        expect(vars[text], `${name}主题缺少 ${text}`).toBeTruthy();
        expect(vars[bg], `${name}主题缺少 ${bg}`).toBeTruthy();
        expect(contrast(vars[text], vars[bg]), `${name}主题 ${label}行`).toBeGreaterThanOrEqual(4.5);
      }
      // 增和删必须是两种颜色，不能都是同一档灰。
      expect(vars["--diff-add-bg"], `${name}主题新增/删除底色相同`).not.toBe(vars["--diff-del-bg"]);
      expect(vars["--diff-add-text"], `${name}主题新增/删除字色相同`).not.toBe(vars["--diff-del-text"]);
    }
  });

  it("辅助文字在三套主题下都达到 4.5:1", () => {
    // 时间戳、单位、提示这类小字压在最亮的容器上也要读得清。
    for (const { name, selector } of THEMES) {
      const vars = themeVars(selector);
      const surfaces = ["--bg", "--bg2", "--bg3", "--bg-surface", "--bg-elevated"]
        .map((key) => vars[key])
        .filter((v): v is string => typeof v === "string" && v.startsWith("#"));
      const brightest = surfaces.reduce((a, b) => (luminance(a) >= luminance(b) ? a : b));
      expect(contrast(vars["--muted"], brightest), `${name}主题 muted 压在 ${brightest} 上`).toBeGreaterThanOrEqual(
        4.5,
      );
    }
  });

  it("正文与次级文字层级够清楚", () => {
    for (const { name, selector } of THEMES) {
      const vars = themeVars(selector);
      const surfaces = ["--bg", "--bg2", "--bg3", "--bg-surface", "--bg-elevated"]
        .map((key) => vars[key])
        .filter((v): v is string => typeof v === "string" && v.startsWith("#"));
      const brightest = surfaces.reduce((a, b) => (luminance(a) >= luminance(b) ? a : b));
      expect(contrast(vars["--text1"], brightest), `${name} text1`).toBeGreaterThanOrEqual(7);
      expect(contrast(vars["--text2"], brightest), `${name} text2`).toBeGreaterThanOrEqual(4.5);
    }
  });

  it("分割线很轻，但确实存在", () => {
    // design/01 要求分割线「极浅，只在必须强分隔时出现」，参考值 #E5E7EB
    // 在 #FFFFFF 上只有 1.24:1。所以这里不能按正文的 4.5 去卡，
    // 只要求「不是完全没有」且「不会抢正文」。
    for (const { name, selector } of THEMES) {
      const vars = themeVars(selector);
      const ratio = contrast(vars["--border"], vars["--bg"]);
      expect(ratio, `${name} border 几乎和背景同色，等于没有`).toBeGreaterThanOrEqual(1.15);
      expect(ratio, `${name} border 太重，会像表格`).toBeLessThan(3);
    }
  });

  it("圆角一律走 token，不再出现裸 px", () => {
    // 以前这里断言「只剩 2px 一个裸值」，因为那时组件还在自己写 `border-radius`。
    // 圆角收敛成 `--radius-*` 之后，组件里应该**一个裸 px 都没有**：
    // 有，就说明有人又绕开 token 直接写了个数字。
    const radii = new Set<string>();
    for (const file of FILES) {
      for (const m of css[file].matchAll(/border-radius:\s*([^;{}]+);/g)) {
        for (const token of m[1].match(/\b\d+px\b/g) ?? []) radii.add(`${file}: ${token}`);
      }
    }
    expect([...radii].sort()).toEqual([]);
  });

  it("间距走 8 点网格，不留 5 / 7 / 9 / 10 / 11 这类随手值", () => {
    const stray = new Set<string>();
    for (const file of FILES) {
      for (const m of css[file].matchAll(/\b(?:gap|row-gap|column-gap)\s*:\s*([^;{}]+);/g)) {
        for (const token of m[1].match(/\b\d+px\b/g) ?? []) {
          const px = Number.parseInt(token, 10);
          // 2px / 6px 是图标与文字之间的微间距，8px 会把两者分开。
          if (px === 2 || px === 6) continue;
          if (px % 4 !== 0) stray.add(token);
        }
      }
    }
    expect([...stray]).toEqual([]);
  });

  it("全局 button 有重置，避免露出浏览器原生按钮", () => {
    // 原生按钮是「近白底 + 黑字」，在墨灰主题里就是一块刺眼的白块。
    const source = stripComments(css["product.css"]);
    const block = /(?:^|\n)button\s*\{([^}]*)\}/.exec(source);
    expect(block, "product.css 里应有全局 button 规则").not.toBeNull();
    const body = block![1];
    expect(body).toMatch(/color:\s*inherit/);
    expect(body).toMatch(/background:\s*transparent/);
    expect(body).toMatch(/appearance:\s*none/);
  });

  it("面板切换按钮显式给了文字色", () => {
    // 只设 border 和 background 不设 color，在暗色主题下文字会继承成黑色。
    const source = stripComments(css["shell.css"]);
    const block = /#panel-switch button,\s*#people-toolbar button,/.exec(source);
    expect(block, "应能定位到面板切换按钮的规则").not.toBeNull();
    const region = source.slice(source.indexOf("#panel-switch button,"));
    expect(region.slice(0, 600)).toMatch(/color:\s*var\(--text\d\)/);
  });

  it("token 文件只放变量，不放组件样式", () => {
    // tokens.css 曾经混进一整段 #sidebar / .session-item 的完整样式，
    // 和 shell.css、product.css 抢同一个选择器，导致改哪边都不确定。
    const source = stripComments(css["tokens.css"]);
    const selectors = [...source.matchAll(/([^{}]+)\{/g)]
      .map((m) => m[1].trim().replace(/\s+/g, " "))
      .filter((sel) => sel && !sel.startsWith("@"));
    const allowed = /^(\*,\s*\*::before,\s*\*::after|:root|html\[data-theme="[a-z]+"\])$/;
    const leaked = selectors.filter((sel) => !allowed.test(sel));
    expect(leaked, "tokens.css 里混入了组件样式").toEqual([]);
  });

  it("整页骨架：body 必须是横向 flex 容器", () => {
    // 左中右三栏靠 body 的 flex 横排 + 各自滚动。
    // 这三条原先只写在 tokens.css 里（那份文件本该只放变量），
    // 清理那段时必须整段迁走。漏掉就会让三栏退化成上下堆叠，
    // 页面高度被内容撑到几千像素——这个错误真实发生过一次。
    const source = stripComments(css["product.css"]);
    const blocks = [...source.matchAll(/(?:^|\n)body\s*\{([^}]*)\}/g)].map((m) => m[1]);
    expect(blocks.length, "product.css 里应有 body 规则").toBeGreaterThan(0);
    const merged = blocks.join("\n");
    expect(merged, "body 缺 display: flex，三栏会垂直堆叠").toMatch(/display:\s*flex/);
    expect(merged, "body 缺 height: 100vh，各栏撑不满视口").toMatch(/height:\s*100vh/);
    expect(merged, "body 缺 overflow: hidden，整页会出现外层滚动条").toMatch(/overflow:\s*hidden/);

    // 三栏自身要能横向排开、固定宽度，不参与拉伸。
    // 宽度与 `flex: 0 0 ...` 只在 shell.css 的 `#sidebar` 里写一次；
    // product.css 只负责外观（背景、边框），不重复声明尺寸，避免两处
    // clamp 互相覆盖。这里两处都查，防止有人把规则整段删掉。
    const shellSource = stripComments(css["shell.css"]);
    const sidebar = /#sidebar\s*\{([^}]*)\}/.exec(shellSource) ?? /#sidebar\s*\{([^}]*)\}/.exec(source);
    expect(sidebar, "#sidebar 应有独立规则").not.toBeNull();
    expect(sidebar![1], "#sidebar 的 flex 应固定宽度、不参与伸缩").toMatch(/flex:\s*0 0/);
  });
});
