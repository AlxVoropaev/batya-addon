import { connectionDetails, database, refresh, signIn } from "./firebase.js";

const syncAlarm = "sync-family";
const maxQueue = 500;
const maxPatterns = 100;
const dnr = chrome.declarativeNetRequest;

let work = Promise.resolve();
let uploadInProgress = false;

function serialized(action) {
  const result = work.then(action);
  work = result.catch(() => {});
  return result;
}

function run(action) {
  void serialized(action).catch((error) => console.warn("Семейное расширение:", error.message));
}

async function currentSession() {
  const { session } = await chrome.storage.local.get("session");
  if (!session || session.expiresAt > Date.now() + 60000) {
    return session;
  }
  const renewed = await refresh(session);
  await chrome.storage.local.set({ session: renewed });
  return renewed;
}

async function applyRules(patterns) {
  if (patterns.length > maxPatterns) {
    throw new Error(`Максимум ${maxPatterns} выражений.`);
  }
  const rules = [];
  for (const [index, pattern] of patterns.entries()) {
    const supported = await dnr.isRegexSupported({ regex: pattern, isCaseSensitive: false });
    if (!supported.isSupported) {
      throw new Error(`Chrome не принял выражение №${index + 1} (${supported.reason}). Действуют прежние правила.`);
    }
    rules.push({
      id: index + 1,
      action: { type: "block" },
      condition: {
        regexFilter: pattern,
        isUrlFilterCaseSensitive: false,
        resourceTypes: ["main_frame"]
      }
    });
  }
  const oldRules = await dnr.getDynamicRules();
  await dnr.updateDynamicRules({ removeRuleIds: oldRules.map(({ id }) => id), addRules: rules });
}

async function syncSettings(session) {
  const settings = await database(session, "settings");
  const device = await database(session, `devices/${session.uid}`);
  const patterns = Object.values(settings?.blockedPatterns ?? {});
  const { appliedPatterns } = await chrome.storage.local.get("appliedPatterns");
  await chrome.storage.local.set({
    device,
    paired: true,
    debugEnabled: settings?.debugEnabled === true
  });
  if (JSON.stringify(patterns) !== JSON.stringify(appliedPatterns)) {
    await applyRules(patterns);
    await chrome.storage.local.set({ appliedPatterns: patterns });
  }
}

async function sync() {
  try {
    const session = await currentSession();
    if (!session) return;
    await syncSettings(session);
    await chrome.storage.local.set({ syncError: null, lastSync: Date.now() });
  } catch (error) {
    await chrome.storage.local.set({ syncError: error.message });
  }
}

async function uploadVisits() {
  if (uploadInProgress) return;
  uploadInProgress = true;
  try {
    const { session, pendingVisits, paired } = await serialized(async () => ({
      session: await currentSession(),
      ...await chrome.storage.local.get(["pendingVisits", "paired"])
    }));
    if (!session || !paired || !pendingVisits?.length) return;

    // Keep collecting browsing events while Firebase requests are in flight.
    const uploaded = [];
    let failure;
    for (const { id, visit } of pendingVisits.slice(0, 25)) {
      try {
        await database(session, `visits/${session.uid}/${id}`, "PUT", visit);
        uploaded.push(id);
      } catch (error) {
        failure = error;
        break;
      }
    }
    await serialized(async () => {
      const { pendingVisits: current = [] } = await chrome.storage.local.get("pendingVisits");
      const sent = new Set(uploaded);
      await chrome.storage.local.set({
        pendingVisits: current.filter(({ id }) => !sent.has(id)),
        uploadError: failure?.message ?? null
      });
    });
  } catch (error) {
    await serialized(() => chrome.storage.local.set({ uploadError: error.message }));
  } finally {
    uploadInProgress = false;
  }
}

async function initialize() {
  if (!await chrome.alarms.get(syncAlarm)) {
    await chrome.alarms.create(syncAlarm, { periodInMinutes: 0.5 });
  }
  await sync();
}

