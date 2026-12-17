pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell

/**
 * Overlay dialog inside PhoneWidget supporting:
 * - mode === "phone": displays the QR code + pairing URL from `ii_link`
 * - mode === "pc": displays 6-digit multi-host pairing code + LAN/Tailscale join form
 */
Rectangle {
    id: root

    property string mode: "phone" // "phone" | "pc"
    property bool open: false
    property int remainingSecs: 0
    property string manualHost: ""
    property string manualPort: "47210"
    property string manualCode: ""
    property string manualFp: ""
    property string manualName: ""

    visible: open
    color: Appearance.colors.colScrim
    radius: Appearance.rounding.normal
    z: 40

    function openPhonePairing() {
        mode = "phone";
        open = true;
        IiLinkService.openPairing();
        countdownTimer.restart();
        _updateRemaining();
    }

    function openPcPairing(prefill) {
        mode = "pc";
        if (prefill) {
            manualHost = prefill.addr || "";
            manualPort = String(prefill.port || 47210);
            manualFp = prefill.fp || "";
            manualName = prefill.name || "";
        } else {
            manualHost = "";
            manualPort = "47210";
            manualFp = "";
            manualName = "";
        }
        manualCode = "";
        open = true;
    }

    function close() {
        if (mode === "phone" && IiLinkService.pairingActive) {
            IiLinkService.cancelPairing();
        } else if (mode === "pc" && IiLinkService.pcPairState?.active) {
            IiLinkService.cancelPcPairing();
        }
        open = false;
    }

    function _updateRemaining() {
        const exp = Number(IiLinkService.pairingExpires || 0);
        remainingSecs = exp > 0 ? Math.max(0, Math.ceil((exp - Date.now()) / 1000)) : 0;
    }

    Connections {
        target: IiLinkService
        function onPairingQrChanged() {
            qrCanvas.requestPaint();
            root._updateRemaining();
        }
        function onPairingActiveChanged() {
            if (!IiLinkService.pairingActive && root.open && root.mode === "phone" && !IiLinkService.pairingRequested) {
                root.open = false;
            }
        }
        function onPcPairStateChanged() {
            if (root.open && root.mode === "pc" && IiLinkService.pcPairState?.error) {
                // Keep open so error displays cleanly
            }
        }
    }

    Timer {
        id: countdownTimer
        interval: 1000
        repeat: true
        running: root.open && root.mode === "phone"
        onTriggered: root._updateRemaining()
    }

    MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        onClicked: root.close()
    }

    Rectangle {
        anchors.centerIn: parent
        width: Math.min(parent.width - 20, 320)
        implicitHeight: cardCol.implicitHeight + 24
        radius: Appearance.rounding.large
        color: Appearance.colors.colSurfaceContainerHigh
        border.width: 1
        border.color: Appearance.colors.colOutlineVariant

        // Eat clicks inside card
        MouseArea {
            anchors.fill: parent
        }

        ColumnLayout {
            id: cardCol
            anchors {
                fill: parent
                margins: 12
            }
            spacing: 10

            // Title Bar
            RowLayout {
                Layout.fillWidth: true
                MaterialSymbol {
                    text: root.mode === "phone" ? "qr_code_2" : "hub"
                    iconSize: Appearance.font.pixelSize.larger
                    color: Appearance.colors.colPrimary
                }
                StyledText {
                    Layout.fillWidth: true
                    text: root.mode === "phone"
                        ? Translation.tr("Pair Phone with ii tools")
                        : Translation.tr("Link Another Host")
                    font.pixelSize: Appearance.font.pixelSize.small
                    font.weight: Font.DemiBold
                    color: Appearance.colors.colOnSurface
                }
                RippleButton {
                    implicitWidth: 28
                    implicitHeight: 28
                    buttonRadius: Appearance.rounding.full
                    onClicked: root.close()
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "close"
                        iconSize: Appearance.font.pixelSize.small
                        color: Appearance.colors.colOnSurfaceVariant
                    }
                }
            }

            // ── Phone QR Mode ─────────────────────────────────────────────────
            ColumnLayout {
                visible: root.mode === "phone"
                Layout.fillWidth: true
                spacing: 8

                Rectangle {
                    Layout.alignment: Qt.AlignHCenter
                    width: 176
                    height: 176
                    radius: Appearance.rounding.small
                    color: "#FFFFFF"

                    Canvas {
                        id: qrCanvas
                        anchors.centerIn: parent
                        width: 164
                        height: 164
                        onPaint: {
                            const ctx = getContext("2d");
                            ctx.fillStyle = "#FFFFFF";
                            ctx.fillRect(0, 0, width, height);
                            const rows = IiLinkService.pairingQr || [];
                            const n = rows.length;
                            if (n <= 0) return;
                            const pad = 2;
                            const total = n + pad * 2;
                            const cell = Math.floor(Math.min(width, height) / total);
                            if (cell <= 0) return;
                            const ox = Math.floor((width - cell * total) / 2);
                            const oy = Math.floor((height - cell * total) / 2);
                            ctx.fillStyle = "#111111";
                            for (let r = 0; r < n; ++r) {
                                const row = String(rows[r] ?? "");
                                for (let c = 0; c < row.length; ++c) {
                                    if (row[c] === "1") {
                                        ctx.fillRect(ox + (c + pad) * cell, oy + (r + pad) * cell, cell, cell);
                                    }
                                }
                            }
                        }
                    }

                    StyledText {
                        visible: (IiLinkService.pairingQr?.length ?? 0) === 0
                        anchors.centerIn: parent
                        text: Translation.tr("Starting...")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: "#333333"
                    }
                }

                StyledText {
                    Layout.fillWidth: true
                    horizontalAlignment: Text.AlignHCenter
                    text: root.remainingSecs > 0
                        ? Translation.tr("Scan in the ii-tools Android app (%1s left)").arg(root.remainingSecs)
                        : Translation.tr("Open ii-tools on Android and tap Scan QR")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.colors.colSubtext
                    wrapMode: Text.WordWrap
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    StyledText {
                        Layout.fillWidth: true
                        text: IiLinkService.pairingUrl || "..."
                        font.family: Appearance.font.family.monospace
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        color: Appearance.colors.colOnSurfaceVariant
                        elide: Text.ElideMiddle
                    }
                    DialogButton {
                        buttonText: Translation.tr("Copy")
                        enabled: (IiLinkService.pairingUrl?.length ?? 0) > 0
                        onClicked: Quickshell.clipboardText = IiLinkService.pairingUrl
                    }
                }
            }

            // ── Multi-Host PC Link Mode ───────────────────────────────────────
            ColumnLayout {
                visible: root.mode === "pc"
                Layout.fillWidth: true
                spacing: 8

                // Option 1: Show 6-digit code on THIS PC
                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: hostBox.implicitHeight + 14
                    radius: Appearance.rounding.small
                    color: Appearance.colors.colLayer2
                    ColumnLayout {
                        id: hostBox
                        anchors { fill: parent; margins: 7 }
                        spacing: 4

                        RowLayout {
                            Layout.fillWidth: true
                            StyledText {
                                Layout.fillWidth: true
                                text: Translation.tr("Host code for other PC")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                            }
                            DialogButton {
                                buttonText: IiLinkService.pcPairState?.active
                                    ? Translation.tr("Close")
                                    : Translation.tr("Generate PIN")
                                onClicked: {
                                    if (IiLinkService.pcPairState?.active) IiLinkService.cancelPcPairing();
                                    else IiLinkService.openPcCode();
                                }
                            }
                        }

                        RowLayout {
                            visible: !!(IiLinkService.pcPairState?.active && IiLinkService.pcPairState?.secret)
                            Layout.fillWidth: true
                            spacing: 8
                            StyledText {
                                text: IiLinkService.pcPairState?.secret ?? ""
                                font.family: Appearance.font.family.monospace
                                font.pixelSize: Appearance.font.pixelSize.large
                                font.weight: Font.Bold
                                color: Appearance.colors.colPrimary
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: `FP ${(IiLinkService.fingerprint || "").slice(0, 8)} • :${IiLinkService.readyPort}`
                                font.family: Appearance.font.family.monospace
                                font.pixelSize: Appearance.font.pixelSize.smallest
                                color: Appearance.colors.colSubtext
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                // Option 2: Join another PC by LAN or Tailscale IP
                StyledText {
                    text: Translation.tr("Or enter remote PC IP / Tailscale + PIN")
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.colors.colSubtext
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    MaterialTextField {
                        id: hostField
                        Layout.fillWidth: true
                        placeholderText: Translation.tr("IP / Tailscale DNS")
                        text: root.manualHost
                        onTextChanged: root.manualHost = text
                    }
                    MaterialTextField {
                        id: portField
                        implicitWidth: 68
                        placeholderText: "47210"
                        text: root.manualPort
                        onTextChanged: root.manualPort = text
                    }
                }

                RowLayout {
                    Layout.fillWidth: true
                    spacing: 6
                    MaterialTextField {
                        id: pinField
                        Layout.fillWidth: true
                        placeholderText: Translation.tr("6-digit PIN from remote host")
                        text: root.manualCode
                        onTextChanged: root.manualCode = text
                    }
                    DialogButton {
                        buttonText: Translation.tr("Connect")
                        enabled: root.manualHost.trim().length > 0 && root.manualCode.trim().length > 0
                        onClicked: {
                            IiLinkService.joinPcCode(
                                root.manualFp,
                                [root.manualHost.trim()],
                                Number(root.manualPort) || 47210,
                                root.manualCode.trim(),
                                root.manualName || root.manualHost.trim()
                            );
                            root.open = false;
                        }
                    }
                }

                StyledText {
                    visible: (IiLinkService.pcPairState?.error?.length ?? 0) > 0
                    Layout.fillWidth: true
                    text: `Error: ${IiLinkService.pcPairState?.error ?? ""}`
                    font.pixelSize: Appearance.font.pixelSize.smallest
                    color: Appearance.colors.colError
                }
            }
        }
    }
}
