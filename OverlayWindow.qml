import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import qs.sdk
import "LensHelpers.js" as Helpers

PluginWindow {
    id: root

    layer: "overlay"
    keyboardFocus: true
    exclusiveZone: -1
    exclusionMode: ExclusionMode.Ignore
    WlrLayershell.exclusionMode: ExclusionMode.Ignore
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

    anchors {
        top: true
        bottom: true
        left: true
        right: true
    }

    readonly property var mainObj: plugin ? plugin.main : null
    readonly property var themeObj: plugin ? plugin.theme : null
    readonly property real radiusVal: themeObj ? themeObj.borderRadius : 16
    readonly property string screenName: root.screen ? String(root.screen.name || "") : ""
    readonly property string imgPath: mainObj ? mainObj.frozenPathForScreen(screenName) : ""
    readonly property int seq: mainObj ? mainObj.freezeSeq : 0
    readonly property var words: mainObj ? mainObj.wordsForScreen(screenName) : []

    readonly property bool isWorking: !!(mainObj && mainObj.overlayWorking)
    readonly property string qrResult: mainObj ? String(mainObj.overlayQrText || "") : ""
    readonly property bool isTranslating: !!(mainObj && mainObj.translating)
    readonly property string translatedText: mainObj ? String(mainObj.translatedText || "") : ""
    readonly property string translatedSrc: mainObj ? String(mainObj.translatedSrcLang || "") : ""
    readonly property string translatedDst: mainObj ? String(mainObj.translatedDstLang || "") : ""
    readonly property string translateErr: mainObj ? String(mainObj.translateError || "") : ""
    readonly property bool hasTranslatePanel: root.selectedLiveText !== "" && !root.drawing && !root.hasFrame && (root.isTranslating || root.translatedText !== "" || root.translateErr !== "")
    property string circleMode: mainObj ? mainObj.activeMode : "visual"

    // Freehand circling state (no frame while drawing)
    property bool drawing: false
    property var strokePoints: []
    property real strokeOpacity: 0.0

    // Post-release rounded white corner-bracket frame
    property bool hasFrame: false
    property real frameOpacity: 0.0
    property real frameScale: 1.0
    property real selX: 0
    property real selY: 0
    property real selW: 0
    property real selH: 0

    // Draggable corner handle state
    property string draggingCorner: ""

    // Live Text word selection (double-click word, triple-click line, drag or handles -> Ctrl+C)
    property int hoveredWordIdx: -1
    property bool textSelecting: false
    property string draggingTextHandle: ""
    property int textAnchorIdx: -1
    property var selectedWordIds: []
    property string selectedLiveText: ""
    property real liveSelMinX: 0
    property real liveSelMinY: 0
    property real liveSelMaxX: 0
    property real liveSelMaxY: 0

    property string toastMessage: ""
    property bool toastIsError: false

    // Silky multi-stage Circle-to-Search animation properties
    property real introProgress: 0.0     // 0 -> 1 over 1350ms (aurora wave + sparkles)
    property real dimProgress: 0.0       // 0 -> 1 over 540ms (smooth vignette & screen settle)
    property real uiEnter: 0.0           // 0 -> 1 over 680ms (staggered bottom capsule & close button)
    property real exitOpacity: 1.0       // 1 -> 0 over 150ms on graceful close
    property bool closing: false
    property real loadSweep: 0.0
    property real auroraBreath: 0.0      // Subtle GPU-only ambient edge breathing
    property int _focusRetries: 0

    readonly property var _translateLangs: [
        { code: "ru", label: "Русский" },
        { code: "en", label: "English" },
        { code: "uk", label: "Українська" },
        { code: "de", label: "Deutsch" },
        { code: "fr", label: "Français" },
        { code: "es", label: "Español" },
        { code: "it", label: "Italiano" },
        { code: "pl", label: "Polski" },
        { code: "pt", label: "Português" },
        { code: "tr", label: "Türkçe" },
        { code: "ja", label: "日本語" },
        { code: "ko", label: "한국어" },
        { code: "zh-CN", label: "中文" }
    ]

    // Deterministic 4-point sparkles scattered across the screen for the Circle-to-Search sweep
    readonly property var _sparkles: [
        { x: 0.14, y: 0.82, s: 10, d: 0.04, c: 0 },
        { x: 0.28, y: 0.74, s: 14, d: 0.10, c: 1 },
        { x: 0.44, y: 0.86, s: 9,  d: 0.06, c: 2 },
        { x: 0.62, y: 0.78, s: 15, d: 0.09, c: 0 },
        { x: 0.78, y: 0.84, s: 11, d: 0.05, c: 3 },
        { x: 0.88, y: 0.70, s: 10, d: 0.14, c: 1 },
        { x: 0.10, y: 0.58, s: 13, d: 0.18, c: 2 },
        { x: 0.24, y: 0.50, s: 16, d: 0.23, c: 0 },
        { x: 0.39, y: 0.60, s: 11, d: 0.19, c: 3 },
        { x: 0.54, y: 0.52, s: 15, d: 0.24, c: 1 },
        { x: 0.71, y: 0.58, s: 12, d: 0.20, c: 2 },
        { x: 0.85, y: 0.48, s: 14, d: 0.26, c: 0 },
        { x: 0.18, y: 0.34, s: 12, d: 0.32, c: 1 },
        { x: 0.33, y: 0.28, s: 15, d: 0.36, c: 0 },
        { x: 0.49, y: 0.36, s: 10, d: 0.31, c: 3 },
        { x: 0.64, y: 0.30, s: 14, d: 0.35, c: 2 },
        { x: 0.80, y: 0.32, s: 11, d: 0.34, c: 1 },
        { x: 0.91, y: 0.24, s: 9,  d: 0.40, c: 0 },
        { x: 0.12, y: 0.16, s: 11, d: 0.44, c: 2 },
        { x: 0.42, y: 0.14, s: 13, d: 0.46, c: 0 },
        { x: 0.69, y: 0.15, s: 12, d: 0.45, c: 3 },
        { x: 0.26, y: 0.19, s: 9,  d: 0.42, c: 1 }
    ]

    function _colorRgba(col, alpha) {
        var c = Qt.color(col);
        return "rgba(" + Math.round(c.r * 255) + "," + Math.round(c.g * 255) + "," + Math.round(c.b * 255) + "," + alpha.toFixed(3) + ")";
    }

    function requestClose() {
        if (closing) return;
        closing = true;
        if (mainObj) mainObj.cancelActiveAction();
        closeAnim.restart();
    }

    Timer {
        id: focusRetryTimer
        interval: 50
        repeat: true
        onTriggered: {
            if (typeof root.requestActivate === "function") root.requestActivate();
            keyHandler.forceActiveFocus();
            root._focusRetries++;
            if (keyHandler.activeFocus || root._focusRetries >= 5) {
                stop();
            }
        }
    }

    function acquireOverlayFocus() {
        _focusRetries = 0;
        if (typeof root.requestActivate === "function") root.requestActivate();
        keyHandler.forceActiveFocus();
        focusRetryTimer.restart();
    }

    // Master silky intro choreography
    ParallelAnimation {
        id: introAnim

        NumberAnimation {
            target: root
            property: "dimProgress"
            from: 0.0
            to: 1.0
            duration: 540
            easing.type: Easing.OutCubic
        }

        NumberAnimation {
            target: root
            property: "introProgress"
            from: 0.0
            to: 1.0
            duration: 1350
            easing.type: Easing.OutCubic
        }

        SequentialAnimation {
            PauseAnimation { duration: 110 }
            NumberAnimation {
                target: root
                property: "uiEnter"
                from: 0.0
                to: 1.0
                duration: 680
                easing.type: Easing.OutQuint
            }
        }
    }

    // Graceful fast exit fade
    ParallelAnimation {
        id: closeAnim
        NumberAnimation {
            target: root
            property: "exitOpacity"
            to: 0.0
            duration: 150
            easing.type: Easing.OutCubic
        }
        NumberAnimation {
            target: root
            property: "uiEnter"
            to: 0.0
            duration: 140
            easing.type: Easing.InCubic
        }
        onFinished: {
            root.closing = false;
            root.exitOpacity = 1.0;
            if (mainObj) mainObj.closeOverlay();
            else root.close();
        }
    }

    // Subtle GPU-only ambient edge glow breathing while overlay stays open
    SequentialAnimation {
        running: root.visible && !root.closing
        loops: Animation.Infinite
        NumberAnimation { target: root; property: "auroraBreath"; from: 0.0; to: 1.0; duration: 2800; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "auroraBreath"; from: 1.0; to: 0.0; duration: 2800; easing.type: Easing.InOutSine }
    }

    NumberAnimation {
        id: strokeFadeAnim
        target: root
        property: "strokeOpacity"
        to: 0.0
        duration: 300
        easing.type: Easing.OutCubic
        onFinished: {
            if (!root.drawing) {
                root.strokePoints = [];
                drawCanvas.requestPaint();
            }
        }
    }

    ParallelAnimation {
        id: frameRevealAnim
        NumberAnimation {
            target: root
            property: "frameOpacity"
            from: 0.0
            to: 1.0
            duration: 340
            easing.type: Easing.OutQuint
        }
        NumberAnimation {
            target: root
            property: "frameScale"
            from: 1.07
            to: 1.0
            duration: 400
            easing.type: Easing.OutBack
        }
    }

    SequentialAnimation {
        loops: Animation.Infinite
        running: root.isWorking
        NumberAnimation { target: root; property: "loadSweep"; from: 0.0; to: 1.0; duration: 850; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "loadSweep"; from: 1.0; to: 0.0; duration: 850; easing.type: Easing.InOutSine }
    }

    Timer {
        id: toastTimer
        interval: 1850
        repeat: false
        onTriggered: root.toastMessage = ""
    }

    function showToast(msg, isError) {
        toastMessage = msg;
        toastIsError = !!isError;
        toastTimer.restart();
    }

    function clearLiveTextSelection() {
        textSelecting = false;
        draggingTextHandle = "";
        textAnchorIdx = -1;
        selectedWordIds = [];
        selectedLiveText = "";
        if (mainObj) mainObj.clearTranslation();
        drawCanvas.requestPaint();
    }

    function resetSelection() {
        drawing = false;
        draggingCorner = "";
        strokePoints = [];
        strokeOpacity = 0.0;
        hasFrame = false;
        frameOpacity = 0.0;
        frameScale = 1.0;
        selX = 0; selY = 0; selW = 0; selH = 0;
        clearLiveTextSelection();
        if (mainObj) mainObj.cancelActiveAction();
        drawCanvas.requestPaint();
    }

    function _playIntro() {
        closing = false;
        exitOpacity = 1.0;
        dimProgress = 0.0;
        introProgress = 0.0;
        uiEnter = 0.0;
        introAnim.restart();
    }

    function _wordAt(px, py) {
        if (!words || words.length === 0 || width <= 0 || height <= 0) return -1;
        var pad = 4;
        for (var i = 0; i < words.length; i++) {
            var w = words[i];
            if (px >= w.rx * width - pad && px <= (w.rx + w.rw) * width + pad &&
                py >= w.ry * height - pad && py <= (w.ry + w.rh) * height + pad) {
                return i;
            }
        }
        return -1;
    }

    function _handleHit(px, py) {
        if (!selectedWordIds || selectedWordIds.length === 0 || !words || words.length === 0) return "";
        var firstW = words[selectedWordIds[0]];
        var lastW = words[selectedWordIds[selectedWordIds.length - 1]];
        var r = 16;
        if (firstW) {
            var fx = firstW.rx * width - 2;
            var fy = (firstW.ry + firstW.rh) * height + 5;
            if ((px - fx) * (px - fx) + (py - fy) * (py - fy) <= r * r) return "start";
        }
        if (lastW) {
            var lx = (lastW.rx + lastW.rw) * width + 2;
            var ly = (lastW.ry + lastW.rh) * height + 5;
            if ((px - lx) * (px - lx) + (py - ly) * (py - ly) <= r * r) return "end";
        }
        return "";
    }

    function _nearestWord(px, py) {
        if (!words || words.length === 0 || width <= 0 || height <= 0) return -1;
        var best = -1;
        var bestScore = 1e12;
        for (var i = 0; i < words.length; i++) {
            var w = words[i];
            var x1 = w.rx * width, x2 = (w.rx + w.rw) * width;
            var y1 = w.ry * height, y2 = (w.ry + w.rh) * height;
            var dx = (px < x1) ? (x1 - px) : (px > x2 ? (px - x2) : 0);
            var dy = (py < y1) ? (y1 - py) : (py > y2 ? (py - y2) : 0);
            var score = dx * dx + (dy * 1.6) * (dy * 1.6);
            if (score < bestScore) { bestScore = score; best = i; }
        }
        return bestScore < 140 * 140 ? best : -1;
    }

    function _setSelectedRange(idxA, idxB) {
        if (idxA < 0 || idxB < 0 || !words || idxA >= words.length || idxB >= words.length) return;
        var wA = words[idxA];
        var wB = words[idxB];

        var lineMap = {};
        var allLines = [];
        for (var i = 0; i < words.length; i++) {
            var wi = words[i];
            var lKey = (wi.lineIdx !== undefined) ? wi.lineIdx : i;
            var lm = lineMap[lKey];
            if (!lm) {
                lm = {
                    lineIdx: lKey,
                    paraIdx: (wi.paraIdx !== undefined) ? wi.paraIdx : -1,
                    left: wi.rx,
                    right: wi.rx + wi.rw,
                    top: wi.ry,
                    bottom: wi.ry + wi.rh,
                    cy: wi.ry + wi.rh * 0.5,
                    h: wi.rh,
                    indices: []
                };
                lineMap[lKey] = lm;
                allLines.push(lm);
            }
            if (wi.rx < lm.left) lm.left = wi.rx;
            if (wi.rx + wi.rw > lm.right) lm.right = wi.rx + wi.rw;
            if (wi.ry < lm.top) lm.top = wi.ry;
            if (wi.ry + wi.rh > lm.bottom) lm.bottom = wi.ry + wi.rh;
            lm.cy = (lm.top + lm.bottom) * 0.5;
            lm.h = Math.max(lm.h, wi.rh);
            lm.indices.push(i);
        }

        var lA = (wA.lineIdx !== undefined) ? lineMap[wA.lineIdx] : null;
        var lB = (wB.lineIdx !== undefined) ? lineMap[wB.lineIdx] : null;
        var ay = lA ? lA.cy : (wA.ry + wA.rh * 0.5);
        var by = lB ? lB.cy : (wB.ry + wB.rh * 0.5);
        var rowTol = Math.max(wA.rh, wB.rh, 14 / Math.max(1, height)) * 0.72;

        if (Math.abs(ay - by) <= rowTol) {
            var minX = Math.min(wA.rx, wB.rx) - 0.002;
            var maxX = Math.max(wA.rx + wA.rw, wB.rx + wB.rw) + 0.002;
            var midY = (ay + by) * 0.5;
            var singleIds = [];
            for (var s = 0; s < words.length; s++) {
                var ws = words[s];
                var scx = ws.rx + ws.rw * 0.5;
                var scy = ws.ry + ws.rh * 0.5;
                if (Math.abs(scy - midY) <= rowTol && scx >= minX && scx <= maxX) {
                    singleIds.push(s);
                }
            }
            singleIds.sort(function(u, v) { return words[u].rx - words[v].rx; });
            _applySelectedWordIndices(singleIds.length > 0 ? singleIds : [idxA]);
            return;
        }

        var aFirst = ay < by;
        var startW = aFirst ? wA : wB;
        var endW = aFirst ? wB : wA;
        var startY = aFirst ? ay : by;
        var endY = aFirst ? by : ay;
        var pA = (wA.paraIdx !== undefined) ? wA.paraIdx : -1;
        var pB = (wB.paraIdx !== undefined) ? wB.paraIdx : -1;

        var colMin = Math.min(wA.rx, wB.rx);
        var colMax = Math.max(wA.rx + wA.rw, wB.rx + wB.rw);
        for (var c = 0; c < allLines.length; c++) {
            var cl = allLines[c];
            if ((pA >= 0 && cl.paraIdx === pA) || (pB >= 0 && cl.paraIdx === pB)) {
                if (cl.left < colMin) colMin = cl.left;
                if (cl.right > colMax) colMax = cl.right;
            }
        }

        for (var pass = 0; pass < 2; pass++) {
            for (var e = 0; e < allLines.length; e++) {
                var el = allLines[e];
                if (el.cy < startY - rowTol || el.cy > endY + rowTol) continue;
                var eov = Math.min(el.right, colMax) - Math.max(el.left, colMin);
                var elW = Math.max(0.0005, el.right - el.left);
                if (eov > 0 && (eov / elW) >= 0.30) {
                    if (el.left < colMin) colMin = el.left;
                    if (el.right > colMax) colMax = el.right;
                }
            }
        }

        var selectedLines = [];
        for (var k = 0; k < allLines.length; k++) {
            var ln = allLines[k];
            if (ln.cy < startY - rowTol || ln.cy > endY + rowTol) continue;
            var ov = Math.min(ln.right, colMax) - Math.max(ln.left, colMin);
            var lnW = Math.max(0.0005, ln.right - ln.left);
            var isEndpoint = (lA && ln.lineIdx === lA.lineIdx) || (lB && ln.lineIdx === lB.lineIdx);
            if (!isEndpoint && !(ov > 0 && (ov / lnW) >= 0.25)) continue;
            selectedLines.push(ln);
        }

        selectedLines.sort(function(u, v) {
            var tol = Math.max(u.h, v.h, rowTol) * 0.65;
            if (Math.abs(u.cy - v.cy) > tol) return u.cy - v.cy;
            return u.left - v.left;
        });

        var ids = [];
        for (var li = 0; li < selectedLines.length; li++) {
            var curLn = selectedLines[li];
            var sortedIdx = curLn.indices.slice().sort(function(u, v) { return words[u].rx - words[v].rx; });
            var onStartRow = Math.abs(curLn.cy - startY) <= rowTol;
            var onEndRow = Math.abs(curLn.cy - endY) <= rowTol;
            for (var wi2 = 0; wi2 < sortedIdx.length; wi2++) {
                var idx = sortedIdx[wi2];
                var ww = words[idx];
                var wcx = ww.rx + ww.rw * 0.5;
                if (onStartRow && wcx < startW.rx - 0.002) continue;
                if (onEndRow && wcx > endW.rx + endW.rw + 0.002) continue;
                ids.push(idx);
            }
        }
        _applySelectedWordIndices(ids.length > 0 ? ids : [idxA]);
    }

    function _selectWordLine(idx) {
        if (idx < 0 || !words || idx >= words.length) return;
        var w0 = words[idx];
        var row = [];
        if (w0.lineIdx !== undefined) {
            for (var i = 0; i < words.length; i++) {
                if (words[i].lineIdx === w0.lineIdx) row.push(i);
            }
        } else {
            var targetY = (w0.ry + w0.rh * 0.5) * height;
            var tol = Math.max(w0.rh * height, 14) * 0.85;
            for (var j = 0; j < words.length; j++) {
                var cy = (words[j].ry + words[j].rh * 0.5) * height;
                if (Math.abs(cy - targetY) <= tol) row.push(j);
            }
            row.sort(function(a, b) { return words[a].rx - words[b].rx; });
        }
        _applySelectedWordIndices(row.length > 0 ? row : [idx]);
    }

    function _applySelectedWordIndices(ids) {
        selectedWordIds = ids;
        if (!ids || ids.length === 0) {
            selectedLiveText = "";
            drawCanvas.requestPaint();
            return;
        }
        var minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
        var out = "";
        var prevCy = -1e9;
        var prevH = 0;
        for (var i = 0; i < ids.length; i++) {
            var w = words[ids[i]];
            if (!w) continue;
            var x1 = w.rx * width;
            var y1 = w.ry * height;
            var x2 = (w.rx + w.rw) * width;
            var y2 = (w.ry + w.rh) * height;
            var cy = (y1 + y2) * 0.5;
            var wh = y2 - y1;
            if (x1 < minX) minX = x1;
            if (y1 < minY) minY = y1;
            if (x2 > maxX) maxX = x2;
            if (y2 > maxY) maxY = y2;
            if (i > 0) {
                var sameRow = Math.abs(cy - prevCy) <= Math.max(wh, prevH, 12) * 0.72;
                out += sameRow ? " " : "\n";
            }
            out += w.text;
            prevCy = cy;
            prevH = wh;
        }
        liveSelMinX = minX; liveSelMinY = minY;
        liveSelMaxX = maxX; liveSelMaxY = maxY;
        var nextTxt = out.trim();
        if (nextTxt !== selectedLiveText && mainObj) mainObj.clearTranslation();
        selectedLiveText = nextTxt;
        drawCanvas.requestPaint();
    }

    function copyCurrentSelection() {
        var toCopy = "";
        if (selectedLiveText !== "") toCopy = selectedLiveText;
        else if (qrResult !== "") toCopy = qrResult;
        if (toCopy !== "" && mainObj) {
            mainObj.recordLiveTextCopy(toCopy);
            showToast(plugin ? plugin.t("popup.copied", "Copied!") : "Copied!");
            return true;
        }
        return false;
    }

    function _triggerAnalyzeForFrame() {
        if (!mainObj || !hasFrame || width <= 0 || height <= 0) return;
        mainObj.runFloatingLensSelection(
            root.screenName,
            root.circleMode,
            selX / width,
            selY / height,
            selW / width,
            selH / height,
            function(ok, info) {
                if (!ok) {
                    root.showToast(info || (plugin ? plugin.t("error.failed", "Recognition failed.") : "Recognition failed."), true);
                } else if (info === "ocr") {
                    root.showToast(plugin ? plugin.t("popup.copied", "Copied!") : "Copied!", false);
                }
            }
        );
    }

    function _cornerHit(px, py) {
        if (!hasFrame) return "";
        var r = 22;
        if (Math.abs(px - selX) <= r && Math.abs(py - selY) <= r) return "tl";
        if (Math.abs(px - (selX + selW)) <= r && Math.abs(py - selY) <= r) return "tr";
        if (Math.abs(px - selX) <= r && Math.abs(py - (selY + selH)) <= r) return "bl";
        if (Math.abs(px - (selX + selW)) <= r && Math.abs(py - (selY + selH)) <= r) return "br";
        return "";
    }

    function _cycleOcrLang() {
        if (!mainObj || !mainObj.availableLangs || mainObj.availableLangs.length <= 1) return;
        var list = mainObj.availableLangs;
        var cur = list.indexOf(mainObj.ocrLang);
        var next = list[(cur + 1) % list.length];
        mainObj.setOcrLang(next);
        var lbl = plugin ? plugin.t("popup.ocrLang", "OCR language") : "OCR language";
        showToast(lbl + ": " + Helpers.langLabel(next), false);
    }

    onSeqChanged: {
        resetSelection();
        if (mainObj) circleMode = mainObj.activeMode || "visual";
        _playIntro();
        acquireOverlayFocus();
    }

    onStrokeOpacityChanged: drawCanvas.requestPaint()
    onFrameOpacityChanged: drawCanvas.requestPaint()
    onFrameScaleChanged: drawCanvas.requestPaint()
    onIntroProgressChanged: drawCanvas.requestPaint()
    onDimProgressChanged: drawCanvas.requestPaint()
    onLoadSweepChanged: if (root.isWorking && root.hasFrame) drawCanvas.requestPaint()
    onWordsChanged: drawCanvas.requestPaint()

    Component.onCompleted: {
        _playIntro();
        acquireOverlayFocus();
    }

    // Escape immediately cancels any running search and smoothly closes overlay
    Shortcut {
        sequence: "Escape"
        context: Qt.ApplicationShortcut
        onActivated: root.requestClose()
    }

    Shortcut {
        sequences: [StandardKey.Copy]
        context: Qt.ApplicationShortcut
        enabled: !quickSearchField.hasFocus
        onActivated: root.copyCurrentSelection()
    }

    Item {
        id: keyHandler
        anchors.fill: parent
        focus: true
        opacity: root.exitOpacity

        Keys.onEscapePressed: root.requestClose()

        Keys.onPressed: function(ev) {
            if ((ev.modifiers & Qt.ControlModifier) && ev.key === Qt.Key_C) {
                if (!quickSearchField.hasFocus) {
                    if (root.copyCurrentSelection()) ev.accepted = true;
                }
            }
        }

        // Exact 1:1 frozen desktop screenshot with subtle camera-focus settle
        Image {
            id: frozenImg
            anchors.fill: parent
            source: root.imgPath !== "" ? ("file://" + root.imgPath + "?v=" + root.seq) : ""
            cache: false
            asynchronous: false
            fillMode: Image.Stretch
            smooth: true
            scale: 1.0 + (1.0 - root.dimProgress) * 0.012
        }

        // GPU-accelerated subtle ambient edge aurora (0% CPU when idle, silky 144Hz breathing)
        Item {
            anchors.fill: parent
            opacity: root.dimProgress * (root.hasFrame ? 0.35 : 1.0)
            Behavior on opacity { NumberAnimation { duration: 300; easing.type: Easing.OutCubic } }

            // Bottom ambient glow
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: Math.round(parent.height * 0.16)
                opacity: 0.18 + 0.12 * root.auroraBreath
                gradient: Gradient {
                    GradientStop { position: 0.0; color: "transparent" }
                    GradientStop { position: 1.0; color: themeObj ? themeObj.blue : "#89b4fa" }
                }
            }

            // Top ambient glow
            Rectangle {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: Math.round(parent.height * 0.12)
                opacity: 0.12 + 0.10 * (1.0 - root.auroraBreath)
                gradient: Gradient {
                    GradientStop { position: 0.0; color: themeObj ? themeObj.mauve : "#cba6f7" }
                    GradientStop { position: 1.0; color: "transparent" }
                }
            }

            // Left ambient edge
            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                width: Math.round(parent.width * 0.08)
                opacity: 0.12 + 0.08 * root.auroraBreath
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: themeObj ? themeObj.teal : "#94e2d5" }
                    GradientStop { position: 1.0; color: "transparent" }
                }
            }

            // Right ambient edge
            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: Math.round(parent.width * 0.08)
                opacity: 0.12 + 0.08 * (1.0 - root.auroraBreath)
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: "transparent" }
                    GradientStop { position: 1.0; color: themeObj ? themeObj.sapphire : "#74c7ec" }
                }
            }
        }

        // Circle-to-Search Aurora Sweep + Sparkles + Frame + Live Text Canvas
        Canvas {
            id: drawCanvas
            anchors.fill: parent

            onPaint: {
                var ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);

                var cBlue = root.themeObj ? root.themeObj.blue : "#89b4fa";
                var cMauve = root.themeObj ? root.themeObj.mauve : "#cba6f7";
                var cTeal = root.themeObj ? root.themeObj.teal : "#94e2d5";
                var cSapphire = root.themeObj ? root.themeObj.sapphire : "#74c7ec";
                var palette = [cBlue, cMauve, cTeal, cSapphire];

                // Smoothly settled dim scrim
                var baseDim = 0.19 * root.dimProgress;
                var dimAlpha = root.hasFrame ? (baseDim + 0.34 * root.frameOpacity) : baseDim;
                ctx.fillStyle = "rgba(12, 15, 24, " + dimAlpha.toFixed(3) + ")";
                ctx.fillRect(0, 0, width, height);

                // --- Multi-layered Circle-to-Search Entrance Sweep & Sparkles ---
                if (root.introProgress > 0.001 && root.introProgress < 0.999) {
                    var p = root.introProgress;
                    // Smooth bell-shaped envelope: quick velvety rise, long silky tail
                    var rise = Math.min(1.0, p / 0.18);
                    var fall = Math.max(0.0, 1.0 - Math.pow(p, 1.35));
                    var env = rise * fall;

                    ctx.save();
                    // 1. Expanding aurora wave rising from bottom-center across the screen
                    var waveCy = height * (1.18 - p * 1.48);
                    var waveBand = Math.max(width, height) * 0.42;
                    var waveGrad = ctx.createLinearGradient(0, waveCy - waveBand, 0, waveCy + waveBand);
                    waveGrad.addColorStop(0.0, "rgba(255,255,255,0.0)");
                    waveGrad.addColorStop(0.32, root._colorRgba(cTeal, env * 0.20));
                    waveGrad.addColorStop(0.50, root._colorRgba(cBlue, env * 0.34));
                    waveGrad.addColorStop(0.68, root._colorRgba(cMauve, env * 0.26));
                    waveGrad.addColorStop(1.0, "rgba(255,255,255,0.0)");
                    ctx.fillStyle = waveGrad;
                    ctx.fillRect(0, 0, width, height);

                    // 2. Soft luminous crescent crest riding the wavefront
                    var crestGrad = ctx.createRadialGradient(
                        width * 0.5, waveCy + height * 0.10, Math.min(width, height) * 0.05,
                        width * 0.5, waveCy + height * 0.10, Math.max(width, height) * 0.68
                    );
                    crestGrad.addColorStop(0.0, "rgba(255,255,255," + (env * 0.22).toFixed(3) + ")");
                    crestGrad.addColorStop(0.42, root._colorRgba(cSapphire, env * 0.22));
                    crestGrad.addColorStop(0.76, root._colorRgba(cMauve, env * 0.14));
                    crestGrad.addColorStop(1.0, "rgba(255,255,255,0.0)");
                    ctx.fillStyle = crestGrad;
                    ctx.fillRect(0, 0, width, height);

                    // 3. Perimeter chromatic bloom during entrance
                    var edgeEnv = Math.sin(Math.min(1.0, p / 0.22) * Math.PI * 0.5) * Math.pow(1.0 - p, 0.9);
                    var edgeGrad = ctx.createRadialGradient(
                        width * 0.5, height * 0.5, Math.min(width, height) * 0.22,
                        width * 0.5, height * 0.5, Math.max(width, height) * 0.72
                    );
                    edgeGrad.addColorStop(0.0, "rgba(0,0,0,0.0)");
                    edgeGrad.addColorStop(0.68, root._colorRgba(cBlue, edgeEnv * 0.18));
                    edgeGrad.addColorStop(0.88, root._colorRgba(cMauve, edgeEnv * 0.30));
                    edgeGrad.addColorStop(1.0, root._colorRgba(cTeal, edgeEnv * 0.42));
                    ctx.fillStyle = edgeGrad;
                    ctx.fillRect(0, 0, width, height);

                    // 4. Shimmering 4-point sparkles blooming along the sweep
                    var spList = root._sparkles;
                    for (var spIdx = 0; spIdx < spList.length; spIdx++) {
                        var sp = spList[spIdx];
                        var localT = (p - sp.d) / 0.48;
                        if (localT <= 0.0 || localT >= 1.0) continue;
                        var spAlpha = Math.sin(localT * Math.PI);
                        spAlpha = spAlpha * spAlpha;
                        var spScale = 0.45 + 0.75 * Math.sin(localT * Math.PI);
                        var sx = sp.x * width;
                        var sy = sp.y * height - localT * 18.0;
                        var sr = sp.s * spScale;
                        var col = palette[sp.c % palette.length];

                        // Soft halo behind star
                        ctx.save();
                        ctx.translate(sx, sy);
                        ctx.rotate(localT * 0.35);
                        var halo = ctx.createRadialGradient(0, 0, 0, 0, 0, sr * 1.8);
                        halo.addColorStop(0.0, root._colorRgba(col, spAlpha * 0.55));
                        halo.addColorStop(1.0, "rgba(255,255,255,0.0)");
                        ctx.fillStyle = halo;
                        ctx.beginPath();
                        ctx.arc(0, 0, sr * 1.8, 0, Math.PI * 2);
                        ctx.fill();

                        // Crisp 4-point star
                        ctx.fillStyle = "rgba(255,255,255," + (spAlpha * 0.92).toFixed(3) + ")";
                        _drawStar4(ctx, 0, 0, sr);
                        ctx.restore();
                    }
                    ctx.restore();
                }

                // --- Post-release rounded white corner-bracket frame ---
                if (root.hasFrame && root.selW > 4 && root.selH > 4 && root.frameOpacity > 0.01) {
                    var sc = root.frameScale;
                    var cx = root.selX + root.selW * 0.5;
                    var cy = root.selY + root.selH * 0.5;
                    var bw = root.selW * sc;
                    var bh = root.selH * sc;
                    var bx = cx - bw * 0.5;
                    var by = cy - bh * 0.5;
                    var rad = Math.min(20, bw / 4, bh / 4);

                    ctx.save();
                    ctx.globalCompositeOperation = "destination-out";
                    ctx.globalAlpha = root.frameOpacity;
                    ctx.beginPath();
                    ctx.moveTo(bx + rad, by);
                    ctx.lineTo(bx + bw - rad, by);
                    ctx.quadraticCurveTo(bx + bw, by, bx + bw, by + rad);
                    ctx.lineTo(bx + bw, by + bh - rad);
                    ctx.quadraticCurveTo(bx + bw, by + bh, bx + bw - rad, by + bh);
                    ctx.lineTo(bx + rad, by + bh);
                    ctx.quadraticCurveTo(bx, by + bh, bx, by + bh - rad);
                    ctx.lineTo(bx, by + rad);
                    ctx.quadraticCurveTo(bx, by, bx + rad, by);
                    ctx.closePath();
                    ctx.fill();
                    ctx.restore();

                    var arm = Math.min(30, bw * 0.28, bh * 0.28);
                    ctx.save();
                    ctx.lineCap = "round";
                    ctx.lineJoin = "round";

                    // Soft accent glow around brackets while analyzing
                    if (root.isWorking) {
                        var glowGrad = ctx.createLinearGradient(
                            bx + bw * (root.loadSweep - 0.3), by,
                            bx + bw * (root.loadSweep + 0.5), by + bh
                        );
                        glowGrad.addColorStop(0.0, root._colorRgba(cBlue, 0.55));
                        glowGrad.addColorStop(0.5, root._colorRgba(cMauve, 0.65));
                        glowGrad.addColorStop(1.0, root._colorRgba(cTeal, 0.55));
                        ctx.strokeStyle = glowGrad;
                        ctx.lineWidth = 11.0;
                        ctx.globalAlpha = root.frameOpacity * 0.65;
                        _drawCorners(ctx, bx, by, bw, bh, rad, arm);
                    }

                    ctx.strokeStyle = "rgba(0, 0, 0, 0.36)";
                    ctx.lineWidth = 7.5;
                    ctx.globalAlpha = root.frameOpacity;
                    _drawCorners(ctx, bx, by, bw, bh, rad, arm);

                    ctx.strokeStyle = "#ffffff";
                    ctx.lineWidth = 4.2;
                    ctx.globalAlpha = root.frameOpacity;
                    _drawCorners(ctx, bx, by, bw, bh, rad, arm);
                    ctx.restore();
                }

                // --- Hovered OCR word subtle highlight ---
                if (!root.drawing && root.hoveredWordIdx >= 0 && root.hoveredWordIdx < root.words.length) {
                    var hw = root.words[root.hoveredWordIdx];
                    ctx.save();
                    ctx.fillStyle = root._colorRgba(cBlue, 0.20);
                    ctx.fillRect(hw.rx * width - 2, hw.ry * height - 1, hw.rw * width + 4, hw.rh * height + 2);
                    ctx.restore();
                }

                // --- Live Text selection boxes + handles ---
                if (root.selectedWordIds.length > 0 && root.words.length > 0) {
                    ctx.save();
                    var segs = [];
                    for (var si = 0; si < root.selectedWordIds.length; si++) {
                        var sw = root.words[root.selectedWordIds[si]];
                        if (!sw) continue;
                        var sx1 = sw.rx * width - 2;
                        var sy1 = sw.ry * height - 2;
                        var sx2 = (sw.rx + sw.rw) * width + 2;
                        var sy2 = (sw.ry + sw.rh) * height + 2;
                        var scy = (sy1 + sy2) * 0.5;
                        var sh = sy2 - sy1;
                        var prevSeg = segs.length > 0 ? segs[segs.length - 1] : null;
                        if (prevSeg && Math.abs(scy - prevSeg.cy) <= Math.max(sh, prevSeg.h, 12) * 0.72 && (sx1 - prevSeg.x2) <= 64) {
                            prevSeg.x1 = Math.min(prevSeg.x1, sx1);
                            prevSeg.y1 = Math.min(prevSeg.y1, sy1);
                            prevSeg.x2 = Math.max(prevSeg.x2, sx2);
                            prevSeg.y2 = Math.max(prevSeg.y2, sy2);
                            prevSeg.cy = (prevSeg.y1 + prevSeg.y2) * 0.5;
                            prevSeg.h = Math.max(prevSeg.h, sh);
                        } else {
                            segs.push({ x1: sx1, y1: sy1, x2: sx2, y2: sy2, cy: scy, h: sh });
                        }
                    }

                    ctx.fillStyle = root._colorRgba(cBlue, 0.38);
                    for (var gi = 0; gi < segs.length; gi++) {
                        var sg = segs[gi];
                        var rw = Math.max(4, sg.x2 - sg.x1);
                        var rh = Math.max(6, sg.y2 - sg.y1);
                        var rr = Math.min(4, rw * 0.25, rh * 0.25);
                        ctx.beginPath();
                        ctx.moveTo(sg.x1 + rr, sg.y1);
                        ctx.lineTo(sg.x2 - rr, sg.y1);
                        ctx.quadraticCurveTo(sg.x2, sg.y1, sg.x2, sg.y1 + rr);
                        ctx.lineTo(sg.x2, sg.y2 - rr);
                        ctx.quadraticCurveTo(sg.x2, sg.y2, sg.x2 - rr, sg.y2);
                        ctx.lineTo(sg.x1 + rr, sg.y2);
                        ctx.quadraticCurveTo(sg.x1, sg.y2, sg.x1, sg.y2 - rr);
                        ctx.lineTo(sg.x1, sg.y1 + rr);
                        ctx.quadraticCurveTo(sg.x1, sg.y1, sg.x1 + rr, sg.y1);
                        ctx.closePath();
                        ctx.fill();
                    }

                    var firstW = root.words[root.selectedWordIds[0]];
                    var lastW = root.words[root.selectedWordIds[root.selectedWordIds.length - 1]];
                    if (firstW && lastW) {
                        ctx.fillStyle = String(cBlue);
                        var fx = firstW.rx * width - 2, fy = firstW.ry * height - 2, fh = firstW.rh * height + 4;
                        ctx.fillRect(fx, fy, 2.5, fh);
                        ctx.beginPath(); ctx.arc(fx + 1.25, fy + fh + 5, 5.5, 0, Math.PI * 2); ctx.fill();

                        var lx = (lastW.rx + lastW.rw) * width + 1, ly = lastW.ry * height - 2, lh = lastW.rh * height + 4;
                        ctx.fillRect(lx, ly, 2.5, lh);
                        ctx.beginPath(); ctx.arc(lx + 1.25, ly + lh + 5, 5.5, 0, Math.PI * 2); ctx.fill();
                    }
                    ctx.restore();
                }

                // --- Luminous smooth freehand circling stroke ---
                if (root.strokePoints.length >= 2 && root.strokeOpacity > 0.01) {
                    var pts = root.strokePoints;
                    var p0 = pts[0];
                    var pLast = pts[pts.length - 1];
                    ctx.save();
                    ctx.lineCap = "round";
                    ctx.lineJoin = "round";

                    var strokeGrad = ctx.createLinearGradient(p0.x, p0.y, pLast.x + 1, pLast.y + 1);
                    strokeGrad.addColorStop(0.0, String(cTeal));
                    strokeGrad.addColorStop(0.5, String(cBlue));
                    strokeGrad.addColorStop(1.0, String(cMauve));

                    ctx.strokeStyle = strokeGrad;
                    ctx.globalAlpha = root.strokeOpacity * 0.36;
                    ctx.lineWidth = 18;
                    _traceSmoothPath(ctx, pts); ctx.stroke();

                    ctx.strokeStyle = "#ffffff";
                    ctx.globalAlpha = root.strokeOpacity * 0.45;
                    ctx.lineWidth = 9.5;
                    _traceSmoothPath(ctx, pts); ctx.stroke();

                    ctx.strokeStyle = "#ffffff";
                    ctx.globalAlpha = root.strokeOpacity * 0.98;
                    ctx.lineWidth = 4.6;
                    _traceSmoothPath(ctx, pts); ctx.stroke();
                    ctx.restore();
                }
            }

            function _drawStar4(ctx, cx, cy, r) {
                var inner = r * 0.24;
                ctx.beginPath();
                ctx.moveTo(cx, cy - r);
                ctx.quadraticCurveTo(cx + inner * 0.45, cy - inner * 0.45, cx + r, cy);
                ctx.quadraticCurveTo(cx + inner * 0.45, cy + inner * 0.45, cx, cy + r);
                ctx.quadraticCurveTo(cx - inner * 0.45, cy + inner * 0.45, cx - r, cy);
                ctx.quadraticCurveTo(cx - inner * 0.45, cy - inner * 0.45, cx, cy - r);
                ctx.closePath();
                ctx.fill();
            }

            function _traceSmoothPath(ctx, pts) {
                ctx.beginPath();
                ctx.moveTo(pts[0].x, pts[0].y);
                for (var i = 1; i < pts.length - 1; i++) {
                    var mx = (pts[i].x + pts[i + 1].x) * 0.5;
                    var my = (pts[i].y + pts[i + 1].y) * 0.5;
                    ctx.quadraticCurveTo(pts[i].x, pts[i].y, mx, my);
                }
                var last = pts[pts.length - 1];
                ctx.lineTo(last.x, last.y);
            }

            function _drawCorners(ctx, bx, by, bw, bh, rad, arm) {
                ctx.beginPath();
                ctx.moveTo(bx, by + arm); ctx.lineTo(bx, by + rad); ctx.quadraticCurveTo(bx, by, bx + rad, by); ctx.lineTo(bx + arm, by);
                ctx.moveTo(bx + bw - arm, by); ctx.lineTo(bx + bw - rad, by); ctx.quadraticCurveTo(bx + bw, by, bx + bw, by + rad); ctx.lineTo(bx + bw, by + arm);
                ctx.moveTo(bx + bw, by + bh - arm); ctx.lineTo(bx + bw, by + bh - rad); ctx.quadraticCurveTo(bx + bw, by + bh, bx + bw - rad, by + bh); ctx.lineTo(bx + bw - arm, by + bh);
                ctx.moveTo(bx + arm, by + bh); ctx.lineTo(bx + rad, by + bh); ctx.quadraticCurveTo(bx, by + bh, bx, by + bh - rad); ctx.lineTo(bx, by + bh - arm);
                ctx.stroke();
            }
        }

        // Fullscreen pointer handler
        MouseArea {
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton | Qt.RightButton

            property real pressX: 0
            property real pressY: 0
            property bool movedEnough: false
            property double lastDoubleClickMs: 0

            cursorShape: {
                if (root.draggingCorner === "tl" || root.draggingCorner === "br") return Qt.SizeFDiagCursor;
                if (root.draggingCorner === "tr" || root.draggingCorner === "bl") return Qt.SizeBDiagCursor;
                var ch = root._cornerHit(mouseX, mouseY);
                if (ch === "tl" || ch === "br") return Qt.SizeFDiagCursor;
                if (ch === "tr" || ch === "bl") return Qt.SizeBDiagCursor;
                if (root.draggingTextHandle !== "" || root._handleHit(mouseX, mouseY) !== "") return Qt.PointingHandCursor;
                if (root.hoveredWordIdx >= 0 && !root.drawing) return Qt.IBeamCursor;
                return Qt.CrossCursor;
            }

            onDoubleClicked: function(mouse) {
                if (mouse.button !== Qt.LeftButton) return;
                keyHandler.forceActiveFocus();
                var wIdx = root._wordAt(mouse.x, mouse.y);
                if (wIdx < 0) wIdx = root._nearestWord(mouse.x, mouse.y);
                if (wIdx >= 0) {
                    var now = Date.now();
                    if (now - lastDoubleClickMs < 480) root._selectWordLine(wIdx);
                    else { root.textAnchorIdx = wIdx; root._applySelectedWordIndices([wIdx]); }
                    lastDoubleClickMs = now;
                    root.drawing = false;
                    root.strokePoints = [];
                    root.strokeOpacity = 0.0;
                    drawCanvas.requestPaint();
                }
            }

            onPressed: function(mouse) {
                keyHandler.forceActiveFocus();
                if (mouse.button === Qt.RightButton) {
                    root.requestClose();
                    return;
                }

                pressX = mouse.x; pressY = mouse.y;
                movedEnough = false;

                var corner = root._cornerHit(mouse.x, mouse.y);
                if (corner !== "") { root.draggingCorner = corner; return; }

                var hHit = root._handleHit(mouse.x, mouse.y);
                if (hHit !== "" && root.selectedWordIds.length > 0) {
                    root.draggingTextHandle = hHit;
                    root.textAnchorIdx = (hHit === "start")
                        ? root.selectedWordIds[root.selectedWordIds.length - 1]
                        : root.selectedWordIds[0];
                    return;
                }

                if ((mouse.modifiers & Qt.ShiftModifier) && root.textAnchorIdx >= 0) {
                    var wShift = root._wordAt(mouse.x, mouse.y);
                    if (wShift < 0) wShift = root._nearestWord(mouse.x, mouse.y);
                    if (wShift >= 0) { root._setSelectedRange(root.textAnchorIdx, wShift); return; }
                }

                var hitW = root._wordAt(mouse.x, mouse.y);
                if (hitW >= 0 && root.selectedWordIds.length > 0) {
                    root.textSelecting = true;
                    root.textAnchorIdx = hitW;
                    root._applySelectedWordIndices([hitW]);
                    return;
                }

                strokeFadeAnim.stop();
                root.drawing = true;
                root.strokePoints = [{ x: mouse.x, y: mouse.y }];
                root.strokeOpacity = 1.0;
            }

            onPositionChanged: function(mouse) {
                var x = Math.max(0, Math.min(width, mouse.x));
                var y = Math.max(0, Math.min(height, mouse.y));

                if (!pressed) {
                    var hw = root._wordAt(x, y);
                    if (hw !== root.hoveredWordIdx) { root.hoveredWordIdx = hw; drawCanvas.requestPaint(); }
                    return;
                }

                if (root.draggingCorner !== "") {
                    var x1 = root.selX, y1 = root.selY, x2 = root.selX + root.selW, y2 = root.selY + root.selH;
                    var minSz = 24;
                    if (root.draggingCorner === "tl") { x1 = Math.min(x, x2 - minSz); y1 = Math.min(y, y2 - minSz); }
                    else if (root.draggingCorner === "tr") { x2 = Math.max(x, x1 + minSz); y1 = Math.min(y, y2 - minSz); }
                    else if (root.draggingCorner === "bl") { x1 = Math.min(x, x2 - minSz); y2 = Math.max(y, y1 + minSz); }
                    else if (root.draggingCorner === "br") { x2 = Math.max(x, x1 + minSz); y2 = Math.max(y, y1 + minSz); }
                    root.selX = x1; root.selY = y1; root.selW = x2 - x1; root.selH = y2 - y1;
                    drawCanvas.requestPaint();
                    return;
                }

                if (root.draggingTextHandle !== "" || root.textSelecting) {
                    var wCur = root._wordAt(x, y);
                    if (wCur < 0) wCur = root._nearestWord(x, y);
                    if (wCur >= 0 && root.textAnchorIdx >= 0) root._setSelectedRange(root.textAnchorIdx, wCur);
                    return;
                }

                if (root.drawing) {
                    var distStart = (x - pressX) * (x - pressX) + (y - pressY) * (y - pressY);
                    if (!movedEnough && distStart >= 36) {
                        movedEnough = true;
                        root.hasFrame = false;
                        root.frameOpacity = 0.0;
                        root.frameScale = 1.0;
                        root.clearLiveTextSelection();
                        if (mainObj) mainObj.cancelActiveAction();
                    }
                    if (movedEnough) {
                        var last = root.strokePoints[root.strokePoints.length - 1];
                        var dx = x - last.x, dy = y - last.y;
                        if (dx * dx + dy * dy >= 8) {
                            root.strokePoints.push({ x: x, y: y });
                            drawCanvas.requestPaint();
                        }
                    }
                }
            }

            onReleased: function(mouse) {
                if (mouse.button !== Qt.LeftButton) return;

                if (root.draggingCorner !== "") {
                    root.draggingCorner = "";
                    root._triggerAnalyzeForFrame();
                    return;
                }
                if (root.draggingTextHandle !== "") { root.draggingTextHandle = ""; return; }
                if (root.textSelecting) { root.textSelecting = false; return; }
                if (!root.drawing) return;
                root.drawing = false;

                if (!movedEnough || root.strokePoints.length < 3) {
                    root.strokePoints = [];
                    root.strokeOpacity = 0.0;
                    if (root._wordAt(mouse.x, mouse.y) < 0) root.clearLiveTextSelection();
                    drawCanvas.requestPaint();
                    return;
                }

                var minX = 1e9, minY = 1e9, maxX = -1e9, maxY = -1e9;
                for (var i = 0; i < root.strokePoints.length; i++) {
                    var pt = root.strokePoints[i];
                    if (pt.x < minX) minX = pt.x; if (pt.x > maxX) maxX = pt.x;
                    if (pt.y < minY) minY = pt.y; if (pt.y > maxY) maxY = pt.y;
                }

                var pad = 6;
                var bx = Math.max(0, minX - pad), by = Math.max(0, minY - pad);
                var ex = Math.min(width, maxX + pad), ey = Math.min(height, maxY + pad);
                var bw = ex - bx, bh = ey - by;

                if (bw < 16 || bh < 16) { strokeFadeAnim.restart(); return; }

                root.selX = bx; root.selY = by; root.selW = bw; root.selH = bh;
                root.hasFrame = true;
                strokeFadeAnim.restart();
                frameRevealAnim.restart();
                root._triggerAnalyzeForFrame();
            }
        }

        // Top-left close button with silky slide-in
        PluginIconButton {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.topMargin: plugin ? plugin.s(22) : 22
            anchors.leftMargin: plugin ? plugin.s(24) : 24
            icon: "󰅖"
            size: plugin ? plugin.s(36) : 36
            iconFontSize: plugin ? plugin.s(16) : 16
            cornerRadius: size / 2
            accentColor: themeObj ? themeObj.base : "#1e1e2e"
            textColor: themeObj ? themeObj.text : "#cdd6f4"
            opacity: root.drawing ? 0.0 : root.uiEnter
            scale: 0.86 + 0.14 * root.uiEnter
            z: 5
            transform: Translate { y: (1.0 - root.uiEnter) * -18 }
            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            onClicked: root.requestClose()
        }

        // Bottom Circle-to-Search bar & round action buttons with smooth slide-up entrance
        RowLayout {
            anchors.bottom: parent.bottom
            anchors.bottomMargin: plugin ? plugin.s(64) : 64
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: plugin ? plugin.s(10) : 10
            opacity: root.drawing ? 0.0 : root.uiEnter
            scale: 0.93 + 0.07 * root.uiEnter
            z: 5
            transform: Translate { y: (1.0 - root.uiEnter) * 42 }
            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }

            // Capsule combining Google Lens icon + search field
            Rectangle {
                implicitWidth: Math.min(plugin ? plugin.s(472) : 472, root.width - (plugin ? plugin.s(140) : 140))
                implicitHeight: plugin ? plugin.s(44) : 44
                radius: implicitHeight / 2
                color: themeObj ? themeObj.base : "#1e1e2e"

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: plugin ? plugin.s(14) : 14
                    anchors.rightMargin: plugin ? plugin.s(6) : 6
                    spacing: plugin ? plugin.s(4) : 4

                    LensIcon {
                        size: plugin ? plugin.s(18) : 18
                        theme: root.themeObj
                        pulsing: root.isWorking
                    }

                    PluginInput {
                        id: quickSearchField
                        Layout.fillWidth: true
                        implicitHeight: plugin ? plugin.s(40) : 40
                        cornerRadius: implicitHeight / 2
                        fontPixelSize: plugin ? plugin.s(13) : 13
                        baseColor: "transparent"
                        borderColor: "transparent"
                        accentColor: "transparent"
                        textColor: themeObj ? themeObj.text : "#cdd6f4"
                        subTextColor: themeObj ? themeObj.subtext1 : "#bac2de"
                        placeholderText: plugin ? plugin.t("overlay.capsuleHint", "Circle to search or double-click text...") : "Circle to search or double-click text..."
                        onAccepted: {
                            if (mainObj && text.trim() !== "") {
                                mainObj.searchWebTextFloating(text.trim(), -1, root.screenName);
                                root.requestClose();
                            }
                        }
                    }
                }
            }

            PluginIconButton {
                icon: "󰊄"
                size: plugin ? plugin.s(44) : 44
                iconFontSize: plugin ? plugin.s(18) : 18
                cornerRadius: size / 2
                accentColor: root.circleMode === "ocr"
                    ? (themeObj ? themeObj.surface1 : "#45475a")
                    : (themeObj ? themeObj.base : "#1e1e2e")
                textColor: root.circleMode === "ocr"
                    ? (themeObj ? themeObj.blue : "#89b4fa")
                    : (themeObj ? themeObj.text : "#cdd6f4")
                onClicked: {
                    root.circleMode = (root.circleMode === "ocr") ? "visual" : "ocr";
                    root.showToast(root.circleMode === "ocr"
                        ? (plugin ? plugin.t("overlay.modeOcr", "Text OCR") : "Text OCR")
                        : (plugin ? plugin.t("overlay.modeVisual", "Google Lens") : "Google Lens"));
                }
            }

            PluginIconButton {
                icon: "󰗊"
                size: plugin ? plugin.s(44) : 44
                iconFontSize: plugin ? plugin.s(18) : 18
                cornerRadius: size / 2
                accentColor: themeObj ? themeObj.base : "#1e1e2e"
                textColor: themeObj ? themeObj.text : "#cdd6f4"
                onClicked: {
                    if (mainObj && mainObj.availableLangs && mainObj.availableLangs.length > 1) root._cycleOcrLang();
                    else {
                        var lbl = plugin ? plugin.t("popup.ocrLang", "OCR language") : "OCR language";
                        root.showToast(lbl + ": " + Helpers.langLabel(mainObj ? mainObj.ocrLang : "eng"), false);
                    }
                }
            }
        }

        // Floating Live Text action pill right above highlighted words (smooth fade + spring scale)
        PluginCard {
            id: liveTextCard
            readonly property bool active: root.selectedLiveText !== "" && !root.drawing && !root.hasFrame
            visible: opacity > 0.01
            opacity: active ? 1.0 : 0.0
            scale: active ? 1.0 : 0.92
            Behavior on opacity { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 240; easing.type: Easing.OutBack } }

            baseColor: themeObj ? themeObj.base : "#1e1e2e"
            x: Math.max(12, Math.min(root.width - width - 12, (root.liveSelMinX + root.liveSelMaxX) * 0.5 - width * 0.5))
            y: root.liveSelMinY > 64 ? (root.liveSelMinY - height - 10) : Math.min(root.height - height - 100, root.liveSelMaxY + 14)
            implicitWidth: livePillRow.implicitWidth + (plugin ? plugin.s(14) : 14)
            implicitHeight: livePillRow.implicitHeight + (plugin ? plugin.s(10) : 10)
            z: 7

            RowLayout {
                id: livePillRow
                anchors.centerIn: parent
                spacing: plugin ? plugin.s(6) : 6

                PluginButton {
                    icon: "󰆏"
                    text: (plugin ? plugin.t("action.copy", "Copy") : "Copy") + " (Ctrl+C)"
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: root.copyCurrentSelection()
                }

                PluginButton {
                    icon: "󰗊"
                    text: plugin ? plugin.t("action.translate", "Translate") : "Translate"
                    accentColor: root.hasTranslatePanel
                        ? (themeObj ? themeObj.mauve : "#cba6f7")
                        : (themeObj ? themeObj.surface1 : "#45475a")
                    textColor: root.hasTranslatePanel
                        ? (themeObj ? themeObj.crust : "#11111b")
                        : (themeObj ? themeObj.text : "#cdd6f4")
                    onClicked: {
                        if (mainObj) mainObj.translateText(root.selectedLiveText, "");
                    }
                }

                PluginButton {
                    icon: "󰍉"
                    text: plugin ? plugin.t("action.search", "Search") : "Search"
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: {
                        if (mainObj) {
                            var cx = root.width > 0 ? ((root.liveSelMinX + root.liveSelMaxX) * 0.5 / root.width) : -1;
                            mainObj.searchWebTextFloating(root.selectedLiveText, cx, root.screenName);
                            root.requestClose();
                        }
                    }
                }

                PluginButton {
                    visible: Helpers.isHttpUrl(root.selectedLiveText)
                    icon: "󰏌"
                    text: plugin ? plugin.t("action.openLink", "Open") : "Open"
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: if (mainObj) mainObj.openExternalUrl(root.selectedLiveText)
                }
            }
        }

        // Inline translation card directly below (or above) the highlighted text — no browser needed!
        PluginCard {
            id: translateCard
            readonly property bool active: root.hasTranslatePanel
            visible: opacity > 0.01
            opacity: active ? 1.0 : 0.0
            scale: active ? 1.0 : 0.94
            Behavior on opacity { NumberAnimation { duration: 190; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 260; easing.type: Easing.OutBack } }

            baseColor: themeObj ? themeObj.base : "#1e1e2e"
            width: Math.min(plugin ? plugin.s(436) : 436, root.width - (plugin ? plugin.s(28) : 28))
            implicitHeight: Math.min(plugin ? plugin.s(300) : 300, translateCol.implicitHeight + (plugin ? plugin.s(24) : 24))
            height: implicitHeight
            x: Math.max(14, Math.min(root.width - width - 14, (root.liveSelMinX + root.liveSelMaxX) * 0.5 - width * 0.5))
            y: {
                var belowY = root.liveSelMaxY + 18;
                var bottomLimit = root.height - (plugin ? plugin.s(126) : 126);
                if (belowY + height <= bottomLimit) return belowY;
                var aboveY = liveTextCard.y - height - 10;
                if (aboveY >= 16) return aboveY;
                return Math.max(16, Math.min(bottomLimit - height, belowY));
            }
            z: 8

            ColumnLayout {
                id: translateCol
                anchors.fill: parent
                anchors.margins: plugin ? plugin.s(12) : 12
                spacing: plugin ? plugin.s(8) : 8

                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin ? plugin.s(6) : 6

                    PluginIcon {
                        text: "󰗊"
                        font.pixelSize: plugin ? plugin.s(15) : 15
                        color: themeObj ? themeObj.mauve : "#cba6f7"
                    }

                    PluginText {
                        Layout.fillWidth: true
                        text: root.isTranslating
                            ? (plugin ? plugin.t("status.translating", "Translating...") : "Translating...")
                            : (root.translatedSrc !== "" && root.translatedDst !== ""
                                ? (root.translatedSrc + " → " + root.translatedDst)
                                : (plugin ? plugin.t("action.translate", "Translation") : "Translation"))
                        textFormat: Text.PlainText
                        font.pixelSize: plugin ? plugin.s(11) : 11
                        font.bold: true
                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                    }

                    PluginIconButton {
                        visible: !root.isTranslating && root.translatedText !== ""
                        icon: "󰆏"
                        size: plugin ? plugin.s(26) : 26
                        iconFontSize: plugin ? plugin.s(13) : 13
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        textColor: themeObj ? themeObj.text : "#cdd6f4"
                        onClicked: {
                            if (mainObj && root.translatedText !== "") {
                                mainObj.recordLiveTextCopy(root.translatedText);
                                root.showToast(plugin ? plugin.t("popup.copied", "Copied!") : "Copied!");
                            }
                        }
                    }

                    PluginIconButton {
                        icon: "󰅖"
                        size: plugin ? plugin.s(26) : 26
                        iconFontSize: plugin ? plugin.s(12) : 12
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        textColor: themeObj ? themeObj.subtext0 : "#a6adc8"
                        onClicked: if (mainObj) mainObj.clearTranslation()
                    }
                }

                // Target language strip (scroll with wheel or drag, click to translate immediately)
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: plugin ? plugin.s(30) : 30
                    radius: plugin ? plugin.s(8) : 8
                    color: themeObj ? themeObj.surface0 : "#313244"

                    Flickable {
                        id: trLangFlick
                        anchors.fill: parent
                        anchors.leftMargin: plugin ? plugin.s(4) : 4
                        anchors.rightMargin: plugin ? plugin.s(4) : 4
                        contentWidth: trLangRow.implicitWidth
                        contentHeight: height
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        flickableDirection: Flickable.HorizontalFlick

                        WheelHandler {
                            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                            onWheel: function(event) {
                                var maxScroll = Math.max(0, trLangFlick.contentWidth - trLangFlick.width);
                                if (maxScroll <= 0) return;
                                var delta = Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y)
                                    ? event.angleDelta.x
                                    : event.angleDelta.y;
                                trLangFlick.contentX = Math.max(0, Math.min(maxScroll, trLangFlick.contentX - delta * 0.45));
                                event.accepted = true;
                            }
                        }

                        Row {
                            id: trLangRow
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: plugin ? plugin.s(4) : 4

                            Repeater {
                                model: root._translateLangs

                                delegate: Rectangle {
                                    required property var modelData
                                    readonly property bool activeLang: root.translatedDst !== ""
                                        && root.translatedDst.toLowerCase() === modelData.code.toLowerCase()
                                    width: trChipLbl.implicitWidth + (plugin ? plugin.s(14) : 14)
                                    height: plugin ? plugin.s(22) : 22
                                    radius: plugin ? plugin.s(6) : 6
                                    color: activeLang
                                        ? (themeObj ? themeObj.mauve : "#cba6f7")
                                        : (trChipMouse.containsMouse
                                            ? (themeObj ? themeObj.surface1 : "#45475a")
                                            : "transparent")

                                    Behavior on color { ColorAnimation { duration: 110 } }

                                    PluginText {
                                        id: trChipLbl
                                        anchors.centerIn: parent
                                        text: modelData.label
                                        textFormat: Text.PlainText
                                        font.pixelSize: plugin ? plugin.s(10.5) : 10.5
                                        font.bold: activeLang
                                        color: activeLang
                                            ? (themeObj ? themeObj.crust : "#11111b")
                                            : (trChipMouse.containsMouse
                                                ? (themeObj ? themeObj.text : "#cdd6f4")
                                                : (themeObj ? themeObj.subtext0 : "#a6adc8"))
                                    }

                                    MouseArea {
                                        id: trChipMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: {
                                            if (mainObj && root.selectedLiveText !== "") {
                                                mainObj.translateText(root.selectedLiveText, modelData.code);
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                // Progress bar while translating
                Item {
                    visible: root.isTranslating
                    Layout.fillWidth: true
                    implicitHeight: plugin ? plugin.s(22) : 22
                    clip: true

                    Rectangle {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width
                        height: 3
                        radius: 2
                        color: themeObj ? themeObj.surface1 : "#45475a"

                        Rectangle {
                            id: trSweepBar
                            height: parent.height
                            width: parent.width * 0.42
                            radius: 2
                            property real pos: 0.0
                            x: (parent.width - width) * pos
                            gradient: Gradient {
                                orientation: Gradient.Horizontal
                                GradientStop { position: 0.0; color: themeObj ? themeObj.teal : "#94e2d5" }
                                GradientStop { position: 0.5; color: themeObj ? themeObj.blue : "#89b4fa" }
                                GradientStop { position: 1.0; color: themeObj ? themeObj.mauve : "#cba6f7" }
                            }
                            SequentialAnimation {
                                running: root.isTranslating
                                loops: Animation.Infinite
                                NumberAnimation { target: trSweepBar; property: "pos"; from: 0.0; to: 1.0; duration: 680; easing.type: Easing.InOutSine }
                                NumberAnimation { target: trSweepBar; property: "pos"; from: 1.0; to: 0.0; duration: 680; easing.type: Easing.InOutSine }
                            }
                        }
                    }
                }

                // Error notice
                PluginText {
                    visible: !root.isTranslating && root.translateErr !== ""
                    Layout.fillWidth: true
                    text: root.translateErr
                    textFormat: Text.PlainText
                    font.pixelSize: plugin ? plugin.s(12) : 12
                    wrapMode: Text.WordWrap
                    color: themeObj ? themeObj.red : "#f38ba8"
                }

                // Scrollable translated text body
                Flickable {
                    id: trFlick
                    visible: !root.isTranslating && root.translatedText !== ""
                    Layout.fillWidth: true
                    implicitHeight: Math.min(plugin ? plugin.s(180) : 180, trBodyText.implicitHeight)
                    contentWidth: width
                    contentHeight: trBodyText.implicitHeight
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds

                    WheelHandler {
                        acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                        onWheel: function(event) {
                            var maxY = Math.max(0, trFlick.contentHeight - trFlick.height);
                            if (maxY <= 0) return;
                            trFlick.contentY = Math.max(0, Math.min(maxY, trFlick.contentY - event.angleDelta.y * 0.45));
                            event.accepted = true;
                        }
                    }

                    PluginText {
                        id: trBodyText
                        width: parent.width
                        text: root.translatedText
                        textFormat: Text.PlainText
                        font.pixelSize: plugin ? plugin.s(13) : 13
                        wrapMode: Text.WordWrap
                        color: themeObj ? themeObj.text : "#cdd6f4"
                    }
                }
            }
        }

        // Compact loading pill right below the circled frame (smooth fade + gradient sweep)
        Rectangle {
            readonly property bool active: root.isWorking && root.hasFrame
            visible: opacity > 0.01
            opacity: active ? 1.0 : 0.0
            scale: active ? 1.0 : 0.92
            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 240; easing.type: Easing.OutBack } }

            z: 6
            width: Math.max(plugin ? plugin.s(228) : 228, workingRow.implicitWidth + (plugin ? plugin.s(28) : 28))
            height: plugin ? plugin.s(40) : 40
            radius: height / 2
            color: themeObj ? themeObj.base : "#1e1e2e"
            clip: true
            x: Math.max(16, Math.min(root.width - width - 16, root.selX + root.selW * 0.5 - width * 0.5))
            y: (root.selY + root.selH + height + 16 < root.height)
                ? (root.selY + root.selH + 14)
                : Math.max(16, root.selY - height - 14)

            RowLayout {
                id: workingRow
                anchors.centerIn: parent
                spacing: plugin ? plugin.s(8) : 8

                LensIcon {
                    visible: root.circleMode !== "ocr"
                    size: plugin ? plugin.s(16) : 16
                    theme: root.themeObj
                    pulsing: true
                }

                PluginIcon {
                    visible: root.circleMode === "ocr"
                    text: "󰊄"
                    font.pixelSize: plugin ? plugin.s(15) : 15
                    color: themeObj ? themeObj.blue : "#89b4fa"
                }

                PluginText {
                    text: root.circleMode === "ocr"
                        ? (plugin ? plugin.t("status.readingText", "Reading text...") : "Reading text...")
                        : (plugin ? plugin.t("status.openingLens", "Opening visual search...") : "Opening visual search...")
                    textFormat: Text.PlainText
                    font.pixelSize: plugin ? plugin.s(12) : 12
                    font.bold: true
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                height: 2.5
                width: parent.width * 0.42
                x: (parent.width - width) * root.loadSweep
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: themeObj ? themeObj.teal : "#94e2d5" }
                    GradientStop { position: 0.5; color: themeObj ? themeObj.blue : "#89b4fa" }
                    GradientStop { position: 1.0; color: themeObj ? themeObj.mauve : "#cba6f7" }
                }
            }
        }

        // Compact QR result pill right below the frame (smooth fade + spring scale)
        PluginCard {
            readonly property bool active: root.qrResult !== "" && !root.isWorking && root.hasFrame
            visible: opacity > 0.01
            opacity: active ? 1.0 : 0.0
            scale: active ? 1.0 : 0.92
            Behavior on opacity { NumberAnimation { duration: 180; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 260; easing.type: Easing.OutBack } }

            z: 7
            baseColor: themeObj ? themeObj.base : "#1e1e2e"
            implicitWidth: qrPillRow.implicitWidth + (plugin ? plugin.s(24) : 24)
            implicitHeight: qrPillRow.implicitHeight + (plugin ? plugin.s(16) : 16)
            width: Math.min(root.width - (plugin ? plugin.s(32) : 32), implicitWidth)
            x: Math.max(16, Math.min(root.width - width - 16, root.selX + root.selW * 0.5 - width * 0.5))
            y: (root.selY + root.selH + height + 16 < root.height)
                ? (root.selY + root.selH + 14)
                : Math.max(16, root.selY - height - 14)

            RowLayout {
                id: qrPillRow
                anchors.fill: parent
                anchors.leftMargin: plugin ? plugin.s(12) : 12
                anchors.rightMargin: plugin ? plugin.s(12) : 12
                anchors.topMargin: plugin ? plugin.s(8) : 8
                anchors.bottomMargin: plugin ? plugin.s(8) : 8
                spacing: plugin ? plugin.s(8) : 8

                PluginIcon { text: "󰐲"; font.pixelSize: plugin ? plugin.s(16) : 16; color: themeObj ? themeObj.green : "#a6e3a1" }

                PluginText {
                    Layout.fillWidth: true
                    Layout.maximumWidth: plugin ? plugin.s(220) : 220
                    text: root.qrResult
                    textFormat: Text.PlainText
                    font.pixelSize: plugin ? plugin.s(12) : 12
                    font.bold: true
                    elide: Text.ElideMiddle
                }

                PluginButton {
                    icon: "󰆏"
                    text: plugin ? plugin.t("action.copy", "Copy") : "Copy"
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: root.copyCurrentSelection()
                }

                PluginButton {
                    visible: Helpers.isHttpUrl(root.qrResult)
                    icon: "󰏌"
                    text: plugin ? plugin.t("action.openLink", "Open") : "Open"
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: {
                        if (mainObj) {
                            mainObj.openExternalUrl(root.qrResult);
                            root.requestClose();
                        }
                    }
                }
            }
        }

        // Toast pill with silky slide & fade
        PluginCard {
            readonly property bool active: root.toastMessage !== ""
            visible: opacity > 0.01
            opacity: active ? 1.0 : 0.0
            scale: active ? 1.0 : 0.92
            Behavior on opacity { NumberAnimation { duration: 170; easing.type: Easing.OutCubic } }
            Behavior on scale { NumberAnimation { duration: 240; easing.type: Easing.OutBack } }

            z: 9
            anchors.bottom: parent.bottom
            anchors.bottomMargin: plugin ? plugin.s(96) : 96
            anchors.horizontalCenter: parent.horizontalCenter
            baseColor: themeObj ? themeObj.base : "#1e1e2e"
            implicitWidth: toastRow.implicitWidth + (plugin ? plugin.s(22) : 22)
            implicitHeight: toastRow.implicitHeight + (plugin ? plugin.s(12) : 12)

            RowLayout {
                id: toastRow
                anchors.centerIn: parent
                spacing: plugin ? plugin.s(6) : 6

                PluginIcon {
                    text: root.toastIsError ? "󰀦" : "󰄬"
                    font.pixelSize: plugin ? plugin.s(14) : 14
                    color: root.toastIsError
                        ? (themeObj ? themeObj.red : "#f38ba8")
                        : (themeObj ? themeObj.green : "#a6e3a1")
                }
                PluginText { text: root.toastMessage; textFormat: Text.PlainText; font.pixelSize: plugin ? plugin.s(12) : 12; font.bold: true }
            }
        }
    }
}
