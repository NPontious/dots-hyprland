import QtQuick
import QtQuick.Layouts
import qs
import qs.services
import qs.modules.common
import qs.modules.common.widgets

IconToolbarButton {
    Layout.fillHeight: false
    implicitHeight: 30
    text: "smartphone"
    toggled: GlobalStates.sidebarLeftOpen
    colText: toggled ? Appearance.colors.colOnSecondaryContainer : Appearance.colors.colOnLayer0
    onClicked: GlobalStates.sidebarLeftOpen = !GlobalStates.sidebarLeftOpen

    StyledToolTip { text: Translation.tr("Phone") }
}
