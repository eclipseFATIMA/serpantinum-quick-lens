import QtQuick
import qs.sdk

BarFace {
    id: root

    readonly property var mainObj: plugin ? plugin.main : null
    readonly property var themeObj: plugin ? plugin.theme : null
    readonly property bool isBusy: !root.isPreview && !!(mainObj && mainObj.busy)
    readonly property bool justDone: !root.isPreview && !!(mainObj && mainObj.justSucceeded)
    readonly property bool hasError: !root.isPreview && !!(mainObj && mainObj.errorText !== "")

    padding: root.s(root.isCompact ? 8 : 10)

    tooltip: {
        if (!plugin) return "";
        if (root.isPreview) return plugin.t("tooltip.idle", "Circle to Search — click to start, right-click for history");
        if (isBusy) return plugin.t("status.processing", "Capturing screen...");
        if (hasError) return mainObj.errorText;
        if (justDone && mainObj.lastSummary) return mainObj.lastSummary;
        return plugin.t("tooltip.idle", "Circle to Search — click to start, right-click for history");
    }

    // 1-click instant Circle to Search overlay! Right-click opens history & language popup.
    onClicked: {
        if (root.isPreview || !mainObj) return;
        mainObj.startCapture("visual", false);
    }
    onRightClicked: root.togglePopup("lens")
    onMiddleClicked: if (mainObj && !root.isPreview) mainObj.startCapture("ocr", true)

    HoverHandler {
        id: barHover
        enabled: !root.isPreview
    }

    Grid {
        columns: root.isVertical ? 1 : (isBusy ? 2 : 1)
        spacing: root.s(6)
        horizontalItemAlignment: Grid.AlignHCenter
        verticalItemAlignment: Grid.AlignVCenter

        Item {
            width: root.s(root.isCompact ? 16 : 18)
            height: root.s(root.isCompact ? 16 : 18)
            scale: barHover.hovered ? 1.12 : 1.0
            Behavior on scale { NumberAnimation { duration: 220; easing.type: Easing.OutBack } }

            LensIcon {
                anchors.centerIn: parent
                size: parent.width
                theme: root.themeObj
                monochrome: root.hasError || root.justDone
                tintColor: root.hasError
                    ? (root.themeObj ? root.themeObj.red : "#f38ba8")
                    : (root.themeObj ? root.themeObj.green : "#a6e3a1")
                pulsing: root.isBusy
            }
        }

        PluginText {
            visible: isBusy
            text: "…"
            font.pixelSize: root.s(12)
            font.bold: true
            color: root.themeObj ? root.themeObj.mauve : "#cba6f7"
        }
    }
}
