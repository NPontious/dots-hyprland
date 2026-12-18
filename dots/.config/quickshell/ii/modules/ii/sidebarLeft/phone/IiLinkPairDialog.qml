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
    property string inputError: ""
    readonly property bool canJoin: IiLinkService.validPcCode(manualHost.trim(), manualPort.trim(),
        manualFp.trim(), manualCode.trim())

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
        fillPcFields(prefill);
        open = true;
    }

    function fillPcFields(peer) {
        manualHost = peer?.addr ?? "";
        manualPort = String(peer?.port ?? 47210);
        manualFp = peer?.fp ?? "";
        manualCode = peer?.secret ?? "";
        inputError = "";
    }

    function pasteInvite() {
        const peer = IiLinkService.parsePcInvite(Quickshell.clipboardText);
        if (peer) fillPcFields(peer);
        else inputError = Translation.tr("The clipboard has no valid PC invite.");
    }

    function pairingError(code) {
        switch (code) {
        case "bad_secret":
        case "bad_code": return Translation.tr("Incorrect PIN. Generate a new invite.");
        case "expired":
        case "not_pairing": return Translation.tr("The invite has expired or closed. Generate a new one.");
        case "certificate": return Translation.tr("Certificate mismatch. Check the host and fingerprint.");
        case "unreachable": return Translation.tr("Cannot reach this PC. Check its address and port.");
        case "same_pc": return Translation.tr("Use the invite from the other PC.");
        default: return code;
        }
    }

    function close() {
        if (mode === "phone" && IiLinkService.pairingActive) {
            IiLinkService.cancelPairing();
        } else if (mode === "pc" && IiLinkService.pcOpening) {
            IiLinkService.cancelPcPairing();
        }
        manualCode = "";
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
        function onPcLinked() {
            if (root.open && root.mode === "pc") {
                root.manualCode = "";
                root.open = false;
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
        color: Appearance.m3colors.m3surfaceContainerHigh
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

                RowLayout {
                    Layout.fillWidth: true
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Host on this PC")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        font.weight: Font.DemiBold
                    }
                    DialogButton {
                        buttonText: IiLinkService.pcOpening ? Translation.tr("Cancel") : Translation.tr("Generate PIN")
                        enabled: !IiLinkService.pcPairingRequested || IiLinkService.pcOpening
                        onClicked: {
                            root.inputError = "";
                            if (IiLinkService.pcOpening) IiLinkService.cancelPcPairing();
                            else root.inputError = IiLinkService.openPcCode();
                        }
                    }
                }

                ColumnLayout {
                    visible: IiLinkService.pcPairState.active
                    Layout.fillWidth: true
                    spacing: 6
                    RowLayout {
                        Layout.fillWidth: true
                        StyledText {
                            Layout.fillWidth: true
                            text: IiLinkService.pcPairState.secret ?? ""
                            font.family: Appearance.font.family.monospace
                            font.pixelSize: Appearance.font.pixelSize.large
                            font.weight: Font.Bold
                            color: Appearance.colors.colPrimary
                        }
                        DialogButton {
                            buttonText: Translation.tr("Copy Invite")
                            enabled: IiLinkService.pcInvite().length > 0
                            onClicked: Quickshell.clipboardText = IiLinkService.pcInvite()
                        }
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: `${IiLinkService.pcPairState.hosts?.[0] ?? ""}:${IiLinkService.pcPairState.port ?? ""}\n${IiLinkService.pcPairState.fp ?? ""}`
                        font.family: Appearance.font.family.monospace
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        wrapMode: Text.WrapAnywhere
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: Translation.tr("Share privately. The invite works once for two minutes. Keep this window open.")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colSubtext
                        wrapMode: Text.WordWrap
                    }
                }

                ColumnLayout {
                    visible: !IiLinkService.pcOpening
                    enabled: !IiLinkService.pcPairingRequested
                    Layout.fillWidth: true
                    spacing: 6
                    RowLayout {
                        Layout.fillWidth: true
                        StyledText {
                            Layout.fillWidth: true
                            text: Translation.tr("Join another PC")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            font.weight: Font.DemiBold
                        }
                        DialogButton {
                            buttonText: Translation.tr("Paste Invite")
                            onClicked: root.pasteInvite()
                        }
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        MaterialTextField {
                            Layout.fillWidth: true
                            placeholderText: Translation.tr("IP / Tailscale DNS")
                            text: root.manualHost
                            onTextEdited: root.manualHost = text
                        }
                        MaterialTextField {
                            Layout.preferredWidth: 80
                            placeholderText: Translation.tr("Port")
                            text: root.manualPort
                            onTextEdited: root.manualPort = text
                        }
                    }
                    MaterialTextField {
                        Layout.fillWidth: true
                        placeholderText: Translation.tr("TLS fingerprint (64 hex digits)")
                        text: root.manualFp
                        font.family: Appearance.font.family.monospace
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        wrapMode: TextInput.NoWrap
                        onTextEdited: root.manualFp = text
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 6
                        MaterialTextField {
                            Layout.fillWidth: true
                            placeholderText: Translation.tr("6-digit PIN")
                            text: root.manualCode
                            onTextEdited: root.manualCode = text
                        }
                        DialogButton {
                            buttonText: IiLinkService.pcJoining ? Translation.tr("Connecting…") : Translation.tr("Connect")
                            enabled: root.canJoin
                            onClicked: root.inputError = IiLinkService.joinPcCode(root.manualFp.trim(),
                                root.manualHost.trim(), root.manualPort.trim(), root.manualCode.trim())
                        }
                    }
                }

                StyledText {
                    Layout.fillWidth: true
                    text: root.inputError || root.pairingError(IiLinkService.pcPairState.error)
                    visible: text.length > 0
                    wrapMode: Text.WordWrap
                    font.pixelSize: Appearance.font.pixelSize.smaller
                    color: Appearance.colors.colError
                }
            }
        }
    }
}
