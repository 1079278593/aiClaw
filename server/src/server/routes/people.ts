import type { ProviderName } from "../../config/index.js";
import { getProviderCredential } from "../../config/index.js";
import { createProvider } from "../../llm/index.js";
import { normalizeImageBuffer } from "../../media/image.js";
import {
  PeopleError,
  appendEntry,
  createPerson,
  deleteEntry,
  deletePerson,
  getPersonRecord,
  listPeople,
  pageEntries,
  patchEntry,
  personForClient,
  readEntries,
  readLastEntryPreview,
  updatePersonMeta,
} from "../../people/store.js";
import {
  addPersonPhoto,
  replacePersonPhoto,
  clearPersonAvatar,
  deletePersonPhoto,
  patchPersonPhoto,
  setPersonAvatar,
} from "../../people/media.js";
import { isAutoOrganizeRunning } from "../../people/auto-organize.js";
import {
  deleteLinkBetween,
  listLinks,
  otherEnd,
  PersonLinkError,
  upsertLink,
} from "../../people/links.js";
import { createSession, listPersonSessions } from "../../session/index.js";
import { parseRecognition, RECOGNIZE_PROMPT } from "../../people/recognize.js";
import { readMultipart } from "../form.js";
import type { RouteHandler } from "../http-types.js";
import { readJsonBody, sendJson } from "../http-types.js";

const MAX_IMAGES = 20;

