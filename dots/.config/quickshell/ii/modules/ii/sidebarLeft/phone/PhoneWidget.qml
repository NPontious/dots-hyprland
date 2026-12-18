pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io

/**
 * Phone integration for the left sidebar (`ii-tools` / `iilink/1`).
 * Keeps idle footprint zero unless paired devices exist or pairing is opened.
 */
Item {
    id: root

    property string appFilterQuery: ""
    property string dialDraft: ""
    property string manualFilePath: ""
    property bool showManualFileInput: false

    readonly property bool statsTabVisible: GlobalStates.sidebarLeftOpen
        && IiLinkService.helperInstalled && tabBar.currentIndex === 2

    onStatsTabVisibleChanged: IiLinkService.setPhonePerfSubscribed(statsTabVisible)
    Component.onCompleted: IiLinkService.probeEnvironment()
    Component.onDestruction: IiLinkService.setPhonePerfSubscribed(false)

    function _formatBytes(bytes) {
        const b = Number(bytes ?? 0);
        if (b >= 1073741824) return (b / 1073741824).toFixed(1) + " GB";
        if (b >= 1048576) return (b / 1048576).toFixed(0) + " MB";
        if (b >= 1024) return (b / 1024).toFixed(0) + " KB";
        return b + " B";
    }

    function _formatRate(bps) {
        const b = Number(bps ?? 0);
        if (b >= 1048576) return (b / 1048576).toFixed(1) + " MB/s";
        if (b >= 1024) return (b / 1024).toFixed(0) + " KB/s";
        return b + " B/s";
    }

    function _connectionKindLabel(dev) {
        if (!dev) return Translation.tr("Offline");
        if (IiLinkUsbService.hasUsbFor(dev.model, dev.name)) return "USB";
        if (String(dev.addr ?? "").startsWith("100.")) return "Tailscale";
        return "LAN";
    }

    function _pickFileToSend() {
        if (filePickerProc.running) return;
        filePickerProc.running = true;
    }

    Process {
        id: filePickerProc
        command: ["bash", "-c",
            'if command -v kdialog >/dev/null 2>&1; then kdialog --getopenfilename "$HOME"; ' +
            'elif command -v zenity >/dev/null 2>&1; then zenity --file-selection; ' +
            'else echo "__NO_PICKER__"; fi'
        ]
        stdout: StdioCollector {
            onStreamFinished: {
                const picked = text.trim();
                if (picked === "__NO_PICKER__") {
                    root.showManualFileInput = !root.showManualFileInput;
                } else if (picked.length > 0) {
                    IiLinkService.sendFile("", picked);
                }
            }
        }
    }

    // ── Empty State: Binary not yet compiled / installed ──────────────────────
    ColumnLayout {
        visible: !IiLinkService.helperInstalled
        anchors.fill: parent
        spacing: 10

        Item { Layout.fillHeight: true }

        MaterialSymbol {
            Layout.alignment: Qt.AlignHCenter
            text: "build_circle"
            iconSize: 42
            color: Appearance.colors.colPrimary
        }

        StyledText {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: Translation.tr("ii_link daemon not installed")
            font.pixelSize: Appearance.font.pixelSize.small
            font.weight: Font.DemiBold
            color: Appearance.colors.colOnSurface
        }

        StyledText {
            Layout.fillWidth: true
            horizontalAlignment: Text.AlignHCenter
            text: Translation.tr("Builds once to ~/.local/share/ii-link/ii_link cleanly outside Nix store.")
            font.pixelSize: Appearance.font.pixelSize.smaller
            color: Appearance.colors.colSubtext
            wrapMode: Text.WordWrap
        }

        DialogButton {
            Layout.alignment: Qt.AlignHCenter
            enabled: !IiLinkService.buildingHelper
            buttonText: IiLinkService.buildingHelper
                ? Translation.tr("Building...")
                : Translation.tr("Build & Install ii_link")
            onClicked: IiLinkService.buildHelper()
        }

        ScrollView {
            visible: IiLinkService.buildLog.length > 0
            Layout.fillWidth: true
            Layout.preferredHeight: 110
            TextArea {
                readOnly: true
                text: IiLinkService.buildLog
                font.family: Appearance.font.family.monospace
                font.pixelSize: Appearance.font.pixelSize.smallest
                color: Appearance.colors.colOnSurfaceVariant
                wrapMode: Text.WrapAnywhere
                background: Rectangle {
                    radius: Appearance.rounding.small
                    color: Appearance.colors.colLayer1
                }
            }
        }

        Item { Layout.fillHeight: true }
    }

    // ── Active UI ─────────────────────────────────────────────────────────────
    ColumnLayout {
        visible: IiLinkService.helperInstalled
        anchors.fill: parent
        spacing: 6

        // 1. Header Strip: Device status + quick Pair / Ring / Clipboard / Send File
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: headerRow.implicitHeight + 12
            radius: Appearance.rounding.small
            color: Appearance.colors.colLayer2

            RowLayout {
                id: headerRow
                anchors { fill: parent; margins: 6 }
                spacing: 6

                RippleButton {
                    Layout.fillWidth: true
                    implicitHeight: 30
                    buttonRadius: Appearance.rounding.small
                    colBackground: "transparent"
                    onClicked: {
                        const list = IiLinkService.connectedDevices;
                        if (list.length > 1) {
                            const idx = list.findIndex(d => d.id === IiLinkService.activeDevice?.id);
                            IiLinkService.selectDevice(list[(idx + 1) % list.length].id);
                        } else if (!IiLinkService.anyConnected) {
                            pairDialog.openPhonePairing();
                        }
                    }
                    contentItem: RowLayout {
                        spacing: 6
                        MaterialSymbol {
                            text: IiLinkService.anyConnected ? "smartphone" : "phonelink_off"
                            iconSize: Appearance.font.pixelSize.normal
                            color: IiLinkService.anyConnected ? Appearance.colors.colPrimary : Appearance.colors.colSubtext
                        }
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 0
                            StyledText {
                                Layout.fillWidth: true
                                text: IiLinkService.activeDevice
                                    ? IiLinkService.activeDevice.name
                                    : (IiLinkService.pairedPeers.length > 0
                                        ? Translation.tr("Phone offline (%1 paired)").arg(IiLinkService.pairedPeers.length)
                                        : Translation.tr("No phone paired"))
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                                elide: Text.ElideRight
                            }
                            StyledText {
                                visible: IiLinkService.anyConnected
                                Layout.fillWidth: true
                                text: {
                                    const d = IiLinkService.activeDevice;
                                    if (!d) return "";
                                    const kind = root._connectionKindLabel(d);
                                    const bat = d.battery ? ` • ${Math.round(d.battery.level ?? 0)}%${d.battery.charging ? "⚡" : ""}` : "";
                                    return `${kind}${bat}`;
                                }
                                font.pixelSize: Appearance.font.pixelSize.smallest
                                color: Appearance.colors.colSubtext
                                elide: Text.ElideRight
                            }
                        }
                    }
                }

                // Ring Phone
                RippleButton {
                    visible: IiLinkService.anyConnected
                    implicitWidth: 30
                    implicitHeight: 30
                    buttonRadius: Appearance.rounding.full
                    toggled: !!(IiLinkService.activeDevice?.ringing)
                    onClicked: IiLinkService.ringPhone()
                    StyledToolTip { text: Translation.tr("Find phone (ring)") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: IiLinkService.activeDevice?.ringing ? "notifications_off" : "notifications_active"
                        iconSize: Appearance.font.pixelSize.normal
                        color: IiLinkService.activeDevice?.ringing ? Appearance.colors.colOnPrimary : Appearance.colors.colOnSurface
                    }
                }

                // Push Clipboard
                RippleButton {
                    visible: IiLinkService.anyConnected
                    implicitWidth: 30
                    implicitHeight: 30
                    buttonRadius: Appearance.rounding.full
                    onClicked: IiLinkService.sendClipboard()
                    StyledToolTip { text: Translation.tr("Send clipboard to phone") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "content_paste_go"
                        iconSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colOnSurface
                    }
                }

                // Send File
                RippleButton {
                    visible: IiLinkService.anyConnected
                    implicitWidth: 30
                    implicitHeight: 30
                    buttonRadius: Appearance.rounding.full
                    onClicked: root._pickFileToSend()
                    StyledToolTip { text: Translation.tr("Send file to phone") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "upload_file"
                        iconSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colOnSurface
                    }
                }

                // Pair New Phone
                RippleButton {
                    implicitWidth: 30
                    implicitHeight: 30
                    buttonRadius: Appearance.rounding.full
                    onClicked: pairDialog.openPhonePairing()
                    StyledToolTip { text: Translation.tr("Pair phone via QR") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "qr_code_2"
                        iconSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colPrimary
                    }
                }
            }
        }

        // Manual file path fallback if neither kdialog nor zenity exists
        RowLayout {
            visible: root.showManualFileInput && IiLinkService.anyConnected
            Layout.fillWidth: true
            spacing: 6
            MaterialTextField {
                Layout.fillWidth: true
                placeholderText: Translation.tr("File path to send...")
                text: root.manualFilePath
                onTextChanged: root.manualFilePath = text
            }
            DialogButton {
                buttonText: Translation.tr("Send")
                enabled: root.manualFilePath.trim().length > 0
                onClicked: {
                    IiLinkService.sendFile("", root.manualFilePath.trim());
                    root.manualFilePath = "";
                    root.showManualFileInput = false;
                }
            }
        }

        // 2. Sub-navigation tabs
        SecondaryTabBar {
            id: tabBar
            currentIndex: swipeView.currentIndex

            SecondaryTabButton {
                buttonText: Translation.tr("Quick")
                buttonIcon: "smartphone"
            }
            SecondaryTabButton {
                buttonText: Translation.tr("Filters")
                buttonIcon: "filter_list"
            }
            SecondaryTabButton {
                buttonText: Translation.tr("Stats")
                buttonIcon: "monitoring"
            }
            SecondaryTabButton {
                buttonText: Translation.tr("Hosts")
                buttonIcon: "devices"
            }
            SecondaryTabButton {
                buttonText: Translation.tr("Mirror")
                buttonIcon: "screen_share"
            }
        }

        // 3. Swipe Pages
        SwipeView {
            id: swipeView
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            currentIndex: tabBar.currentIndex
            // Horizontal drags on the mirrored display belong to Android.
            interactive: !mirrorPage.item?.mirroring

            // ── TAB 0: Quick Actions & Hardware Controls ──────────────────────
            Flickable {
                contentWidth: width
                contentHeight: quickCol.implicitHeight
                clip: true

                ColumnLayout {
                    id: quickCol
                    width: parent.width
                    spacing: 8

                    // Empty connected prompt
                    Rectangle {
                        visible: !IiLinkService.anyConnected
                        Layout.fillWidth: true
                        implicitHeight: emptyCol.implicitHeight + 20
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        ColumnLayout {
                            id: emptyCol
                            anchors { fill: parent; margins: 10 }
                            spacing: 6
                            StyledText {
                                Layout.fillWidth: true
                                text: IiLinkService.pairedPeers.length > 0
                                    ? Translation.tr("Waiting for paired phone on LAN / Tailscale / USB...")
                                    : Translation.tr("Scan the QR code in the ii-tools Android app to connect clipboard, notifications, calls, webcam, mic, and second screen.")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colSubtext
                                wrapMode: Text.WordWrap
                            }
                            DialogButton {
                                buttonText: Translation.tr("Show QR Code")
                                onClicked: pairDialog.openPhonePairing()
                            }
                        }
                    }

                    // Quick Action Buttons (when connected)
                    GridLayout {
                        visible: IiLinkService.anyConnected
                        Layout.fillWidth: true
                        columns: 3
                        rowSpacing: 6
                        columnSpacing: 6

                        DialogButton {
                            Layout.fillWidth: true
                            buttonText: Translation.tr("Ping")
                            onClicked: IiLinkService.pingPhone()
                        }
                        DialogButton {
                            Layout.fillWidth: true
                            buttonText: IiLinkService.activeMountPath
                                ? Translation.tr("Open Files")
                                : Translation.tr("Browse Files")
                            enabled: IiLinkService.capsProbe.sshfs
                            onClicked: IiLinkService.browsePhoneFiles()
                        }
                        DialogButton {
                            Layout.fillWidth: true
                            buttonText: Translation.tr("Downloads")
                            onClicked: IiLinkService.openDownloadsFolder()
                        }
                    }

                    // Dialer / Call strip
                    RowLayout {
                        visible: IiLinkService.anyConnected
                        Layout.fillWidth: true
                        spacing: 6
                        MaterialTextField {
                            Layout.fillWidth: true
                            placeholderText: Translation.tr("Call number on phone...")
                            text: root.dialDraft
                            onTextChanged: root.dialDraft = text
                            onAccepted: {
                                if (root.dialDraft.trim()) {
                                    IiLinkService.dialNumber(root.dialDraft.trim());
                                    root.dialDraft = "";
                                }
                            }
                        }
                        DialogButton {
                            buttonText: Translation.tr("Call")
                            enabled: root.dialDraft.trim().length > 0
                            onClicked: {
                                IiLinkService.dialNumber(root.dialDraft.trim());
                                root.dialDraft = "";
                            }
                        }
                    }

                    // Hardware Streams Card: Mic, Webcam, Second Screen
                    Rectangle {
                        visible: IiLinkService.anyConnected
                        Layout.fillWidth: true
                        implicitHeight: hwCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        ColumnLayout {
                            id: hwCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 6

                            StyledText {
                                text: Translation.tr("Phone Hardware")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                            }

                            // Phone Mic Row
                            RowLayout {
                                Layout.fillWidth: true
                                MaterialSymbol {
                                    text: "mic"
                                    iconSize: Appearance.font.pixelSize.normal
                                    color: IiLinkService.micState === "live" ? Appearance.colors.colPrimary : Appearance.colors.colOnSurfaceVariant
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    StyledText {
                                        text: Translation.tr("Phone Microphone")
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: Appearance.colors.colOnSurface
                                    }
                                    StyledText {
                                        text: !IiLinkService.capsProbe.pwCat
                                            ? Translation.tr("pw-cat missing")
                                            : (IiLinkService.micState === "live"
                                                ? Translation.tr("Live -> ii-tools-mic (%1 Hz)").arg(IiLinkService.micRate)
                                                : (IiLinkService.micAsking ? Translation.tr("Accept on phone...") : Translation.tr("PipeWire Audio/Source")))
                                        font.pixelSize: Appearance.font.pixelSize.smallest
                                        color: Appearance.colors.colSubtext
                                    }
                                }
                                DialogButton {
                                    enabled: IiLinkService.capsProbe.pwCat
                                    buttonText: (IiLinkService.micState === "idle" || IiLinkService.micState === "error")
                                        ? Translation.tr("Start")
                                        : Translation.tr("Stop")
                                    onClicked: IiLinkService.toggleMic()
                                }
                            }

                            // Phone Webcam Row
                            RowLayout {
                                id: camRow
                                Layout.fillWidth: true
                                readonly property bool camCapable: IiLinkService.capsProbe.ffmpeg && ((IiLinkService.capsProbe.v4l2Devices?.length ?? 0) > 0 || IiLinkService.capsProbe.gst)
                                MaterialSymbol {
                                    text: "videocam"
                                    iconSize: Appearance.font.pixelSize.normal
                                    color: IiLinkService.cameraState === "live" ? Appearance.colors.colPrimary : Appearance.colors.colOnSurfaceVariant
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    StyledText {
                                        text: Translation.tr("Phone Webcam")
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: Appearance.colors.colOnSurface
                                    }
                                    StyledText {
                                        text: !camRow.camCapable
                                            ? (!IiLinkService.capsProbe.ffmpeg
                                                ? Translation.tr("Install ffmpeg (+ v4l2loopback or gst)")
                                                : Translation.tr("Needs v4l2loopback or gst-launch-1.0"))
                                            : (IiLinkService.cameraState === "live"
                                                ? Translation.tr("Live -> %1").arg(IiLinkService.cameraDeviceNode || IiLinkService.cameraSinkKind || "camera")
                                                : (IiLinkService.cameraAsking ? Translation.tr("Accept on phone...") : Translation.tr("Virtual V4L2/PipeWire camera")))
                                        font.pixelSize: Appearance.font.pixelSize.smallest
                                        color: Appearance.colors.colSubtext
                                    }
                                }
                                DialogButton {
                                    enabled: camRow.camCapable
                                    buttonText: (IiLinkService.cameraState === "idle" || IiLinkService.cameraState === "error")
                                        ? Translation.tr("Start")
                                        : Translation.tr("Stop")
                                    onClicked: IiLinkService.toggleWebcam()
                                }
                            }

                            // Second Screen Row
                            RowLayout {
                                Layout.fillWidth: true
                                MaterialSymbol {
                                    text: "cast"
                                    iconSize: Appearance.font.pixelSize.normal
                                    color: IiLinkService.screenState === "live" ? Appearance.colors.colPrimary : Appearance.colors.colOnSurfaceVariant
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true
                                    spacing: 0
                                    StyledText {
                                        text: Translation.tr("Second Screen")
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: Appearance.colors.colOnSurface
                                    }
                                    StyledText {
                                        text: !IiLinkService.capsProbe.wfRecorder
                                            ? Translation.tr("wf-recorder missing")
                                            : (IiLinkService.screenState === "live"
                                                ? `${IiLinkService.screenMode} • ${IiLinkService.screenOutput} (${IiLinkService.screenEncoder || IiLinkService.screenTransport})`
                                                : (IiLinkService.screenError || Translation.tr("PC screen on phone")))
                                        font.pixelSize: Appearance.font.pixelSize.smallest
                                        color: IiLinkService.screenError ? Appearance.colors.colError : Appearance.colors.colSubtext
                                        elide: Text.ElideRight
                                    }
                                }
                                DialogButton {
                                    visible: IiLinkService.screenState === "idle" || IiLinkService.screenState === "error"
                                    enabled: IiLinkService.capsProbe.wfRecorder
                                    buttonText: Translation.tr("Extend")
                                    onClicked: IiLinkService.startPhoneScreen("", { mode: "extend" })
                                }
                                DialogButton {
                                    visible: IiLinkService.screenState === "idle" || IiLinkService.screenState === "error"
                                    enabled: IiLinkService.capsProbe.wfRecorder
                                    buttonText: Translation.tr("Mirror")
                                    onClicked: IiLinkService.startPhoneScreen("", { mode: "mirror" })
                                }
                                DialogButton {
                                    visible: IiLinkService.screenState !== "idle" && IiLinkService.screenState !== "error"
                                    buttonText: Translation.tr("Stop")
                                    onClicked: IiLinkService.stopPhoneScreen()
                                }
                            }
                        }
                    }

                    // Paired Phones List (manage/unpair even when offline)
                    Rectangle {
                        visible: IiLinkService.pairedPeers.length > 0
                        Layout.fillWidth: true
                        implicitHeight: pairedCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        ColumnLayout {
                            id: pairedCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 4
                            StyledText {
                                text: Translation.tr("Paired Phones")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                            }
                            Repeater {
                                model: IiLinkService.pairedPeers
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 6
                                    readonly property bool isOnline: IiLinkService.connectedDevices.some(d => d.id === modelData.id)
                                    Rectangle {
                                        width: 8; height: 8; radius: 4
                                        color: isOnline ? Appearance.m3colors.m3success : Appearance.colors.colSubtext
                                    }
                                    StyledText {
                                        Layout.fillWidth: true
                                        text: `${modelData.name || "Phone"}${modelData.model ? " (" + modelData.model + ")" : ""}`
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: Appearance.colors.colOnSurface
                                        elide: Text.ElideRight
                                    }
                                    RippleButton {
                                        implicitWidth: 26; implicitHeight: 26
                                        buttonRadius: Appearance.rounding.full
                                        onClicked: IiLinkService.unpairDevice(modelData.id)
                                        StyledToolTip { text: Translation.tr("Unpair") }
                                        contentItem: MaterialSymbol {
                                            anchors.centerIn: parent
                                            text: "link_off"
                                            iconSize: Appearance.font.pixelSize.smaller
                                            color: Appearance.colors.colError
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ── TAB 1: Notification Sync & Per-App Filters ────────────────────
            ColumnLayout {
                spacing: 6

                Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: notifSettingsCol.implicitHeight + 14
                    radius: Appearance.rounding.small
                    color: Appearance.colors.colLayer1

                    ColumnLayout {
                        id: notifSettingsCol
                        anchors { fill: parent; margins: 7 }
                        spacing: 6

                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            MaterialSymbol {
                                text: "notifications_active"
                                iconSize: 16
                                color: Appearance.colors.colPrimary
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: IiLinkService.unreadCount > 0
                                    ? Translation.tr("System Notifications (%1 from phone)").arg(IiLinkService.unreadCount)
                                    : Translation.tr("Unified with System Notifications")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                                elide: Text.ElideRight
                            }
                            DialogButton {
                                visible: IiLinkService.unreadCount > 0
                                buttonText: Translation.tr("Clear")
                                onClicked: IiLinkService.clearNotifications()
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            StyledText {
                                Layout.fillWidth: true
                                text: Translation.tr("Mirror phone notifications")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colOnSurface
                            }
                            StyledSwitch {
                                checked: Config.options?.iiTools?.notifications?.enable ?? true
                                onClicked: {
                                    if (Config.options?.iiTools?.notifications) {
                                        Config.options.iiTools.notifications.enable = checked;
                                    }
                                }
                            }
                        }

                        RowLayout {
                            Layout.fillWidth: true
                            StyledText {
                                Layout.fillWidth: true
                                text: Translation.tr("Desktop popups for phone")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: (Config.options?.iiTools?.notifications?.enable ?? true)
                                    ? Appearance.colors.colOnSurface
                                    : Appearance.colors.colSubtext
                            }
                            StyledSwitch {
                                enabled: Config.options?.iiTools?.notifications?.enable ?? true
                                checked: Config.options?.iiTools?.notifications?.popup ?? true
                                onClicked: {
                                    if (Config.options?.iiTools?.notifications) {
                                        Config.options.iiTools.notifications.popup = checked;
                                    }
                                }
                            }
                        }
                    }
                }

                MaterialTextField {
                    visible: IiLinkService.notifApps.length > 6
                    Layout.fillWidth: true
                    placeholderText: Translation.tr("Filter phone apps...")
                    text: root.appFilterQuery
                    onTextChanged: root.appFilterQuery = text
                }

                Item {
                    visible: IiLinkService.notifApps.length === 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    ColumnLayout {
                        anchors.centerIn: parent
                        width: parent.width - 24
                        spacing: 6
                        MaterialSymbol {
                            Layout.alignment: Qt.AlignHCenter
                            text: "filter_list"
                            iconSize: 32
                            color: Appearance.colors.colSubtext
                        }
                        StyledText {
                            Layout.fillWidth: true
                            horizontalAlignment: Text.AlignHCenter
                            wrapMode: Text.WordWrap
                            text: IiLinkService.anyConnected
                                ? Translation.tr("Per-app filters appear once your phone syncs seen notification apps.")
                                : Translation.tr("Connect a phone to manage per-app notification filters.")
                            font.pixelSize: Appearance.font.pixelSize.smaller
                            color: Appearance.colors.colSubtext
                        }
                    }
                }

                StyledListView {
                    visible: IiLinkService.notifApps.length > 0
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    spacing: 4
                    model: {
                        const q = root.appFilterQuery.trim().toLowerCase();
                        if (!q) return IiLinkService.notifApps;
                        return IiLinkService.notifApps.filter(a =>
                            String(a.name ?? "").toLowerCase().includes(q) ||
                            String(a.pkg ?? "").toLowerCase().includes(q)
                        );
                    }
                    delegate: Rectangle {
                        id: appFilterDelegate
                        required property var modelData
                        width: ListView.view.width
                        implicitHeight: appFilterRow.implicitHeight + 12
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        RowLayout {
                            id: appFilterRow
                            anchors { fill: parent; margins: 6 }
                            spacing: 8

                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 1
                                StyledText {
                                    Layout.fillWidth: true
                                    text: appFilterDelegate.modelData.name || appFilterDelegate.modelData.pkg
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    font.weight: Font.DemiBold
                                    color: appFilterDelegate.modelData.blocked
                                        ? Appearance.colors.colSubtext
                                        : Appearance.colors.colOnSurface
                                    elide: Text.ElideRight
                                }
                                StyledText {
                                    visible: !!appFilterDelegate.modelData.pkg && appFilterDelegate.modelData.pkg !== appFilterDelegate.modelData.name
                                    Layout.fillWidth: true
                                    text: appFilterDelegate.modelData.pkg
                                    font.pixelSize: Appearance.font.pixelSize.smallest
                                    color: Appearance.colors.colSubtext
                                    elide: Text.ElideRight
                                }
                            }

                            StyledSwitch {
                                checked: !appFilterDelegate.modelData.blocked
                                onClicked: IiLinkService.toggleNotifAppFilter(
                                    appFilterDelegate.modelData.devId,
                                    appFilterDelegate.modelData.pkg,
                                    !checked
                                )
                            }
                        }
                    }
                }
            }

            // ── TAB 2: Live Phone Stats (phonePerf) ───────────────────────────
            Flickable {
                contentWidth: width
                contentHeight: statsCol.implicitHeight
                clip: true

                ColumnLayout {
                    id: statsCol
                    width: parent.width
                    spacing: 8

                    StyledText {
                        visible: !IiLinkService.activePhonePerf
                        Layout.fillWidth: true
                        Layout.topMargin: 24
                        horizontalAlignment: Text.AlignHCenter
                        text: IiLinkService.anyConnected
                            ? Translation.tr("Waiting for phone telemetry sample...")
                            : Translation.tr("Connect a phone to view live CPU, RAM, Battery, Thermal, and Network stats.")
                        font.pixelSize: Appearance.font.pixelSize.smaller
                        color: Appearance.colors.colSubtext
                        wrapMode: Text.WordWrap
                    }

                    // Device & Battery Card
                    Rectangle {
                        id: devStatCard
                        visible: !!IiLinkService.activePhonePerf
                        Layout.fillWidth: true
                        implicitHeight: devStatCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1
                        readonly property var p: IiLinkService.activePhonePerf ?? ({})

                        ColumnLayout {
                            id: devStatCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 4
                            StyledText {
                                text: `${devStatCard.p.device?.maker ?? ""} ${devStatCard.p.device?.model ?? "Phone"} • Android ${devStatCard.p.device?.android ?? "?"}`
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                            }
                            StyledText {
                                visible: !!devStatCard.p.battery
                                readonly property var b: devStatCard.p.battery ?? ({})
                                text: Translation.tr("Battery: %1%%2 • %3°C • %4 mV")
                                    .arg(Math.round(b.level ?? 0))
                                    .arg(b.charging ? " (Charging)" : "")
                                    .arg(Number(b.temp ?? 0).toFixed(1))
                                    .arg(Math.round(b.mv ?? 0))
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colOnSurfaceVariant
                            }
                            StyledText {
                                visible: !!devStatCard.p.net
                                readonly property var n: devStatCard.p.net ?? ({})
                                text: Translation.tr("Net: ↓ %1  •  ↑ %2").arg(root._formatRate(n.rx)).arg(root._formatRate(n.tx))
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colOnSurfaceVariant
                            }
                            StyledText {
                                visible: devStatCard.p.shell?.cpu?.usage !== undefined
                                text: Translation.tr("CPU Usage (Shizuku): %1%").arg(Math.round((devStatCard.p.shell?.cpu?.usage ?? 0) * 100))
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colPrimary
                            }
                        }
                    }

                    // RAM & Storage Card
                    Rectangle {
                        id: memStatCard
                        visible: !!IiLinkService.activePhonePerf
                        Layout.fillWidth: true
                        implicitHeight: memCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1
                        readonly property var p: IiLinkService.activePhonePerf ?? ({})
                        readonly property real ramUsed: Math.max(0, (p.ram?.total ?? 0) - (p.ram?.avail ?? 0))
                        readonly property real ramFrac: (p.ram?.total ?? 0) > 0 ? ramUsed / p.ram.total : 0

                        ColumnLayout {
                            id: memCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 6
                            RowLayout {
                                Layout.fillWidth: true
                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("RAM")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    font.weight: Font.DemiBold
                                    color: Appearance.colors.colOnSurface
                                }
                                StyledText {
                                    text: `${root._formatBytes(memStatCard.ramUsed)} / ${root._formatBytes(memStatCard.p.ram?.total)}`
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colSubtext
                                }
                            }
                            StyledProgressBar {
                                Layout.fillWidth: true
                                value: memStatCard.ramFrac
                            }

                            RowLayout {
                                visible: !!memStatCard.p.storage
                                Layout.fillWidth: true
                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Storage")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    font.weight: Font.DemiBold
                                    color: Appearance.colors.colOnSurface
                                }
                                StyledText {
                                    readonly property var st: memStatCard.p.storage ?? ({})
                                    text: `${root._formatBytes(st.free)} free / ${root._formatBytes(st.total)}`
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colSubtext
                                }
                            }
                        }
                    }
                }
            }

            // ── TAB 3: Multi-Host (Routes, Linked PCs, Wake-on-LAN) ───────────
            Flickable {
                contentWidth: width
                contentHeight: hostsCol.implicitHeight
                clip: true

                ColumnLayout {
                    id: hostsCol
                    width: parent.width
                    spacing: 8

                    // This PC's Multi-Host Identity & Routes
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: selfCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        ColumnLayout {
                            id: selfCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 4

                            StyledText {
                                text: `${IiLinkService.hostName || "This PC"} • FP ${(IiLinkService.fingerprint || "-").slice(0, 8)}`
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                            }
                            StyledText {
                                Layout.fillWidth: true
                                text: {
                                    const lan = (IiLinkService.readyAddrs || []).join(", ") || "none";
                                    const ts = TailscaleService.connected && TailscaleService.selfNode?.ip
                                        ? `${TailscaleService.selfNode.ip}${TailscaleService.selfNode.dnsName ? " (" + TailscaleService.selfNode.dnsName + ")" : ""}`
                                        : "offline";
                                    return `LAN: ${lan}\nTailscale: ${ts}`;
                                }
                                font.family: Appearance.font.family.monospace
                                font.pixelSize: Appearance.font.pixelSize.smallest
                                color: Appearance.colors.colSubtext
                                wrapMode: Text.WordWrap
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Away from home (Tailscale route)")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnSurface
                                }
                                StyledSwitch {
                                    checked: IiLinkService.cfg.awayFromHome ?? true
                                    onToggled: IiLinkService.cfg.awayFromHome = checked
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Link with other PCs")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnSurface
                                }
                                StyledSwitch {
                                    checked: IiLinkService.cfg.pcLink ?? true
                                    onToggled: IiLinkService.cfg.pcLink = checked
                                }
                            }

                            RowLayout {
                                Layout.fillWidth: true
                                StyledText {
                                    Layout.fillWidth: true
                                    text: Translation.tr("Advertise Wake-on-LAN & relay")
                                    font.pixelSize: Appearance.font.pixelSize.smaller
                                    color: Appearance.colors.colOnSurface
                                }
                                StyledSwitch {
                                    checked: IiLinkService.cfg.wakeOnLan ?? true
                                    onToggled: IiLinkService.cfg.wakeOnLan = checked
                                }
                            }
                        }
                    }

                    // Link Actions Row
                    RowLayout {
                        Layout.fillWidth: true
                        enabled: IiLinkService.featureEnabled && (IiLinkService.cfg.pcLink ?? true) && IiLinkService.helperInstalled
                        spacing: 6
                        DialogButton {
                            Layout.fillWidth: true
                            buttonText: Translation.tr("Link Another PC")
                            onClicked: pairDialog.openPcPairing(null)
                        }
                        DialogButton {
                            buttonText: IiLinkService.pcDiscovering ? Translation.tr("Scanning...") : Translation.tr("Scan LAN")
                            enabled: !IiLinkService.pcDiscovering
                            onClicked: IiLinkService.discoverPcs()
                        }
                    }

                    // Discovered LAN PCs
                    Rectangle {
                        visible: (IiLinkService.cfg.pcLink ?? true) && (IiLinkService.pcFound?.length ?? 0) > 0
                        Layout.fillWidth: true
                        implicitHeight: foundCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        ColumnLayout {
                            id: foundCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 4
                            StyledText {
                                text: Translation.tr("Discovered on LAN")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colPrimary
                            }
                            Repeater {
                                model: IiLinkService.pcFound
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 6
                                    StyledText {
                                        Layout.fillWidth: true
                                        text: `${modelData.name} (${modelData.addr}) • ${(modelData.fp || "").slice(0, 8)}`
                                        font.pixelSize: Appearance.font.pixelSize.smaller
                                        color: Appearance.colors.colOnSurface
                                        elide: Text.ElideRight
                                    }
                                    DialogButton {
                                        buttonText: Translation.tr("Pair")
                                        onClicked: pairDialog.openPcPairing(modelData)
                                    }
                                }
                            }
                        }
                    }

                    // Linked PCs List
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: linkedCol.implicitHeight + 14
                        radius: Appearance.rounding.small
                        color: Appearance.colors.colLayer1

                        ColumnLayout {
                            id: linkedCol
                            anchors { fill: parent; margins: 7 }
                            spacing: 6
                            StyledText {
                                text: Translation.tr("Linked Hosts (%1)").arg(IiLinkService.pcPeers?.length ?? 0)
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                font.weight: Font.DemiBold
                                color: Appearance.colors.colOnSurface
                            }
                            StyledText {
                                visible: (IiLinkService.pcPeers?.length ?? 0) === 0
                                Layout.fillWidth: true
                                text: Translation.tr("Link your other laptops/desktops to sync clipboard, send files, and Wake-on-LAN remotely from your phone.")
                                font.pixelSize: Appearance.font.pixelSize.smaller
                                color: Appearance.colors.colSubtext
                                wrapMode: Text.WordWrap
                            }
                            Repeater {
                                model: IiLinkService.pcPeers
                                delegate: RowLayout {
                                    required property var modelData
                                    Layout.fillWidth: true
                                    spacing: 6
                                    readonly property bool online: IiLinkService.pcConnectedIds.includes(modelData.fp)

                                    Rectangle {
                                        width: 8; height: 8; radius: 4
                                        color: online ? Appearance.m3colors.m3success : Appearance.colors.colSubtext
                                    }
                                    ColumnLayout {
                                        Layout.fillWidth: true
                                        spacing: 0
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: modelData.name || "Host"
                                            font.pixelSize: Appearance.font.pixelSize.smaller
                                            color: Appearance.colors.colOnSurface
                                            elide: Text.ElideRight
                                        }
                                        StyledText {
                                            Layout.fillWidth: true
                                            text: (modelData.hosts || []).join(", ") || String(modelData.fp || "").slice(0, 8)
                                            font.family: Appearance.font.family.monospace
                                            font.pixelSize: Appearance.font.pixelSize.smallest
                                            color: Appearance.colors.colSubtext
                                            elide: Text.ElideRight
                                        }
                                    }
                                    DialogButton {
                                        visible: !online
                                        buttonText: Translation.tr("Wake")
                                        onClicked: IiLinkService.wakePc(modelData.fp)
                                    }
                                    RippleButton {
                                        implicitWidth: 26; implicitHeight: 26
                                        buttonRadius: Appearance.rounding.full
                                        onClicked: IiLinkService.unpairPc(modelData.fp)
                                        StyledToolTip { text: Translation.tr("Unlink host") }
                                        contentItem: MaterialSymbol {
                                            anchors.centerIn: parent
                                            text: "link_off"
                                            iconSize: Appearance.font.pixelSize.smaller
                                            color: Appearance.colors.colError
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // ── TAB 4: Android screen on this PC ─────────────────────────────
            Loader {
                id: mirrorPage
                active: SwipeView.isCurrentItem && GlobalStates.sidebarLeftOpen
                    && IiLinkService.helperInstalled && !GlobalStates.screenLocked && !pairDialog.open
                sourceComponent: PhoneMirror {}
            }
        }
    }

    IiLinkPairDialog {
        id: pairDialog
        anchors.fill: parent
    }
}
