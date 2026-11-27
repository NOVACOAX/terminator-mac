// Terminator companion: lists/closes tabs and measures them on demand.
// Works in any Chromium browser (Chrome, Brave, Edge, Arc): only standard chrome.* APIs.

const URL_ = "ws://127.0.0.1:47615";
const KEEPALIVE_MS = 20_000; // < 30 s, keeps the MV3 service worker alive while connected
const BACKOFF_MIN_MS = 1_000;
const BACKOFF_MAX_MS = 30_000;
const BATCH_SIZE = 4;
const WAKE_ALARM = "reconnect";
const SAMPLE_GAP_MS = 1_000;

let ws = null;
let backoff = BACKOFF_MIN_MS;
let reconnectTimer = null;
let keepaliveTimer = null;
let measuring = false;

function send(message) {
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify(message));
}

// ---- browser identity -------------------------------------------------------------------
// Several Chromium browsers can run the extension at once. Each announces a random per-install id (kept in
// IndexedDB, which needs no extra permission) and its brand, so the app can keep one session per browser.

function idb() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open("terminator", 1);
    req.onupgradeneeded = () => req.result.createObjectStore("kv");
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(req.error);
  });
}

async function installId() {
  try {
    const db = await idb();
    const store = (mode) => db.transaction("kv", mode).objectStore("kv");
    const existing = await new Promise((resolve, reject) => {
      const r = store("readonly").get("installId");
      r.onsuccess = () => resolve(r.result);
      r.onerror = () => reject(r.error);
    });
    if (existing) return existing;
    const fresh = crypto.randomUUID();
    await new Promise((resolve, reject) => {
      const r = store("readwrite").put(fresh, "installId");
      r.onsuccess = () => resolve();
      r.onerror = () => reject(r.error);
    });
    return fresh;
  } catch (_) {
    return crypto.randomUUID(); // storage unavailable: a fresh id per worker start still works
  }
}

function browserName() {
  const brands = (navigator.userAgentData && navigator.userAgentData.brands) || [];
  const named = brands.find((b) => !/not.?a.?brand|chromium/i.test(b.brand));
  return (named || brands[0] || { brand: "Chromium" }).brand;
}

const identity = installId();

// ---- connection -------------------------------------------------------------------------

function connect() {
  if (ws && (ws.readyState === WebSocket.OPEN || ws.readyState === WebSocket.CONNECTING)) return;
  clearTimeout(reconnectTimer);
  reconnectTimer = null;
  let socket;
  try {
    socket = new WebSocket(URL_);
  } catch (_) {
    scheduleReconnect();
    return;
  }
  ws = socket;
  socket.onopen = async () => {
    backoff = BACKOFF_MIN_MS;
    send({
      type: "hello",
      version: chrome.runtime.getManifest().version,
      browser: await identity,
      browserName: browserName(),
    });
    publishTabs();
    clearInterval(keepaliveTimer);
    keepaliveTimer = setInterval(() => send({ type: "ping" }), KEEPALIVE_MS);
  };
  socket.onmessage = (event) => {
    let message;
    try {
      message = JSON.parse(event.data);
    } catch (_) {
      return;
    }
    handle(message);
  };
  socket.onclose = () => {
    if (ws === socket) ws = null;
    clearInterval(keepaliveTimer);
    keepaliveTimer = null;
    scheduleReconnect();
  };
  socket.onerror = () => {
    // onclose follows and schedules the reconnect.
  };
}

function scheduleReconnect() {
  if (reconnectTimer) return;
  reconnectTimer = setTimeout(() => {
    reconnectTimer = null;
    connect();
  }, backoff);
  backoff = Math.min(backoff * 2, BACKOFF_MAX_MS);
}

// ---- tabs -------------------------------------------------------------------------------

function toTab(t) {
  return {
    id: t.id,
    windowId: t.windowId,
    title: t.title || "",
    url: t.url || t.pendingUrl || "",
    active: !!t.active,
    audible: !!t.audible,
    discarded: !!t.discarded,
  };
}

