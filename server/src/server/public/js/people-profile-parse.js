/** 与 App `parsePersonProfile` 对齐：拆 `profile.md` 为基本信息键值与其余栏目。 */
export function parsePersonProfile(markdown) {
  const body = String(markdown ?? "").replace(/^\uFEFF?---\r?\n[\s\S]*?\r?\n---\r?\n?/, "");
  const basics = {};
  const sections = [];
  const chunks = body.split(/(?=^## )/m);
  for (const chunk of chunks) {
    const match = /^##\s+(.+)\s*$/m.exec(chunk);
    if (!match) continue;
    const title = match[1].trim();
    const rest = chunk.slice(match.index + match[0].length).trim();
    if (title === "基本信息") {
      for (const line of rest.split("\n")) {
        const item = /^-\s*([^：:]+)[：:]\s*(.*)$/.exec(line.trim());
        if (!item) continue;
        const value = item[2].trim();
        if (!value) continue;
        basics[item[1].trim()] = value;
      }
      continue;
    }
    sections.push({ title, body: rest });
  }
  return { basics, sections };
}

export function profileSectionEmpty(body) {
  const text = String(body ?? "").trim();
  return !text || text === "无";
}

export function personImageUrl(path) {
  const trimmed = String(path ?? "").trim();
  if (!trimmed) return "";
  return `/api/image?path=${encodeURIComponent(trimmed)}`;
}

export function personInitial(name) {
  const trimmed = String(name ?? "").trim();
  if (!trimmed) return "?";
  return [...trimmed][0] || "?";
}