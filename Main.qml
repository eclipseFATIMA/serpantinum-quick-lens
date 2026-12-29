import QtQuick
import Quickshell
import Quickshell.Io
import qs.sdk
import "LensHelpers.js" as Helpers

PluginMain {
    id: root

    readonly property bool canExec: !!(plugin && plugin.permissions && plugin.permissions.has("exec"))
    readonly property bool canClipboard: !!(plugin && plugin.permissions && plugin.permissions.has("clipboard") && plugin.clipboard)
    readonly property bool canNetwork: !!(plugin && plugin.permissions && plugin.permissions.has("network"))

    readonly property string selectionMode: {
        var m = plugin ? String(plugin.setting("selectionMode", "circle") || "circle") : "circle";
        return (m === "slurp") ? "slurp" : "circle";
    }
    readonly property string ocrLang: plugin ? String(plugin.setting("ocrLang", "eng+rus") || "eng+rus").trim() : "eng+rus"
    readonly property string visualEngine: {
        var e = plugin ? String(plugin.setting("visualEngine", "lens") || "lens") : "lens";
        return ["lens", "yandex", "bing"].indexOf(e) >= 0 ? e : "lens";
    }
    readonly property bool visualUpload: plugin ? !!plugin.setting("visualUpload", true) : true
    readonly property string textSearchEngine: {
        var e = plugin ? String(plugin.setting("textSearchEngine", "google") || "google") : "google";
        return ["google", "duckduckgo", "yandex"].indexOf(e) >= 0 ? e : "google";
    }
    readonly property bool autoOpenQr: plugin ? !!plugin.setting("autoOpenQr", false) : false
    readonly property bool notifyResults: plugin ? !!plugin.setting("notifyResults", true) : true

    // Discovered tools & languages
    property var availableLangs: ["eng"]
    property bool hasGrim: true
    property bool hasSlurp: true
    property bool hasTesseract: true
    property bool hasZbar: true
    property bool _capsLoaded: false

    // Active overlay & capture state
    property bool busy: false
    property bool overlayWorking: false
    property string activeMode: "visual"
    property var frozenFiles: ({})
    property int freezeSeq: 0
    property string errorText: ""
    property bool justSucceeded: false
    property string lastSummary: ""
    property string overlayQrText: ""

    // Live Text word boxes per screen
    property var screenWords: ({})

    // Integrated Android-style result sheet state (right inside OverlayWindow!)
    property bool sheetOpen: false
    property bool sheetLoading: false
    property bool handoffLoading: false
    property string sheetScreen: ""
    property string sheetError: ""
    property string sheetCropPath: ""
    property int sheetCropSeq: 0
    property string sheetQuery: ""
    property string sheetBestGuess: ""
    property string sheetOcrText: ""
    property string sheetQrText: ""
    property var sheetVisualMatches: []
    property var sheetWebResults: []

    // Persistent history
    property var history: []

    property bool _unloading: false
    property string _pendingCaptureMode: ""
    property bool _pendingForceSlurp: false
    property int _analyzeToken: 0

    function _t(key, fallback) {
        return plugin ? plugin.t(key, fallback) : fallback;
    }

    function _backendPath() {
        return plugin ? (plugin.path + "/ocr_backend.py") : "";
    }

    function clearError() {
        errorText = "";
    }

    function setOcrLang(lang) {
        if (!plugin || !lang) return;
        plugin.setSetting("ocrLang", String(lang));
    }

    function refreshCapabilities() {
        if (!plugin || !canExec || _unloading) return;
        plugin.exec(["python3", _backendPath(), "langs"], function(code, stdout) {
            if (_unloading) return;
            if (code !== 0 || !stdout) return;
            try {
                var data = JSON.parse(stdout.trim());
                if (data && data.ok) {
                    if (Array.isArray(data.languages) && data.languages.length > 0) {
                        availableLangs = data.languages;
                        if (ocrLang === "eng" && data.languages.indexOf("eng+rus") >= 0 && _uiLocale() === "ru") {
                            setOcrLang("eng+rus");
                        }
                    }
                    hasGrim = !!data.hasGrim;
                    hasSlurp = !!data.hasSlurp;
                    hasTesseract = !!data.hasTesseract;
                    hasZbar = !!data.hasZbar;
                    _capsLoaded = true;
                }
            } catch (e) {}
        });
    }

    function copyText(text) {
        var s = String(text || "");
        if (s === "" || !plugin) return;
        if (canClipboard) {
            plugin.clipboard.copy(s);
        } else if (canExec) {
            plugin.exec(["wl-copy", "--", s], null);
        }
    }

    function copyCroppedImage() {
        if (!plugin || !canExec || sheetCropPath === "") return;
        plugin.exec(["python3", _backendPath(), "copy-image", sheetCropPath], null);
    }

    function _uiLocale() {
        var loc = String(Qt.locale().name || "en");
        return loc.indexOf("ru") === 0 ? "ru" : "en";
    }

    function openFloatingApp(url, selCx, screenName) {
        if (!plugin || !url || !Helpers.isHttpUrl(url)) return;
        if (canExec) {
            var argv = ["python3", _backendPath(), "open-app", url, "--profile-dir", plugin.cacheDir + "/lens-profile"];
            if (typeof selCx === "number" && selCx >= 0 && selCx <= 1) argv.push("--sel-cx", String(selCx));
            if (screenName) argv.push("--screen", String(screenName));
            plugin.exec(argv, null);
        } else {
            plugin.openUrl(url);
        }
    }

    function searchWebTextFloating(text, selCx, screenName) {
        var q = String(text || "").trim();
        if (!plugin || q === "") return;
        var u = Helpers.buildTextSearchUrl(textSearchEngine, q);
        openFloatingApp(u, selCx, screenName);
        _pushHistory({
            id: Date.now() + "_" + Math.floor(Math.random() * 10000),
            kind: "search_text",
            text: q,
            url: u,
            isUrl: true,
            timestamp: Qt.formatTime(new Date(), "hh:mm")
        });
    }

    function runFloatingLensSelection(screenName, mode, rx, ry, rw, rh, cb) {
        if (!plugin || !canExec || _unloading) return;
        var srcPath = frozenPathForScreen(screenName);
        if (srcPath === "") return;

        var m = ["ocr", "qr", "search_text", "visual"].indexOf(mode) >= 0 ? mode : "visual";
        activeMode = m;
        overlayWorking = true;
        overlayQrText = "";
        var token = ++_analyzeToken;

        if (m === "visual") {
            var selCx = rx + rw * 0.5;
            var argv = [
                "python3", _backendPath(), "lens-popup",
                "--source", srcPath,
                "--rx", String(rx),
                "--ry", String(ry),
                "--rw", String(rw),
                "--rh", String(rh),
                "--sel-cx", String(selCx),
                "--screen", String(screenName || ""),
                "--engine", visualEngine,
                "--hl", _uiLocale(),
                "--profile-dir", plugin.cacheDir + "/lens-profile"
            ];
            if (visualUpload && canNetwork) argv.push("--allow-upload");

            plugin.exec(argv, function(code, stdout) {
                if (_unloading || token !== _analyzeToken) return;
                overlayWorking = false;
                var data = null;
                try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
                if (code !== 0 || !data || !data.ok) {
                    var err = (data && data.error) ? String(data.error) : _t("error.failed", "Recognition failed.");
                    if (cb) cb(false, err);
                    return;
                }
                if (data.kind === "qr" && data.qrText) {
                    var qtxt = String(data.qrText);
                    overlayQrText = qtxt;
                    copyText(qtxt);
                    var qUrl = Helpers.isHttpUrl(qtxt);
                    _pushHistory({
                        id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                        kind: "qr",
                        text: qtxt,
                        url: qUrl ? qtxt : "",
                        isUrl: qUrl,
                        timestamp: Qt.formatTime(new Date(), "hh:mm")
                    });
                    if (qUrl && autoOpenQr) openExternalUrl(qtxt);
                    justSucceeded = true;
                    lastSummary = Helpers.previewText(qtxt, 72);
                    successBadgeTimer.restart();
                    if (cb) cb(true, "qr");
                    return;
                }

                // Floating 460x740 Google Lens mini-window opened via uploadbyurl! Close overlay cleanly.
                var engName = Helpers.engineLabel(visualEngine);
                _pushHistory({
                    id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                    kind: "visual",
                    text: engName,
                    url: String(data.url || ""),
                    isUrl: !!data.url,
                    timestamp: Qt.formatTime(new Date(), "hh:mm")
                });
                justSucceeded = true;
                lastSummary = engName;
                successBadgeTimer.restart();
                if (data.method === "clipboard" && notifyResults && plugin) {
                    plugin.notify(_t("notify.visualTitle", "Visual search"), _t("notify.visualPaste", "Image copied — press Ctrl+V"), { icon: "edit-find" });
                }
                closeOverlay();
            });
            return;
        }

        // Fast OCR / QR / Text search mode (~0.3s)
        var argvOcr = [
            "python3", _backendPath(), "ocr-crop",
            "--mode", m,
            "--lang", ocrLang || "eng",
            "--source", srcPath,
            "--rx", String(rx),
            "--ry", String(ry),
            "--rw", String(rw),
            "--rh", String(rh)
        ];
        plugin.exec(argvOcr, function(code, stdout) {
            if (_unloading || token !== _analyzeToken) return;
            overlayWorking = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (code !== 0 || !data || !data.ok) {
                var err = (data && data.error) ? String(data.error) : _t("error.emptyOcr", "No text found in the selected area.");
                if (cb) cb(false, err);
                return;
            }
            var kind = String(data.kind || m);
            var txt = String(data.text || "").trim();
            if (txt === "") {
                if (cb) cb(false, _t("error.emptyOcr", "No text found in the selected area."));
                return;
            }
            copyText(txt);
            var isUrl = Helpers.isHttpUrl(txt);
            _pushHistory({
                id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                kind: kind,
                text: txt,
                url: isUrl ? txt : "",
                isUrl: isUrl,
                timestamp: Qt.formatTime(new Date(), "hh:mm")
            });
            justSucceeded = true;
            lastSummary = Helpers.previewText(txt, 72);
            successBadgeTimer.restart();
            if (kind === "qr") {
                overlayQrText = txt;
                if (isUrl && autoOpenQr) openExternalUrl(txt);
                if (cb) cb(true, "qr");
            } else if (kind === "search_text") {
                searchWebTextFloating(txt, rx + rw * 0.5, screenName);
                closeOverlay();
            } else {
                if (notifyResults && plugin) {
                    plugin.notify(_t("notify.ocrTitle", "Text copied"), Helpers.previewText(txt, 90), { icon: "edit-copy" });
                }
                if (cb) cb(true, "ocr");
            }
        });
    }

    function openExternalUrl(url) {
        if (!plugin || !url || !Helpers.isHttpUrl(url)) return;
        plugin.openUrl(url);
    }

    function openVisualHandoff(engineKey) {
        if (!plugin || !canExec || sheetCropPath === "" || handoffLoading) return;
        var eng = engineKey || visualEngine;
        if (!visualUpload || !canNetwork) {
            copyCroppedImage();
            plugin.openUrl(Helpers.buildVisualHomeUrl(eng));
            return;
        }
        handoffLoading = true;
        plugin.exec(["python3", _backendPath(), "handoff", sheetCropPath, "--engine", eng], function(code, stdout) {
            if (_unloading) return;
            handoffLoading = false;
            try {
                var d = JSON.parse(String(stdout || "").trim());
                if (d && d.ok && d.url) {
                    plugin.openUrl(d.url);
                    return;
                }
            } catch (e) {}
            plugin.openUrl(Helpers.buildVisualHomeUrl(eng));
        });
    }

    function searchWebText(text) {
        if (!plugin || !text) return;
        plugin.openUrl(Helpers.buildTextSearchUrl(textSearchEngine, text));
    }

    function recordLiveTextCopy(text) {
        var s = String(text || "").trim();
        if (s === "") return;
        copyText(s);
        justSucceeded = true;
        lastSummary = Helpers.previewText(s, 72);
        successBadgeTimer.restart();
        var isUrl = Helpers.isHttpUrl(s);
        _pushHistory({
            id: Date.now() + "_" + Math.floor(Math.random() * 10000),
            kind: isUrl ? "qr" : "ocr",
            text: s,
            url: isUrl ? s : "",
            isUrl: isUrl,
            timestamp: Qt.formatTime(new Date(), "hh:mm")
        });
    }

    function clearSheet() {
        _analyzeToken++;
        sheetOpen = false;
        sheetLoading = false;
        handoffLoading = false;
        sheetError = "";
        sheetQuery = "";
        sheetBestGuess = "";
        sheetOcrText = "";
        sheetQrText = "";
        sheetVisualMatches = [];
        sheetWebResults = [];
    }

    function startCapture(mode, forceSlurp) {
        if (!plugin || !canExec) {
            errorText = _t("error.noExec", "Command execution permission is required.");
            return false;
        }
        if (busy) return false;

        var m = ["ocr", "qr", "search_text", "visual"].indexOf(mode) >= 0 ? mode : "visual";
        activeMode = m;
        errorText = "";
        _pendingCaptureMode = m;
        _pendingForceSlurp = !!forceSlurp;

        plugin.popups.close("lens");
        captureDelayTimer.restart();
        return true;
    }

    function _launchPendingCapture() {
        if (_unloading || !plugin || !canExec) return;
        var useSlurp = _pendingForceSlurp || selectionMode === "slurp";
        if (useSlurp) {
            _runSlurpCapture(_pendingCaptureMode);
        } else {
            _freezeAndOpenOverlay(_pendingCaptureMode);
        }
    }

    function _freezeAndOpenOverlay(mode) {
        busy = true;
        activeMode = mode;
        clearSheet();
        screenWords = ({});

        var argv = ["python3", _backendPath(), "freeze", plugin.cacheDir];
        var screens = Quickshell.screens || [];
        for (var i = 0; i < screens.length; i++) {
            if (screens[i] && screens[i].name) {
                argv.push(String(screens[i].name));
            }
        }

        plugin.exec(argv, function(code, stdout) {
            if (_unloading) return;
            busy = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}

            if (code !== 0 || !data || !data.ok || !data.files) {
                errorText = (data && data.error) ? String(data.error) : _t("error.captureFailed", "Could not capture screen.");
                return;
            }
            frozenFiles = data.files;
            freezeSeq++;
            plugin.windows.open("overlay");

            var seqSnap = freezeSeq;
            for (var key in data.files) {
                _indexScreenWords(key, data.files[key], seqSnap);
            }
        });
    }

    function _indexScreenWords(screenKey, imgPath, seqSnap) {
        if (!plugin || !canExec || !imgPath || _unloading) return;
        plugin.exec(["python3", _backendPath(), "words", imgPath, "--lang", ocrLang || "eng"], function(code, stdout) {
            if (_unloading || seqSnap !== freezeSeq) return;
            if (code !== 0 || !stdout) return;
            try {
                var data = JSON.parse(stdout.trim());
                if (data && data.ok && Array.isArray(data.words)) {
                    var next = Object.assign({}, screenWords);
                    next[screenKey] = data.words;
                    screenWords = next;
                }
            } catch (e) {}
        });
    }

    function wordsForScreen(screenName) {
        if (!screenWords) return [];
        if (screenName && screenWords[screenName]) return screenWords[screenName];
        if (screenWords["__all__"]) return screenWords["__all__"];
        var keys = Object.keys(screenWords);
        return keys.length > 0 ? screenWords[keys[0]] : [];
    }

    function frozenPathForScreen(screenName) {
        if (!frozenFiles) return "";
        if (screenName && frozenFiles[screenName]) return String(frozenFiles[screenName]);
        if (frozenFiles["__all__"]) return String(frozenFiles["__all__"]);
        var keys = Object.keys(frozenFiles);
        return keys.length > 0 ? String(frozenFiles[keys[0]]) : "";
    }

    function closeOverlay() {
        clearSheet();
        overlayWorking = false;
        overlayQrText = "";
        screenWords = ({});
        if (plugin) plugin.windows.close("overlay");
        _cleanupTempFiles();
    }

    // Ultra-fast parallel (~1.5s) analysis directly inside the integrated overlay sheet!
    function analyzeOverlaySelection(screenName, rx, ry, rw, rh) {
        if (!plugin || !canExec || _unloading) return;
        var srcPath = frozenPathForScreen(screenName);
        if (srcPath === "") return;

        var token = ++_analyzeToken;
        var cropDst = plugin.cacheDir + "/crop_" + token + ".jpg";

        sheetScreen = screenName || "";
        sheetOpen = true;
        sheetLoading = true;
        handoffLoading = false;
        sheetError = "";
        sheetQuery = "";
        sheetBestGuess = "";
        sheetOcrText = "";
        sheetQrText = "";
        sheetVisualMatches = [];
        sheetWebResults = [];

        var argv = [
            "python3", _backendPath(), "analyze",
            "--lang", ocrLang || "eng",
            "--source", srcPath,
            "--crop-out", cropDst,
            "--rx", String(rx),
            "--ry", String(ry),
            "--rw", String(rw),
            "--rh", String(rh)
        ];
        if (canNetwork) argv.push("--allow-network");

        plugin.exec(argv, function(code, stdout) {
            if (_unloading || token !== _analyzeToken) return;
            sheetLoading = false;

            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (code !== 0 || !data || !data.ok) {
                sheetError = (data && data.error) ? String(data.error) : _t("error.failed", "Recognition failed.");
                return;
            }

            sheetCropPath = String(data.cropPath || "");
            sheetCropSeq++;
            sheetOcrText = String(data.ocrText || "");
            sheetQrText = String(data.qrText || "");
            sheetBestGuess = String(data.bestGuess || "");
            sheetVisualMatches = Array.isArray(data.visualMatches) ? data.visualMatches : [];
            sheetWebResults = Array.isArray(data.webResults) ? data.webResults : [];
            sheetQuery = sheetBestGuess || (sheetOcrText ? sheetOcrText.split("\n")[0].slice(0, 90) : "");

            if (sheetQrText !== "") {
                copyText(sheetQrText);
                var qUrl = Helpers.isHttpUrl(sheetQrText);
                _pushHistory({
                    id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                    kind: "qr",
                    text: sheetQrText,
                    url: qUrl ? sheetQrText : "",
                    isUrl: qUrl,
                    timestamp: Qt.formatTime(new Date(), "hh:mm")
                });
                if (qUrl && autoOpenQr) openExternalUrl(sheetQrText);
            } else if (sheetBestGuess !== "" || sheetVisualMatches.length > 0) {
                var topTitle = sheetBestGuess || sheetVisualMatches[0].title;
                var topUrl = sheetVisualMatches.length > 0 ? sheetVisualMatches[0].url : Helpers.buildTextSearchUrl(textSearchEngine, topTitle);
                _pushHistory({
                    id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                    kind: "visual",
                    text: topTitle,
                    url: topUrl,
                    isUrl: true,
                    timestamp: Qt.formatTime(new Date(), "hh:mm")
                });
            } else if (sheetOcrText !== "") {
                copyText(sheetOcrText);
                var oUrl = Helpers.isHttpUrl(sheetOcrText);
                _pushHistory({
                    id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                    kind: "ocr",
                    text: sheetOcrText,
                    url: oUrl ? sheetOcrText : "",
                    isUrl: oUrl,
                    timestamp: Qt.formatTime(new Date(), "hh:mm")
                });
            }

            justSucceeded = true;
            lastSummary = sheetBestGuess || Helpers.previewText(sheetQrText || sheetOcrText || "Quick Lens", 70);
            successBadgeTimer.restart();
        });
    }

    function searchTextInSheet(screenName, queryText) {
        if (!plugin || !canExec || _unloading) return;
        var q = String(queryText || "").trim();
        if (q === "") return;

        var token = ++_analyzeToken;
        sheetScreen = screenName || sheetScreen;
        sheetOpen = true;
        sheetLoading = true;
        sheetError = "";
        sheetQuery = q;
        sheetBestGuess = "";
        sheetVisualMatches = [];
        sheetWebResults = [];

        if (!canNetwork) {
            sheetLoading = false;
            sheetError = _t("error.noNetwork", "Network permission is disabled.");
            return;
        }

        plugin.exec(["python3", _backendPath(), "search-text", "--query", q], function(code, stdout) {
            if (_unloading || token !== _analyzeToken) return;
            sheetLoading = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (code !== 0 || !data || !data.ok) {
                sheetError = (data && data.error) ? String(data.error) : _t("error.failed", "Search failed.");
                return;
            }
            sheetWebResults = Array.isArray(data.webResults) ? data.webResults : [];
            sheetVisualMatches = Array.isArray(data.visualMatches) ? data.visualMatches : [];
            _pushHistory({
                id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                kind: "search_text",
                text: q,
                url: Helpers.buildTextSearchUrl(textSearchEngine, q),
                isUrl: true,
                timestamp: Qt.formatTime(new Date(), "hh:mm")
            });
        });
    }

    function _runSlurpCapture(mode) {
        if (!plugin || !canExec || _unloading) return;
        busy = true;
        activeMode = mode;
        errorText = "";

        var argv = [
            "python3", _backendPath(), "process",
            "--mode", mode,
            "--lang", ocrLang || "eng",
            "--slurp"
        ];
        if (mode === "visual" && visualUpload && canNetwork) argv.push("--allow-upload");

        plugin.exec(argv, function(code, stdout) {
            if (_unloading) return;
            busy = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (!data || !data.ok) {
                if (data && data.code === "cancelled") return;
                errorText = (data && data.error) ? String(data.error) : _t("error.failed", "Recognition failed.");
                return;
            }
            var kind = String(data.kind || mode);
            justSucceeded = true;
            successBadgeTimer.restart();
            if (kind === "visual" && data.url) {
                plugin.openUrl(data.url);
                return;
            }
            var txt = String(data.text || "").trim();
            if (txt === "") return;
            copyText(txt);
            var isUrl = Helpers.isHttpUrl(txt);
            _pushHistory({
                id: Date.now() + "_" + Math.floor(Math.random() * 10000),
                kind: kind,
                text: txt,
                url: isUrl ? txt : "",
                isUrl: isUrl,
                timestamp: Qt.formatTime(new Date(), "hh:mm")
            });
            if (kind === "search_text") searchWebText(txt);
            else if (kind === "qr" && isUrl && autoOpenQr) openExternalUrl(txt);
            if (notifyResults && plugin) {
                plugin.notify(
                    kind === "qr" ? _t("notify.qrTitle", "QR code copied") : _t("notify.ocrTitle", "Text copied"),
                    Helpers.previewText(txt, 90),
                    { icon: "edit-copy" }
                );
            }
        });
    }

    function _cleanupTempFiles() {
        var files = frozenFiles || {};
        var paths = [];
        for (var k in files) {
            if (files[k]) paths.push(String(files[k]));
        }
        if (sheetCropPath !== "") paths.push(sheetCropPath);
        frozenFiles = ({});
        sheetCropPath = "";
        if (paths.length > 0 && canExec && plugin) {
            plugin.exec(["rm", "-f"].concat(paths), null);
        }
    }

    function _pushHistory(entry) {
        var next = [entry].concat(history);
        if (next.length > 25) next = next.slice(0, 25);
        history = next;
        _saveHistory();
    }

    function clearHistory() {
        history = [];
        _saveHistory();
    }

    function _loadHistory() {
        if (!plugin) return;
        try {
            var raw = historyFile.text();
            if (!raw || raw.trim() === "") return;
            var parsed = JSON.parse(raw);
            if (Array.isArray(parsed)) history = parsed.slice(0, 25);
        } catch (e) {}
    }

    function _saveHistory() {
        if (!plugin) return;
        try {
            historyFile.setText(JSON.stringify(history));
        } catch (e) {}
    }

    Timer {
        id: captureDelayTimer
        interval: 120
        repeat: false
        onTriggered: root._launchPendingCapture()
    }

    Timer {
        id: successBadgeTimer
        interval: 4500
        repeat: false
        onTriggered: root.justSucceeded = false
    }

    FileView {
        id: historyFile
        path: plugin ? (plugin.dataDir + "/history.json") : ""
        preload: true
        printErrors: false
        onLoaded: root._loadHistory()
    }

    Ipc {
        function circleSearch(mode): string { return root.startCapture(mode || "visual", false) ? "ok" : "error"; }
        function ocr(): string { return root.startCapture("ocr", false) ? "ok" : "error"; }
        function qr(): string { return root.startCapture("qr", false) ? "ok" : "error"; }
        function searchText(): string { return root.startCapture("search_text", false) ? "ok" : "error"; }
        function searchImage(): string { return root.startCapture("visual", false) ? "ok" : "error"; }
        function slurpOcr(): string { return root.startCapture("ocr", true) ? "ok" : "error"; }
        function slurpQr(): string { return root.startCapture("qr", true) ? "ok" : "error"; }
        function slurpSearchImage(): string { return root.startCapture("visual", true) ? "ok" : "error"; }
        function status(): string {
            return JSON.stringify({
                busy: root.busy,
                mode: root.activeMode,
                ocrLang: root.ocrLang,
                availableLangs: root.availableLangs,
                historyCount: root.history.length
            });
        }
    }

    onCanExecChanged: if (canExec && !_capsLoaded) refreshCapabilities()

    onLoaded: {
        _loadHistory();
        if (canExec) refreshCapabilities();
    }

    onUnloading: {
        _unloading = true;
        captureDelayTimer.stop();
        successBadgeTimer.stop();
        if (plugin) plugin.windows.close("overlay");
        _cleanupTempFiles();
    }

    Component.onDestruction: {
        _unloading = true;
    }
}
