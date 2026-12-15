pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import MeoUI 1.0
import Meo.System 1.0 as MeoSystem
import ".."
import "../components"

PageFrame {
    id: page
    readonly property bool hasActiveNetwork: page.controller
                                             && page.controller.networkState !== "no-interface"
                                             && page.controller.networkState !== "unknown"
    primaryEnabled: page.hasActiveNetwork
    primaryLabel: primaryEnabled ? qsTr("Continue") : qsTr("Connect to continue")
    primaryAccessibleDescription: primaryEnabled
                                  ? qsTr("Continue with the active network; Internet and package downloads are checked again before installation")
                                  : qsTr("Connect a network interface before continuing with installation")

    function signalIcon(strength) {
        if (strength >= 70) return "signal_wifi_4_bar"
        if (strength >= 40) return "network_wifi_3_bar"
        if (strength >= 20) return "network_wifi_2_bar"
        return "network_wifi_1_bar"
    }

    Column {
        width: parent.width
        spacing: page.dp(14)

        PageHeading {
            width: parent.width
            title: qsTr("Connect to the Internet")
            subtitle: qsTr("MeoArch downloads the latest packages while it installs. Connect with Wi-Fi or a cable.")
        }
        // One status line for the whole page; the recheck action lives with it.
        InfoBanner {
            width: parent.width
            readonly property string networkStatus: page.controller ? page.controller.networkState : "unknown"
            title: networkStatus === "online" ? qsTr("Connected to the Internet")
                   : networkStatus === "checking" ? qsTr("Checking the connection…")
                   : networkStatus === "repository" ? qsTr("Connected, but the MeoArch package source is not reachable")
                   : networkStatus === "portal" ? qsTr("This network needs you to sign in")
                   : networkStatus === "no-interface" ? qsTr("Not connected")
                   : qsTr("Internet access not confirmed")
            message: (page.controller ? page.controller.networkDetail : qsTr("Network status is unavailable."))
                     + (networkStatus === "no-interface" ? " " + qsTr("Choose a Wi-Fi network below or plug in a cable.")
                        : networkStatus === "offline" || networkStatus === "repository"
                          ? " " + qsTr("You can keep going; downloads are tried again before installation starts.")
                          : "")
            tone: networkStatus === "online" ? "success"
                  : networkStatus === "no-interface" ? "error"
                  : networkStatus === "checking" ? "info" : "warning"
        }
        MeoButton {
            visible: page.controller && page.controller.networkState !== "online"
            text: page.controller && page.controller.networkState === "checking"
                  ? qsTr("Checking connection…") : qsTr("Check connection again")
            type: "tonal"
            icon.name: "refresh"
            loading: page.controller && page.controller.networkState === "checking"
            enabled: page.controller && page.controller.networkState !== "checking"
            Accessible.description: qsTr("Rechecks Internet and package-source reachability without blocking the rest of the setup wizard")
            onClicked: page.controller.retryNetwork()
        }
        // Wired or other non-Wi-Fi connection; a connected Wi-Fi network is
        // already marked in the list below.
        SelectionCard {
            visible: MeoSystem.SystemState.networkConnected
                     && !Array.from(MeoSystem.SystemState.wifiNetworks || []).some(network => network.connected)
            width: parent.width
            iconText: "lan"
            title: String(MeoSystem.SystemState.networkName).length ? MeoSystem.SystemState.networkName : qsTr("Active connection")
            value: MeoSystem.SystemState.networkStatus
            actionable: false
            trailingIcon: ""
        }
        Item {
            width: parent.width
            height: page.dp(40)
            MeoText {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Wi-Fi")
                typeRole: "title"
                typeSize: "small"
                emphasized: true
                color: MeoTheme.contentOnSurface
            }
            Row {
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                spacing: page.dp(8)
                MeoSwitch {
                    id: wifiSwitch
                    checked: MeoSystem.SystemState.wirelessAvailable && MeoSystem.SystemState.wirelessEnabled
                    enabled: MeoSystem.SystemState.wirelessAvailable
                    Accessible.name: qsTr("Wi-Fi enabled")
                    onToggled: checkedState => { MeoSystem.SystemState.wirelessEnabled = checkedState }
                }
                MeoIconButton {
                    id: scanButton
                    icon.name: "refresh"
                    type: "tonal"
                    Accessible.name: qsTr("Scan for Wi-Fi networks")
                    enabled: MeoSystem.SystemState.wirelessAvailable && MeoSystem.SystemState.wirelessEnabled && !MeoSystem.SystemState.wifiScanning && !MeoSystem.SystemState.networkBusy
                    onClicked: MeoSystem.SystemState.requestWifiScan()
                }
            }
        }
        Row {
            visible: MeoSystem.SystemState.wifiScanning || MeoSystem.SystemState.networkBusy
            spacing: page.dp(8)
            MeoLoadingIndicator { indeterminate: true; width: page.dp(20); height: width }
            MeoText {
                text: MeoSystem.SystemState.wifiScanning ? qsTr("Scanning for Wi-Fi networks…") : qsTr("Connecting…")
                typeRole: "body"; typeSize: "small"; color: MeoTheme.contentOnSurfaceVariant
            }
        }
        InfoBanner {
            visible: !MeoSystem.SystemState.wirelessAvailable && !MeoSystem.SystemState.networkConnected
            width: parent.width
            tone: "info"
            title: qsTr("Wi-Fi is not available")
            message: MeoSystem.SystemState.networkConnected
                     ? qsTr("This device is connected through Ethernet. Wi-Fi is not required.")
                     : qsTr("No Wi-Fi adapter was detected. Connect Ethernet or attach a supported Wi-Fi adapter.")
        }
        InfoBanner {
            visible: MeoSystem.SystemState.wirelessAvailable && String(MeoSystem.SystemState.operationError).length > 0
            width: parent.width
            tone: "error"
            title: qsTr("Network operation failed")
            message: MeoSystem.SystemState.operationError
        }
        ListView {
            id: networkList
            visible: MeoSystem.SystemState.wirelessAvailable && MeoSystem.SystemState.wirelessEnabled
            width: parent.width
            height: Math.min(contentHeight, page.compactHeight ? page.dp(200) : page.dp(270))
            clip: true
            spacing: page.dp(6)
            model: MeoSystem.SystemState.wifiNetworks
            keyNavigationEnabled: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: MeoScrollBar { policy: ScrollBar.AsNeeded }
            delegate: SelectionCard {
                required property var modelData
                width: ListView.view.width
                height: page.dp(72)
                iconText: page.signalIcon(modelData.strength)
                title: modelData.ssid
                value: modelData.connected ? qsTr("Connected")
                       : modelData.connecting ? qsTr("Connecting…")
                       : modelData.saved ? qsTr("Saved · %1").arg(modelData.securityLabel)
                       : modelData.securityLabel
                selected: modelData.connected
                selectionIndicator: true
                enabled: !MeoSystem.SystemState.networkBusy
                onClicked: {
                    MeoSystem.SystemState.clearOperationError()
                    if (modelData.connected) MeoSystem.SystemState.disconnectWifi()
                    else if (modelData.saved || !modelData.secured) MeoSystem.SystemState.connectWifi(modelData.ssid, "")
                    else { passwordDialog.ssid = modelData.ssid; passwordDialog.openFrom(this) }
                }
            }
        }
        MeoButton {
            visible: MeoSystem.SystemState.wirelessAvailable && MeoSystem.SystemState.wirelessEnabled && Array.from(MeoSystem.SystemState.wifiNetworks).length === 0
            text: MeoSystem.SystemState.wifiScanning ? qsTr("Scanning…") : qsTr("Scan for networks")
            type: "tonal"
            loading: MeoSystem.SystemState.wifiScanning
            enabled: !MeoSystem.SystemState.wifiScanning
            onClicked: MeoSystem.SystemState.requestWifiScan()
        }

        // Optional: carry this connection into the installed system.
        ToggleRow {
            width: parent.width
            visible: page.controller && page.controller.networkHandoffState === "ready"
            title: qsTr("Remember this network after installation")
            subtitle: page.controller ? page.controller.networkHandoffMessage : ""
            checked: page.controller ? page.controller.networkHandoffEnabled : false
            onToggled: checked => page.controller.setNetworkHandoffEnabled(checked)
        }
        MeoText {
            width: parent.width
            visible: page.controller
                     && (page.controller.networkState === "online"
                         || page.controller.networkState === "repository")
                     && page.controller.networkHandoffState !== "ready"
            text: qsTr("This network will not be copied") + " · "
                  + (page.controller ? page.controller.networkHandoffMessage : "")
            typeRole: "body"; typeSize: "small"; color: MeoTheme.contentOnSurfaceVariant
            wrapMode: Text.WordWrap
        }
    }

    Timer {
        id: connectivityRetry
        interval: 900
        repeat: false
        onTriggered: {
            if (page.controller)
                page.controller.retryNetwork()
        }
    }

    Connections {
        target: MeoSystem.SystemState
        function onNetworkChanged() {
            // Refresh on both connect and disconnect so a stale "online" state
            // can never keep navigation enabled after the last interface drops.
            connectivityRetry.restart()
        }
    }

    MeoMotionPopup {
        id: passwordDialog
        presentation: MeoMotionPopup.Dialog
        property string ssid: ""
        anchors.centerIn: Overlay.overlay
        width: Math.min(page.dp(500), Overlay.overlay ? Overlay.overlay.width - page.dp(48) : page.dp(500))
        padding: page.dp(28)
        closePolicy: Popup.CloseOnEscape
        onOpened: wifiPassword.forceActiveFocus()
        function submit() {
            if (!wifiPassword.text.length)
                return
            MeoSystem.SystemState.connectWifi(passwordDialog.ssid, wifiPassword.text)
            wifiPassword.clear()
            passwordDialog.close()
        }
        contentItem: Column {
            spacing: page.dp(16)
            MeoText { width: parent.width; text: qsTr("Connect to %1").arg(passwordDialog.ssid); typeRole: "title"; typeSize: "medium"; emphasized: true; color: MeoTheme.contentOnSurface }
            MeoTextField { id: wifiPassword; width: parent.width; type: "outlined"; size: "l"; label: qsTr("Wi-Fi password"); echoMode: TextInput.Password; isPassword: true; onAccepted: passwordDialog.submit() }
            Row {
                anchors.right: parent.right; spacing: page.dp(8)
                MeoButton { text: qsTr("Cancel"); type: "text"; onClicked: { wifiPassword.clear(); passwordDialog.close() } }
                MeoButton { text: qsTr("Connect"); type: "filled"; enabled: wifiPassword.text.length > 0; onClicked: passwordDialog.submit() }
            }
        }
    }
}
