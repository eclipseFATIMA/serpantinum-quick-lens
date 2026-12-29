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
    onRightClicked: if (!root.isPreview) root.togglePopup("lens")
    onMiddleClicked: if (mainObj && !root.isPreview) mainObj.startCapture("ocr", true)

    Grid {
        columns: root.isVertical ? 1 : (isBusy ? 2 : 1)
        spacing: root.s(6)
        horizontalItemAlignment: Grid.AlignHCenter
        verticalItemAlignment: Grid.AlignVCenter

        // Monochrome Nerd Font Google Lens icon (nf-md-google_lens U+F09F6) matching the shell's bar modules
        PluginIcon {
            text: {
                if (hasError) return "󰀦";
                if (justDone) return "󰄬";
                return "󰧶";
            }
            font.pixelSize: root.s(root.isCompact ? 15 : 16)
            color: {
                if (!themeObj) return "#cdd6f4";
                if (hasError) return themeObj.red;
                if (justDone) return themeObj.green;
                if (isBusy) return themeObj.mauve;
                return themeObj.text;
            }
        }

        PluginText {
            visible: isBusy
            text: "…"
            font.pixelSize: root.s(12)
            font.bold: true
            color: themeObj ? themeObj.mauve : "#cba6f7"
        }
    }
}
