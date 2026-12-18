pragma ComponentBehavior: Bound

import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell

Item {
    id: root

    property var device: null
    property string errorMessage: ""
    readonly property bool mirroring: device !== null
    readonly property bool live: display.item?.ready ?? false

    Component.onCompleted: IiLinkUsbService.refreshDevices()

    onDeviceChanged: {
        // WaylandOutput needs the window at creation and cannot change it later.
        if (device)
            display.setSource("mirror/MirrorSurface.qml", { hostWindow: display.Window.window });
        else
            display.source = "";
    }

    function stop(message = "") {
        device = null;
        errorMessage = message;
        IiLinkUsbService.refreshDevices();
    }

    function navigate(key) {
        if (!live) return;
        Quickshell.execDetached(["adb", "-s", device.serial, "shell", "input", "keyevent", key]);
        display.item.focusPhone();
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 8
        visible: !root.mirroring

        RowLayout {
            Layout.fillWidth: true
            StyledText {
                Layout.fillWidth: true
                text: Translation.tr("Android screen")
                font.weight: Font.DemiBold
            }
            DialogButton {
                buttonText: IiLinkUsbService.refreshing ? Translation.tr("Scanning…") : Translation.tr("Refresh")
                enabled: !IiLinkUsbService.refreshing
                onClicked: {
                    root.errorMessage = "";
                    IiLinkUsbService.refreshDevices();
                }
            }
        }

        StyledText {
            Layout.fillWidth: true
            visible: root.errorMessage.length > 0
            text: root.errorMessage
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Appearance.colors.colError
            font.pixelSize: Appearance.font.pixelSize.smaller
        }

        StyledText {
            Layout.fillWidth: true
            text: !IiLinkUsbService.adbAvailable
                ? Translation.tr("Install Android platform tools (adb) and restart Quickshell to find phones.")
                : IiLinkUsbService.adbDevices.length === 0
                    ? Translation.tr("Enable USB debugging and connect your phone by cable, or connect with wireless ADB. Then refresh the list.")
                    : Translation.tr("Choose a phone to view and control with your mouse and keyboard.")
            wrapMode: Text.WordWrap
            color: Appearance.colors.colSubtext
            font.pixelSize: Appearance.font.pixelSize.smaller
        }

        ListView {
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            spacing: 6
            model: IiLinkUsbService.adbDevices

            delegate: Rectangle {
                id: row
                required property var modelData
                readonly property bool authorized: modelData.status === "device"
                width: ListView.view.width
                implicitHeight: details.implicitHeight + 20
                radius: Appearance.rounding.small
                color: Appearance.colors.colLayer1

                RowLayout {
                    id: details
                    anchors { fill: parent; margins: 10 }
                    spacing: 10

                    MaterialSymbol {
                        text: row.modelData.wireless ? "wifi" : "usb"
                        iconSize: Appearance.font.pixelSize.huge
                        color: Appearance.colors.colPrimary
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        spacing: 2
                        StyledText {
                            Layout.fillWidth: true
                            text: row.modelData.model || Translation.tr("Android device")
                            textFormat: Text.PlainText
                            elide: Text.ElideRight
                        }
                        StyledText {
                            Layout.fillWidth: true
                            text: row.modelData.serial
                            textFormat: Text.PlainText
                            elide: Text.ElideMiddle
                            color: Appearance.colors.colSubtext
                            font.pixelSize: Appearance.font.pixelSize.smaller
                        }
                        StyledText {
                            Layout.fillWidth: true
                            visible: !row.authorized
                            text: row.modelData.status === "unauthorized"
                                ? Translation.tr("Unlock the phone and allow USB debugging.")
                                : Translation.tr("Device unavailable. Reconnect and refresh.")
                            wrapMode: Text.WordWrap
                            color: Appearance.colors.colError
                            font.pixelSize: Appearance.font.pixelSize.smaller
                        }
                    }
                    DialogButton {
                        visible: row.authorized
                        buttonText: Translation.tr("Start")
                        onClicked: root.device = row.modelData
                    }
                }
            }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        visible: root.mirroring
        spacing: 6

        // Load Qt Wayland Compositor only for an explicitly started session.
        Loader {
            id: display
            Layout.fillWidth: true
            Layout.fillHeight: true
            onLoaded: item.start(root.device.serial)
            onStatusChanged: {
                if (status === Loader.Error)
                    root.stop(Translation.tr("Install the Qt 6 Wayland Compositor QML module to use Mirror."));
            }

            Connections {
                target: display.item
                function onEnded(message) {
                    root.stop(message || Translation.tr("Screen mirroring ended. Check the phone connection and try again."));
                }
            }

            StyledText {
                anchors.centerIn: parent
                visible: !root.live
                text: Translation.tr("Starting scrcpy…")
                color: Appearance.colors.colSubtext
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 38
            Layout.maximumHeight: 38
            StyledText {
                Layout.fillWidth: true
                text: root.device?.model || root.device?.serial || ""
                textFormat: Text.PlainText
                font.pixelSize: Appearance.font.pixelSize.smaller
                elide: Text.ElideRight
            }
            IconToolbarButton {
                text: "arrow_back"
                enabled: root.live
                onClicked: root.navigate("KEYCODE_BACK")
                StyledToolTip { text: Translation.tr("Back") }
            }
            IconToolbarButton {
                text: "circle"
                enabled: root.live
                onClicked: root.navigate("KEYCODE_HOME")
                StyledToolTip { text: Translation.tr("Home") }
            }
            IconToolbarButton {
                text: "square"
                enabled: root.live
                onClicked: root.navigate("KEYCODE_APP_SWITCH")
                StyledToolTip { text: Translation.tr("Recent apps") }
            }
            DialogButton {
                buttonText: root.live ? Translation.tr("Stop") : Translation.tr("Cancel")
                onClicked: root.stop()
            }
        }
    }

    Timer {
        interval: 30000
        running: root.mirroring && !root.live
        onTriggered: root.stop(Translation.tr("Timed out starting scrcpy. Check ADB and try again."))
    }
}
