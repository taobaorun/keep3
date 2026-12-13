// The only command is a click on the source artwork. Keep page titles, URLs,
// history and the tab list inside the browser. Never guess between players.
let port;
let generation = 0;

async function audible() {
  const tabs = await chrome.tabs.query({audible: true, windowType: "normal"});
  return tabs.filter(t => !t.incognito && !t.discarded && !t.mutedInfo?.muted &&
    Number.isInteger(t.id) && Number.isInteger(t.windowId) && t.id >= 0 && t.windowId >= 0);
}

async function reveal(from, message) {
  if (port !== from || message?.action !== "revealAudible" ||
      !Number.isFinite(message.time) || Math.abs(Date.now() - message.time) > 1250) return;
  const tabs = await audible();
  if (tabs.length !== 1 || port !== from) return;
  const [tab] = tabs;
  const confirmed = await chrome.tabs.get(tab.id);
  if (port !== from || !confirmed.audible || confirmed.incognito ||
      confirmed.windowId !== tab.windowId || confirmed.mutedInfo?.muted ||
      Math.abs(Date.now() - message.time) > 1250) return;
  await chrome.tabs.update(tab.id, {active: true});
  if (port === from) await chrome.windows.update(tab.windowId, {focused: true});
}

async function sync() {
  const revision = ++generation;
  const matches = await audible();
  if (revision !== generation) return;
  if (matches.length !== 1) {
    const old = port;
    port = undefined;
    old?.disconnect();
    return;
  }
  if (port) return;
  const current = chrome.runtime.connectNative("dev.keep3.playing_tab");
  port = current;
  current.onMessage.addListener(message => { reveal(current, message).catch(() => {}); });
  current.onDisconnect.addListener(() => {
    void chrome.runtime.lastError;
    if (port === current) port = undefined;
  });
}

function reconcile() { sync().catch(() => {}); }
chrome.tabs.onUpdated.addListener((_, change) => {
  if ("audible" in change || "mutedInfo" in change) reconcile();
});
chrome.tabs.onRemoved.addListener(reconcile);
chrome.runtime.onStartup.addListener(reconcile);
chrome.runtime.onInstalled.addListener(reconcile);
chrome.action.onClicked.addListener(reconcile);
reconcile();