export const handlePeopleRoutes: RouteHandler = async ({ req, res, url, config }) => {
  const entryMatch = /^\/api\/people\/([A-Za-z0-9]+)\/entries\/([A-Za-z0-9]+)$/.exec(url.pathname);
  const entriesMatch = /^\/api\/people\/([A-Za-z0-9]+)\/entries$/.exec(url.pathname);
  // 边的独立路由。`personMatch` 只认不带后缀的路径，必须单独匹配。
  const linksMatch = /^\/api\/people\/([A-Za-z0-9]+)\/links$/.exec(url.pathname);
  const recognizeMatch = /^\/api\/people\/([A-Za-z0-9]+)\/recognize$/.exec(url.pathname);
  const sessionsMatch = /^\/api\/people\/([A-Za-z0-9]+)\/sessions$/.exec(url.pathname);
  const avatarMatch = /^\/api\/people\/([A-Za-z0-9]+)\/avatar$/.exec(url.pathname);
  const photoMatch = /^\/api\/people\/([A-Za-z0-9]+)\/photos\/([A-Za-z0-9]+)$/.exec(url.pathname);
  const photosMatch = /^\/api\/people\/([A-Za-z0-9]+)\/photos$/.exec(url.pathname);
  const personMatch = /^\/api\/people\/([A-Za-z0-9]+)$/.exec(url.pathname);

  try {
    if (url.pathname === "/api/people" && req.method === "GET") {
      const sort = url.searchParams.get("sort") === "name" ? "name" : "recent";
      const people = await listPeople();
      // 预览取末尾一条：以前这里是 `readEntries` 整份读+逐行 parse，
      // 120 人 × 200 条时这一项就比读档案本身更贵。
      const listed = await Promise.all(people.map(async (person) => ({
        ...personForClient(person),
        preview: await readLastEntryPreview(person.id),
      })));
      listed.sort((a, b) => sort === "name"
        ? a.name.localeCompare(b.name, "zh-CN")
        : b.updatedAt.localeCompare(a.updatedAt));
      sendJson(res, { people: listed });
      return true;
    }

    if (url.pathname === "/api/people" && req.method === "POST") {
      const body = await readJsonBody<{ name?: string }>(req);
      sendJson(res, await createPerson(body.name ?? ""));
      return true;
    }

    if (personMatch && req.method === "GET") {
      const record = await getPersonRecord(personMatch[1]);
      // `organizing` 让界面知道后台整理还在跑：此刻简报和当前判断都还是旧的，
      // 只显示「整理于 xx:xx」会让人以为没生效。
      sendJson(res, {
        ...record,
        person: personForClient(record.person),
        organizing: isAutoOrganizeRunning(personMatch[1]),
        links: await linksForClient(personMatch[1]),
      });
      return true;
    }

    if (personMatch && req.method === "PATCH") {
      const body = await readJsonBody<{
        name?: string;
        nicknames?: string[];
        shortNames?: string[];
        relation?: string;
        location?: string;
        role?: string;
        birthday?: string;
        contact?: string;
        howMet?: string;
        facts?: Array<{ key?: string; value?: string }>;
      }>(req);
      const person = await updatePersonMeta(personMatch[1], {
        ...body,
        facts: body.facts?.map((item) => ({ key: `${item.key ?? ""}`, value: `${item.value ?? ""}` })),
      });
      sendJson(res, { person: personForClient(person) });
      return true;
    }

    if (avatarMatch && req.method === "POST") {
      const form = await readMultipart(req);
      const file = form.files.find((item) => item.field === "file") ?? form.files[0];
      if (!file?.data.length) throw new PeopleError("缺少图片", 400);
      const person = await setPersonAvatar(avatarMatch[1], file.data);
      sendJson(res, { person: personForClient(person) });
      return true;
    }

    if (avatarMatch && req.method === "DELETE") {
      const person = await clearPersonAvatar(avatarMatch[1]);
      sendJson(res, { person: personForClient(person) });
      return true;
    }

    if (photosMatch && req.method === "POST") {
      const form = await readMultipart(req);
      const file = form.files.find((item) => item.field === "file") ?? form.files[0];
      if (!file?.data.length) throw new PeopleError("缺少图片", 400);
      const note = form.fields.get("note");
      const result = await addPersonPhoto(photosMatch[1], file.data, note);
      sendJson(res, { person: personForClient(result.person), photo: result.photo });
      return true;
    }

    if (photoMatch && req.method === "POST") {
      const form = await readMultipart(req);
      const file = form.files.find((item) => item.field === "file") ?? form.files[0];
      if (!file?.data.length) throw new PeopleError("缺少图片", 400);
      const person = await replacePersonPhoto(photoMatch[1], photoMatch[2], file.data);
      sendJson(res, { person: personForClient(person) });
      return true;
    }

    if (photoMatch && req.method === "PATCH") {
      const body = await readJsonBody<{ note?: string }>(req);
      const person = await patchPersonPhoto(photoMatch[1], photoMatch[2], body);
      sendJson(res, { person: personForClient(person) });
      return true;
    }

    if (photoMatch && req.method === "DELETE") {
      const person = await deletePersonPhoto(photoMatch[1], photoMatch[2]);
      sendJson(res, { person: personForClient(person) });
      return true;
    }

    if (personMatch && req.method === "DELETE") {
      await deletePerson(personMatch[1]);
      sendJson(res, { ok: true });
      return true;
    }

    if (linksMatch && req.method === "PUT") {
      const body = await readJsonBody<{ personId?: string; relationType?: string; note?: string }>(req);
      const other = `${body.personId ?? ""}`.trim();
      if (!other) throw new PeopleError("没有指定对方", 400);
      if (other === linksMatch[1]) throw new PeopleError("不能和自己建立关系", 400);
      // 两端都必须是已有人物：否则关系卡上会出现一个打不开的空白名字。
      await getPersonRecord(linksMatch[1]);
      await getPersonRecord(other);
      const link = await upsertLink({
        personIdA: linksMatch[1],
        personIdB: other,
        relationType: `${body.relationType ?? ""}`,
        note: body.note,
      });
      sendJson(res, { link, links: await linksForClient(linksMatch[1]) });
      return true;
    }

    if (linksMatch && req.method === "DELETE") {
      const body = await readJsonBody<{ personId?: string }>(req);
      const other = `${body.personId ?? url.searchParams.get("personId") ?? ""}`.trim();
      if (!other) throw new PeopleError("没有指定对方", 400);
      const removed = await deleteLinkBetween(linksMatch[1], other);
      if (!removed) throw new PeopleError("没有这条关系", 404);
      sendJson(res, { ok: true, links: await linksForClient(linksMatch[1]) });
      return true;
    }

    if (entriesMatch && req.method === "GET") {
      const limit = Number(url.searchParams.get("limit") ?? "50");
      const page = pageEntries(await readEntries(entriesMatch[1]), url.searchParams.get("before") ?? undefined, Number.isFinite(limit) && limit > 0 ? limit : 50);
      sendJson(res, page);
      return true;
    }

    if (entriesMatch && req.method === "POST") {
      const body = await readJsonBody<{ kind?: "line" | "note"; speaker?: "me" | "them"; text?: string }>(req);
      sendJson(res, await appendEntry(entriesMatch[1], { kind: body.kind ?? "line", speaker: body.speaker, text: body.text ?? "" }));
      return true;
    }

    if (entryMatch && req.method === "PATCH") {
      const body = await readJsonBody<{ text?: string; speaker?: "me" | "them" }>(req);
      sendJson(res, { entry: await patchEntry(entryMatch[1], entryMatch[2], body) });
      return true;
    }

    if (entryMatch && req.method === "DELETE") {
      await deleteEntry(entryMatch[1], entryMatch[2]);
      sendJson(res, { ok: true });
      return true;
    }

    if (recognizeMatch && req.method === "POST") {
      sendJson(res, await recognizeImages(recognizeMatch[1], req, config));
      return true;
    }

    if (sessionsMatch && (req.method === "GET" || req.method === "POST")) {
      const personId = sessionsMatch[1];
      await getPersonRecord(personId);
      if (req.method === "GET") {
        const sessions = await listPersonSessions(personId);
        sendJson(res, {
          sessions: sessions.map((session) => ({
            id: session.id,
            title: session.title,
            updatedAt: session.updatedAt,
            createdAt: session.createdAt,
            personId: session.personId,
          })),
        });
        return true;
      }
      const session = await createSession(undefined, undefined, personId);
      sendJson(res, {
        session: {
          id: session.id,
          title: session.title,
          updatedAt: session.updatedAt,
          createdAt: session.createdAt,
          personId: session.personId,
        },
      }, 201);
      return true;
    }
  } catch (error) {
    if (error instanceof PeopleError) {
      sendJson(res, { error: error.message }, error.statusCode);
      return true;
    }
    // 边表有自己的错误类型（避免和 store 形成模块环），同样按状态码回。
    if (error instanceof PersonLinkError) {
      sendJson(res, { error: error.message }, error.statusCode);
      return true;
    }
    if (error instanceof SyntaxError) {
      sendJson(res, { error: "请求不是 JSON" }, 400);
      return true;
    }
    sendJson(res, { error: (error as Error).message || "请求失败" }, 400);
    return true;
  }

  if (url.pathname === "/api/people" || url.pathname.startsWith("/api/people/")) return false;
  return false;
};