let publishTimer = null;
function publishTabs() {
  // Coalesce bursts of tab events into one message.
  if (publishTimer) return;
  publishTimer = setTimeout(async () => {
    publishTimer = null;
    try {
      const tabs = await chrome.tabs.query({});
      send({ type: "tabs", tabs: tabs.filter((t) => t.id !== undefined).map(toTab) });
    } catch (_) {
      // Browser shutting down; nothing to report.
    }
  }, 150);
}

// While disconnected nothing keeps the MV3 service worker alive, so Chrome may stop it and the backoff timer
// above dies with it. An alarm wakes the worker every 30 s (Chrome's minimum) to try again; while connected
// it does nothing. Listeners are registered at top level so the alarm can wake a stopped worker.
chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm.name === WAKE_ALARM) connect();
});
chrome.alarms.get(WAKE_ALARM).then((existing) => {
  if (!existing) chrome.alarms.create(WAKE_ALARM, { periodInMinutes: 0.5 });
});
chrome.runtime.onStartup.addListener(connect);

chrome.tabs.onCreated.addListener(publishTabs);
chrome.tabs.onRemoved.addListener(publishTabs);
chrome.tabs.onActivated.addListener(publishTabs);
chrome.tabs.onUpdated.addListener((_id, changeInfo) => {
  if (
    "title" in changeInfo || "url" in changeInfo || "status" in changeInfo ||
    "audible" in changeInfo || "discarded" in changeInfo
  ) {
    publishTabs();
  }
});

// ---- commands from the app --------------------------------------------------------------

function handle(message) {
  if (message.type === "close" && Number.isInteger(message.tabId)) {
    chrome.tabs.remove(message.tabId).catch(() => {});
  } else if (message.type === "measure") {
    measureAll();
  }
}

// ---- measuring (chrome.debugger) --------------------------------------------------------

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function metricsMap(result) {
  const map = {};
  for (const m of result.metrics || []) map[m.name] = m.value;
  return map;
}

async function measureTab(tab) {
  const tabId = tab.id;
  if (tab.discarded) return { tabId, error: "Tab is discarded (not loaded)" };
  if (!/^https?:/i.test(tab.url || "")) return { tabId, error: "Can't measure Chrome's own pages" };

  const target = { tabId };
  let attached = false;
  try {
    await chrome.debugger.attach(target, "1.3");
    attached = true;
    await chrome.debugger.sendCommand(target, "Performance.enable");
    const first = metricsMap(await chrome.debugger.sendCommand(target, "Performance.getMetrics"));
    const t0 = performance.now();
    await sleep(SAMPLE_GAP_MS);
    const second = metricsMap(await chrome.debugger.sendCommand(target, "Performance.getMetrics"));
    const elapsedSeconds = (performance.now() - t0) / 1000;
    const cpu = ((second.TaskDuration - first.TaskDuration) / elapsedSeconds) * 100;
    return {
      tabId,
      jsHeapBytes: Number.isFinite(second.JSHeapUsedSize) ? Math.round(second.JSHeapUsedSize) : null,
      cpuPercent: Number.isFinite(cpu) ? Math.max(0, cpu) : null,
      domNodes: Number.isFinite(second.Nodes) ? Math.round(second.Nodes) : null,
    };
  } catch (e) {
    return { tabId, error: String((e && e.message) || e) };
  } finally {
    if (attached) {
      try {
        await chrome.debugger.detach(target);
      } catch (_) {
        // Tab already closed or navigated away: the debugger is gone with it.
      }
    }
  }
}

async function measureAll() {
  if (measuring) return;
  measuring = true;
  try {
    const tabs = (await chrome.tabs.query({})).filter((t) => t.id !== undefined);
    const results = [];
    for (let i = 0; i < tabs.length; i += BATCH_SIZE) {
      const batch = tabs.slice(i, i + BATCH_SIZE);
      results.push(...(await Promise.all(batch.map(measureTab))));
    }
    send({ type: "metrics", measuredAt: Date.now(), results });
  } finally {
    measuring = false;
  }
}

// ---- lifecycle --------------------------------------------------------------------------

chrome.runtime.onStartup.addListener(connect);
chrome.runtime.onInstalled.addListener(connect);
connect();
