import * as documents from "./features/documents.js";
import { closeKnowledgeModal } from "./features/knowledge.js";
import { closeUsageModal } from "./features/usage.js";
import { initAccountSettings } from "./features/account-settings.js";
import { initContextSources } from "./features/context-sources.js";
import { initSettings } from "./features/settings.js";
import { closeGitSyncModal } from "./features/git-sync.js";
import { createChatFeature } from "./features/chat.js";
import { createPermissionFeature } from "./features/permissions.js";
import { createMentionChoiceFeature } from "./features/mention-choice.js";
import { createPickerFeature } from "./features/pickers.js";
import { createSessionFeature } from "./features/sessions.js";
import { createChatView } from "./dom.js";
import { createMessageRenderer } from "./render/messages.js";
import { createStreamingRenderer } from "./render/streaming.js";
import { createAppState } from "./state.js";
import { createWebSocketClient } from "./websocket.js";
import { ensureAccessTokenGate, fetchHealth, setAccessToken } from "./access-token.js";
import { createPeopleFeature } from "./features/people.js";
import { createReflectionsFeature } from "./features/reflections.js";
import { createPendingFeature } from "./features/pending.js";
import { createExpertsFeature } from "./features/experts.js";

const state = createAppState();
const actions = {};

const socket = createWebSocketClient({
  onMessage: (message) => actions.handleServerMessage(message),
  onStatus: setConnectionStatus,
});
const permissions = createPermissionFeature({ send: socket.send });
const mentionChoice = createMentionChoiceFeature({ state });
const streaming = createStreamingRenderer({ state });
const renderer = createMessageRenderer({
  state,
  streaming,
  onRestart: (messageId, text) => actions.restartFromMessage(messageId, text),
  scrollToBottom: () => actions.scrollToBottom(),
});
const pickers = createPickerFeature({
  state,
  autoResizeInput: () => actions.autoResizeInput(),
  updateSendAvailability: () => actions.updateSendAvailability?.(),
});
const people = createPeopleFeature({ state, actions });
const reflections = createReflectionsFeature({ state, actions });
const pending = createPendingFeature({ state, actions });
const experts = createExpertsFeature({ state, actions });
const view = createChatView({ state, documents, pickers, permissions, actions, people, reflections, mentionChoice });
const chat = createChatFeature({ state, socket, renderer, streaming, pickers, permissions, mentionChoice, documents, actions });
const sessions = createSessionFeature({ state, socket, renderer, pickers, permissions, mentionChoice, actions });

Object.assign(actions, view, chat, sessions, experts, {
  appendTypingDots: streaming.appendTypingDots,
  peopleRemount: () => people.remount(),
  reflectionsRemount: () => reflections.remount(),
  pendingReload: (options) => pending.load(options),
  afterPendingApplied: async (path) => {
    if (state.panel === "reflections") await reflections.reload();
    await documents.refreshDocBrowser();
    void path;
  },
  // 面板切换只有一个实现（people.js），reflections 离开前先 flush 再调它
  setPanel: (next) => people.setPanel(next),
  canLeaveReflections: () => reflections.canLeave(),
  prepareLeaveReflections: () => reflections.prepareLeave(),
});

function setConnectionStatus(connected) {
  document.getElementById("status-dot").className = "status-dot" + (connected ? " connected" : "");
  document.getElementById("status-text").textContent = connected ? "已连接" : "未连接";
  if (connected) {
    permissions.sync();
    state.disconnectNotified = false;
    if (state.currentSessionId) actions.joinSession(state.currentSessionId);
    return;
  }
  if (state.currentSessionId && !state.disconnectNotified) {
    state.disconnectNotified = true;
    actions.showError("Connection lost. Reconnecting...");
  }
}

function openHelpModal() {
  document.getElementById("help-modal").classList.add("open");
}

function closeHelpModal() {
  document.getElementById("help-modal").classList.remove("open");
}

function bindGlobalEvents() {
  document.getElementById("logout-btn")?.addEventListener("click", () => {
    setAccessToken("");
    try {
      socket.stop();
    } finally {
      location.reload();
    }
  });
  document.getElementById("help-btn").addEventListener("click", openHelpModal);
  document.getElementById("help-close-btn").addEventListener("click", closeHelpModal);
  document.getElementById("usage-close-btn").addEventListener("click", closeUsageModal);
  document.getElementById("knowledge-close-btn").addEventListener("click", closeKnowledgeModal);
  document.getElementById("git-sync-close-btn").addEventListener("click", closeGitSyncModal);
  document.getElementById("usage-modal").addEventListener("click", (event) => {
    if (event.target.id === "usage-modal") closeUsageModal();
  });
  document.getElementById("knowledge-modal").addEventListener("click", (event) => {
    if (event.target.id === "knowledge-modal") closeKnowledgeModal();
  });
  document.getElementById("git-sync-modal").addEventListener("click", (event) => {
    if (event.target.id === "git-sync-modal") closeGitSyncModal();
  });
  document.getElementById("help-modal").addEventListener("click", (event) => {
    if (event.target.id === "help-modal") closeHelpModal();
  });
  document.addEventListener("selectionchange", documents.updateSelectedPreviewTextFromSelection);
  pickers.bindGlobalEvents();
  chat.bindGlobalEvents();
  people.bind();
  reflections.bind();
  pending.bind();
  experts.bind();
  // Render initial static lucide icons
  window.lucide?.createIcons();
}

async function boot() {
  initSettings();
  initAccountSettings();
  initContextSources({ state });
  documents.configureDocuments({
    showError: actions.showError,
  });
  bindGlobalEvents();

  const { data: health } = await fetchHealth();
  if (health.authRequired) document.getElementById("logout-btn")?.removeAttribute("hidden");
  const ready = await ensureAccessTokenGate(Boolean(health.authRequired));
  if (!ready) {
    actions.showError?.("需要 access token 才能连接服务器");
    return;
  }

  await actions.loadClientConfig();
  await actions.loadAppState();
  void documents.initExplorer();
  await actions.loadSessions();
  socket.connect();
}

void boot();
