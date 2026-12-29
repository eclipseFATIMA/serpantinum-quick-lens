import QtQuick
import QtQuick.Layouts
import qs.sdk
import "LensHelpers.js" as Helpers

Popup {
    id: root

    readonly property var mainObj: plugin ? plugin.main : null
    readonly property var themeObj: plugin ? plugin.theme : null
    readonly property real radiusVal: themeObj ? themeObj.borderRadius : 12

    property string copiedId: ""

    Timer {
        id: copiedResetTimer
        interval: 1500
        repeat: false
        onTriggered: root.copiedId = ""
    }

    onShownChanged: {
        if (shown && mainObj && !mainObj._capsLoaded) {
            mainObj.refreshCapabilities();
        }
    }

    PluginCard {
        anchors.fill: parent
        baseColor: themeObj ? themeObj.base : "#1e1e2e"

        ColumnLayout {
            anchors.fill: parent
            anchors.margins: plugin.s(14)
            spacing: plugin.s(10)

            // Header
            RowLayout {
                Layout.fillWidth: true
                spacing: plugin.s(8)

                PluginIcon {
                    text: "󰧶"
                    font.pixelSize: plugin.s(19)
                    color: themeObj ? themeObj.mauve : "#cba6f7"
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: plugin.s(1)

                    PluginText {
                        Layout.fillWidth: true
                        text: plugin.t("popup.title", "Quick Lens")
                        textFormat: Text.PlainText
                        font.pixelSize: plugin.s(14)
                        font.bold: true
                        elide: Text.ElideRight
                    }

                    PluginText {
                        Layout.fillWidth: true
                        text: mainObj && mainObj.busy
                            ? plugin.t("status.processing", "Processing selection...")
                            : (mainObj && mainObj.selectionMode === "slurp"
                                ? plugin.t("popup.subSlurp", "Region grab · OCR, QR & search")
                                : plugin.t("popup.subCircle", "Circle to search · OCR, QR & Lens"))
                        textFormat: Text.PlainText
                        font.pixelSize: plugin.s(11)
                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                        elide: Text.ElideRight
                    }
                }

                PluginIconButton {
                    icon: "󰑐"
                    size: plugin.s(28)
                    iconFontSize: plugin.s(14)
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    textColor: themeObj ? themeObj.text : "#cdd6f4"
                    onClicked: if (mainObj) mainObj.refreshCapabilities()
                }
            }

            // Divider
            Rectangle {
                Layout.fillWidth: true
                height: 1
                color: themeObj ? themeObj.surface1 : "#45475a"
            }

            // Permission / error notice (solid surface0, no outline)
            Rectangle {
                visible: !mainObj || !mainObj.canExec || mainObj.errorText !== ""
                Layout.fillWidth: true
                implicitHeight: errRow.implicitHeight + plugin.s(16)
                radius: root.radiusVal
                color: themeObj ? themeObj.surface0 : "#313244"

                RowLayout {
                    id: errRow
                    anchors.fill: parent
                    anchors.margins: plugin.s(8)
                    spacing: plugin.s(8)

                    PluginIcon {
                        text: "󰀦"
                        font.pixelSize: plugin.s(15)
                        color: themeObj ? themeObj.red : "#f38ba8"
                    }

                    PluginText {
                        Layout.fillWidth: true
                        text: (!mainObj || !mainObj.canExec)
                            ? plugin.t("error.noExec", "Command execution permission is required.")
                            : mainObj.errorText
                        textFormat: Text.PlainText
                        font.pixelSize: plugin.s(11)
                        wrapMode: Text.WordWrap
                        color: themeObj ? themeObj.text : "#cdd6f4"
                    }

                    PluginIconButton {
                        visible: !!(mainObj && mainObj.canExec && mainObj.errorText !== "")
                        icon: "󰅖"
                        size: plugin.s(22)
                        iconFontSize: plugin.s(12)
                        accentColor: themeObj ? themeObj.surface1 : "#45475a"
                        textColor: themeObj ? themeObj.subtext0 : "#a6adc8"
                        onClicked: if (mainObj) mainObj.clearError()
                    }
                }
            }

            // 2x2 Quick Action Grid
            GridLayout {
                Layout.fillWidth: true
                columns: 2
                columnSpacing: plugin.s(8)
                rowSpacing: plugin.s(8)

                PluginButton {
                    Layout.fillWidth: true
                    enabled: !!(mainObj && mainObj.canExec && !mainObj.busy)
                    icon: "󰊄"
                    text: plugin.t("action.ocr", "Grab text")
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: if (mainObj) mainObj.startCapture("ocr", false)
                }

                PluginButton {
                    Layout.fillWidth: true
                    enabled: !!(mainObj && mainObj.canExec && !mainObj.busy)
                    icon: "󰋯"
                    text: plugin.t("action.visual", "Visual search")
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: if (mainObj) mainObj.startCapture("visual", false)
                }

                PluginButton {
                    Layout.fillWidth: true
                    enabled: !!(mainObj && mainObj.canExec && !mainObj.busy)
                    icon: "󰍉"
                    text: plugin.t("action.searchText", "Search text")
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: if (mainObj) mainObj.startCapture("search_text", false)
                }

                PluginButton {
                    Layout.fillWidth: true
                    enabled: !!(mainObj && mainObj.canExec && !mainObj.busy)
                    icon: "󰐲"
                    text: plugin.t("action.qr", "Scan QR")
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: if (mainObj) mainObj.startCapture("qr", false)
                }
            }

            // OCR Language selector row (solid surface0, horizontally scrollable for all installed languages)
            Rectangle {
                Layout.fillWidth: true
                implicitHeight: langRow.implicitHeight + plugin.s(14)
                radius: root.radiusVal
                color: themeObj ? themeObj.surface0 : "#313244"

                RowLayout {
                    id: langRow
                    anchors.fill: parent
                    anchors.leftMargin: plugin.s(10)
                    anchors.rightMargin: plugin.s(8)
                    spacing: plugin.s(8)

                    PluginIcon {
                        text: "󰗊"
                        font.pixelSize: plugin.s(14)
                        color: themeObj ? themeObj.blue : "#89b4fa"
                    }

                    PluginText {
                        text: plugin.t("popup.ocrLang", "OCR language")
                        textFormat: Text.PlainText
                        font.pixelSize: plugin.s(11)
                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                    }

                    Flickable {
                        id: langFlick
                        Layout.fillWidth: true
                        implicitHeight: plugin.s(24)
                        contentWidth: langChipsRow.implicitWidth
                        contentHeight: height
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        flickableDirection: Flickable.HorizontalFlick

                        WheelHandler {
                            acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                            onWheel: function(event) {
                                var maxScroll = Math.max(0, langFlick.contentWidth - langFlick.width);
                                if (maxScroll <= 0) return;
                                var delta = Math.abs(event.angleDelta.x) > Math.abs(event.angleDelta.y)
                                    ? event.angleDelta.x
                                    : event.angleDelta.y;
                                var step = -delta * 0.45;
                                langFlick.contentX = Math.max(0, Math.min(maxScroll, langFlick.contentX + step));
                                event.accepted = true;
                            }
                        }

                        Row {
                            id: langChipsRow
                            anchors.verticalCenter: parent.verticalCenter
                            spacing: plugin.s(4)

                            Repeater {
                                model: mainObj ? mainObj.availableLangs : ["eng"]

                                delegate: Rectangle {
                                    required property string modelData
                                    readonly property bool selected: !!(mainObj && mainObj.ocrLang === modelData)
                                    width: langTxt.implicitWidth + plugin.s(12)
                                    height: plugin.s(22)
                                    radius: plugin.s(6)
                                    color: selected
                                        ? (themeObj ? themeObj.surface1 : "#45475a")
                                        : (chipMouse.containsMouse
                                            ? (themeObj ? Qt.alpha(themeObj.surface1, 0.55) : "#45475a88")
                                            : "transparent")

                                    Behavior on color { ColorAnimation { duration: 110 } }

                                    PluginText {
                                        id: langTxt
                                        anchors.centerIn: parent
                                        text: Helpers.langLabel(modelData)
                                        textFormat: Text.PlainText
                                        font.pixelSize: plugin.s(10)
                                        font.bold: selected
                                        color: selected
                                            ? (themeObj ? themeObj.blue : "#89b4fa")
                                            : (chipMouse.containsMouse
                                                ? (themeObj ? themeObj.text : "#cdd6f4")
                                                : (themeObj ? themeObj.subtext0 : "#a6adc8"))
                                    }

                                    MouseArea {
                                        id: chipMouse
                                        anchors.fill: parent
                                        hoverEnabled: true
                                        cursorShape: Qt.PointingHandCursor
                                        onClicked: if (mainObj) mainObj.setOcrLang(modelData)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // History header
            RowLayout {
                Layout.fillWidth: true
                spacing: plugin.s(6)

                PluginText {
                    Layout.fillWidth: true
                    text: plugin.t("popup.history", "Recent captures")
                    textFormat: Text.PlainText
                    font.pixelSize: plugin.s(12)
                    font.bold: true
                    color: themeObj ? themeObj.subtext0 : "#a6adc8"
                }

                PluginButton {
                    visible: !!(mainObj && mainObj.history && mainObj.history.length > 0)
                    text: plugin.t("popup.clear", "Clear")
                    implicitHeight: plugin.s(26)
                    horizontalPadding: plugin.s(10)
                    textFontSize: plugin.s(11)
                    accentColor: themeObj ? themeObj.surface1 : "#45475a"
                    onClicked: if (mainObj) mainObj.clearHistory()
                }
            }

            // History list / empty state
            Item {
                Layout.fillWidth: true
                Layout.fillHeight: true

                ColumnLayout {
                    visible: !mainObj || !mainObj.history || mainObj.history.length === 0
                    anchors.centerIn: parent
                    width: parent.width - plugin.s(16)
                    spacing: plugin.s(6)

                    PluginIcon {
                        Layout.alignment: Qt.AlignHCenter
                        text: "󰋯"
                        font.pixelSize: plugin.s(26)
                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                        opacity: 0.65
                    }

                    PluginText {
                        Layout.fillWidth: true
                        horizontalAlignment: Text.AlignHCenter
                        wrapMode: Text.WordWrap
                        text: plugin.t("popup.empty", "Circle or select any region on screen to copy text, scan QR codes, or search the web by image or text.")
                        textFormat: Text.PlainText
                        font.pixelSize: plugin.s(11)
                        color: themeObj ? themeObj.subtext0 : "#a6adc8"
                    }
                }

                ListView {
                    visible: !!(mainObj && mainObj.history && mainObj.history.length > 0)
                    anchors.fill: parent
                    clip: true
                    spacing: plugin.s(6)
                    model: mainObj ? mainObj.history : []

                    delegate: Rectangle {
                        id: histRow
                        required property var modelData
                        readonly property bool isCopied: root.copiedId === modelData.id
                        width: ListView.view.width
                        height: plugin.s(54)
                        radius: root.radiusVal
                        color: rowMouse.containsMouse
                            ? (themeObj ? themeObj.surface1 : "#45475a")
                            : (themeObj ? themeObj.surface0 : "#313244")

                        Behavior on color { ColorAnimation { duration: 110 } }

                        MouseArea {
                            id: rowMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                if (!mainObj) return;
                                if (modelData.kind === "visual" && modelData.url) {
                                    mainObj.openExternalUrl(modelData.url);
                                } else {
                                    mainObj.copyText(modelData.text);
                                    root.copiedId = modelData.id;
                                    copiedResetTimer.restart();
                                }
                            }
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: plugin.s(10)
                            anchors.rightMargin: plugin.s(8)
                            spacing: plugin.s(8)

                            PluginIcon {
                                text: Helpers.modeIcon(modelData.kind)
                                font.pixelSize: plugin.s(15)
                                color: {
                                    if (!themeObj) return "#89b4fa";
                                    if (modelData.kind === "qr") return themeObj.green;
                                    if (modelData.kind === "visual") return themeObj.mauve;
                                    if (modelData.kind === "search_text") return themeObj.teal;
                                    return themeObj.blue;
                                }
                            }

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: plugin.s(2)

                                PluginText {
                                    Layout.fillWidth: true
                                    text: Helpers.previewText(modelData.text, 64)
                                    textFormat: Text.PlainText
                                    font.pixelSize: plugin.s(12)
                                    font.bold: true
                                    elide: Text.ElideRight
                                }

                                PluginText {
                                    Layout.fillWidth: true
                                    text: {
                                        var lbl = modelData.kind === "qr" ? "QR"
                                            : (modelData.kind === "visual" ? plugin.t("action.visual", "Visual search")
                                            : (modelData.kind === "search_text" ? plugin.t("action.searchText", "Search text") : "OCR"));
                                        if (histRow.isCopied) return plugin.t("popup.copied", "Copied!");
                                        return modelData.timestamp ? (lbl + " · " + modelData.timestamp) : lbl;
                                    }
                                    textFormat: Text.PlainText
                                    font.pixelSize: plugin.s(10)
                                    color: histRow.isCopied
                                        ? (themeObj ? themeObj.green : "#a6e3a1")
                                        : (themeObj ? themeObj.subtext0 : "#a6adc8")
                                    elide: Text.ElideRight
                                }
                            }

                            // Open URL button (for QR links & visual searches)
                            PluginIconButton {
                                visible: !!(modelData.isUrl && modelData.url)
                                icon: "󰏌"
                                size: plugin.s(26)
                                iconFontSize: plugin.s(13)
                                accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                textColor: themeObj ? themeObj.blue : "#89b4fa"
                                onClicked: if (mainObj) mainObj.openExternalUrl(modelData.url)
                            }

                            // Web search button (for non-URL OCR text)
                            PluginIconButton {
                                visible: !modelData.isUrl && modelData.kind !== "visual"
                                icon: "󰍉"
                                size: plugin.s(26)
                                iconFontSize: plugin.s(13)
                                accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                textColor: themeObj ? themeObj.teal : "#94e2d5"
                                onClicked: if (mainObj) mainObj.searchWebText(modelData.text)
                            }

                            // Copy button (for text / QR entries)
                            PluginIconButton {
                                visible: modelData.kind !== "visual"
                                icon: histRow.isCopied ? "󰄬" : "󰆏"
                                size: plugin.s(26)
                                iconFontSize: plugin.s(13)
                                accentColor: themeObj ? themeObj.surface1 : "#45475a"
                                textColor: histRow.isCopied
                                    ? (themeObj ? themeObj.green : "#a6e3a1")
                                    : (themeObj ? themeObj.text : "#cdd6f4")
                                onClicked: {
                                    if (!mainObj) return;
                                    mainObj.copyText(modelData.text);
                                    root.copiedId = modelData.id;
                                    copiedResetTimer.restart();
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}
