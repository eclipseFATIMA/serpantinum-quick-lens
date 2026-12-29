(function () {
  // Close the Quick Lens popup immediately on Escape from anywhere on the page
  window.addEventListener(
    "keydown",
    function (e) {
      if (e.key === "Escape") {
        e.preventDefault();
        e.stopImmediatePropagation();
        try {
          chrome.runtime.sendMessage({ type: "close_lens_window" });
        } catch (err) {
          window.close();
        }
      }
    },
    true
  );

  // Lock overscroll bounce inside the popup card and leave room for the 44px drag header
  const BAR_H = 44;
  const style = document.createElement("style");
  style.textContent =
    "html, body { overscroll-behavior: none !important; }" +
    (window === window.top
      ? "html { scroll-padding-top: " +
        BAR_H +
        "px !important; } body { margin-top: " +
        BAR_H +
        "px !important; }"
      : "");
  (document.head || document.documentElement).appendChild(style);

  // Everything below runs only in the top-level document
  if (window !== window.top) return;

  let cachedDragMode = "native";
  try {
    chrome.runtime.sendMessage({ type: "get_drag_mode" }, function (res) {
      if (res && res.dragMode) cachedDragMode = res.dragMode;
    });
  } catch (err) {}

  function ensureDragBar() {
    if (document.getElementById("ql-drag-bar")) return;
    const host = document.documentElement;
    if (!host) return;

    const bar = document.createElement("div");
    bar.id = "ql-drag-bar";
    bar.setAttribute(
      "style",
      [
        "position: fixed",
        "top: 0",
        "left: 0",
        "right: 0",
        "height: " + BAR_H + "px",
        "z-index: 2147483647",
        "display: flex",
        "align-items: center",
        "justify-content: center",
        "padding: 0 14px",
        "background: #1b1b22",
        "border-bottom: 1px solid rgba(255, 255, 255, 0.09)",
        "user-select: none",
        "-webkit-user-select: none",
        "cursor: grab",
        "box-sizing: border-box",
        "font-family: system-ui, -apple-system, sans-serif",
      ].join(";")
    );

    const title = document.createElement("span");
    title.id = "ql-drag-title";
    title.textContent = "Quick Lens";
    title.setAttribute(
      "style",
      [
        "position: absolute",
        "left: 16px",
        "font-size: 12px",
        "font-weight: 600",
        "letter-spacing: 0.2px",
        "color: rgba(205, 214, 244, 0.72)",
        "pointer-events: none",
      ].join(";")
    );
    bar.appendChild(title);

    const pill = document.createElement("div");
    pill.setAttribute(
      "style",
      [
        "width: 56px",
        "height: 5px",
        "border-radius: 999px",
        "background: rgba(205, 214, 244, 0.45)",
        "pointer-events: none",
      ].join(";")
    );
    bar.appendChild(pill);

    const closeBtn = document.createElement("button");
    closeBtn.type = "button";
    closeBtn.title = "Close (Esc)";
    closeBtn.textContent = "×";
    closeBtn.setAttribute(
      "style",
      [
        "position: absolute",
        "right: 12px",
        "top: 6px",
        "width: 32px",
        "height: 32px",
        "border: none",
        "border-radius: 999px",
        "background: rgba(255, 255, 255, 0.07)",
        "color: rgba(205, 214, 244, 0.90)",
        "font-size: 20px",
        "line-height: 30px",
        "cursor: pointer",
        "display: flex",
        "align-items: center",
        "justify-content: center",
        "padding: 0",
        "transition: background 120ms ease, color 120ms ease",
      ].join(";")
    );
    closeBtn.addEventListener("mouseenter", function () {
      closeBtn.style.background = "rgba(243, 139, 168, 0.24)";
      closeBtn.style.color = "#f38ba8";
    });
    closeBtn.addEventListener("mouseleave", function () {
      closeBtn.style.background = "rgba(255, 255, 255, 0.07)";
      closeBtn.style.color = "rgba(205, 214, 244, 0.90)";
    });
    closeBtn.addEventListener("pointerdown", function (e) {
      e.stopPropagation();
    });
    closeBtn.addEventListener("click", function (e) {
      e.preventDefault();
      e.stopPropagation();
      try {
        chrome.runtime.sendMessage({ type: "close_lens_window" });
      } catch (err) {
        window.close();
      }
    });
    bar.appendChild(closeBtn);

    let dragging = false;
    let grabX = 0;
    let grabY = 0;
    let inFlight = false;
    let pendingDx = 0;
    let pendingDy = 0;

    function flushDelta() {
      if (inFlight || (Math.abs(pendingDx) < 1 && Math.abs(pendingDy) < 1)) return;
      const dx = pendingDx;
      const dy = pendingDy;
      pendingDx = 0;
      pendingDy = 0;
      inFlight = true;
      try {
        chrome.runtime.sendMessage({ type: "drag_step", dx: dx, dy: dy }, function () {
          inFlight = false;
          if (dragging && (Math.abs(pendingDx) >= 1 || Math.abs(pendingDy) >= 1)) {
            flushDelta();
          }
        });
      } catch (err) {
        inFlight = false;
      }
    }

    bar.addEventListener("pointerdown", function (e) {
      if (e.button !== 0 || e.target === closeBtn) return;
      e.preventDefault();
      dragging = true;
      grabX = e.clientX;
      grabY = e.clientY;
      pendingDx = 0;
      pendingDy = 0;
      bar.style.cursor = "grabbing";
      try {
        bar.setPointerCapture(e.pointerId);
      } catch (err) {}
    });

    bar.addEventListener("pointermove", function (e) {
      if (!dragging) return;
      if ((e.buttons & 1) === 0) {
        dragging = false;
        bar.style.cursor = "grab";
        return;
      }
      const dx = e.clientX - grabX;
      const dy = e.clientY - grabY;
      if (cachedDragMode === "native") {
        if (Math.abs(dx) >= 2 || Math.abs(dy) >= 2) {
          dragging = false;
          bar.style.cursor = "grab";
          try {
            bar.releasePointerCapture(e.pointerId);
          } catch (err) {}
          try {
            chrome.runtime.sendMessage({ type: "start_drag" });
          } catch (err) {}
        }
      } else if (cachedDragMode === "delta") {
        if (Math.abs(dx) >= 1 || Math.abs(dy) >= 1) {
          pendingDx = dx;
          pendingDy = dy;
          flushDelta();
        }
      }
    });

    function endDrag(e) {
      if (!dragging) return;
      dragging = false;
      bar.style.cursor = "grab";
      try {
        bar.releasePointerCapture(e.pointerId);
      } catch (err) {}
    }

    bar.addEventListener("pointerup", endDrag);
    bar.addEventListener("pointercancel", endDrag);

    host.appendChild(bar);
  }

  // --- Automatic local image insertion (no third-party upload, no manual Ctrl+V) ---
  function isResultsUrl() {
    const href = location.href;
    const host = location.hostname.toLowerCase();
    const path = location.pathname.toLowerCase();
    const qs = location.search.toLowerCase();
    if (host.includes("google.")) {
      if (path.startsWith("/search") || qs.includes("vsrid=") || qs.includes("lns_surface=") || path.startsWith("/uploadbyurl")) {
        return true;
      }
    }
    if (host.includes("yandex.")) {
      if (path.includes("/search") || qs.includes("rpt=imageview") || qs.includes("cbir_id=")) {
        return true;
      }
    }
    if (host.includes("bing.com")) {
      if (qs.includes("detailv2") || qs.includes("iss=sbi")) {
        return true;
      }
    }
    return false;
  }

  function isUploadLandingUrl() {
    if (isResultsUrl()) return false;
    const host = location.hostname.toLowerCase();
    const path = location.pathname.toLowerCase();
    if (host === "lens.google.com") return true;
    if (host.includes("google.")) return path === "/" || path === "/imghp" || location.search.includes("olud");
    if (host.includes("yandex.")) return path.startsWith("/images");
    if (host.includes("bing.com")) return path.startsWith("/visualsearch") || path.startsWith("/images");
    return false;
  }

  function base64ToFile(base64, mime) {
    const binary = atob(base64);
    const bytes = new Uint8Array(binary.length);
    for (let i = 0; i < binary.length; i++) {
      bytes[i] = binary.charCodeAt(i);
    }
    const ext = mime && mime.includes("png") ? "png" : "jpg";
    return new File([bytes], "capture." + ext, { type: mime || "image/jpeg" });
  }

  function findFileInputs(rootNode) {
    const found = [];
    const seen = new Set();
    function walk(node) {
      if (!node || seen.has(node)) return;
      seen.add(node);
      if (node.querySelectorAll) {
        const inputs = node.querySelectorAll('input[type="file"]');
        for (const inp of inputs) found.push(inp);
        const all = node.querySelectorAll("*");
        for (const el of all) {
          if (el.shadowRoot) walk(el.shadowRoot);
        }
      }
    }
    walk(rootNode || document);
    return found;
  }

  function tryInjectViaFileInput(file) {
    const inputs = findFileInputs(document);
    if (!inputs.length) return false;
    // Prefer image-accepting or known Lens/Yandex/Bing inputs
    inputs.sort(function (a, b) {
      const score = function (el) {
        const name = (el.name || "").toLowerCase();
        const id = (el.id || "").toLowerCase();
        const acc = (el.accept || "").toLowerCase();
        let s = 0;
        if (name === "encoded_image" || name === "upfile" || id === "sb_fileinput") s += 10;
        if (acc.includes("image")) s += 5;
        return s;
      };
      return score(b) - score(a);
    });
    const target = inputs[0];
    try {
      const dt = new DataTransfer();
      dt.items.add(file);
      target.files = dt.files;
      target.dispatchEvent(new Event("input", { bubbles: true }));
      target.dispatchEvent(new Event("change", { bubbles: true }));
      return true;
    } catch (e) {
      return false;
    }
  }

  function tryInjectViaPaste(file) {
    try {
      const dt = new DataTransfer();
      dt.items.add(file);
      const ev = new ClipboardEvent("paste", {
        bubbles: true,
        cancelable: true,
        clipboardData: dt,
      });
      const target = document.activeElement && document.activeElement !== document.body
        ? document.activeElement
        : document.body || document.documentElement;
      if (target) target.dispatchEvent(ev);
      document.dispatchEvent(
        new ClipboardEvent("paste", { bubbles: true, cancelable: true, clipboardData: dt })
      );
      return true;
    } catch (e) {
      return false;
    }
  }

  function tryInjectViaDrop(file) {
    try {
      const dt = new DataTransfer();
      dt.items.add(file);
      const candidates = [
        document.querySelector('[role="dialog"]'),
        document.querySelector('[data-drop-target]'),
        document.querySelector('.cB9M7'),
        document.body,
      ].filter(Boolean);
      const target = candidates[0];
      if (!target) return false;
      target.dispatchEvent(new DragEvent("dragenter", { bubbles: true, cancelable: true, dataTransfer: dt }));
      target.dispatchEvent(new DragEvent("dragover", { bubbles: true, cancelable: true, dataTransfer: dt }));
      target.dispatchEvent(new DragEvent("drop", { bubbles: true, cancelable: true, dataTransfer: dt }));
      return true;
    } catch (e) {
      return false;
    }
  }

  function maybeOpenYandexCameraModal() {
    if (!location.hostname.toLowerCase().includes("yandex.")) return false;
    const btn =
      document.querySelector('button[aria-label*="картинк" i]') ||
      document.querySelector('button[aria-label*="изображен" i]') ||
      document.querySelector('button[aria-label*="image" i]') ||
      document.querySelector('.input__cbir-button button, button.input__cbir-button, .cbir-icon');
    if (btn && typeof btn.click === "function") {
      btn.click();
      return true;
    }
    return false;
  }

  function startAutoInsert() {
    if (isResultsUrl()) {
      try {
        chrome.runtime.sendMessage({ type: "clear_pending_image" });
      } catch (e) {}
      return;
    }
    if (!isUploadLandingUrl()) return;

    try {
      chrome.runtime.sendMessage({ type: "get_pending_image" }, function (res) {
        if (!res || !res.ok || !res.base64) return;
        const file = base64ToFile(res.base64, res.mime);
        let done = false;
        let yandexClicked = false;
        let step = 0;

        function markConsumed() {
          if (done) return;
          done = true;
          try {
            chrome.runtime.sendMessage({ type: "clear_pending_image" });
          } catch (e) {}
        }

        window.addEventListener("beforeunload", markConsumed, { once: true });
        window.addEventListener("pagehide", markConsumed, { once: true });

        function runAttempt() {
          if (done) return;
          if (isResultsUrl()) {
            markConsumed();
            return;
          }
          step++;
          if (step > 8) return;

          // Strategy 1: direct <input type="file"> (works natively across isolated/main worlds)
          const hasInput = tryInjectViaFileInput(file);

          // For Yandex Images, click the camera icon if input[type=file] isn't mounted yet
          if (!hasInput && !yandexClicked) {
            yandexClicked = maybeOpenYandexCameraModal();
          }

          // Strategy 2 & 3 on subsequent attempts if page did not start uploading yet
          if (step >= 2) {
            tryInjectViaPaste(file);
          }
          if (step >= 3) {
            tryInjectViaDrop(file);
          }

          // Wait long enough for an accepted upload to start navigating before retrying
          setTimeout(runAttempt, hasInput ? 1100 : 400);
        }

        function kickOff() {
          // Wait briefly after window.load so Google Wiz / Yandex / Bing JS controllers are hydrated
          setTimeout(runAttempt, 350);
        }

        if (document.readyState === "complete") {
          kickOff();
        } else {
          window.addEventListener("load", kickOff, { once: true });
        }
      });
    } catch (err) {}
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", ensureDragBar, { once: true });
  } else {
    ensureDragBar();
  }
  setTimeout(ensureDragBar, 250);
  setTimeout(ensureDragBar, 1000);
  startAutoInsert();
})();
