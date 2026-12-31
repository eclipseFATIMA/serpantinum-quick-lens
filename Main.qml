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
    readonly property bool visualUpload: plugin ? !!plugin.setting("visualUpload", false) : false
    readonly property bool openInBrowserTab: plugin ? !!plugin.setting("openInBrowserTab", false) : false
    readonly property string textSearchEngine: {
        var e = plugin ? String(plugin.setting("textSearchEngine", "google") || "google") : "google";
        return ["google", "duckduckgo", "yandex"].indexOf(e) >= 0 ? e : "google";
    }
    readonly property bool autoOpenQr: plugin ? !!plugin.setting("autoOpenQr", false) : false
    readonly property bool notifyResults: plugin ? !!plugin.setting("notifyResults", true) : true
    readonly property string openHotkey: plugin ? String(plugin.setting("openHotkey", "") || "").trim() : ""
    readonly property string translateTarget: plugin ? String(plugin.setting("translateTarget", "auto") || "auto").trim() : "auto"

    // Inline translation state
    property bool translating: false
    property string translatedText: ""
    property string translatedSrcLang: ""
    property string translatedDstLang: ""
    property string translateError: ""
    property int _translateToken: 0

    // Global hotkey state
    property string hotkeyWm: ""
    property string hotkeyConfigPath: ""
    property bool hotkeySupported: true
    property string hotkeyCommand: "serpantinum ipc call plugins call eclipsefatima.quick-lens circleSearch visual"
    property string hotkeyStatus: ""
    property bool hotkeyError: false
    property bool hotkeyBusy: false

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

    // Persistent history
    property var history: []

    property bool _unloading: false
    property string _pendingCaptureMode: ""
    property bool _pendingForceSlurp: false
    property int _analyzeToken: 0
    property int _activeActionToken: 0
    property string _activeActionMode: ""
    property var _activeActionCallback: null
    property real _activeActionSelCx: -1.0
    property string _activeActionScreen: ""
    property bool _actionStopping: false
    property var _pendingActionSpec: null

    function _t(key, fallback) {
        return plugin ? plugin.t(key, fallback) : fallback;
    }

    function _backendPath() {
        return plugin ? (plugin.path + "/ocr_backend.py") : "";
    }

    function _cacheDir() {
        return plugin ? String(plugin.cacheDir || "") : "";
    }

    function _errorForCode(code, fallbackMsg) {
        var c = String(code || "");
        if (c === "no_tesseract") return _t("error.noTesseract", "tesseract is not installed.");
        if (c === "no_zbar") return _t("error.noZbar", "zbarimg (zbar) is not installed.");
        if (c === "no_grim") return _t("error.noGrim", "grim is not installed.");
        if (c === "no_capture_tools") return _t("error.noCapture", "grim and slurp are required.");
        if (c === "empty_ocr") return _t("error.emptyOcr", "No text found in the selected area.");
        if (c === "no_qr") return _t("error.noQr", "No QR code found in the selected area.");
        return fallbackMsg || _t("error.failed", "Recognition failed.");
    }

    function clearError() {
        errorText = "";
    }

    function setOcrLang(lang) {
        if (!plugin || !lang) return;
        plugin.setSetting("ocrLang", String(lang));
    }

    function refreshHotkeyInfo() {
        if (!plugin || !canExec || _unloading) return;
        plugin.exec(["python3", _backendPath(), "hotkey-info"], function(code, stdout) {
            if (_unloading || code !== 0 || !stdout) return;
            try {
                var data = JSON.parse(stdout.trim());
                if (data && data.ok) {
                    hotkeyWm = String(data.wm || "");
                    hotkeyConfigPath = String(data.configPath || "");
                    hotkeySupported = !!data.supported;
                    if (data.command) hotkeyCommand = String(data.command);
                }
            } catch (e) {}
        });
    }

    function applyHotkey(combo) {
        if (!plugin) return;
        var clean = String(combo || "").trim();
        if (!canExec) {
            hotkeyError = true;
            hotkeyStatus = _t("error.noExec", "Command execution permission is required.");
            return;
        }
        hotkeyBusy = true;
        hotkeyError = false;
        hotkeyStatus = "";
        plugin.exec(["python3", _backendPath(), "set-hotkey", "--combo", clean], function(code, stdout) {
            if (_unloading) return;
            hotkeyBusy = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (code !== 0 || !data || !data.ok) {
                hotkeyError = true;
                hotkeyStatus = (data && data.error) ? String(data.error) : _t("settings.hotkeyFailed", "Could not update compositor keybinds.");
                return;
            }
            hotkeyWm = String(data.wm || hotkeyWm);
            hotkeyConfigPath = String(data.configPath || hotkeyConfigPath);
            plugin.setSetting("openHotkey", String(data.combo || ""));
            hotkeyError = false;
            if (data.combo) {
                hotkeyStatus = _t("settings.hotkeySaved", "Shortcut applied");
            } else {
                hotkeyStatus = _t("settings.hotkeyCleared", "Shortcut removed");
            }
        });
    }

    function refreshCapabilities() {
        if (!plugin || !canExec || _unloading) return;
        var argv = ["python3", _backendPath(), "langs"];
        if (_cacheDir() !== "") argv.push("--cache-dir", _cacheDir());
        plugin.exec(argv, function(code, stdout) {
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
        if (s === "" || !plugin || !canClipboard) return;
        plugin.clipboard.copy(s);
    }

    function _uiLocale() {
        var loc = String(Qt.locale().name || "en");
        return loc.indexOf("ru") === 0 ? "ru" : "en";
    }

    function openFloatingApp(url, selCx, screenName) {
        if (!plugin || !url || !Helpers.isHttpUrl(url)) return;
        if (canExec) {
            var argv = ["python3", _backendPath(), "open-app", url, "--profile-dir", _cacheDir() + "/lens-profile"];
            if (typeof selCx === "number" && selCx >= 0 && selCx <= 1) argv.push("--sel-cx", String(selCx));
            if (screenName) argv.push("--screen", String(screenName));
            if (openInBrowserTab) argv.push("--prefer-tab");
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

    function cancelActiveAction() {
        _analyzeToken++;
        _activeActionToken = 0;
        _activeActionCallback = null;
        _pendingActionSpec = null;
        overlayWorking = false;
        clearTranslation();
        if (actionProc.running) {
            _actionStopping = true;
            actionProc.signal(15);
        }
    }

    function clearTranslation() {
        _translateToken++;
        translating = false;
        translatedText = "";
        translatedSrcLang = "";
        translatedDstLang = "";
        translateError = "";
    }

    function translateText(text, overrideTarget) {
        var clean = String(text || "").trim();
        if (!plugin || clean === "" || _unloading) return;
        if (!canExec) {
            translateError = _t("error.noExec", "Command execution permission is required.");
            return;
        }
        if (!canNetwork) {
            translateError = _t("error.noNetwork", "Network permission is required to translate text.");
            return;
        }
        var tok = ++_translateToken;
        var tgt = String(overrideTarget || translateTarget || "auto").trim();
        translating = true;
        translateError = "";
        translatedText = "";
        var argv = [
            "python3", _backendPath(), "translate",
            "--text", clean,
            "--target", tgt,
            "--ui-lang", _uiLocale()
        ];
        plugin.exec(argv, function(code, stdout) {
            if (_unloading || tok !== _translateToken) return;
            translating = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (code !== 0 || !data || !data.ok || !data.translated) {
                translateError = (data && data.error) ? String(data.error) : _t("error.translateFailed", "Could not translate text.");
                return;
            }
            translatedText = String(data.translated);
            translatedSrcLang = String(data.sourceLang || "").toUpperCase();
            translatedDstLang = String(data.targetLang || "").toUpperCase();
            translateError = "";
        });
    }

    function _startActionSpec(spec) {
        if (!spec || _unloading) return;
        activeMode = spec.mode;
        overlayWorking = true;
        overlayQrText = "";
        _activeActionToken = spec.token;
        _activeActionMode = spec.mode;
        _activeActionCallback = spec.cb;
        _activeActionSelCx = spec.selCx;
        _activeActionScreen = spec.screen;
        actionProc.command = spec.argv;
        actionProc.running = true;
    }

    function runFloatingLensSelection(screenName, mode, rx, ry, rw, rh, cb) {
        if (!plugin || !canExec || _unloading) return;
        var srcPath = frozenPathForScreen(screenName);
        if (srcPath === "") return;

        var m = ["ocr", "qr", "search_text", "visual"].indexOf(mode) >= 0 ? mode : "visual";
        if (_capsLoaded && (m === "ocr" || m === "search_text") && !hasTesseract) {
            var tErr = _t("error.noTesseract", "tesseract is not installed.");
            errorText = tErr;
            if (cb) cb(false, tErr);
            return;
        }
        if (_capsLoaded && m === "qr" && !hasZbar) {
            var zErr = _t("error.noZbar", "zbarimg (zbar) is not installed.");
            errorText = zErr;
            if (cb) cb(false, zErr);
            return;
        }

        var token = ++_analyzeToken;
        var selCx = rx + rw * 0.5;
        var screenStr = String(screenName || "");

        var argv;
        if (m === "visual") {
            argv = [
                "python3", _backendPath(), "lens-popup",
                "--source", srcPath,
                "--rx", String(rx),
                "--ry", String(ry),
                "--rw", String(rw),
                "--rh", String(rh),
                "--sel-cx", String(selCx),
                "--screen", screenStr,
                "--engine", visualEngine,
                "--hl", _uiLocale(),
                "--profile-dir", _cacheDir() + "/lens-profile"
            ];
            if (visualUpload && canNetwork && hasZbar) argv.push("--allow-upload");
            if (canClipboard) argv.push("--allow-clipboard");
            if (openInBrowserTab) argv.push("--prefer-tab");
        } else {
            argv = [
                "python3", _backendPath(), "ocr-crop",
                "--mode", m,
                "--lang", ocrLang || "eng",
                "--source", srcPath,
                "--rx", String(rx),
                "--ry", String(ry),
                "--rw", String(rw),
                "--rh", String(rh)
            ];
            if (_cacheDir() !== "") argv.push("--cache-dir", _cacheDir());
        }

        var spec = {
            token: token,
            mode: m,
            argv: argv,
            cb: cb || null,
            selCx: selCx,
            screen: screenStr
        };

        if (actionProc.running) {
            // Queue the new search and let onExited start it cleanly after the old process stops
            _activeActionToken = 0;
            _activeActionCallback = null;
            _pendingActionSpec = spec;
            _actionStopping = true;
            overlayWorking = true;
            actionProc.signal(15);
            return;
        }

        _pendingActionSpec = null;
        _actionStopping = false;
        _startActionSpec(spec);
    }

    function _handleActionOutput(code, stdout) {
        var token = _activeActionToken;
        var m = _activeActionMode;
        var cb = _activeActionCallback;
        _activeActionToken = 0;
        _activeActionCallback = null;
        if (_unloading || token === 0 || token !== _analyzeToken) return;
        overlayWorking = false;

        var data = null;
        try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}

        if (m === "visual") {
            if (code !== 0 || !data || !data.ok) {
                var err = _errorForCode(data ? data.code : "", data ? String(data.error || "") : "");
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
            return;
        }

        if (code !== 0 || !data || !data.ok) {
            var oErr = _errorForCode(data ? data.code : "", data ? String(data.error || "") : _t("error.emptyOcr", "No text found in the selected area."));
            if (cb) cb(false, oErr);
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
            searchWebTextFloating(txt, _activeActionSelCx, _activeActionScreen);
            closeOverlay();
        } else {
            if (notifyResults && plugin) {
                plugin.notify(_t("notify.ocrTitle", "Text copied"), Helpers.previewText(txt, 90), { icon: "edit-copy" });
            }
            if (cb) cb(true, "ocr");
        }
    }

    function openExternalUrl(url) {
        if (!plugin || !url || !Helpers.isHttpUrl(url)) return;
        plugin.openUrl(url);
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

    function startCapture(mode, forceSlurp) {
        if (!plugin || !canExec) {
            errorText = _t("error.noExec", "Command execution permission is required.");
            return false;
        }
        if (busy) return false;

        var m = ["ocr", "qr", "search_text", "visual"].indexOf(mode) >= 0 ? mode : "visual";
        if (_capsLoaded && !hasGrim) {
            errorText = _t("error.noGrim", "grim is not installed.");
            return false;
        }
        if (_capsLoaded && (forceSlurp || selectionMode === "slurp") && !hasSlurp) {
            errorText = _t("error.noCapture", "grim and slurp are required.");
            return false;
        }
        if (_capsLoaded && (m === "ocr" || m === "search_text") && !hasTesseract) {
            errorText = _t("error.noTesseract", "tesseract is not installed.");
            return false;
        }
        if (_capsLoaded && m === "qr" && !hasZbar) {
            errorText = _t("error.noZbar", "zbarimg (zbar) is not installed.");
            return false;
        }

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
        cancelActiveAction();
        screenWords = ({});

        var argv = ["python3", _backendPath(), "freeze", _cacheDir()];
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
                errorText = _errorForCode(data ? data.code : "", data ? String(data.error || "") : _t("error.captureFailed", "Could not capture screen."));
                return;
            }
            frozenFiles = data.files;
            freezeSeq++;
            plugin.windows.open("overlay");

            var seqSnap = freezeSeq;
            if (!_capsLoaded || hasTesseract) {
                for (var key in data.files) {
                    _indexScreenWords(key, data.files[key], seqSnap);
                }
            }
        });
    }

    function _indexScreenWords(screenKey, imgPath, seqSnap) {
        if (!plugin || !canExec || !imgPath || _unloading) return;
        var argv = ["python3", _backendPath(), "words", imgPath, "--lang", ocrLang || "eng"];
        if (_cacheDir() !== "") argv.push("--cache-dir", _cacheDir());
        plugin.exec(argv, function(code, stdout) {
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
        cancelActiveAction();
        overlayQrText = "";
        screenWords = ({});
        if (plugin) plugin.windows.close("overlay");
        _cleanupTempFiles();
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
            "--engine", visualEngine,
            "--hl", _uiLocale(),
            "--slurp",
            "--profile-dir", _cacheDir() + "/lens-profile"
        ];
        if (_cacheDir() !== "") argv.push("--cache-dir", _cacheDir());
        if (mode === "visual" && visualUpload && canNetwork && hasZbar) argv.push("--allow-upload");
        if (canClipboard) argv.push("--allow-clipboard");
        if (openInBrowserTab) argv.push("--prefer-tab");

        plugin.exec(argv, function(code, stdout) {
            if (_unloading) return;
            busy = false;
            var data = null;
            try { data = JSON.parse(String(stdout || "").trim()); } catch (e) {}
            if (!data || !data.ok) {
                if (data && data.code === "cancelled") return;
                errorText = _errorForCode(data ? data.code : "", data ? String(data.error || "") : "");
                return;
            }
            var kind = String(data.kind || mode);
            justSucceeded = true;
            successBadgeTimer.restart();
            if (kind === "visual" && data.url) {
                if (!data.opened) openFloatingApp(data.url, -1, "");
                if (data.method === "clipboard" && notifyResults && plugin) {
                    plugin.notify(_t("notify.visualTitle", "Visual search"), _t("notify.visualPaste", "Image copied — press Ctrl+V"), { icon: "edit-find" });
                }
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
            if (kind === "search_text") searchWebTextFloating(txt, -1, "");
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
        frozenFiles = ({});
        if (paths.length > 0 && canExec && plugin && _cacheDir() !== "") {
            plugin.exec(["python3", _backendPath(), "cleanup", "--cache-dir", _cacheDir()].concat(paths), null);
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

    // Cancellable backend process for lens-popup and ocr-crop (stopped immediately on Escape!)
    Process {
        id: actionProc
        running: false

        stdout: StdioCollector {
            id: actionOut
            waitForEnd: true
        }

        onExited: function(code) {
            if (root._actionStopping) {
                root._actionStopping = false;
                var next = root._pendingActionSpec;
                root._pendingActionSpec = null;
                if (next && !root._unloading && next.token === root._analyzeToken) {
                    root._startActionSpec(next);
                }
                return;
            }
            root._handleActionOutput(code, actionOut.text);
        }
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
                hasGrim: root.hasGrim,
                hasTesseract: root.hasTesseract,
                hasZbar: root.hasZbar,
                historyCount: root.history.length
            });
        }
    }

    onCanExecChanged: {
        if (canExec) {
            if (!_capsLoaded) refreshCapabilities();
            refreshHotkeyInfo();
        }
    }

    onLoaded: {
        _loadHistory();
        if (canExec) {
            refreshCapabilities();
            refreshHotkeyInfo();
        }
    }

    onUnloading: {
        _unloading = true;
        cancelActiveAction();
        captureDelayTimer.stop();
        successBadgeTimer.stop();
        if (plugin) plugin.windows.close("overlay");
        _cleanupTempFiles();
    }

    Component.onDestruction: {
        _unloading = true;
        if (actionProc.running) actionProc.signal(15);
    }
}
