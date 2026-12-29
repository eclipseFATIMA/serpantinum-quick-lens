import QtQuick
import QtQuick.Layouts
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
    readonly property bool showSheetHere: !!(mainObj && mainObj.sheetOpen && (mainObj.sheetScreen === "" || mainObj.sheetScreen === root.screenName))

    readonly property bool isWorking: !!(mainObj && mainObj.overlayWorking)
    readonly property string qrResult: mainObj ? String(mainObj.overlayQrText || "") : ""
    property string circleMode: mainObj ? mainObj.activeMode : "visual"

    // Freehand circling state (NO frame shown while drawing!)
    property bool drawing: false
    property var strokePoints: []
    property real strokeOpacity: 0.0

    // Post-release rounded white corner-bracket frame (appears ONLY AFTER mouse release!)
    property bool hasFrame: false
    property real frameOpacity: 0.0
    property real selX: 0
    property real selY: 0
    property real selW: 0
    property real selH: 0

    // Draggable corner handle state
    property string draggingCorner: ""

    // Live Text word selection (double-click word, triple-click line, drag or handles -> Ctrl+C!)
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
    property real introWash: 1.0
    property real loadSweep: 0.0
    property int _focusRetries: 0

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

    readonly property bool dockBottom: !root.hasFrame || ((root.selY + root.selH) < root.height * 0.56)
    readonly property bool dockLeft: !dockBottom && ((root.selX + root.selW * 0.5) > root.width * 0.50)

    NumberAnimation {
        id: introWashAnim
        target: root
        property: "introWash"
        from: 1.0
        to: 0.0
        duration: 520
        easing.type: Easing.OutCubic
    }

    NumberAnimation {
        id: strokeFadeAnim
        target: root
        property: "strokeOpacity"
        to: 0.0
        duration: 190
        easing.type: Easing.OutCubic
        onFinished: {
            if (!root.drawing) {
                root.strokePoints = [];
                drawCanvas.requestPaint();
            }
        }
    }

    NumberAnimation {
        id: frameRevealAnim
        target: root
        property: "frameOpacity"
        from: 0.0
        to: 1.0
        duration: 190
        easing.type: Easing.OutCubic
    }

    SequentialAnimation {
        loops: Animation.Infinite
        running: root.isWorking
        NumberAnimation { target: root; property: "loadSweep"; from: 0.0; to: 1.0; duration: 750; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "loadSweep"; from: 1.0; to: 0.0; duration: 750; easing.type: Easing.InOutSine }
    }

    Timer {
        id: toastTimer
        interval: 1500
        repeat: false
        onTriggered: root.toastMessage = ""
    }

    function showToast(msg) {
        toastMessage = msg;
        toastTimer.restart();
    }

    function clearLiveTextSelection() {
        textSelecting = false;
        draggingTextHandle = "";
        textAnchorIdx = -1;
        selectedWordIds = [];
        selectedLiveText = "";
        drawCanvas.requestPaint();
    }

    function resetSelection() {
        drawing = false;
        draggingCorner = "";
        strokePoints = [];
        strokeOpacity = 0.0;
        hasFrame = false;
        frameOpacity = 0.0;
        selX = 0; selY = 0; selW = 0; selH = 0;
        clearLiveTextSelection();
        if (mainObj) mainObj.clearSheet();
        drawCanvas.requestPaint();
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
            // Weight vertical distance slightly higher so dragging stays on the intended line
            var score = dx * dx + (dy * 1.6) * (dy * 1.6);
            if (score < bestScore) { bestScore = score; best = i; }
        }
        return bestScore < 140 * 140 ? best : -1;
    }

    function _setSelectedRange(idxA, idxB) {
        if (idxA < 0 || idxB < 0 || !words || idxA >= words.length || idxB >= words.length) return;
        var wA = words[idxA];
        var wB = words[idxB];

        // Build visual line table from current words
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

        // Single visual row selection (even if an inline icon split the row into 2 lineIdx segments!)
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

        // Multi-line selection: determine reading-order start & end
        var aFirst = ay < by;
        var startW = aFirst ? wA : wB;
        var endW = aFirst ? wB : wA;
        var startY = aFirst ? ay : by;
        var endY = aFirst ? by : ay;
        var pA = (wA.paraIdx !== undefined) ? wA.paraIdx : -1;
        var pB = (wB.paraIdx !== undefined) ? wB.paraIdx : -1;

        // Compute initial column envelope from paragraphs of start & end words
        var colMin = Math.min(wA.rx, wB.rx);
        var colMax = Math.max(wA.rx + wA.rw, wB.rx + wB.rw);
        for (var c = 0; c < allLines.length; c++) {
            var cl = allLines[c];
            if ((pA >= 0 && cl.paraIdx === pA) || (pB >= 0 && cl.paraIdx === pB)) {
                if (cl.left < colMin) colMin = cl.left;
                if (cl.right > colMax) colMax = cl.right;
            }
        }

        // 2-pass column expansion ONLY across lines vertically between startY and endY
        // that already genuinely overlap [colMin, colMax] (>= 30%): captures indented bullets/code
        // without EVER pulling in adjacent sidebars or separate panes!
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

        // Select EVERY word in this column between startW and endW (regardless of paraIdx!)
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

        // Sort lines top-to-bottom (grouping fragments on the same visual row left-to-right!)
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
        selectedLiveText = out.trim();
        drawCanvas.requestPaint();
    }

    function copyCurrentSelection() {
        var toCopy = "";
        if (selectedLiveText !== "") toCopy = selectedLiveText;
        else if (mainObj && mainObj.sheetQrText !== "") toCopy = mainObj.sheetQrText;
        else if (mainObj && mainObj.sheetOcrText !== "") toCopy = mainObj.sheetOcrText;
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
                    root.showToast(info || "Nothing found");
                } else if (info === "ocr") {
                    root.showToast(plugin ? plugin.t("popup.copied", "Copied!") : "Copied!");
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
        showToast("OCR: " + Helpers.langLabel(next));
    }

    onSeqChanged: {
        resetSelection();
        if (mainObj) circleMode = mainObj.activeMode || "visual";
        introWashAnim.restart();
        acquireOverlayFocus();
    }

    onStrokeOpacityChanged: drawCanvas.requestPaint()
    onFrameOpacityChanged: drawCanvas.requestPaint()
    onIntroWashChanged: drawCanvas.requestPaint()
    onWordsChanged: drawCanvas.requestPaint()

    Component.onCompleted: {
        introWashAnim.restart();
        acquireOverlayFocus();
    }

    // Escape ALWAYS exits immediately back to desktop!
    Shortcut {
        sequence: "Escape"
        context: Qt.ApplicationShortcut
        onActivated: if (mainObj) mainObj.closeOverlay(); else root.close()
    }

    Shortcut {
        sequence: StandardKey.Copy
        context: Qt.ApplicationShortcut
        enabled: !sheetSearchInput.activeFocus && !quickSearchField.activeFocus && !ocrEdit.activeFocus
        onActivated: root.copyCurrentSelection()
    }

    Item {
        id: keyHandler
        anchors.fill: parent
        focus: true

        Keys.onEscapePressed: if (mainObj) mainObj.closeOverlay(); else root.close()

        Keys.onPressed: function(ev) {
            if ((ev.modifiers & Qt.ControlModifier) && ev.key === Qt.Key_C) {
                if (!sheetSearchInput.activeFocus && !quickSearchField.activeFocus && !ocrEdit.activeFocus) {
                    if (root.copyCurrentSelection()) ev.accepted = true;
                }
            }
        }

        // Exact 1:1 frozen desktop screenshot
        Image {
            id: frozenImg
            anchors.fill: parent
            source: root.imgPath !== "" ? ("file://" + root.imgPath + "?v=" + root.seq) : ""
            cache: false
            asynchronous: false
            fillMode: Image.Stretch
            smooth: true
        }

        // Android Circle-to-Search Canvas
        Canvas {
            id: drawCanvas
            anchors.fill: parent

            onPaint: {
                var ctx = getContext("2d");
                ctx.clearRect(0, 0, width, height);

                var dimAlpha = root.hasFrame ? (0.18 + 0.34 * root.frameOpacity) : 0.18;
                ctx.fillStyle = "rgba(17, 20, 34, " + dimAlpha.toFixed(3) + ")";
                ctx.fillRect(0, 0, width, height);

                // Soft bluish-lavender entry wash
                if (root.introWash > 0.01) {
                    ctx.save();
                    var gWash = ctx.createRadialGradient(width * 0.5, height * 0.5, Math.min(width, height) * 0.15, width * 0.5, height * 0.5, Math.max(width, height) * 0.72);
                    gWash.addColorStop(0.0, "rgba(137, 180, 250, 0.0)");
                    gWash.addColorStop(0.65, "rgba(137, 180, 250, " + (root.introWash * 0.18).toFixed(3) + ")");
                    gWash.addColorStop(1.0, "rgba(203, 166, 247, " + (root.introWash * 0.34).toFixed(3) + ")");
                    ctx.fillStyle = gWash;
                    ctx.fillRect(0, 0, width, height);
                    ctx.restore();
                }

                // Bright cutout + rounded white corner frame ONLY AFTER release!
                if (root.hasFrame && root.selW > 4 && root.selH > 4 && root.frameOpacity > 0.01) {
                    var bx = root.selX, by = root.selY, bw = root.selW, bh = root.selH;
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

                    var arm = Math.min(28, bw * 0.28, bh * 0.28);
                    ctx.save();
                    ctx.lineCap = "round";
                    ctx.lineJoin = "round";
                    ctx.strokeStyle = "rgba(0, 0, 0, 0.35)";
                    ctx.lineWidth = 7.5;
                    ctx.globalAlpha = root.frameOpacity;
                    _drawCorners(ctx, bx, by, bw, bh, rad, arm);

                    ctx.strokeStyle = "#ffffff";
                    ctx.lineWidth = 4.2;
                    ctx.globalAlpha = root.frameOpacity;
                    _drawCorners(ctx, bx, by, bw, bh, rad, arm);
                    ctx.restore();
                }

                // Subtle hover highlight on selectable Live Text words
                if (!root.drawing && root.hoveredWordIdx >= 0 && root.hoveredWordIdx < root.words.length) {
                    var hw = root.words[root.hoveredWordIdx];
                    ctx.save();
                    ctx.fillStyle = "rgba(137, 180, 250, 0.18)";
                    ctx.fillRect(hw.rx * width - 2, hw.ry * height - 1, hw.rw * width + 4, hw.rh * height + 2);
                    ctx.restore();
                }

                // Live Text continuous per-line highlight strips + draggable teardrop handles
                if (root.selectedWordIds.length > 0 && root.words.length > 0) {
                    ctx.save();
                    // Merge consecutive selected words on the same visual row into one smooth bar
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

                    ctx.fillStyle = "rgba(137, 180, 250, 0.38)";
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
                        ctx.fillStyle = "#89b4fa";
                        var fx = firstW.rx * width - 2, fy = firstW.ry * height - 2, fh = firstW.rh * height + 4;
                        ctx.fillRect(fx, fy, 2.5, fh);
                        ctx.beginPath(); ctx.arc(fx + 1.25, fy + fh + 5, 5.5, 0, Math.PI * 2); ctx.fill();

                        var lx = (lastW.rx + lastW.rw) * width + 1, ly = lastW.ry * height - 2, lh = lastW.rh * height + 4;
                        ctx.fillRect(lx, ly, 2.5, lh);
                        ctx.beginPath(); ctx.arc(lx + 1.25, ly + lh + 5, 5.5, 0, Math.PI * 2); ctx.fill();
                    }
                    ctx.restore();
                }

                // Pure glowing white freehand stroke while circling (NO box during draw!)
                if (root.strokePoints.length >= 2 && root.strokeOpacity > 0.01) {
                    var pts = root.strokePoints;
                    ctx.save();
                    ctx.lineCap = "round";
                    ctx.lineJoin = "round";

                    ctx.strokeStyle = "#89b4fa";
                    ctx.globalAlpha = root.strokeOpacity * 0.34;
                    ctx.lineWidth = 18;
                    _traceSmoothPath(ctx, pts); ctx.stroke();

                    ctx.strokeStyle = "#ffffff";
                    ctx.globalAlpha = root.strokeOpacity * 0.42;
                    ctx.lineWidth = 10;
                    _traceSmoothPath(ctx, pts); ctx.stroke();

                    ctx.strokeStyle = "#ffffff";
                    ctx.globalAlpha = root.strokeOpacity * 0.98;
                    ctx.lineWidth = 5.2;
                    _traceSmoothPath(ctx, pts); ctx.stroke();
                    ctx.restore();
                }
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
                    if (mainObj) mainObj.closeOverlay();
                    else root.close();
                    return;
                }

                pressX = mouse.x; pressY = mouse.y;
                movedEnough = false;

                var corner = root._cornerHit(mouse.x, mouse.y);
                if (corner !== "") { root.draggingCorner = corner; return; }

                // Dragging either blue teardrop selection handle adjusts selection seamlessly!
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
                        root.clearLiveTextSelection();
                        if (mainObj) mainObj.clearSheet();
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

        // Minimal top-left × button (no header label!)
        PluginIconButton {
            anchors.top: parent.top
            anchors.left: parent.left
            anchors.topMargin: plugin ? plugin.s(22) : 22
            anchors.leftMargin: plugin ? plugin.s(24) : 24
            icon: "󰅖"
            size: plugin ? plugin.s(36) : 36
            iconFontSize: plugin ? plugin.s(16) : 16
            accentColor: Qt.rgba(0.12, 0.12, 0.18, 0.70)
            textColor: "#ffffff"
            opacity: root.drawing ? 0.0 : 1.0
            z: 5
            Behavior on opacity { NumberAnimation { duration: 120 } }
            onClicked: if (mainObj) mainObj.closeOverlay(); else root.close()
        }

        // Bottom Google-style floating search capsule (visible before result sheet opens)
        RowLayout {
            visible: !root.showSheetHere
            anchors.bottom: parent.bottom
            anchors.bottomMargin: plugin ? plugin.s(34) : 34
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: plugin ? plugin.s(10) : 10
            opacity: root.drawing ? 0.0 : 1.0
            z: 5
            Behavior on opacity { NumberAnimation { duration: 130 } }

            Rectangle {
                width: Math.min(plugin ? plugin.s(460) : 460, root.width - (plugin ? plugin.s(110) : 110))
                height: plugin ? plugin.s(48) : 48
                radius: height / 2
                color: themeObj ? Qt.rgba(themeObj.base.r, themeObj.base.g, themeObj.base.b, 0.94) : Qt.rgba(0.12, 0.12, 0.18, 0.94)

                MouseArea { anchors.fill: parent; hoverEnabled: true }

                RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: plugin ? plugin.s(16) : 16
                    anchors.rightMargin: plugin ? plugin.s(14) : 14
                    spacing: plugin ? plugin.s(10) : 10

                    PluginIcon { text: "󰋯"; font.pixelSize: plugin ? plugin.s(18) : 18; color: themeObj ? themeObj.blue : "#89b4fa" }

                    TextInput {
                        id: quickSearchField
                        Layout.fillWidth: true
                        font.family: themeObj ? themeObj.fontFamily : "sans-serif"
                        font.pixelSize: plugin ? plugin.s(13) : 13
                        color: themeObj ? themeObj.text : "#cdd6f4"
                        selectionColor: themeObj ? themeObj.blue : "#89b4fa"
                        clip: true

                        onAccepted: {
                            if (mainObj && text.trim() !== "") {
                                mainObj.searchWebTextFloating(text.trim());
                                mainObj.closeOverlay();
                            }
                        }

                        PluginText {
                            anchors.fill: parent
                            verticalAlignment: Text.AlignVCenter
                            visible: quickSearchField.text === ""
                            text: plugin ? plugin.t("overlay.capsuleHint", "Circle to search or double-click text...") : "Circle to search or double-click text..."
                            textFormat: Text.PlainText
                            font.pixelSize: plugin ? plugin.s(13) : 13
                            color: themeObj ? themeObj.subtext0 : "#a6adc8"
                            elide: Text.ElideRight
                        }
                    }

                    PluginIcon { text: "󰍉"; font.pixelSize: plugin ? plugin.s(16) : 16; color: themeObj ? themeObj.subtext0 : "#a6adc8" }
                }
            }

            // Round OCR-circle toggle button beside search capsule
            Rectangle {
                width: plugin ? plugin.s(48) : 48
                height: plugin ? plugin.s(48) : 48
                radius: height / 2
                color: root.circleMode === "ocr"
                    ? (themeObj ? themeObj.surface1 : "#45475a")
                    : (themeObj ? Qt.rgba(themeObj.base.r, themeObj.base.g, themeObj.base.b, 0.94) : Qt.rgba(0.12, 0.12, 0.18, 0.94))

                PluginIcon {
                    anchors.centerIn: parent
                    text: "󰊄"
                    font.pixelSize: plugin ? plugin.s(18) : 18
                    color: root.circleMode === "ocr"
                        ? (themeObj ? themeObj.blue : "#89b4fa")
                        : (themeObj ? themeObj.text : "#cdd6f4")
                }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        root.circleMode = (root.circleMode === "ocr") ? "visual" : "ocr";
                        root.showToast(root.circleMode === "ocr"
                            ? (plugin ? plugin.t("overlay.modeOcr", "Text OCR") : "Text OCR")
                            : "Google Lens");
                    }
                }
            }

            Rectangle {
                width: plugin ? plugin.s(48) : 48
                height: plugin ? plugin.s(48) : 48
                radius: height / 2
                color: themeObj ? Qt.rgba(themeObj.base.r, themeObj.base.g, themeObj.base.b, 0.94) : Qt.rgba(0.12, 0.12, 0.18, 0.94)

                PluginIcon { anchors.centerIn: parent; text: "󰗊"; font.pixelSize: plugin ? plugin.s(19) : 19; color: themeObj ? themeObj.text : "#cdd6f4" }

                MouseArea {
                    anchors.fill: parent
                    cursorShape: Qt.PointingHandCursor
                    onClicked: {
                        if (mainObj && mainObj.availableLangs && mainObj.availableLangs.length > 1) root._cycleOcrLang();
                        else root.showToast("OCR: " + Helpers.langLabel(mainObj ? mainObj.ocrLang : "eng"));
                    }
                }
            }
        }

        // Floating Live Text action pill right above double-clicked / highlighted words
        PluginCard {
            visible: root.selectedLiveText !== "" && !root.drawing && !root.hasFrame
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
                    icon: "󰍉"
                    text: plugin ? plugin.t("action.search", "Search") : "Search"
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: {
                        if (mainObj) {
                            var cx = root.width > 0 ? ((root.liveSelMinX + root.liveSelMaxX) * 0.5 / root.width) : -1;
                            mainObj.searchWebTextFloating(root.selectedLiveText, cx, root.screenName);
                            mainObj.closeOverlay();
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

        // Compact loading pill right below the circled frame while opening floating Google Lens (~1s)
        Rectangle {
            visible: root.isWorking && root.hasFrame
            z: 6
            width: Math.max(plugin ? plugin.s(220) : 220, workingRow.implicitWidth + (plugin ? plugin.s(28) : 28))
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

                PluginIcon {
                    text: root.circleMode === "ocr" ? "󰊄" : "󰋯"
                    font.pixelSize: plugin ? plugin.s(15) : 15
                    color: themeObj ? themeObj.blue : "#89b4fa"
                }

                PluginText {
                    text: root.circleMode === "ocr"
                        ? (plugin ? plugin.t("status.readingText", "Reading text...") : "Reading text...")
                        : (plugin ? plugin.t("status.openingLens", "Searching with Google Lens...") : "Searching with Google Lens...")
                    textFormat: Text.PlainText
                    font.pixelSize: plugin ? plugin.s(12) : 12
                    font.bold: true
                }
            }

            Rectangle {
                anchors.bottom: parent.bottom
                height: 2.5
                width: parent.width * 0.38
                x: (parent.width - width) * root.loadSweep
                color: themeObj ? themeObj.blue : "#89b4fa"
            }
        }

        // Compact QR result pill right below the frame when a QR code is decoded
        PluginCard {
            visible: root.qrResult !== "" && !root.isWorking && root.hasFrame
            z: 7
            baseColor: themeObj ? themeObj.base : "#1e1e2e"
            implicitWidth: Math.min(plugin ? plugin.s(420) : 420, qrPillRow.implicitWidth + (plugin ? plugin.s(24) : 24))
            implicitHeight: qrPillRow.implicitHeight + (plugin ? plugin.s(16) : 16)
            x: Math.max(16, Math.min(root.width - width - 16, root.selX + root.selW * 0.5 - width * 0.5))
            y: (root.selY + root.selH + height + 16 < root.height)
                ? (root.selY + root.selH + 14)
                : Math.max(16, root.selY - height - 14)

            RowLayout {
                id: qrPillRow
                anchors.centerIn: parent
                spacing: plugin ? plugin.s(8) : 8

                PluginIcon { text: "󰐲"; font.pixelSize: plugin ? plugin.s(16) : 16; color: themeObj ? themeObj.green : "#a6e3a1" }

                PluginText {
                    Layout.maximumWidth: plugin ? plugin.s(210) : 210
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
                            mainObj.closeOverlay();
                        }
                    }
                }
            }
        }

        // Integrated Android-style Result Sheet (stays seamlessly inside the overlay on the desktop!)
        Rectangle {
            id: resultSheet
            visible: root.showSheetHere
            z: 6
            radius: plugin ? plugin.s(22) : 22
            color: themeObj ? themeObj.base : "#1e1e2e"

            width: root.dockBottom
                ? Math.min(plugin ? plugin.s(660) : 660, root.width - (plugin ? plugin.s(60) : 60))
                : Math.min(plugin ? plugin.s(440) : 440, root.width * 0.42)
            height: root.dockBottom
                ? Math.min(plugin ? plugin.s(430) : 430, root.height * 0.46)
                : Math.min(root.height - (plugin ? plugin.s(110) : 110), plugin ? plugin.s(650) : 650)

            x: root.dockBottom
                ? (root.width - width) * 0.5
                : (root.dockLeft ? (plugin ? plugin.s(26) : 26) : (root.width - width - (plugin ? plugin.s(26) : 26)))
            y: root.dockBottom
                ? (root.height - height - (plugin ? plugin.s(20) : 20))
                : Math.max(plugin ? plugin.s(74) : 74, (root.height - height) * 0.5)

            MouseArea { anchors.fill: parent; hoverEnabled: true }

            ColumnLayout {
                anchors.fill: parent
                anchors.leftMargin: plugin ? plugin.s(16) : 16
                anchors.rightMargin: plugin ? plugin.s(16) : 16
                anchors.topMargin: plugin ? plugin.s(10) : 10
                anchors.bottomMargin: plugin ? plugin.s(14) : 14
                spacing: plugin ? plugin.s(10) : 10

                // Android sheet handle pill
                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    width: plugin ? plugin.s(38) : 38
                    height: plugin ? plugin.s(4) : 4
                    radius: 2
                    color: themeObj ? themeObj.surface2 : "#585b70"
                }

                // Search capsule with cropped thumbnail + "Дополните запрос" + loading bar
                Rectangle {
                    Layout.fillWidth: true
                    height: plugin ? plugin.s(46) : 46
                    radius: height / 2
                    color: themeObj ? themeObj.surface0 : "#313244"
                    clip: true

                    RowLayout {
                        anchors.fill: parent
                        anchors.leftMargin: plugin ? plugin.s(14) : 14
                        anchors.rightMargin: plugin ? plugin.s(8) : 8
                        spacing: plugin ? plugin.s(10) : 10

                        PluginIcon { text: "󰋯"; font.pixelSize: plugin ? plugin.s(17) : 17; color: themeObj ? themeObj.blue : "#89b4fa" }

                        Rectangle {
                            visible: !!(mainObj && mainObj.sheetCropPath !== "")
                            width: plugin ? plugin.s(34) : 34
                            height: plugin ? plugin.s(34) : 34
                            radius: plugin ? plugin.s(9) : 9
                            color: themeObj ? themeObj.surface1 : "#45475a"
                            clip: true

                            Image {
                                anchors.fill: parent
                                source: (mainObj && mainObj.sheetCropPath !== "")
                                    ? ("file://" + mainObj.sheetCropPath + "?v=" + mainObj.sheetCropSeq)
                                    : ""
                                cache: false
                                fillMode: Image.PreserveAspectCrop
                                smooth: true
                            }
                        }

                        TextInput {
                            id: sheetSearchInput
                            Layout.fillWidth: true
                            text: mainObj ? mainObj.sheetQuery : ""
                            font.family: themeObj ? themeObj.fontFamily : "sans-serif"
                            font.pixelSize: plugin ? plugin.s(13) : 13
                            color: themeObj ? themeObj.text : "#cdd6f4"
                            selectionColor: themeObj ? themeObj.blue : "#89b4fa"
                            clip: true

                            onAccepted: {
                                if (mainObj && text.trim() !== "") {
                                    mainObj.searchTextInSheet(root.screenName, text.trim());
                                }
                            }

                            PluginText {
                                anchors.fill: parent
                                verticalAlignment: Text.AlignVCenter
                                visible: sheetSearchInput.text === ""
                                text: plugin ? plugin.t("sheet.addSearch", "Add to your search") : "Add to your search"
                                textFormat: Text.PlainText
                                font.pixelSize: plugin ? plugin.s(13) : 13
                                color: themeObj ? themeObj.subtext0 : "#a6adc8"
                                elide: Text.ElideRight
                            }
                        }

                        PluginIconButton {
                            icon: "󰅖"
                            size: plugin ? plugin.s(28) : 28
                            iconFontSize: plugin ? plugin.s(13) : 13
                            accentColor: themeObj ? themeObj.surface1 : "#45475a"
                            textColor: themeObj ? themeObj.subtext0 : "#a6adc8"
                            onClicked: root.resetSelection()
                        }
                    }

                    Rectangle {
                        visible: !!(mainObj && (mainObj.sheetLoading || mainObj.handoffLoading))
                        anchors.bottom: parent.bottom
                        height: 2.5
                        width: parent.width * 0.36
                        x: (parent.width - width) * root.loadSweep
                        radius: 2
                        color: themeObj ? themeObj.blue : "#89b4fa"
                    }
                }

                // Compact optional browser handoff pills (ONLY opens browser if clicked!)
                RowLayout {
                    Layout.fillWidth: true
                    spacing: plugin ? plugin.s(6) : 6

                    PluginButton {
                        Layout.fillWidth: true
                        enabled: !(mainObj && mainObj.handoffLoading)
                        icon: "󰋯"
                        text: "Google Lens"
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        onClicked: if (mainObj) mainObj.openVisualHandoff("lens")
                    }

                    PluginButton {
                        Layout.fillWidth: true
                        enabled: !(mainObj && mainObj.handoffLoading)
                        icon: "󰍉"
                        text: "Yandex"
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        onClicked: if (mainObj) mainObj.openVisualHandoff("yandex")
                    }

                    PluginButton {
                        Layout.fillWidth: true
                        enabled: !(mainObj && mainObj.handoffLoading)
                        icon: "󰖟"
                        text: "Bing"
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        onClicked: if (mainObj) mainObj.openVisualHandoff("bing")
                    }

                    PluginIconButton {
                        visible: !!(mainObj && mainObj.sheetCropPath !== "")
                        icon: "󰆏"
                        size: plugin ? plugin.s(32) : 32
                        iconFontSize: plugin ? plugin.s(14) : 14
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        textColor: themeObj ? themeObj.text : "#cdd6f4"
                        onClicked: {
                            if (mainObj) {
                                mainObj.copyCroppedImage();
                                root.showToast(plugin ? plugin.t("sheet.imageCopied", "Image copied") : "Image copied");
                            }
                        }
                    }
                }

                // Scrollable results area
                Flickable {
                    id: sheetFlick
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    contentWidth: width
                    contentHeight: sheetContentCol.implicitHeight
                    boundsBehavior: Flickable.StopAtBounds

                    ColumnLayout {
                        id: sheetContentCol
                        width: sheetFlick.width
                        spacing: plugin ? plugin.s(10) : 10

                        // Shimmer placeholders (~1.5s)
                        GridLayout {
                            visible: !!(mainObj && mainObj.sheetLoading)
                            Layout.fillWidth: true
                            columns: root.dockBottom ? 3 : 2
                            columnSpacing: plugin ? plugin.s(8) : 8
                            rowSpacing: plugin ? plugin.s(8) : 8

                            Repeater {
                                model: root.dockBottom ? 3 : 4
                                delegate: Rectangle {
                                    Layout.fillWidth: true
                                    height: plugin ? plugin.s(128) : 128
                                    radius: root.radiusVal
                                    color: themeObj ? themeObj.surface0 : "#313244"
                                    SequentialAnimation on opacity {
                                        loops: Animation.Infinite
                                        running: !!(mainObj && mainObj.sheetLoading)
                                        NumberAnimation { from: 0.4; to: 0.85; duration: 550 }
                                        NumberAnimation { from: 0.85; to: 0.4; duration: 550 }
                                    }
                                }
                            }
                        }

                        // QR code detected card
                        Rectangle {
                            visible: !!(mainObj && !mainObj.sheetLoading && mainObj.sheetQrText !== "")
                            Layout.fillWidth: true
                            implicitHeight: qrRow.implicitHeight + (plugin ? plugin.s(18) : 18)
                            radius: root.radiusVal
                            color: themeObj ? themeObj.surface0 : "#313244"

                            RowLayout {
                                id: qrRow
                                anchors.fill: parent
                                anchors.margins: plugin ? plugin.s(9) : 9
                                spacing: plugin ? plugin.s(8) : 8

                                PluginIcon { text: "󰐲"; font.pixelSize: plugin ? plugin.s(15) : 15; color: themeObj ? themeObj.green : "#a6e3a1" }
                                PluginText {
                                    Layout.fillWidth: true
                                    text: mainObj ? mainObj.sheetQrText : ""
                                    textFormat: Text.PlainText
                                    font.pixelSize: plugin ? plugin.s(12) : 12
                                    font.bold: true
                                    elide: Text.ElideMiddle
                                }
                                PluginButton {
                                    icon: "󰆏"
                                    text: plugin ? plugin.t("action.copy", "Copy") : "Copy"
                                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                    onClicked: {
                                        if (mainObj) {
                                            mainObj.copyText(mainObj.sheetQrText);
                                            root.showToast(plugin ? plugin.t("popup.copied", "Copied!") : "Copied!");
                                        }
                                    }
                                }
                                PluginButton {
                                    visible: !!(mainObj && Helpers.isHttpUrl(mainObj.sheetQrText))
                                    icon: "󰏌"
                                    text: plugin ? plugin.t("action.openLink", "Open") : "Open"
                                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                    onClicked: if (mainObj) mainObj.openExternalUrl(mainObj.sheetQrText)
                                }
                            }
                        }

                        // Best match / character banner
                        Rectangle {
                            visible: !!(mainObj && !mainObj.sheetLoading && mainObj.sheetBestGuess !== "")
                            Layout.fillWidth: true
                            implicitHeight: bestRow.implicitHeight + (plugin ? plugin.s(14) : 14)
                            radius: root.radiusVal
                            color: themeObj ? themeObj.surface0 : "#313244"

                            RowLayout {
                                id: bestRow
                                anchors.fill: parent
                                anchors.leftMargin: plugin ? plugin.s(10) : 10
                                anchors.rightMargin: plugin ? plugin.s(10) : 10
                                spacing: plugin ? plugin.s(8) : 8

                                PluginIcon { text: "󰋯"; font.pixelSize: plugin ? plugin.s(15) : 15; color: themeObj ? themeObj.mauve : "#cba6f7" }
                                PluginText {
                                    Layout.fillWidth: true
                                    text: mainObj ? mainObj.sheetBestGuess : ""
                                    textFormat: Text.PlainText
                                    font.pixelSize: plugin ? plugin.s(13) : 13
                                    font.bold: true
                                    elide: Text.ElideRight
                                }
                            }
                        }

                        // Visual matches grid (SauceNAO anime/art + trace.moe + Bing thumbnails)
                        GridLayout {
                            visible: !!(mainObj && !mainObj.sheetLoading && mainObj.sheetVisualMatches.length > 0)
                            Layout.fillWidth: true
                            columns: root.dockBottom ? 3 : 2
                            columnSpacing: plugin ? plugin.s(8) : 8
                            rowSpacing: plugin ? plugin.s(8) : 8

                            Repeater {
                                model: mainObj ? mainObj.sheetVisualMatches : []

                                delegate: Rectangle {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    implicitHeight: plugin ? plugin.s(154) : 154
                                    radius: root.radiusVal
                                    color: themeObj ? themeObj.surface0 : "#313244"
                                    clip: true

                                    MouseArea {
                                        anchors.fill: parent
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: if (mainObj) mainObj.openExternalUrl(modelData.url)
                                    }

                                    ColumnLayout {
                                        anchors.fill: parent
                                        spacing: 0

                                        Image {
                                            Layout.fillWidth: true
                                            Layout.preferredHeight: plugin ? plugin.s(100) : 100
                                            source: modelData.thumb || ""
                                            fillMode: Image.PreserveAspectCrop
                                            asynchronous: true
                                            smooth: true
                                        }

                                        ColumnLayout {
                                            Layout.fillWidth: true
                                            Layout.fillHeight: true
                                            Layout.margins: plugin ? plugin.s(7) : 7
                                            spacing: 2

                                            PluginText {
                                                Layout.fillWidth: true
                                                text: modelData.domain || ""
                                                textFormat: Text.PlainText
                                                font.pixelSize: plugin ? plugin.s(10) : 10
                                                color: themeObj ? themeObj.subtext0 : "#a6adc8"
                                                elide: Text.ElideRight
                                            }

                                            PluginText {
                                                Layout.fillWidth: true
                                                text: modelData.title || ""
                                                textFormat: Text.PlainText
                                                font.pixelSize: plugin ? plugin.s(11) : 11
                                                font.bold: true
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Selectable recognized text card
                        Rectangle {
                            visible: !!(mainObj && !mainObj.sheetLoading && mainObj.sheetOcrText !== "")
                            Layout.fillWidth: true
                            implicitHeight: ocrCol.implicitHeight + (plugin ? plugin.s(18) : 18)
                            radius: root.radiusVal
                            color: themeObj ? themeObj.surface0 : "#313244"

                            ColumnLayout {
                                id: ocrCol
                                anchors.fill: parent
                                anchors.margins: plugin ? plugin.s(10) : 10
                                spacing: plugin ? plugin.s(6) : 6

                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: plugin ? plugin.s(6) : 6
                                    PluginIcon { text: "󰊄"; font.pixelSize: plugin ? plugin.s(14) : 14; color: themeObj ? themeObj.blue : "#89b4fa" }
                                    PluginText {
                                        Layout.fillWidth: true
                                        text: plugin ? plugin.t("sheet.textFound", "Recognized text") : "Recognized text"
                                        textFormat: Text.PlainText
                                        font.pixelSize: plugin ? plugin.s(11) : 11
                                        font.bold: true
                                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                                    }
                                    PluginIconButton {
                                        icon: "󰍉"
                                        size: plugin ? plugin.s(26) : 26
                                        iconFontSize: plugin ? plugin.s(13) : 13
                                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                        textColor: themeObj ? themeObj.teal : "#94e2d5"
                                        onClicked: if (mainObj) mainObj.searchTextInSheet(root.screenName, mainObj.sheetOcrText)
                                    }
                                    PluginIconButton {
                                        icon: "󰆏"
                                        size: plugin ? plugin.s(26) : 26
                                        iconFontSize: plugin ? plugin.s(13) : 13
                                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                        textColor: themeObj ? themeObj.text : "#cdd6f4"
                                        onClicked: {
                                            if (mainObj) {
                                                mainObj.recordLiveTextCopy(mainObj.sheetOcrText);
                                                root.showToast(plugin ? plugin.t("popup.copied", "Copied!") : "Copied!");
                                            }
                                        }
                                    }
                                }

                                TextEdit {
                                    id: ocrEdit
                                    Layout.fillWidth: true
                                    text: mainObj ? mainObj.sheetOcrText : ""
                                    textFormat: TextEdit.PlainText
                                    readOnly: true
                                    selectByMouse: true
                                    wrapMode: TextEdit.Wrap
                                    font.family: themeObj ? themeObj.fontFamily : "sans-serif"
                                    font.pixelSize: plugin ? plugin.s(12) : 12
                                    color: themeObj ? themeObj.text : "#cdd6f4"
                                    selectionColor: themeObj ? themeObj.blue : "#89b4fa"
                                    selectedTextColor: themeObj ? themeObj.base : "#1e1e2e"
                                }
                            }
                        }

                        // Web results list
                        Repeater {
                            model: (mainObj && !mainObj.sheetLoading) ? mainObj.sheetWebResults : []

                            delegate: Rectangle {
                                required property var modelData
                                Layout.fillWidth: true
                                implicitHeight: wrCol.implicitHeight + (plugin ? plugin.s(16) : 16)
                                radius: root.radiusVal
                                color: themeObj ? themeObj.surface0 : "#313244"

                                MouseArea {
                                    anchors.fill: parent
                                    cursorShape: Qt.PointingHandCursor
                                    onClicked: if (mainObj) mainObj.openExternalUrl(modelData.url)
                                }

                                ColumnLayout {
                                    id: wrCol
                                    anchors.fill: parent
                                    anchors.margins: plugin ? plugin.s(9) : 9
                                    spacing: 2

                                    PluginText {
                                        Layout.fillWidth: true
                                        text: modelData.domain || ""
                                        textFormat: Text.PlainText
                                        font.pixelSize: plugin ? plugin.s(10) : 10
                                        color: themeObj ? themeObj.blue : "#89b4fa"
                                        elide: Text.ElideRight
                                    }

                                    PluginText {
                                        Layout.fillWidth: true
                                        text: modelData.title || ""
                                        textFormat: Text.PlainText
                                        font.pixelSize: plugin ? plugin.s(12) : 12
                                        font.bold: true
                                        wrapMode: Text.WordWrap
                                        maximumLineCount: 2
                                        elide: Text.ElideRight
                                    }

                                    PluginText {
                                        visible: !!(modelData.snippet && modelData.snippet !== "")
                                        Layout.fillWidth: true
                                        text: modelData.snippet || ""
                                        textFormat: Text.PlainText
                                        font.pixelSize: plugin ? plugin.s(11) : 11
                                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                                        wrapMode: Text.WordWrap
                                        maximumLineCount: 2
                                        elide: Text.ElideRight
                                    }
                                }
                            }
                        }

                        // Fallback notice
                        Rectangle {
                            visible: !!(mainObj && !mainObj.sheetLoading
                                && mainObj.sheetOcrText === "" && mainObj.sheetQrText === ""
                                && mainObj.sheetVisualMatches.length === 0 && mainObj.sheetWebResults.length === 0)
                            Layout.fillWidth: true
                            implicitHeight: emptyNotice.implicitHeight + (plugin ? plugin.s(20) : 20)
                            radius: root.radiusVal
                            color: themeObj ? themeObj.surface0 : "#313244"

                            PluginText {
                                id: emptyNotice
                                anchors.fill: parent
                                anchors.margins: plugin ? plugin.s(10) : 10
                                horizontalAlignment: Text.AlignHCenter
                                wrapMode: Text.WordWrap
                                text: mainObj && mainObj.sheetError !== ""
                                    ? mainObj.sheetError
                                    : (plugin ? plugin.t("sheet.noMatches", "Tap Google Lens, Yandex, or Bing above to view full visual results.") : "Tap Google Lens, Yandex, or Bing above to view full visual results.")
                                textFormat: Text.PlainText
                                font.pixelSize: plugin ? plugin.s(11) : 11
                                color: themeObj ? themeObj.subtext0 : "#a6adc8"
                            }
                        }
                    }
                }
            }
        }

        // Toast pill ("Copied!")
        PluginCard {
            visible: root.toastMessage !== ""
            z: 9
            anchors.bottom: parent.bottom
            anchors.bottomMargin: root.showSheetHere ? (plugin ? plugin.s(16) : 16) : (plugin ? plugin.s(96) : 96)
            anchors.horizontalCenter: parent.horizontalCenter
            baseColor: themeObj ? themeObj.base : "#1e1e2e"
            implicitWidth: toastRow.implicitWidth + (plugin ? plugin.s(22) : 22)
            implicitHeight: toastRow.implicitHeight + (plugin ? plugin.s(12) : 12)

            RowLayout {
                id: toastRow
                anchors.centerIn: parent
                spacing: plugin ? plugin.s(6) : 6

                PluginIcon { text: "󰄬"; font.pixelSize: plugin ? plugin.s(14) : 14; color: themeObj ? themeObj.green : "#a6e3a1" }
                PluginText { text: root.toastMessage; textFormat: Text.PlainText; font.pixelSize: plugin ? plugin.s(12) : 12; font.bold: true }
            }
        }
    }
}
