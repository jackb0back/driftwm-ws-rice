import QtQuick
import qs.modules.common

Rectangle {
    id: root

    radius: 16
    color: Appearance.colors.colFrostSurface
    border.width: 1
    border.color: Appearance.colors.colFrostBorder

    signal openAudioOutputDialog()
    signal openAudioInputDialog()
    signal openBluetoothDialog()
    signal openNightLightDialog()
    signal openWifiDialog()
}
