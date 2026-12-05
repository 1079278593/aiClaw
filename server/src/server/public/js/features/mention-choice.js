/**
 * 「这句话提到的人」候选条（plan_people_links §7）。
 *
 * 与工具权限弹窗刻意分开：权限不答就不执行，这个不答也不影响这一轮回答。
 * 所以它不抢焦点、不遮消息，只贴在输入框上方；选了就记在 `state.personThread`，
 * 下一次发送时随 `chatMessage.focusPersonId` 带给服务端。
 */

import { escapeHtml } from "../format.js";

export function createMentionChoiceFeature({ state }) {
  /** 这一条事件只属于当前会话：切走就失效，回来也不再提示。 */
  let pending = null;

  function init() {
    const box = document.getElementById("person-mention-choice");
    if (!box) return;
    box.addEventListener("click", (event) => {
      const pick = event.target.closest("[data-mention-person]");
      if (pick) {
        choose(pick.dataset.mentionPerson);
        return;
      }
      if (event.target.closest("[data-mention-dismiss]")) dismiss();
    });
  }

  function show(message) {
    if (!state.personThread) return;
    pending = message;
    render();
  }

  /** 换会话、换人、发下一条消息时收起：它只对刚刚那一句话有效。 */
  function clear() {
    pending = null;
    render();
  }

  function choose(personId) {
    if (!personId) return;
    if (state.personThread) state.personThread.focusPersonId = personId;
    pending = null;
    render();
  }

  function dismiss() {
    pending = null;
    render();
  }

  function render() {
    const box = document.getElementById("person-mention-choice");
    if (!box) return;
    const candidates = pending?.candidates ?? [];
    if (!pending || candidates.length === 0) {
      box.hidden = true;
      box.innerHTML = "";
      return;
    }
    const labels = (pending.labels ?? []).slice(0, 3);
    const title = labels.length ? `你提到的「${labels.join("、")}」是谁？` : "这句话提到的是谁？";
    box.hidden = false;
    box.innerHTML = `
      <div class="mention-choice-head">
        <span>${escapeHtml(title)}</span>
        <button type="button" class="mention-choice-dismiss" data-mention-dismiss title="不用了">×</button>
      </div>
      <div class="mention-choice-list">
        ${candidates.map((item) => {
          const note = item.linkType || item.relation || "";
          const label = note ? `${item.name}（${note}）` : item.name;
          // 有关系的那几个排前面（服务端已排序），这里再标一下来源。
          const hint = item.linkType ? `<span class="mention-choice-hint">${escapeHtml(item.linkType)}</span>` : "";
          return `<button type="button" class="mention-choice-item" data-mention-person="${escapeHtml(item.personId)}">
            <span>${escapeHtml(label)}</span>${hint}
          </button>`;
        }).join("")}
      </div>`;
  }

  return { init, show, clear };
}
