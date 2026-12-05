import { jsonRequest, requestJson } from "../api.js";
import { escHtml } from "../format.js";
import { openImagePreview } from "../render/image-preview.js";
import {
  parsePersonProfile,
  personImageUrl,
  personInitial,
  profileSectionEmpty,
} from "../people-profile-parse.js";

export function createPeopleFeature({ state, actions }) {
  let sort = "recent";
  let people = [];
  let personId = "";
  let detail = null;
  let entries = [];
  let pane = "raw";
  /** 档案子模式：阅读 | 编辑资料 | 编辑全文 markdown。 */
  let profileMode = "read";
  /** 相册里点「替换」时选中的照片 id，等文件选完再用。 */
  let albumReplaceTarget = "";
  let mine = false;
  let note = false;
  let analysisSessions = [];
  let analysisId = "";
  /** 自动整理开关的实际取值（`app_state` 优先，否则跟配置默认值，服务端已合并）。 */
  let autoOrganize = true;

  function threadPath() {
    return personId ? `people/${personId}` : "";
  }

  function syncThread() {
    if (state.panel !== "people" || !personId) {
      state.personThread = null;
      const banner = document.getElementById("person-banner");
      if (banner) banner.hidden = true;
      const button = document.getElementById("organize-btn");
      if (button) button.hidden = true;
      return;
    }
    const organizedAt = detail?.person?.organizedAt || "";
    const canOrganize = entries.some((entry) => !organizedAt || entry.at > organizedAt);
    const samePerson = state.personThread?.id === personId;
    const selectedText = samePerson ? state.personThread.selectedText || "" : "";
    const previewPath = pane === "raw"
      ? `${threadPath()}/entries.jsonl`
      : pane === "digest"
        ? `${threadPath()}/digest.md`
        : selectedText ? state.personThread.previewPath || "" : "";
    state.personThread = {
      id: personId,
      name: detail?.person?.name || "",
      canOrganize,
      previewPath,
      selectedText,
      captureJob: state.personThread?.captureJob,
      // 候选条上选过的人（plan_people_links §7）。换人时清掉：那是针对
      // 上一个人的对话选的，带到新的人身上就是错的。
      focusPersonId: samePerson ? state.personThread.focusPersonId : undefined,
    };
    const banner = document.getElementById("person-banner");
    if (banner) {
      banner.hidden = false;
      banner.textContent = `带上${state.personThread.name}的档案`;
    }
    const button = document.getElementById("organize-btn");
    if (button) {
      button.hidden = false;
      button.disabled = !canOrganize || state.isStreaming;
    }
  }

  async function loadPeople() {
    const { data } = await requestJson(`/api/people?sort=${sort}`);
    people = data.people || [];
    renderList();
  }

  function renderList() {
    const toolbar = document.getElementById("people-toolbar");
    const list = document.getElementById("people-list");
    if (!toolbar || !list) return;
    toolbar.innerHTML = `
      <button type="button" data-sort="recent" class="${sort === "recent" ? "active" : ""}">最近</button>
      <button type="button" data-sort="name" class="${sort === "name" ? "active" : ""}">按称呼</button>
      <button type="button" id="people-create">新建</button>`;
    toolbar.querySelectorAll("[data-sort]").forEach((button) => {
      button.addEventListener("click", () => {
        sort = button.dataset.sort;
        void loadPeople();
      });
    });
    toolbar.querySelector("#people-create")?.addEventListener("click", () => void createPerson());
    list.innerHTML = people.map((person) => {
      const avatar = person.avatarPath ? personImageUrl(person.avatarPath) : "";
      const initial = escHtml(personInitial(person.name));
      const face = avatar
        ? `<img class="people-row-avatar" src="${escHtml(avatar)}" alt="" loading="lazy">`
        : `<span class="people-row-avatar people-row-avatar-fallback" aria-hidden="true">${initial}</span>`;
      return `<button type="button" class="people-row ${person.id === personId ? "active" : ""}" data-id="${escHtml(person.id)}">
        ${face}
        <span class="people-row-text">
          <strong>${escHtml(person.name || "")}</strong>
          <span>${escHtml(person.preview || "空")}</span>
        </span>
      </button>`;
    }).join("") || `<p class="empty-state-copy">还没有人</p>`;
    list.querySelectorAll(".people-row").forEach((button) => {
      button.addEventListener("click", () => void openPerson(button.dataset.id));
    });
  }

  async function createPerson() {
    const name = window.prompt("称呼");
    if (!name || !name.trim()) return;
    const { response, data } = await requestJson("/api/people", jsonRequest("POST", { name: name.trim() }));
    if (!response.ok) {
      actions.showError?.(data.error || "建立失败");
      return;
    }
    await loadPeople();
    if (data.person?.id) await openPerson(data.person.id);
  }

  function analysisBar() {
    if (!personId) return "";
    const options = analysisSessions.map((session) =>
      `<option value="${escHtml(session.id)}"${session.id === analysisId ? " selected" : ""}>${escHtml(session.title || "新对话")}</option>`).join("");
    const last = detail?.person?.lastOrganize;
    const statusClass = last?.status === "failed" ? " people-organize-status-failed" : "";
    return `<div class="people-sessions">
      <select id="people-session"${options ? "" : " disabled"}>${options}</select>
      <button type="button" id="people-session-new">新建对话</button>
      <button type="button" id="people-session-delete">删除这条对话</button>
      <span class="people-auto-organize">
        <label title="发消息后自动更新摘要和当前判断；不会改档案">
          <input type="checkbox" id="people-auto-organize"${autoOrganize ? " checked" : ""}>
          自动整理
        </label>
        <span id="people-auto-organize-state" class="people-auto-organize-state">${autoOrganize ? "开" : "关"}</span>
        <span id="people-organize-status" class="people-organize-status${statusClass}">${escHtml(organizeStatusText())}</span>
      </span>
    </div>`;
  }

  function bindAnalysisBar(stage) {
    stage.querySelector("#people-session")?.addEventListener("change", (event) => {
      const next = analysisSessions.find((session) => session.id === event.target.value);
      if (!next) return;
      analysisId = next.id;
      actions.openDetachedSession?.(next);
    });
    stage.querySelector("#people-session-new")?.addEventListener("click", () => void createAnalysis());
    stage.querySelector("#people-session-delete")?.addEventListener("click", () => void deleteAnalysis());
    const auto = stage.querySelector("#people-auto-organize");
    auto?.addEventListener("change", () => void setAutoOrganize(auto.checked));
  }

  /** 读一次开关的实际取值（配置默认值已被服务端合并成 autoOrganizeEffective）。 */
  async function loadAutoOrganize() {
    try {
      const { data } = await requestJson("/api/app-state");
      autoOrganize = data?.autoOrganizeEffective ?? data?.autoOrganize ?? true;
    } catch {
      autoOrganize = true;
    }
  }

  /**
   * 上次整理的结局。自动整理在 `chatEnd` 之后才跑，界面不能只看简报有没有变，
   * 得有一行字说明「跑完了 / 跳过了 / 失败了」。
   */
  function organizeStatusText() {
    if (detail?.organizing) return "整理中…";
    const last = detail?.person?.lastOrganize;
    if (!last) return "还没整理过";
    const time = new Date(last.at);
    const clock = Number.isNaN(time.getTime())
      ? ""
      : ` ${String(time.getHours()).padStart(2, "0")}:${String(time.getMinutes()).padStart(2, "0")}`;
    if (last.status === "ok") return `整理于${clock}`;
    if (last.status === "failed") return `上次整理失败${clock}：${last.message || "原因不详"}`;
    return `上次跳过${clock}${last.message ? `：${last.message}` : ""}`;
  }

  async function setAutoOrganize(enabled) {
    const { response, data } = await requestJson(
      "/api/app-state/auto-organize",
      jsonRequest("PUT", { enabled }),
    );
    if (!response.ok) {
      actions.showError?.(data.error || "自动整理开关没有保存");
      await loadAutoOrganize();
      renderStage();
      return;
    }
    autoOrganize = data?.autoOrganizeEffective ?? enabled;
    renderStage();
  }

  async function ensureAnalysis() {
    if (!personId) return;
    const listed = await requestJson(`/api/people/${personId}/sessions`);
    analysisSessions = listed.data.sessions || [];
    if (!analysisSessions.some((session) => session.id === analysisId)) {
      if (!analysisSessions.length) {
        const created = await requestJson(`/api/people/${personId}/sessions`, jsonRequest("POST", {}));
        if (!created.response.ok || !created.data.session) {
          actions.showError?.(created.data.error || "对话建立失败");
          return;
        }
        analysisSessions = [created.data.session];
      }
      analysisId = analysisSessions[0].id;
    }
    const current = analysisSessions.find((session) => session.id === analysisId);
    if (current && state.currentSessionId !== current.id) actions.openDetachedSession?.(current);
  }

  async function createAnalysis() {
    if (!personId) return;
    const { response, data } = await requestJson(`/api/people/${personId}/sessions`, jsonRequest("POST", {}));
    if (!response.ok || !data.session) {
      actions.showError?.(data.error || "新建对话失败");
      return;
    }
    analysisId = data.session.id;
    analysisSessions = [data.session, ...analysisSessions.filter((session) => session.id !== data.session.id)];
    actions.openDetachedSession?.(data.session);
    renderStage();
  }

  async function deleteAnalysis() {
    if (!personId || !analysisId) return;
    const { response, data } = await requestJson(`/api/sessions/${analysisId}`, { method: "DELETE" });
    if (!response.ok) {
      actions.showError?.(data.error || "删除失败");
      return;
    }
    analysisId = "";
    await ensureAnalysis();
    renderStage();
  }

  /**
   * 后台整理还在跑时，界面手里是旧数据；隔一会儿再拉一次，拉到了就停。
   *
   * 只更新状态那一行，不整页重绘：原文面板里有正在写的输入框，
   * 每 1.5 秒重建一次会把用户打的字清掉。摘要面板没有输入，可以重绘。
   */
  let organizePollTimer = 0;

  function paintOrganizeStatus() {
    const span = document.getElementById("people-organize-status");
    if (!span) return;
    const last = detail?.person?.lastOrganize;
    span.textContent = organizeStatusText();
    span.classList.toggle("people-organize-status-failed", last?.status === "failed");
  }

  function pollOrganize(personIdAtStart) {
    clearTimeout(organizePollTimer);
    organizePollTimer = window.setTimeout(async () => {
      if (personId !== personIdAtStart || state.panel !== "people") return;
      try {
        const { data } = await requestJson(`/api/people/${personIdAtStart}`);
        if (personId !== personIdAtStart || state.panel !== "people") return;
        detail = data;
        if (pane === "digest") {
          renderStage();
          syncThread();
        } else {
          paintOrganizeStatus();
        }
        if (data.organizing) pollOrganize(personIdAtStart);
      } catch {
        // 人可能已经切走或被删了：下一轮打开会重新拉。
      }
    }, 1500);
  }

  async function reloadDetail() {
    if (!personId) return;
    const { data } = await requestJson(`/api/people/${personId}`);
    detail = data;
    const page = await requestJson(`/api/people/${personId}/entries`);
    entries = page.data.entries || [];
    await loadAutoOrganize();
    renderStage();
    syncThread();
    // `chatEnd` 一到就拉，此刻后台整理才刚开始，简报与当前判断都是旧的。
    // 显示「整理中」，并过一会儿再拉，直到服务端说跑完了。
    if (data.organizing) pollOrganize(personId);
  }

  /** 只刷新原文列表，不动输入框与正在写的自述。 */
  async function reloadEntries() {
    if (!personId) return;
    const page = await requestJson(`/api/people/${personId}/entries`);
    entries = page.data.entries || [];
    const list = document.getElementById("people-entries");
    if (list) {
      list.innerHTML = renderEntries();
      const stage = document.getElementById("people-stage");
      if (stage) bindEntryActions(stage);
    }
    syncThread();
  }

  async function openPerson(id) {
    if (id !== personId) analysisId = "";
    personId = id;
    pane = "raw";
    const { data } = await requestJson(`/api/people/${id}`);
    detail = data;
    const page = await requestJson(`/api/people/${id}/entries`);
    entries = page.data.entries || [];
    await loadAutoOrganize();
    await ensureAnalysis();
    renderList();
    renderStage();
    syncThread();
    // 切走又切回来时整理可能还在跑：和发完消息一样，先显示「整理中」再重拉。
    if (data.organizing) pollOrganize(id);
  }

  function profileChips(person) {
    return [person?.relation, person?.location, person?.role].map((item) => String(item ?? "").trim()).filter(Boolean);
  }

  // ---- 直接关系 ----
  // 读写都走 `/api/people/:id/links`：一行是两个人共用的一条边，不进任何一边的档案。
  const LINK_TYPES = ["家人", "伴侣", "朋友", "同事", "同学", "邻居", "合作"];
  const LINK_ROWS_SHOWN = 8;

  function linkRowsDetail() {
    return Array.isArray(detail?.links) ? detail.links : [];
  }

  /** 可选的对方：已建档、不是自己、且没有被别的行占掉。 */
  function linkSelectOptions(selected, taken) {
    const blocked = new Set(taken);
    blocked.delete(selected);
    const options = [`<option value="">选一个人</option>`];
    for (const person of people) {
      if (person.id === personId) continue;
      if (blocked.has(person.id) && person.id !== selected) continue;
      options.push(
        `<option value="${escHtml(person.id)}"${person.id === selected ? " selected" : ""}>${escHtml(person.name || person.id)}</option>`,
      );
    }
    return options.join("");
  }

  function linkEditRowHtml(link, taken) {
    const personIdValue = link?.personId || "";
    const type = link?.type || "朋友";
    const note = link?.note || "";
    return `<div class="people-link-edit" data-link-row>
      <div class="people-link-edit-head">
        <select data-link-person>${linkSelectOptions(personIdValue, taken)}</select>
        <button type="button" data-link-remove title="删除这条关系">×</button>
      </div>
      <div class="people-link-types">
        ${LINK_TYPES.map((item) => `<button type="button" data-link-type="${escHtml(item)}" class="${item === type ? "active" : ""}">${escHtml(item)}</button>`).join("")}
      </div>
      <input type="text" data-link-note placeholder="一句说明，例如最近一起做项目" value="${escHtml(note)}" maxlength="80">
    </div>`;
  }

  function linksReadCardHtml() {
    const rows = linkRowsDetail();
    if (!rows.length) return "";
    const shown = rows.slice(0, LINK_ROWS_SHOWN);
    const more = rows.length > shown.length
      ? `<p class="people-link-more">还有 ${rows.length - shown.length} 条，只显示直接关系</p>`
      : "";
    return `<section class="people-profile-card people-links-card">
      <h3>直接关系</h3>
      ${shown
        .map((link) => {
          const name = link.name || link.personId || "";
          const note = String(link.note || "").trim();
          // 和「基本信息」的键值行同一个形状：左列类型，右列人与一句说明。
          return `<div class="people-fact-row"><span>${escHtml(link.relationType || "")}</span><p>${escHtml(name)}${note ? `<em class="people-link-note">${escHtml(note)}</em>` : ""}</p></div>`;
        })
        .join("")}
      ${more}
    </section>`;
  }

  function linksEditSectionHtml() {
    const rows = linkRowsDetail();
    const taken = rows.map((link) => link.personId);
    return `<div class="people-link-section">
      <div class="people-link-head">
        <span>直接关系</span>
        <button type="button" id="people-link-add">添加一个人</button>
      </div>
      <div id="people-link-rows">
        ${rows.map((link) => linkEditRowHtml({ personId: link.personId, type: link.relationType, note: String(link.note || "") }, taken)).join("")}
      </div>
    </div>`;
  }

  function metaFactRowHtml(key = "", value = "", index = 0) {
    return `<div class="people-meta-fact" data-fact-index="${index}">
      <input type="text" data-fact-key placeholder="名称" value="${escHtml(key)}">
      <input type="text" data-fact-value placeholder="内容" value="${escHtml(value)}">
      <button type="button" data-fact-remove title="移除">×</button>
    </div>`;
  }

  function renderProfileReadBody() {
    const person = detail?.person || {};
    const parsed = parsePersonProfile(detail?.profile || "");
    const name = person.name || "";
    const avatarUrl = personImageUrl(person.avatarPath);
    const initial = escHtml(personInitial(name));
    const chips = profileChips(person);
    const nickBits = [];
    if (person.nicknames?.length) nickBits.push(`又名 ${person.nicknames.join("、")}`);
    if (person.shortNames?.length) nickBits.push(`简称 ${person.shortNames.join("、")}`);
    const nickLine = nickBits.length ? `<p class="people-profile-nick">${escHtml(nickBits.join(" · "))}</p>` : "";
    const chipHtml = chips.length
      ? `<div class="people-profile-chips">${chips.map((chip) => `<span class="people-profile-chip">${escHtml(chip)}</span>`).join("")}</div>`
      : "";
    const faceInner = avatarUrl
      ? `<img class="people-profile-avatar" src="${escHtml(avatarUrl)}" alt="">`
      : `<span class="people-profile-avatar people-profile-avatar-fallback">${initial}</span>`;
    // 有图时点它看大图；占位时点它直接选图（占位没有大图可看）。
    const face = avatarUrl
      ? `<button type="button" class="people-avatar-hit" data-avatar-view title="看大图">${faceInner}</button>`
      : `<label class="people-avatar-hit" title="点击上传头像">
          <input type="file" id="people-avatar-file" accept="image/png,image/jpeg,image/gif,image/webp" hidden>
          ${faceInner}
        </label>`;
    const avatarCamera = avatarUrl
      ? `<label class="people-avatar-camera" title="更换头像">
          <input type="file" id="people-avatar-file" accept="image/png,image/jpeg,image/gif,image/webp" hidden>
          <span aria-hidden="true">◎</span>
        </label>`
      : "";
    const clearAvatar = person.avatarPath
      ? `<button type="button" id="people-avatar-clear" class="people-link-btn">恢复为首字头像</button>`
      : "";
    const photos = person.photos || [];
    const album = `<div class="people-album">
      ${photos.map((photo) => {
        const src = personImageUrl(photo.path);
        const note = photo.note ? `<span class="people-album-note">${escHtml(photo.note)}</span>` : "";
        // 点图看大图；替换/改说明/删除收在右上角「⋯」里，避免点一下就改掉图。
        return `<div class="people-album-item">
          <button type="button" class="people-album-thumb" data-photo-view="${escHtml(photo.id)}" title="看大图">
            <img src="${escHtml(src)}" alt="" loading="lazy">${note}
          </button>
          <button type="button" class="people-album-more" data-photo-id="${escHtml(photo.id)}" title="替换、改说明或删除">⋯</button>
        </div>`;
      }).join("")}
      <label class="people-album-add" title="添加照片">
        <input type="file" id="people-album-file" accept="image/png,image/jpeg,image/gif,image/webp" hidden>
        <span aria-hidden="true">+</span>
      </label>
    </div>
    <input type="file" id="people-album-replace-file" accept="image/png,image/jpeg,image/gif,image/webp" hidden>`;
    const facts = (person.facts || []).filter((item) => item?.key && item?.value);
    const howMet = parsed.basics["如何认识"];
    // 基本信息：字段槽位 + 自定义 facts 合成一张卡。
    // 以前拆成「身份」「更多资料」「如何认识」三块，读的人得自己拼；
    // 现在它们本来就是同一段（模型读到的也是同一段），界面跟着合并。
    const basicRows = [
      ["关系", person.relation],
      ["所在", person.location],
      ["身份或工作", person.role],
      ["生日", person.birthday],
      ["联系方式", person.contact],
      ["如何认识", howMet],
      ...facts.map((fact) => [fact.key, fact.value]),
    ].filter(([, value]) => String(value ?? "").trim());
    const basicCard = basicRows.length
      ? `<section class="people-profile-card"><h3>基本信息</h3>${basicRows
          .map(([key, value]) => `<div class="people-fact-row"><span>${escHtml(key)}</span><p>${escHtml(value)}</p></div>`)
          .join("")}</section>`
      : "";
    const sections = parsed.sections.map((section) => {
      const empty = profileSectionEmpty(section.body);
      const body = empty ? "还没有" : section.body;
      return `<section class="people-profile-card"><h3>${escHtml(section.title)}</h3><p class="people-profile-copy${empty ? " muted" : ""}">${escHtml(body)}</p></section>`;
    }).join("");
    return `<div class="people-profile-read">
      <div class="people-profile-bar">
        <span class="people-profile-hint">同一份档案：字段在「编辑」，整段叙述在「编辑全文」。</span>
        <div class="people-profile-bar-actions">
          <button type="button" id="people-profile-meta">编辑</button>
        </div>
      </div>
      <div class="people-profile-head">
        <div class="people-avatar-wrap">
          ${face}${avatarCamera}
        </div>
        <div class="people-profile-head-text">
          <h2>${escHtml(name || "未命名")}</h2>
          ${nickLine}
          ${chipHtml}
        </div>
      </div>
      ${clearAvatar}
      ${album}
      ${linksReadCardHtml()}
      ${basicCard}
      ${sections}
    </div>`;
  }

  function renderProfileMetaBody() {
    const person = detail?.person || {};
    const facts = person.facts || [];
    const factRows = facts.length
      ? facts.map((fact, index) => metaFactRowHtml(fact.key, fact.value, index)).join("")
      : metaFactRowHtml("", "", 0);
    return `<form id="people-meta-form" class="people-meta-form">
      <div class="people-profile-bar">
        <span class="people-profile-hint">改的就是档案里「## 基本信息」那几行，没有第二份要同步。</span>
        <div class="people-profile-bar-actions">
          <button type="button" id="people-meta-cancel">取消</button>
          <button type="submit" id="people-meta-save">保存</button>
        </div>
      </div>
      <label>关系<input id="people-meta-relation" value="${escHtml(person.relation || "")}"></label>
      <label>所在<input id="people-meta-location" value="${escHtml(person.location || "")}"></label>
      <label>身份或工作<input id="people-meta-role" value="${escHtml(person.role || "")}"></label>
      <label>生日<input id="people-meta-birthday" placeholder="自由填写，例如 3 月 2 日" value="${escHtml(person.birthday || "")}"></label>
      <label>联系方式<input id="people-meta-contact" placeholder="手机、微信、邮箱，或一句怎么找到他" value="${escHtml(person.contact || "")}"></label>
      <label>如何认识<input id="people-meta-how" value="${escHtml((parsePersonProfile(detail?.profile || "").basics || {})["如何认识"] || "")}"></label>
      <label>昵称（、分隔）<input id="people-meta-nick" value="${escHtml((person.nicknames || []).join("、"))}"></label>
      <label>简称（、分隔）<input id="people-meta-short" value="${escHtml((person.shortNames || []).join("、"))}"></label>
      <div class="people-meta-facts-head">
        <span>其他资料</span>
        <button type="button" id="people-meta-add-fact">添加一行</button>
      </div>
      <div id="people-meta-facts">${factRows}</div>
      ${linksEditSectionHtml()}
    </form>`;
  }

  function bindMetaFactList(stage, container) {
    if (!container) return;
    container.addEventListener("click", (event) => {
      const button = event.target.closest("[data-fact-remove]");
      if (!button) return;
      const row = button.closest(".people-meta-fact");
      row?.remove();
    });
    stage.querySelector("#people-meta-add-fact")?.addEventListener("click", () => {
      const index = container.querySelectorAll(".people-meta-fact").length;
      container.insertAdjacentHTML("beforeend", metaFactRowHtml("", "", index));
    });
  }

  async function uploadPersonAvatar(file) {
    if (!file || !personId) return;
    const body = new FormData();
    body.set("file", file, file.name);
    const { response, data } = await requestJson(`/api/people/${personId}/avatar`, { method: "POST", body });
    if (!response.ok) {
      actions.showError?.(data.error || "头像上传失败");
      return;
    }
    await reloadDetail();
  }

  async function clearPersonAvatar() {
    if (!personId) return;
    const { response, data } = await requestJson(`/api/people/${personId}/avatar`, { method: "DELETE" });
    if (!response.ok) actions.showError?.(data.error || "清除头像失败");
    else await reloadDetail();
  }

  async function uploadAlbumPhoto(file) {
    if (!file || !personId) return;
    const body = new FormData();
    body.set("file", file, file.name);
    const { response, data } = await requestJson(`/api/people/${personId}/photos`, { method: "POST", body });
    if (!response.ok) actions.showError?.(data.error || "上传失败");
    else await reloadDetail();
  }

  async function replaceAlbumPhoto(photoId, file) {
    if (!file || !personId) return;
    const body = new FormData();
    body.set("file", file, file.name);
    const { response, data } = await requestJson(`/api/people/${personId}/photos/${photoId}`, { method: "POST", body });
    if (!response.ok) actions.showError?.(data.error || "替换失败");
    else await reloadDetail();
  }

  async function patchAlbumPhoto(photoId, note) {
    const { response, data } = await requestJson(
      `/api/people/${personId}/photos/${photoId}`,
      jsonRequest("PATCH", { note }),
    );
    if (!response.ok) actions.showError?.(data.error || "说明没保存");
    else await reloadDetail();
  }

  async function deleteAlbumPhoto(photoId) {
    const { response, data } = await requestJson(`/api/people/${personId}/photos/${photoId}`, { method: "DELETE" });
    if (!response.ok) actions.showError?.(data.error || "删除失败");
    else await reloadDetail();
  }

  async function manageAlbumPhoto(photo) {
    const replace = window.confirm(`替换这张照片？\n\n确定 = 换一张图\n取消 = 继续（改说明或删除）`);
    if (replace) {
      albumReplaceTarget = photo.id;
      document.getElementById("people-album-replace-file")?.click();
      return;
    }
    const edit = window.confirm(`${photo.note ? `说明：${photo.note}\n\n` : ""}确定 = 改说明\n取消 = 看看是否删除`);
    if (edit) {
      const note = window.prompt("照片说明", photo.note || "");
      if (note !== null) await patchAlbumPhoto(photo.id, note.trim());
      return;
    }
    if (window.confirm("删除这张照片？")) await deleteAlbumPhoto(photo.id);
  }

  /** 把编辑区的行读出来。全空行（没选人）不算一条；同一人只留最后一行。 */
  function readLinkRows() {
    const byPeer = new Map();
    document.querySelectorAll("#people-link-rows [data-link-row]").forEach((row) => {
      const peer = row.querySelector("[data-link-person]")?.value?.trim() || "";
      if (!peer) return;
      const active = row.querySelector("[data-link-type].active");
      const note = row.querySelector("[data-link-note]")?.value?.trim() || "";
      // 下拉里选过的人不会再出现，但两行在同一个会话里被改成同一个人是可能的；
      // 同一对人物只能有一条边，后写的覆盖，和边表的规则保持一致。
      byPeer.set(peer, { personId: peer, relationType: active?.dataset.linkType || "朋友", note });
    });
    return [...byPeer.values()];
  }

  /** 逐行 upsert，再删掉被移除的行。整表替换会抹掉别人同时在改的那一行。 */
  async function savePersonLinks() {
    const next = readLinkRows();
    const saved = linkRowsDetail();
    const savedById = new Map(saved.map((link) => [link.personId, link]));
    const kept = new Set();
    for (const row of next) {
      kept.add(row.personId);
      const previous = savedById.get(row.personId);
      if (previous && previous.relationType === row.relationType && String(previous.note || "") === row.note) continue;
      const { response, data } = await requestJson(
        `/api/people/${personId}/links`,
        jsonRequest("PUT", { personId: row.personId, relationType: row.relationType, note: row.note }),
      );
      if (!response.ok) {
        actions.showError?.(data.error || "关系没保存");
        return false;
      }
    }
    for (const link of saved) {
      if (kept.has(link.personId)) continue;
      const { response, data } = await requestJson(
        `/api/people/${personId}/links`,
        jsonRequest("DELETE", { personId: link.personId }),
      );
      if (!response.ok) {
        actions.showError?.(data.error || "关系没删除");
        return false;
      }
    }
    return true;
  }

  async function savePersonMeta(event) {
    event?.preventDefault?.();
    if (!personId) return;
    const container = document.getElementById("people-meta-facts");
    const facts = [];
    container?.querySelectorAll(".people-meta-fact").forEach((row) => {
      const key = row.querySelector("[data-fact-key]")?.value?.trim();
      const value = row.querySelector("[data-fact-value]")?.value?.trim();
      if (key && value) facts.push({ key, value });
    });
    const nickRaw = document.getElementById("people-meta-nick")?.value ?? "";
    const shortRaw = document.getElementById("people-meta-short")?.value ?? "";
    const splitNames = (raw) => raw.split("、").map((part) => part.trim()).filter(Boolean);
    const body = {
      relation: document.getElementById("people-meta-relation")?.value?.trim() ?? "",
      location: document.getElementById("people-meta-location")?.value?.trim() ?? "",
      role: document.getElementById("people-meta-role")?.value?.trim() ?? "",
      birthday: document.getElementById("people-meta-birthday")?.value?.trim() ?? "",
      contact: document.getElementById("people-meta-contact")?.value?.trim() ?? "",
      howMet: document.getElementById("people-meta-how")?.value?.trim() ?? "",
      nicknames: splitNames(nickRaw),
      shortNames: splitNames(shortRaw),
      facts,
    };
    const { response, data } = await requestJson(`/api/people/${personId}`, jsonRequest("PATCH", body));
    if (!response.ok) {
      actions.showError?.(data.error || "资料没保存");
      return;
    }
    // 关系是独立的一张表，档案 PATCH 成功后再落它。
    if (!(await savePersonLinks())) return;
    profileMode = "read";
    await reloadDetail();
  }

  function bindProfileRead(stage) {
    stage.querySelector("#people-profile-meta")?.addEventListener("click", () => {
      profileMode = "meta";
      // 关系编辑要选人：列表还没拿过就先拿一次，否则下拉里只有「选一个人」。
      if (!people.length) {
        void loadPeople().then(() => renderStage());
        return;
      }
      renderStage();
    });
    stage.querySelector("#people-profile-full")?.addEventListener("click", () => {
      profileMode = "full";
      renderStage();
    });
    stage.querySelector("#people-avatar-file")?.addEventListener("change", (event) => {
      const file = event.target.files?.[0];
      event.target.value = "";
      void uploadPersonAvatar(file);
    });
    stage.querySelector("[data-avatar-view]")?.addEventListener("click", () => {
      const url = personImageUrl(detail?.person?.avatarPath);
      if (url) openImagePreview(url, detail?.person?.name || "");
    });
    stage.querySelector("#people-avatar-clear")?.addEventListener("click", () => void clearPersonAvatar());
    stage.querySelector("#people-album-file")?.addEventListener("change", (event) => {
      const file = event.target.files?.[0];
      event.target.value = "";
      void uploadAlbumPhoto(file);
    });
    stage.querySelector("#people-album-replace-file")?.addEventListener("change", (event) => {
      const file = event.target.files?.[0];
      event.target.value = "";
      const target = albumReplaceTarget;
      albumReplaceTarget = "";
      if (file && target) void replaceAlbumPhoto(target, file);
    });
    stage.querySelectorAll("[data-photo-view]").forEach((button) => {
      button.addEventListener("click", () => {
        const photo = (detail?.person?.photos || []).find((item) => item.id === button.dataset.photoView);
        if (photo) openImagePreview(personImageUrl(photo.path), photo.note || "");
      });
    });
    stage.querySelectorAll("[data-photo-id]").forEach((button) => {
      button.addEventListener("click", () => {
        const photo = (detail?.person?.photos || []).find((item) => item.id === button.dataset.photoId);
        if (photo) void manageAlbumPhoto(photo);
      });
    });
  }

  function bindProfileMeta(stage) {
    stage.querySelector("#people-meta-cancel")?.addEventListener("click", () => {
      profileMode = "read";
      renderStage();
    });
    stage.querySelector("#people-meta-form")?.addEventListener("submit", (event) => void savePersonMeta(event));
    bindMetaFactList(stage, stage.querySelector("#people-meta-facts"));
    bindLinkEditor(stage);
  }

  /** 关系编辑区：换类型、删行、加行，全是本地操作，保存时才打接口。 */
  function bindLinkEditor(stage) {
    const container = stage.querySelector("#people-link-rows");
    if (!container) return;
    container.addEventListener("click", (event) => {
      const typeButton = event.target.closest("[data-link-type]");
      if (typeButton) {
        const row = typeButton.closest("[data-link-row]");
        row?.querySelectorAll("[data-link-type]").forEach((button) => {
          button.classList.toggle("active", button === typeButton);
        });
        return;
      }
      if (event.target.closest("[data-link-remove]")) {
        event.target.closest("[data-link-row]")?.remove();
      }
    });
    stage.querySelector("#people-link-add")?.addEventListener("click", () => {
      const taken = [...container.querySelectorAll("[data-link-person]")].map((select) => select.value).filter(Boolean);
      container.insertAdjacentHTML("beforeend", linkEditRowHtml(undefined, taken));
    });
  }

  function renderStage() {
    const panel = document.getElementById("document-panel");
    if (!panel || state.panel !== "people") return;
    let stage = document.getElementById("people-stage");
    if (!stage) {
      stage = document.createElement("div");
      stage.id = "people-stage";
      panel.appendChild(stage);
    }
    const name = detail?.person?.name || "";
    const organizedAt = detail?.person?.organizedAt || "";
    const pending = entries.some((entry) => !organizedAt || entry.at > organizedAt);
    if (pane === "digest") {
      stage.innerHTML = `
        <div class="people-panes">
          <button type="button" data-pane="raw">原文</button>
          <button type="button" data-pane="digest" class="active">摘要</button>
          <button type="button" data-pane="profile">档案</button>
        </div>
        ${analysisBar()}
        ${pending ? `<p>还有原文没写入摘要</p>` : ""}
        <article class="people-doc">${escHtml(detail?.digest || "还没有摘要")}</article>`;
    } else if (pane === "profile") {
      const profileBody = profileMode === "full"
        ? `<div class="people-profile-bar">
            <span class="people-profile-hint">整篇 markdown；「基本信息」里固定字段建议用「编辑资料」维护。</span>
            <div class="people-profile-bar-actions">
              <button type="button" id="people-profile-read-back">返回阅读</button>
              <button type="button" id="people-profile-save" disabled>保存</button>
            </div>
          </div>
          <textarea id="people-profile" spellcheck="false" placeholder="还没有档案">${escHtml(detail?.profile || "")}</textarea>`
        : profileMode === "meta"
          ? renderProfileMetaBody()
          : renderProfileReadBody();
      stage.innerHTML = `
        <div class="people-panes">
          <button type="button" data-pane="raw">原文</button>
          <button type="button" data-pane="digest">摘要</button>
          <button type="button" data-pane="profile" class="active">档案</button>
        </div>
        ${analysisBar()}
        ${profileBody}`;
      if (profileMode === "full") {
        const input = stage.querySelector("#people-profile");
        const save = stage.querySelector("#people-profile-save");
        const markDirty = () => {
          if (save) save.disabled = input.value === (detail?.profile || "");
        };
        input?.addEventListener("input", markDirty);
        input?.addEventListener("keydown", (event) => {
          if ((event.metaKey || event.ctrlKey) && event.key.toLowerCase() === "s") {
            event.preventDefault();
            void saveProfile();
          }
        });
        save?.addEventListener("click", () => void saveProfile());
        stage.querySelector("#people-profile-read-back")?.addEventListener("click", () => {
          profileMode = "read";
          renderStage();
        });
      } else if (profileMode === "meta") {
        bindProfileMeta(stage);
      } else {
        bindProfileRead(stage);
      }
    } else {
      stage.innerHTML = `
        <div class="people-panes">
          <strong>${escHtml(name)}</strong>
          <button type="button" data-pane="raw" class="active">原文</button>
          <button type="button" data-pane="digest">摘要</button>
          <button type="button" data-pane="profile">档案</button>
        </div>
        ${analysisBar()}
        <div id="people-entries">${renderEntries()}</div>
        <form id="people-composer">
          <label><input id="people-mine" type="checkbox" ${mine ? "checked" : ""} ${note ? "hidden" : ""}> 自己</label>
          <button type="button" id="people-note">${note ? "自述中" : "自述"}</button>
          <textarea id="people-text" rows="2"></textarea>
          <input id="people-images" type="file" accept="image/png,image/jpeg,image/gif,image/webp" multiple>
          <button type="submit">发送</button>
        </form>`;
      stage.querySelector("#people-mine")?.addEventListener("change", (event) => { mine = event.target.checked; });
      stage.querySelector("#people-note")?.addEventListener("click", () => { note = !note; renderStage(); });
      stage.querySelector("#people-composer")?.addEventListener("submit", (event) => {
        event.preventDefault();
        void sendEntry();
      });
      stage.querySelector("#people-images")?.addEventListener("change", (event) => {
        void recognizeFiles(event.target.files);
        event.target.value = "";
      });
      stage.querySelector("#people-text")?.addEventListener("paste", (event) => {
        const files = [...(event.clipboardData?.files || [])].filter((file) => file.type.startsWith("image/"));
        if (!files.length) return;
        event.preventDefault();
        void recognizeFiles(files);
      });
      bindEntryActions(stage);
    }
    bindAnalysisBar(stage);
    stage.querySelectorAll("[data-pane]").forEach((button) => {
      button.addEventListener("click", () => {
        pane = button.dataset.pane;
        if (pane !== "profile") profileMode = "read";
        renderStage();
        syncThread();
      });
    });
  }

  function renderEntries() {
    let day = "";
    return entries.map((entry) => {
      const label = dayLabel(entry.at);
      const heading = label === day ? "" : `<p class="people-day">${label}</p>`;
      day = label;
      const who = entry.kind === "note" ? "自述" : entry.speaker === "me" ? "自己" : (detail?.person?.name || "");
      return `${heading}<article class="people-entry ${entry.speaker === "me" ? "mine" : ""}" data-id="${escHtml(entry.id)}">
        <header>${escHtml(who)}</header>
        <p>${escHtml(entry.text || "")}</p>
        <button type="button" data-act="edit">改</button>
        <button type="button" data-act="delete">删除</button>
      </article>`;
    }).join("");
  }

  function bindEntryActions(stage) {
    stage.querySelectorAll(".people-entry").forEach((article) => {
      article.addEventListener("click", (event) => {
        if (event.target.closest("button")) return;
        const entry = entries.find((item) => item.id === article.dataset.id);
        if (!entry || !state.personThread) return;
        state.personThread.selectedText = entry.text;
        state.personThread.previewPath = `${threadPath()}/entries.jsonl`;
        syncThread();
      });
      article.querySelector("[data-act=edit]")?.addEventListener("click", () => void editEntry(article.dataset.id));
      article.querySelector("[data-act=delete]")?.addEventListener("click", () => void deleteEntry(article.dataset.id));
    });
  }

  async function recognizeFiles(fileList) {
    const files = [...(fileList || [])];
    if (!files.length || !personId) return;
    if (files.length > 20) {
      actions.showError?.("一次最多 20 张");
      return;
    }
    const text = document.getElementById("people-text")?.value?.trim();
    if (text) await sendEntry();
    const body = new FormData();
    body.set("provider", state.currentProvider);
    body.set("model", state.currentModel);
    for (const file of files) body.append("images", file, file.name);
    const { response, data } = await requestJson(`/api/people/${personId}/recognize`, { method: "POST", body });
    if (!response.ok) {
      actions.showError?.(data.error || "识别失败");
      return;
    }
    const errors = (data.results || []).filter((item) => !item.ok).map((item) => item.error).filter(Boolean);
    if (errors.length) actions.showError?.(errors.join("、"));
    await openPerson(personId);
  }

  async function sendEntry() {
    const text = document.getElementById("people-text")?.value || "";
    if (!text.trim() || !personId) return;
    const body = note ? { kind: "note", text } : { kind: "line", speaker: mine ? "me" : "them", text };
    const { response, data } = await requestJson(`/api/people/${personId}/entries`, jsonRequest("POST", body));
    if (!response.ok) {
      actions.showError?.(data.error || "发送失败");
      return;
    }
    await openPerson(personId);
  }

  async function editEntry(id) {
    const entry = entries.find((item) => item.id === id);
    if (!entry) return;
    const text = window.prompt("修改", entry.text);
    if (text == null || !text.trim()) return;
    const { response, data } = await requestJson(`/api/people/${personId}/entries/${id}`, jsonRequest("PATCH", { text }));
    if (!response.ok) actions.showError?.(data.error || "修改失败");
    else await openPerson(personId);
  }

  async function deleteEntry(id) {
    if (!window.confirm("删除这条")) return;
    await requestJson(`/api/people/${personId}/entries/${id}`, jsonRequest("DELETE"));
    await openPerson(personId);
  }

  async function saveProfile() {
    const content = document.getElementById("people-profile")?.value ?? "";
    const { response, data } = await requestJson("/api/documents/content", jsonRequest("PUT", {
      path: `${threadPath()}/profile.md`,
      content,
    }));
    if (!response.ok) {
      actions.showError?.(data.error || "档案标题不完整");
      return;
    }
    // 只刷新档案内容，不回到「原文」。
    //
    // 这里原先调 openPerson()，它会顺手把 pane 复位成 raw——保存完人被弹回
    // 原文页，还得再点一次「档案」才能继续改，像是保存失败又像是点错了。
    const { data: latest } = await requestJson(`/api/people/${personId}`);
    detail = latest;
    renderStage();
    syncThread();
  }

  /**
   * 纯 DOM 表现：左栏面板高亮 + 各面板容器显隐 + 中间区 stage 清理。
   * 只负责「显示哪个」，不加载数据、不动会话。
   */
  function applyPanelChrome(next) {
    state.panel = next;
    document.body.classList.toggle("people-panel", next === "people");
    document.body.classList.toggle("reflections-panel", next === "reflections");
    document.getElementById("panel-docs")?.classList.toggle("active", next === "docs");
    document.getElementById("panel-people")?.classList.toggle("active", next === "people");
    document.getElementById("panel-reflections")?.classList.toggle("active", next === "reflections");
    const peopleBrowser = document.getElementById("people-browser");
    if (peopleBrowser) peopleBrowser.hidden = next !== "people";
    const reflectionsBrowser = document.getElementById("reflections-browser");
    if (reflectionsBrowser) reflectionsBrowser.hidden = next !== "reflections";
    // 「待应用」是心得面板内的覆盖层，离开心得就收起，避免挡住文档树。
    if (next !== "reflections") {
      const pendingPanel = document.getElementById("pending-panel");
      if (pendingPanel) pendingPanel.hidden = true;
    }
    if (next !== "people") document.getElementById("people-stage")?.remove();
    if (next !== "reflections") document.getElementById("reflections-stage")?.remove();
    if (next !== "people" && next !== "reflections") state.reflectionPreview = null;
  }

  function setPanel(next) {
    void (async () => {
      // 从心得离开要先落盘，避免未保存正文丢失
      if (state.panel === "reflections" && next !== "reflections") {
        const ok = actions.prepareLeaveReflections
          ? await actions.prepareLeaveReflections()
          : !actions.canLeaveReflections || actions.canLeaveReflections();
        if (!ok) return;
      }
      if (state.panel === "people" && next !== "people") actions.restoreChatSession?.();
      applyPanelChrome(next);
      if (next === "people") {
        state.reflectionPreview = null;
        void loadPeople().then(() => {
          if (personId) void ensureAnalysis();
        });
      }
      remount();
      actions.reflectionsRemount?.();
    })();
  }

  function remount() {
    if (state.panel !== "people") {
      syncThread();
      return;
    }
    renderStage();
    syncThread();
    const button = document.getElementById("organize-btn");
    if (button && button.dataset.bound !== "1") {
      button.dataset.bound = "1";
      button.addEventListener("click", () => {
        if (!state.personThread?.canOrganize || !state.inputEl) return;
        state.personThread.captureJob = "organize";
        state.inputEl.value = "整理目前新增的内容。";
        actions.sendMessage?.();
      });
    }
  }

  function bind() {
    document.getElementById("panel-docs")?.addEventListener("click", () => setPanel("docs"));
    document.getElementById("panel-people")?.addEventListener("click", () => setPanel("people"));
    state.afterChat = () => {
      if (state.panel === "people" && personId) void reloadDetail();
    };
    // 原文在 chatStart 之前就已落盘，气泡一出来就能在原文列表看到。
    state.afterChatStart = () => {
      if (state.panel === "people" && personId) void reloadEntries();
    };
  }

  return { bind, remount, setPanel };
}

function dayLabel(at) {
  const time = new Date(at);
  if (Number.isNaN(time.getTime())) return "录入";
  const month = String(time.getMonth() + 1).padStart(2, "0");
  const day = String(time.getDate()).padStart(2, "0");
  return `录入 ${time.getFullYear()}-${month}-${day}`;
}