function scheduleSync() {
  run(async () => {
    await initialize();
    void uploadVisits();
  });
}

async function queueVisit(details, blocked) {
  if (details.frameId !== 0 || details.documentLifecycle === "prerender") return;
  const url = new URL(details.url);
  if (url.protocol !== "https:" && url.protocol !== "http:") return;
  const { session, pendingVisits = [], droppedVisits = 0 } =
    await chrome.storage.local.get(["session", "pendingVisits", "droppedVisits"]);
  if (!session) return;
  const visit = {
    url: (url.origin + url.pathname).slice(0, 2048),
    timestamp: Math.trunc(details.timeStamp),
    blocked
  };
  const queue = [...pendingVisits, { id: crypto.randomUUID(), visit }];
  await chrome.storage.local.set({
    pendingVisits: queue.slice(-maxQueue),
    droppedVisits: droppedVisits + Math.max(0, queue.length - maxQueue)
  });
}

async function status() {
  const state = await chrome.storage.local.get([
    "session", "device", "paired", "debugEnabled", "appliedPatterns", "lastSync",
    "syncError", "pendingVisits", "uploadError", "droppedVisits"
  ]);
  return {
    uid: state.session?.uid,
    paired: state.paired,
    device: state.device,
    syncError: state.syncError,
    canReconnect: ["INVALID_REFRESH_TOKEN", "TOKEN_EXPIRED", "USER_DISABLED", "USER_NOT_FOUND"]
      .some((code) => [state.syncError, state.uploadError].includes(code)),
    debug: state.debugEnabled ? {
      rules: state.appliedPatterns?.length ?? 0,
      lastSync: state.lastSync,
      queued: state.pendingVisits?.length ?? 0,
      dropped: state.droppedVisits ?? 0,
      uploadError: state.uploadError,
      version: chrome.runtime.getManifest().version
    } : null
  };
}

async function handleMessage(message) {
  switch (message?.type) {
    case "connect": {
      const saved = await chrome.storage.local.get("session");
      if (saved.session && !(await status()).canReconnect) {
        throw new Error("Устройство уже настроено.");
      }
      const connection = saved.session ?? connectionDetails(message);
      const session = await signIn(connectionDetails(connection), message.email, message.password);
      if (saved.session && saved.session.uid !== session.uid) {
        throw new Error("Войдите с прежней учётной записью ребёнка.");
      }
      await chrome.storage.local.set({ session });
      break;
    }
    case "requestRemoval": {
      const session = await currentSession();
      if (!session) throw new Error("Сначала подключите устройство.");
      const path = `devices/${session.uid}`;
      const device = await database(session, path);
      if (!device) throw new Error("Сначала добавьте устройство в приложении родителя.");
      if (!device.removalRequestedAt) {
        await database(session, `${path}/removalRequestedAt`, "PUT", { ".sv": "timestamp" });
      }
      break;
    }
    case "status":
      return status();
    case "sync":
      break;
    default:
      throw new Error("Неизвестная команда.");
  }
  await initialize();
  void uploadVisits();
  return status();
}

chrome.runtime.onInstalled.addListener(scheduleSync);
chrome.runtime.onStartup.addListener(scheduleSync);
chrome.alarms.onAlarm.addListener(({ name }) => {
  if (name === syncAlarm) scheduleSync();
});
chrome.webNavigation.onCommitted.addListener((details) => {
  run(() => queueVisit(details, false));
});
chrome.webNavigation.onErrorOccurred.addListener((details) => {
  if (details.error === "net::ERR_BLOCKED_BY_CLIENT") run(() => queueVisit(details, true));
});
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.url !== chrome.runtime.getURL("popup.html")) return false;
  serialized(() => handleMessage(message)).then(
    (result) => respond({ result }),
    (error) => respond({ error: error.message })
  );
  return true;
});
