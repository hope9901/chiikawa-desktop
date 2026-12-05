const BRIDGE_URL = "http://127.0.0.1:47621/agent/event";

chrome.runtime.onMessage.addListener((msg, _sender, sendResponse) => {
  if (!msg || msg.type !== "CHIIKAWA_EVENT") return;

  fetch(BRIDGE_URL, {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({
      tool: msg.tool || "chatgpt",
      state: msg.state,
      message: msg.message || null
    })
  })
    .then((res) => res.json().catch(() => ({ ok: res.ok })))
    .then((data) => sendResponse({ ok: true, data }))
    .catch((err) => sendResponse({ ok: false, error: String(err) }));

  return true;
});