async function recognizeImages(
  personId: string,
  req: import("node:http").IncomingMessage,
  config: import("../../config/index.js").Config,
) {
  await getPersonRecord(personId);
  const form = await readMultipart(req);
  const provider = form.fields.get("provider") as ProviderName | undefined;
  const model = form.fields.get("model") ?? "";
  if (!provider || !model) throw new PeopleError("缺少模型", 400);
  const modal = config.providers[provider]?.models.find((item) => item.id === model)?.modal ?? "l";
  if (modal !== "vl") throw new PeopleError("请切换到视觉模型后再识别", 400);
  const images = form.files.filter((file) => file.field === "images");
  if (images.length === 0) throw new PeopleError("没有图片", 400);
  if (images.length > MAX_IMAGES) throw new PeopleError("一次最多 20 张", 400);

  const credential = getProviderCredential(config, provider);
  const llm = createProvider(provider);
  const results: Array<{ ok: true; entries: Awaited<ReturnType<typeof appendEntry>>["entry"][] } | { ok: false; error: string }> = [];
  for (const image of images) {
    try {
      const normalized = await normalizeImageBuffer(image.data);
      const dataUrl = `data:${normalized.mimeType};base64,${normalized.buffer.toString("base64")}`;
      const response = await llm.complete(credential.apiKey, [{
        id: "recognize",
        role: "user",
        content: [
          { type: "text", text: RECOGNIZE_PROMPT },
          { type: "image_url", image_url: { url: dataUrl } },
        ],
        timestamp: new Date().toISOString(),
      }], {
        model,
        baseUrl: credential.baseUrl,
        maxTokens: 2000,
        responseFormat: { type: "json_object" },
      });
      const parsed = parseRecognition(response.content ?? "");
      if ("error" in parsed) {
        results.push({ ok: false, error: parsed.error === "group" ? "这是群聊，不能放进个人对话" : "识别失败" });
        continue;
      }
      const entries = [];
      for (const line of parsed.lines) {
        const saved = await appendEntry(personId, { kind: "line", speaker: line.speaker, text: line.text });
        entries.push(saved.entry);
      }
      results.push({ ok: true, entries });
    } catch {
      results.push({ ok: false, error: "识别失败" });
    }
  }
  return { person: (await getPersonRecord(personId)).person, results };
}

/**
 * 人物页/详情接口用的边视图：补上另一端的名字。
 *
 * 只读全表一次。名字读不到（另一端刚好被删）就留空串，不因此让整个页面失败。
 */
async function linksForClient(personId: string) {
  const links = (await listLinks()).filter(
    (link) => link.personIdA === personId || link.personIdB === personId,
  );
  const names = new Map<string, string>();
  for (const link of links) {
    const other = otherEnd(link, personId);
    if (names.has(other)) continue;
    try {
      names.set(other, (await getPersonRecord(other)).person.name);
    } catch {
      names.set(other, "");
    }
  }
  return links.map((link) => {
    const peer = otherEnd(link, personId);
    return {
      id: link.id,
      personId: peer,
      name: names.get(peer) ?? "",
      relationType: link.relationType,
      note: link.note ?? "",
      updatedAt: link.updatedAt,
    };
  });
}
