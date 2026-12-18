pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import qs.modules.ii.sidebarLeft.phone
import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Wayland

Scope {
    PanelWindow {
        id: panelWindow
        visible: GlobalStates.sidebarLeftOpen
        exclusiveZone: 0
        implicitWidth: Appearance.sizes.sidebarWidth
        WlrLayershell.namespace: "quickshell:sidebarLeft"
        WlrLayershell.keyboardFocus: visible ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        color: "transparent"

        anchors {
            top: true
            left: true
            bottom: true
        }
        mask: Region { item: background }

        onVisibleChanged: {
            if (visible) {
                // Keep the widget alive when a file picker takes focus.
                phoneLoader.active = true;
                GlobalFocusGrab.addDismissable(panelWindow);
            } else {
                GlobalFocusGrab.removeDismissable(panelWindow);
            }
        }
        Component.onDestruction: GlobalFocusGrab.removeDismissable(panelWindow)
        Connections {
            target: GlobalFocusGrab
            function onDismissed() {
                GlobalStates.sidebarLeftOpen = false;
            }
        }

        StyledRectangularShadow { target: background }
        Rectangle {
            id: background
            anchors {
                fill: parent
                margins: Appearance.sizes.hyprlandGapsOut
                rightMargin: Appearance.sizes.elevationMargin
            }
            color: Appearance.colors.colLayer0
            border.width: 1
            border.color: Appearance.colors.colLayer0Border
            radius: Appearance.rounding.screenRounding - Appearance.sizes.hyprlandGapsOut + 1

            Loader {
                id: phoneLoader
                active: false
                anchors.fill: parent
                anchors.margins: 10
                focus: panelWindow.visible
                Keys.onEscapePressed: GlobalStates.sidebarLeftOpen = false
                sourceComponent: PhoneWidget {}
            }
        }
    }

    IpcHandler {
        id: ipc
        target: "sidebarLeft"

        function toggle(): void { GlobalStates.sidebarLeftOpen = !GlobalStates.sidebarLeftOpen; }
        function open(): void { GlobalStates.sidebarLeftOpen = true; }
        function close(): void { GlobalStates.sidebarLeftOpen = false; }
    }

    GlobalShortcut {
        name: "sidebarLeftToggle"
        description: "Toggle phone sidebar"
        onPressed: ipc.toggle()
    }
    GlobalShortcut {
        name: "sidebarLeftOpen"
        description: "Open phone sidebar"
        onPressed: ipc.open()
    }
    GlobalShortcut {
        name: "sidebarLeftClose"
        description: "Close phone sidebar"
        onPressed: ipc.close()
    }
}
