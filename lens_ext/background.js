async function loadBridge() {
  try {
    const resp = await fetch(chrome.runtime.getURL("bridge.json"), { cache: "no-store" });
    if (!resp.ok) return null;
    return await resp.json();
  } catch (e) {
    return null;
  }
}

function arrayBufferToBase64(buf) {
  const bytes = new Uint8Array(buf);
  const chunk = 0x8000;
  let binary = "";
  for (let i = 0; i < bytes.length; i += chunk) {
    binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
  }
  return btoa(binary);
}

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg) return;
  if (msg.type === "close_lens_window" && sender.tab && sender.tab.windowId !== undefined) {
    chrome.windows.remove(sender.tab.windowId);
    return;
  }
  if (msg.type === "get_drag_mode") {
    loadBridge().then((cfg) => sendResponse({ dragMode: (cfg && cfg.dragMode) || "none" }));
    return true;
  }
  if (msg.type === "get_pending_image") {
    loadBridge().then(async (cfg) => {
      if (!cfg || !cfg.port || !cfg.token || !cfg.hasPendingImage) {
        sendResponse({ ok: false });
        return;
      }
      try {
        const resp = await fetch("http://127.0.0.1:" + cfg.port + "/pending-image", {
          headers: { "X-Token": String(cfg.token) },
          cache: "no-store",
        });
        if (resp.status !== 200) {
          sendResponse({ ok: false });
          return;
        }
        const mime = resp.headers.get("Content-Type") || "image/jpeg";
        const imageId = resp.headers.get("X-Image-Id") || String(cfg.imageId || "");
        const buf = await resp.arrayBuffer();
        sendResponse({ ok: true, base64: arrayBufferToBase64(buf), mime: mime, imageId: imageId });
      } catch (e) {
        sendResponse({ ok: false });
      }
    });
    return true;
  }
  if (msg.type === "clear_pending_image") {
    loadBridge().then((cfg) => {
      if (!cfg || !cfg.port || !cfg.token) return;
      fetch("http://127.0.0.1:" + cfg.port + "/clear-pending-image", {
        method: "POST",
        headers: { "X-Token": String(cfg.token) },
      }).catch(() => {});
    });
    return;
  }
  if (msg.type === "start_drag") {
    loadBridge().then((cfg) => {
      if (!cfg || !cfg.port || !cfg.token) return;
      fetch("http://127.0.0.1:" + cfg.port + "/drag", {
        method: "POST",
        headers: { "X-Token": String(cfg.token) },
      }).catch(() => {});
    });
    return;
  }
  if (msg.type === "drag_step") {
    loadBridge().then((cfg) => {
      if (!cfg || !cfg.port || !cfg.token) {
        sendResponse({ ok: false });
        return;
      }
      fetch("http://127.0.0.1:" + cfg.port + "/drag-step", {
        method: "POST",
        headers: {
          "X-Token": String(cfg.token),
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ dx: Number(msg.dx || 0), dy: Number(msg.dy || 0) }),
      })
        .then(() => sendResponse({ ok: true }))
        .catch(() => sendResponse({ ok: false }));
    });
    return true;
  }
});
