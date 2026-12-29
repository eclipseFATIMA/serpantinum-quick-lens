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

  // Inject a spacious 44px top drag bar so the floating Lens window is easy to grab & close on every WM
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

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", ensureDragBar, { once: true });
  } else {
    ensureDragBar();
  }
  setTimeout(ensureDragBar, 250);
  setTimeout(ensureDragBar, 1000);
})();
