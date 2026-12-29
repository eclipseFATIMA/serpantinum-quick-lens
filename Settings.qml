import QtQuick
import QtQuick.Layouts
import qs.sdk

SettingsPage {
    id: root

    readonly property var mainObj: plugin ? plugin.main : null
    readonly property var themeObj: plugin ? plugin.theme : null
    readonly property real radiusVal: themeObj ? themeObj.borderRadius : 10

    property bool recording: false
    property bool cmdCopied: false

    spacing: plugin ? plugin.s(6) : 6

    Timer {
        id: cmdCopiedTimer
        interval: 1600
        repeat: false
        onTriggered: root.cmdCopied = false
    }

    Component.onCompleted: {
        if (mainObj) mainObj.refreshHotkeyInfo();
    }

    function _t(key, fallback) {
        return plugin ? plugin.t(key, fallback) : fallback;
    }

    function _wmLabel(wm) {
        if (wm === "mango") return "MangoWM";
        if (wm === "hyprland") return "Hyprland";
        if (wm === "niri") return "Niri";
        if (wm === "sway") return "Sway";
        if (wm === "umbriel") return "Umbriel";
        return "";
    }

    function _formatCombo(combo) {
        var s = String(combo || "").trim();
        if (s === "") return _t("settings.hotkeyNone", "Not set");
        return s.split("+").join(" + ");
    }

    // Map Qt key / Cyrillic layout character to canonical XKB key name
    function _qtKeyToName(key, text) {
        // Ignore standalone modifier keys
        if (key === Qt.Key_Shift || key === Qt.Key_Control || key === Qt.Key_Alt ||
            key === Qt.Key_Meta || key === Qt.Key_Super_L || key === Qt.Key_Super_R ||
            key === Qt.Key_AltGr || key === Qt.Key_CapsLock || key === Qt.Key_NumLock ||
            key === Qt.Key_unknown) {
            return "";
        }

        // Latin A-Z
        if (key >= Qt.Key_A && key <= Qt.Key_Z) {
            return String.fromCharCode(65 + (key - Qt.Key_A));
        }
        // Digits 0-9
        if (key >= Qt.Key_0 && key <= Qt.Key_9) {
            return String.fromCharCode(48 + (key - Qt.Key_0));
        }
        // Function keys F1-F12
        if (key >= Qt.Key_F1 && key <= Qt.Key_F12) {
            return "F" + (1 + (key - Qt.Key_F1));
        }

        var special = {};
        special[Qt.Key_Space] = "Space";
        special[Qt.Key_Return] = "Return";
        special[Qt.Key_Enter] = "Return";
        special[Qt.Key_Tab] = "Tab";
        special[Qt.Key_Backspace] = "BackSpace";
        special[Qt.Key_Print] = "Print";
        special[Qt.Key_Insert] = "Insert";
        special[Qt.Key_Delete] = "Delete";
        special[Qt.Key_Home] = "Home";
        special[Qt.Key_End] = "End";
        special[Qt.Key_PageUp] = "Page_Up";
        special[Qt.Key_PageDown] = "Page_Down";
        special[Qt.Key_Left] = "Left";
        special[Qt.Key_Right] = "Right";
        special[Qt.Key_Up] = "Up";
        special[Qt.Key_Down] = "Down";
        special[Qt.Key_Minus] = "minus";
        special[Qt.Key_Equal] = "equal";
        special[Qt.Key_QuoteLeft] = "grave";
        special[Qt.Key_Slash] = "slash";
        special[Qt.Key_Backslash] = "backslash";
        special[Qt.Key_BracketLeft] = "bracketleft";
        special[Qt.Key_BracketRight] = "bracketright";
        special[Qt.Key_Semicolon] = "semicolon";
        special[Qt.Key_Apostrophe] = "apostrophe";
        special[Qt.Key_Comma] = "comma";
        special[Qt.Key_Period] = "period";
        special[Qt.Key_Pause] = "Pause";
        special[Qt.Key_Menu] = "Menu";
        if (special[key]) return special[key];

        // Russian / Cyrillic layout fallback -> physical QWERTY keysym
        var cyr = {
            "й": "Q", "ц": "W", "у": "E", "к": "R", "е": "T", "н": "Y", "г": "U", "ш": "I", "щ": "O", "з": "P",
            "х": "bracketleft", "ъ": "bracketright",
            "ф": "A", "ы": "S", "в": "D", "а": "F", "п": "G", "р": "H", "о": "J", "л": "K", "д": "L",
            "ж": "semicolon", "э": "apostrophe",
            "я": "Z", "ч": "X", "с": "C", "м": "V", "и": "B", "т": "N", "ь": "M",
            "б": "comma", "ю": "period", "ё": "grave"
        };
        var ch = String(text || "").toLowerCase();
        if (ch.length === 1 && cyr[ch]) return cyr[ch];
        if (key >= 0x0410 && key <= 0x0451) {
            var fromCode = String.fromCharCode(key).toLowerCase();
            if (cyr[fromCode]) return cyr[fromCode];
        }
        return "";
    }

    function _handleRecordKey(ev) {
        if (!root.recording) return;
        ev.accepted = true;

        if (ev.key === Qt.Key_Escape && ev.modifiers === Qt.NoModifier) {
            root.recording = false;
            return;
        }

        var keyName = _qtKeyToName(ev.key, ev.text);
        if (keyName === "") return;

        var mods = [];
        if (ev.modifiers & Qt.MetaModifier) mods.push("Super");
        if (ev.modifiers & Qt.ControlModifier) mods.push("Ctrl");
        if (ev.modifiers & Qt.AltModifier) mods.push("Alt");
        if (ev.modifiers & Qt.ShiftModifier) mods.push("Shift");

        var combo = mods.length > 0 ? (mods.join("+") + "+" + keyName) : keyName;
        root.recording = false;
        if (mainObj) mainObj.applyHotkey(combo);
    }

    component SettingRowBox: Rectangle {
        id: rowBox
        property string title: ""
        property string description: ""
        property color descColor: root.themeObj ? root.themeObj.subtext0 : "#a6adc8"
        default property alias control: controlHost.data

        Layout.fillWidth: true
        implicitHeight: rowLayout.implicitHeight + (root.plugin ? root.plugin.s(20) : 20)
        radius: root.radiusVal
        color: root.themeObj ? Qt.alpha(root.themeObj.surface1, 0.35) : "#45475a59"

        RowLayout {
            id: rowLayout
            anchors.fill: parent
            anchors.leftMargin: root.plugin ? root.plugin.s(12) : 12
            anchors.rightMargin: root.plugin ? root.plugin.s(12) : 12
            anchors.topMargin: root.plugin ? root.plugin.s(10) : 10
            anchors.bottomMargin: root.plugin ? root.plugin.s(10) : 10
            spacing: root.plugin ? root.plugin.s(12) : 12

            ColumnLayout {
                Layout.fillWidth: true
                spacing: root.plugin ? root.plugin.s(2) : 2

                PluginText {
                    Layout.fillWidth: true
                    text: rowBox.title
                    textFormat: Text.PlainText
                    font.pixelSize: root.plugin ? root.plugin.s(12) : 12
                    font.bold: true
                    wrapMode: Text.WordWrap
                }

                PluginText {
                    Layout.fillWidth: true
                    visible: rowBox.description !== ""
                    text: rowBox.description
                    textFormat: Text.PlainText
                    font.pixelSize: root.plugin ? root.plugin.s(11) : 11
                    color: rowBox.descColor
                    wrapMode: Text.WordWrap
                }
            }

            RowLayout {
                id: controlHost
                Layout.alignment: Qt.AlignRight | Qt.AlignVCenter
                spacing: root.plugin ? root.plugin.s(6) : 6
            }
        }
    }

    // --- 1. Interactive Global Hotkey Binder ---
    SettingRowBox {
        title: root._t("settings.openHotkey", "Open shortcut")
        description: {
            if (!mainObj || !mainObj.canExec) {
                return root._t("error.noExec", "Command execution permission is required.");
            }
            if (root.recording) {
                return root._t("settings.hotkeyRecordingHint", "Press any key or combination (e.g. Super+Shift+S, F9). Press Esc to cancel.");
            }
            if (mainObj.hotkeyStatus !== "") {
                var wmTag = root._wmLabel(mainObj.hotkeyWm);
                return wmTag !== "" ? (wmTag + " · " + mainObj.hotkeyStatus) : mainObj.hotkeyStatus;
            }
            if (!mainObj.hotkeySupported) {
                return root._t("settings.hotkeyManual", "Bind this command in your compositor config:") + " " + mainObj.hotkeyCommand;
            }
            var wmName = root._wmLabel(mainObj.hotkeyWm);
            var base = root._t("settings.openHotkeyDesc", "Click to record a key or combination that opens Quick Lens anywhere.");
            return wmName !== "" ? (wmName + " · " + base) : base;
        }
        descColor: (mainObj && mainObj.hotkeyError)
            ? (root.themeObj ? root.themeObj.red : "#f38ba8")
            : (root.recording
                ? (root.themeObj ? root.themeObj.mauve : "#cba6f7")
                : (root.themeObj ? root.themeObj.subtext0 : "#a6adc8"))

        // Key-capture button
        Rectangle {
            id: keyRecorderBtn
            focus: root.recording
            implicitWidth: Math.max(root.plugin ? root.plugin.s(156) : 156, keyRecRow.implicitWidth + (root.plugin ? root.plugin.s(24) : 24))
            implicitHeight: root.plugin ? root.plugin.s(32) : 32
            radius: root.radiusVal
            color: root.recording
                ? (root.themeObj ? root.themeObj.mauve : "#cba6f7")
                : (recHover.hovered
                    ? (root.themeObj ? root.themeObj.surface2 : "#585b70")
                    : (root.themeObj ? root.themeObj.surface1 : "#45475a"))
            opacity: (!mainObj || !mainObj.canExec || mainObj.hotkeyBusy) ? 0.5 : 1.0

            Behavior on color { ColorAnimation { duration: 130 } }

            Keys.onPressed: function(ev) { root._handleRecordKey(ev); }

            onActiveFocusChanged: {
                if (!activeFocus && root.recording) root.recording = false;
            }

            HoverHandler { id: recHover }

            MouseArea {
                anchors.fill: parent
                enabled: !!(mainObj && mainObj.canExec && !mainObj.hotkeyBusy && mainObj.hotkeySupported)
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                    root.recording = !root.recording;
                    if (root.recording) keyRecorderBtn.forceActiveFocus();
                }
            }

            RowLayout {
                id: keyRecRow
                anchors.centerIn: parent
                spacing: root.plugin ? root.plugin.s(6) : 6

                PluginIcon {
                    text: root.recording ? "󰌌" : "󰘳"
                    font.pixelSize: root.plugin ? root.plugin.s(14) : 14
                    color: root.recording
                        ? (root.themeObj ? root.themeObj.crust : "#11111b")
                        : (mainObj && mainObj.openHotkey !== ""
                            ? (root.themeObj ? root.themeObj.mauve : "#cba6f7")
                            : (root.themeObj ? root.themeObj.subtext0 : "#a6adc8"))
                }

                PluginText {
                    text: root.recording
                        ? root._t("settings.hotkeyPress", "Press keys…")
                        : root._formatCombo(mainObj ? mainObj.openHotkey : "")
                    textFormat: Text.PlainText
                    font.pixelSize: root.plugin ? root.plugin.s(12) : 12
                    font.bold: true
                    color: root.recording
                        ? (root.themeObj ? root.themeObj.crust : "#11111b")
                        : (root.themeObj ? root.themeObj.text : "#cdd6f4")
                }
            }
        }

        // Clear shortcut button
        PluginIconButton {
            visible: !!(mainObj && mainObj.openHotkey !== "" && !root.recording && mainObj.hotkeySupported)
            enabled: !!(mainObj && mainObj.canExec && !mainObj.hotkeyBusy)
            icon: "󰅖"
            size: root.plugin ? root.plugin.s(32) : 32
            iconFontSize: root.plugin ? root.plugin.s(14) : 14
            accentColor: root.themeObj ? root.themeObj.surface1 : "#45475a"
            textColor: root.themeObj ? root.themeObj.red : "#f38ba8"
            onClicked: if (mainObj) mainObj.applyHotkey("")
        }

        // Fallback copy command button for unsupported compositors
        PluginButton {
            visible: !!(mainObj && !mainObj.hotkeySupported)
            icon: root.cmdCopied ? "󰄬" : "󰆏"
            text: root.cmdCopied
                ? root._t("popup.copied", "Copied!")
                : root._t("action.copy", "Copy")
            accentColor: root.themeObj ? root.themeObj.surface1 : "#45475a"
            onClicked: {
                if (mainObj) {
                    mainObj.copyText(mainObj.hotkeyCommand);
                    root.cmdCopied = true;
                    cmdCopiedTimer.restart();
                }
            }
        }
    }

    // --- 2. Selection style ---
    SettingRowBox {
        title: root._t("settings.selectionMode", "Selection style")
        description: root._t("settings.selectionModeDesc", "Use the interactive Circle to Search overlay with Live Text or classic grim + slurp rectangle selection.")

        PluginDropdown {
            plugin: root.plugin
            settingKey: "selectionMode"
            defaultValue: "circle"
            values: ["circle", "slurp"]
            options: [
                root._t("settings.modeCircle", "Circle to Search overlay"),
                root._t("settings.modeSlurp", "Classic slurp rectangle")
            ]
        }
    }

    // --- 3. OCR language ---
    SettingRowBox {
        title: root._t("settings.ocrLang", "OCR language")
        description: root._t("settings.ocrLangDesc", "Tesseract language code(s), e.g. eng, rus, or eng+rus.")

        PluginInput {
            plugin: root.plugin
            settingKey: "ocrLang"
            defaultValue: "eng+rus"
        }
    }

    // --- 3b. Inline translation target language ---
    SettingRowBox {
        title: root._t("settings.translateTarget", "Translation language")
        description: root._t("settings.translateTargetDesc", "Target language for one-click inline text translation (Auto flips between Russian and English).")

        PluginDropdown {
            plugin: root.plugin
            settingKey: "translateTarget"
            defaultValue: "auto"
            values: ["auto", "ru", "en", "uk", "de", "fr", "es", "it", "pl", "pt", "tr", "ja", "ko", "zh-CN"]
            options: [
                root._t("settings.translateAuto", "Auto (RU ↔ EN)"),
                "Русский",
                "English",
                "Українська",
                "Deutsch",
                "Français",
                "Español",
                "Italiano",
                "Polski",
                "Português",
                "Türkçe",
                "日本語",
                "한국어",
                "中文"
            ]
        }
    }

    // --- 4. Visual search engine ---
    SettingRowBox {
        title: root._t("settings.visualEngine", "Visual search engine")
        description: root._t("settings.visualEngineDesc", "Search engine opened for circled images.")

        PluginDropdown {
            plugin: root.plugin
            settingKey: "visualEngine"
            defaultValue: "lens"
            values: ["lens", "yandex", "bing"]
            options: ["Google Lens", "Yandex Images", "Bing Visual Search"]
        }
    }

    // --- 5. Temporary auto-upload ---
    SettingRowBox {
        title: root._t("settings.visualUpload", "Temporary auto-upload (tmpfiles.org)")
        description: root._t("settings.visualUploadDesc", "Off by default (passes the image directly into the floating Lens window locally without third-party hosting). Enable to upload non-QR crops via tmpfiles.org (auto-deleted after 60 minutes) for non-Chromium browsers.")

        PluginSwitch {
            plugin: root.plugin
            settingKey: "visualUpload"
            defaultValue: false
        }
    }

    // --- 6. Text search engine ---
    SettingRowBox {
        title: root._t("settings.textSearchEngine", "Text search engine")
        description: root._t("settings.textSearchEngineDesc", "Search engine used for text queries.")

        PluginDropdown {
            plugin: root.plugin
            settingKey: "textSearchEngine"
            defaultValue: "google"
            values: ["google", "duckduckgo", "yandex"]
            options: ["Google", "DuckDuckGo", "Yandex"]
        }
    }

    // --- 7. Auto-open QR links ---
    SettingRowBox {
        title: root._t("settings.autoOpenQr", "Auto-open QR links")
        description: root._t("settings.autoOpenQrDesc", "Automatically open http(s) URLs decoded from QR codes in your browser.")

        PluginSwitch {
            plugin: root.plugin
            settingKey: "autoOpenQr"
            defaultValue: false
        }
    }

    // --- 8. Show notifications ---
    SettingRowBox {
        title: root._t("settings.notifyResults", "Show notifications")
        description: root._t("settings.notifyResultsDesc", "Show a notification after copying text or scanning a QR code.")

        PluginSwitch {
            plugin: root.plugin
            settingKey: "notifyResults"
            defaultValue: true
        }
    }
}
