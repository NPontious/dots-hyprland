pragma ComponentBehavior: Bound

import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets
import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Wayland
import Quickshell.Hyprland

/**
 * Floating phone call notification/control overlay.
 * Active ONLY when `IiLinkService.callState !== "idle"`.
 */
Scope {
    id: callPopupScope

    PanelWindow {
        id: root
        visible: IiLinkService.callState !== "idle"
        screen: Quickshell.screens.find(s => s.name === Hyprland.focusedMonitor?.name) ?? null

        WlrLayershell.namespace: "quickshell:phoneCallPopup"
        WlrLayershell.layer: WlrLayer.Overlay
        exclusiveZone: 0
        color: "transparent"

        anchors {
            top: true
            right: true
        }
        margins {
            top: (Config.options?.bar?.vertical ? 0 : Appearance.sizes.barHeight) + 12
            right: 12
        }

        implicitWidth: 320
        implicitHeight: card.implicitHeight

        Rectangle {
            id: card
            anchors.fill: parent
            implicitHeight: row.implicitHeight + 20
            radius: Appearance.rounding.normal
            color: Appearance.colors.colSurfaceContainerHigh
            border.width: 1
            border.color: Appearance.colors.colOutlineVariant

            RowLayout {
                id: row
                anchors {
                    fill: parent
                    margins: 10
                }
                spacing: 10

                Rectangle {
                    width: 38
                    height: 38
                    radius: Appearance.rounding.full
                    color: IiLinkService.callState === "ringing"
                        ? Appearance.colors.colPrimaryContainer
                        : Appearance.m3colors.m3successContainer

                    MaterialSymbol {
                        anchors.centerIn: parent
                        text: IiLinkService.callState === "ringing" ? "call" : "phone_in_talk"
                        iconSize: Appearance.font.pixelSize.larger
                        color: IiLinkService.callState === "ringing"
                            ? Appearance.colors.colOnPrimaryContainer
                            : Appearance.m3colors.m3onSuccessContainer
                    }
                }

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1
                    StyledText {
                        Layout.fillWidth: true
                        text: IiLinkService.callName || Translation.tr("Unknown caller")
                        font.pixelSize: Appearance.font.pixelSize.small
                        font.weight: Font.DemiBold
                        color: Appearance.colors.colOnSurface
                        elide: Text.ElideRight
                    }
                    StyledText {
                        Layout.fillWidth: true
                        text: (IiLinkService.callState === "ringing"
                            ? Translation.tr("Incoming call")
                            : Translation.tr("Active call")) + (IiLinkService.callDeviceName ? ` • ${IiLinkService.callDeviceName}` : "")
                        font.pixelSize: Appearance.font.pixelSize.smallest
                        color: Appearance.colors.colSubtext
                        elide: Text.ElideRight
                    }
                }

                RippleButton {
                    visible: IiLinkService.callState === "ringing"
                    implicitWidth: 34
                    implicitHeight: 34
                    buttonRadius: Appearance.rounding.full
                    colBackground: Appearance.colors.colLayer2
                    onClicked: IiLinkService.silenceCall()
                    StyledToolTip { text: Translation.tr("Silence ringer") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "volume_off"
                        iconSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colOnSurface
                    }
                }

                RippleButton {
                    visible: IiLinkService.callState === "ringing"
                    implicitWidth: 34
                    implicitHeight: 34
                    buttonRadius: Appearance.rounding.full
                    colBackground: Appearance.m3colors.m3success
                    onClicked: IiLinkService.answerCall()
                    StyledToolTip { text: Translation.tr("Answer call") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "call"
                        iconSize: Appearance.font.pixelSize.normal
                        color: Appearance.m3colors.m3onSuccess
                    }
                }

                RippleButton {
                    implicitWidth: 34
                    implicitHeight: 34
                    buttonRadius: Appearance.rounding.full
                    colBackground: Appearance.colors.colError
                    onClicked: IiLinkService.endCall()
                    StyledToolTip { text: Translation.tr("Decline / Hang up") }
                    contentItem: MaterialSymbol {
                        anchors.centerIn: parent
                        text: "call_end"
                        iconSize: Appearance.font.pixelSize.normal
                        color: Appearance.colors.colOnError
                    }
                }
            }
        }
    }
}
