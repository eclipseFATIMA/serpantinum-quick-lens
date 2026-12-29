import QtQuick

// Crisp vector Google Lens icon rendered at 2x resolution, adapting cleanly to the active Serpantinum theme.
Item {
    id: root

    property var theme: null
    property real size: 18
    property bool monochrome: false
    property color tintColor: theme ? theme.text : "#cdd6f4"
    property bool pulsing: false

    implicitWidth: size
    implicitHeight: size
    width: size
    height: size

    readonly property color colBlue: monochrome ? tintColor : (theme ? theme.blue : "#4285F4")
    readonly property color colRed: monochrome ? tintColor : (theme ? theme.red : "#EA4335")
    readonly property color colYellow: monochrome ? tintColor : (theme ? theme.yellow : "#FBBC04")
    readonly property color colGreen: monochrome ? tintColor : (theme ? theme.green : "#34A853")

    property real pulseScale: 1.0

    SequentialAnimation {
        running: root.pulsing
        loops: Animation.Infinite
        NumberAnimation { target: root; property: "pulseScale"; from: 1.0; to: 1.14; duration: 520; easing.type: Easing.InOutSine }
        NumberAnimation { target: root; property: "pulseScale"; from: 1.14; to: 1.0; duration: 520; easing.type: Easing.InOutSine }
    }

    onPulsingChanged: if (!pulsing) pulseScale = 1.0

    onColBlueChanged: canvas.requestPaint()
    onColRedChanged: canvas.requestPaint()
    onColYellowChanged: canvas.requestPaint()
    onColGreenChanged: canvas.requestPaint()
    onWidthChanged: canvas.requestPaint()
    onHeightChanged: canvas.requestPaint()
    Component.onCompleted: canvas.requestPaint()

    Canvas {
        id: canvas
        anchors.centerIn: parent
        width: Math.max(8, Math.round(root.width))
        height: Math.max(8, Math.round(root.height))
        scale: root.pulseScale
        antialiasing: true
        smooth: true

        onPaint: {
            var ctx = getContext("2d");
            ctx.reset();
            ctx.clearRect(0, 0, width, height);

            var u = Math.min(width, height) / 24.0;
            ctx.save();
            ctx.translate((width - 24 * u) * 0.5, (height - 24 * u) * 0.5);
            ctx.scale(u, u);
            ctx.lineCap = "round";
            ctx.lineJoin = "round";
            ctx.lineWidth = 2.65;

            // Top-left & top-center arc (Google Lens Blue)
            ctx.strokeStyle = String(root.colBlue);
            ctx.beginPath();
            ctx.moveTo(3.2, 13.6);
            ctx.lineTo(3.2, 8.0);
            ctx.quadraticCurveTo(3.2, 3.2, 8.0, 3.2);
            ctx.lineTo(13.2, 3.2);
            ctx.stroke();

            // Top-right arc (Google Lens Red)
            ctx.strokeStyle = String(root.colRed);
            ctx.beginPath();
            ctx.moveTo(13.2, 3.2);
            ctx.lineTo(16.0, 3.2);
            ctx.quadraticCurveTo(20.8, 3.2, 20.8, 8.0);
            ctx.lineTo(20.8, 11.2);
            ctx.stroke();

            // Bottom-left arc (Google Lens Yellow)
            ctx.strokeStyle = String(root.colYellow);
            ctx.beginPath();
            ctx.moveTo(3.2, 13.6);
            ctx.lineTo(3.2, 16.0);
            ctx.quadraticCurveTo(3.2, 20.8, 8.0, 20.8);
            ctx.lineTo(12.2, 20.8);
            ctx.stroke();

            // Bottom-right corner dot (Google Lens Green)
            ctx.fillStyle = String(root.colGreen);
            ctx.beginPath();
            ctx.arc(18.6, 18.6, 2.15, 0, Math.PI * 2);
            ctx.fill();

            // Center lens dot (Google Lens Blue)
            ctx.fillStyle = String(root.colBlue);
            ctx.beginPath();
            ctx.arc(12.0, 12.0, 3.45, 0, Math.PI * 2);
            ctx.fill();

            ctx.restore();
        }
    }
}
