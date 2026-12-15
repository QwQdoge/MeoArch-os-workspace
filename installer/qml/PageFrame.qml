pragma ComponentBehavior: Bound
import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import MeoUI 1.0
import "."

Item {
    id: frame

    property var controller: PreviewController
    property bool desktopLive: false
    property int pageIndex: 0
    property int pageCount: 12
    property string pageTitle: ""
    property string pageSubtitle: ""
    property string primaryLabel: pageIndex === 0 ? qsTr("Get Started") : qsTr("Continue")
    property bool showBackButton: pageIndex > 0 && pageIndex < 9
    property bool showPrimaryButton: true
    property bool primaryEnabled: true
    property bool primaryLoading: false
    property bool primaryAdvances: true
    property string primaryAccessibleDescription: qsTr("Continue to the next installation step")
    property string statusMessage: ""
    default property alias content: bodyHost.data

    readonly property real pageMargin: windowMetrics.pageMargin
    readonly property real cardInset: compactHeight ? dp(24)
                                                     : windowMetrics.isExtraLargeWidth ? dp(48)
                                                                                       : windowMetrics.isLargeWidth ? dp(40) : dp(32)
    readonly property real mainCardWidth: Math.min(width - pageMargin * 2,
                                                    windowMetrics.isExtraLargeWidth ? dp(1152)
                                                                                   : windowMetrics.isLargeWidth ? dp(860) : dp(760))
    readonly property bool reserveTopBar: height < dp(720)
    readonly property real cardTop: reserveTopBar ? pageMargin + dp(64)
                                                   : (height - mainCardHeight) / 2
    readonly property real mainCardHeight: Math.min(height - pageMargin * 2,
                                                     reserveTopBar ? height - cardTop - pageMargin : Number.MAX_VALUE,
                                                     windowMetrics.isExtraLargeWidth ? dp(736)
                                                                                    : windowMetrics.isLargeWidth
                                                                                      ? (windowMetrics.isExpandedHeight ? dp(680) : dp(612))
                                                                                      : dp(520))
    readonly property real footerHeight: compactHeight ? dp(64)
                                                        : windowMetrics.isExtraLargeWidth ? dp(96)
                                                                                          : windowMetrics.isLargeWidth ? dp(80) : dp(72)
    readonly property bool compactHeight: windowMetrics.isCompactHeight || mainCardHeight < dp(560)
    // A 960 px kiosk can still have a high UI scale.  Collapse decorative
    // chrome before the brand and footer controls compete for the same space.
    readonly property bool compactChrome: windowMetrics.isCompactWidth || width < dp(760)
    // Pixel's top-app-bar actions are visually compact.  MeoIconButton keeps
    // its 48dp accessible target for S even though the rendered container is
    // only 40dp, so this reduces kiosk chrome without reducing hit targets.
    readonly property string topActionSize: "s"
    readonly property string topActionType: "standard"
    readonly property bool showFooterPageIndicator: !compactChrome
    readonly property string roboto: robotoLoader.name.length ? robotoLoader.name : MeoTheme.typefacePlain
    readonly property string comfortaa: comfortaaLoader.name.length ? comfortaaLoader.name : MeoTheme.typefaceBrand
    readonly property string symbols: symbolsLoader.name.length ? symbolsLoader.name : "Material Symbols Rounded"
    property url assetsRoot: String(Qt.resolvedUrl("." )).indexOf("/opt/meoarch-installer/") >= 0
                             ? Qt.resolvedUrl("../assets/") : Qt.resolvedUrl("../../assets/")

    signal nextRequested()
    signal previousRequested()
    signal exitRequested()
    signal primaryRequested()
    signal navigateRequested(int index)

    function dp(value) { return Math.round(value * MeoTheme.globalScale) }
    function openPowerOptions() { powerPopup.openFrom(powerButton) }
    function asset(path) { return String(assetsRoot) + path }
    function firePrimary() { primaryAdvances ? nextRequested() : primaryRequested() }
    readonly property string currentStepHelp: {
        switch (pageIndex) {
        case 0:
            return qsTr("This installer guides you through language, keyboard, network, privacy, storage, account, software, and a final review. Nothing changes until you confirm the final plan.")
        case 1:
            return qsTr("Choose the language and regional formats used by the installed desktop. You can change them later in Settings.")
        case 2:
            return qsTr("Choose a keyboard layout and make sure typing feels right before continuing.")
        case 3:
            return qsTr("Connect to a network when you need online packages. Continue offline only when this page says that it is available.")
        case 4:
            return qsTr("Review privacy choices. This installer shows only settings that have a real backend.")
        case 5:
            return qsTr("Check the target storage carefully. Erase actions run only after final confirmation and remove data from that device.")
        case 6:
            return qsTr("Create a local account. Keep the password safe: it is not shown again after installation.")
        case 7:
            return qsTr("Choose a software profile. Third-party software is always opt-in and is never added by default.")
        case 8:
            return qsTr("Choose how cautiously MeoArch updates after installation. Stable is the safe choice for most people.")
        case 9:
            return qsTr("Review every selection. Install now still opens one final confirmation before an erase plan can run.")
        case 10:
            return qsTr("Installation is in progress. Do not power off or force a restart; if it fails, note the stage and check the Live diagnostic log.")
        case 11:
            return qsTr("When installation is complete, remove the installation media before restarting into the new system. Keep the diagnostic log if validation reports a problem.")
        default:
            return qsTr("Review this page before continuing. Nothing is written to disk until the final confirmation.")
        }
    }
    onStatusMessageChanged: if (statusMessage.length) snackbar.open()
    Component.onCompleted: MeoTheme.isDarkMode = false

    MeoWindowMetrics {
        id: windowMetrics
        availableWidth: frame.width
        availableHeight: frame.height
    }

    FontLoader {
        id: robotoLoader
        source: frame.asset("fonts/Roboto/Roboto-VariableFont_wdth,wght.ttf")
    }
    FontLoader {
        id: comfortaaLoader
        source: frame.asset("fonts/Comfortaa/Comfortaa-VariableFont_wght.ttf")
    }
    FontLoader {
        id: symbolsLoader
        source: frame.asset("fonts/Material_Symbols_Outlined,Material_Symbols_Rounded,Material_Symbols_Sharp/Material_Symbols_Rounded/static/MaterialSymbolsRounded_28pt-Regular.ttf")
    }

    MeoMotionSurface {
        x: frame.pageMargin
        y: frame.pageMargin
        width: frame.compactChrome ? frame.dp(104)
                                   : windowMetrics.isExtraLargeWidth ? frame.dp(328) : frame.dp(278)
        height: windowMetrics.isExtraLargeWidth ? frame.dp(56) : frame.dp(48)
        color: MeoTheme.surfaceContainer
        radius: MeoTheme.shapeLargeIncreased
        elevation: 0

        Row {
            anchors.fill: parent
            anchors.leftMargin: frame.dp(18)
            spacing: frame.compactChrome ? 0 : frame.dp(12)

            Image {
                width: frame.dp(68)
                height: frame.dp(32)
                anchors.verticalCenter: parent.verticalCenter
                source: frame.asset("icons/Logo.png")
                fillMode: Image.PreserveAspectFit
            }
            MeoText {
                visible: !frame.compactChrome
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("MeoArch Installer")
                typeRole: "title"
                typeSize: "small"
                emphasized: true
                color: MeoTheme.contentOnSurface
            }
        }
    }

    Row {
        id: actions
        anchors.top: parent.top
        anchors.right: parent.right
        anchors.topMargin: frame.pageMargin
        anchors.rightMargin: frame.pageMargin
        spacing: frame.dp(8)

        MeoIconButton {
            id: diagnosticButton
            visible: frame.controller && frame.controller.diagnosticConsoleAvailable
            icon.name: "terminal"
            size: frame.topActionSize
            type: frame.topActionType
            Accessible.name: qsTr("Open diagnostic console")
            Accessible.description: qsTr("Runs diagnostic commands inside the Cage installer as the unprivileged Live user")
            onClicked: diagnosticPopup.openFrom(diagnosticButton)
        }
        MeoIconButton {
            id: helpButton
            icon.name: "help"
            size: frame.topActionSize
            type: frame.topActionType
            Accessible.name: qsTr("Help")
            onClicked: helpPopup.openFrom(helpButton)
        }
        MeoIconButton {
            id: languageButton
            visible: frame.controller && frame.controller.uiLanguages.length > 1
            icon.name: "language"
            size: frame.topActionSize
            type: frame.topActionType
            Accessible.name: qsTr("Installer language")
            onClicked: languagePopup.openFrom(languageButton)
        }
        MeoIconButton {
            id: powerButton
            icon.name: "power_settings_new"
            size: frame.topActionSize
            type: frame.topActionType
            Accessible.name: qsTr("Power")
            onClicked: frame.openPowerOptions()
        }
    }

    MeoMotionPopup {
        id: diagnosticPopup
        presentation: MeoMotionPopup.Dialog
        centerInViewport: true
        x: (frame.width - width) / 2
        y: (frame.height - height) / 2
        width: Math.min(frame.dp(1080), frame.width - frame.pageMargin * 2)
        height: Math.min(frame.dp(720), frame.height - frame.pageMargin * 2)
        padding: frame.dp(16)
        // A stray click beside the console must not close it mid-command.
        closePolicy: Popup.CloseOnEscape
        readonly property bool shellRunning: frame.controller && frame.controller.diagnosticConsoleRunning
        property var history: []
        property int historyIndex: -1

        function startShell() {
            if (frame.controller)
                frame.controller.runDiagnosticCommand("")
            syncSize()
        }
        function syncSize() {
            if (!frame.controller || typeof frame.controller.resizeDiagnosticConsole !== "function")
                return
            const columns = Math.floor((diagnosticOutput.width - frame.dp(8)) / Math.max(1, consoleMetrics.averageCharacterWidth))
            const rows = Math.floor(diagnosticOutput.height / Math.max(1, consoleMetrics.height))
            if (columns > 10 && rows > 3)
                frame.controller.resizeDiagnosticConsole(columns, rows)
        }
        function runQuick(command) {
            if (!shellRunning)
                startShell()
            frame.controller.runDiagnosticCommand(command)
            commandField.forceActiveFocus()
        }
        function submit() {
            const command = commandField.text
            if (command.trim().length) {
                const list = history.slice(-49)
                if (list[list.length - 1] !== command)
                    list.push(command)
                history = list
            }
            historyIndex = -1
            commandField.text = ""
            if (!shellRunning)
                startShell()
            frame.controller.writeDiagnosticInput(command + "\n")
        }
        function recall(step) {
            if (!history.length)
                return
            let index = historyIndex < 0 ? history.length : historyIndex
            index = Math.max(0, Math.min(history.length, index + step))
            historyIndex = index >= history.length ? -1 : index
            commandField.text = historyIndex < 0 ? "" : history[historyIndex]
            commandField.cursorPosition = commandField.text.length
        }

        onOpened: {
            startShell()
            commandField.forceActiveFocus()
        }

        FontMetrics {
            id: consoleMetrics
            font.family: "monospace"
            font.pixelSize: frame.dp(13)
        }

        contentItem: ColumnLayout {
            id: diagnosticContent
            spacing: frame.dp(12)

            RowLayout {
                Layout.fillWidth: true
                spacing: frame.dp(12)

                MeoIcon {
                    icon: "terminal"
                    size: frame.dp(28)
                    color: MeoTheme.contentOnSurface
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: frame.dp(2)
                    MeoText {
                        Layout.fillWidth: true
                        text: qsTr("Terminal")
                        typeRole: "title"
                        typeSize: "small"
                        emphasized: true
                        color: MeoTheme.contentOnSurface
                    }
                    MeoText {
                        Layout.fillWidth: true
                        text: diagnosticPopup.shellRunning
                              ? qsTr("Live session · unprivileged user. Commands here cannot change the disks.")
                              : qsTr("The shell has ended. Start a new one to run more commands.")
                        typeRole: "body"
                        typeSize: "small"
                        color: diagnosticPopup.shellRunning ? MeoTheme.contentOnSurfaceVariant : MeoTheme.error
                        wrapMode: Text.WordWrap
                    }
                }
                MeoButton {
                    visible: !diagnosticPopup.shellRunning
                    text: qsTr("Start new shell")
                    icon.name: "restart_alt"
                    type: "tonal"
                    onClicked: {
                        diagnosticPopup.startShell()
                        commandField.forceActiveFocus()
                    }
                }
            }

            Flow {
                Layout.fillWidth: true
                spacing: frame.dp(8)

                MeoButton {
                    text: qsTr("Network checks")
                    icon.name: "network_check"
                    type: "tonal"
                    Accessible.description: qsTr("Shows network devices, routes, DNS and whether the package servers answer")
                    onClicked: diagnosticPopup.runQuick(
                        "printf '=== NetworkManager ===\\n'; " +
                        "nmcli device status 2>&1; " +
                        "printf '\\n=== Routes ===\\n'; ip route 2>&1; " +
                        "printf '\\n=== DNS ===\\n'; " +
                        "getent ahosts archlinux.org 2>&1 | head -n 4; " +
                        "getent ahosts packages.meoarch.org 2>&1 | head -n 4; " +
                        "printf '\\n=== Public HTTPS ===\\n'; " +
                        "curl -sS -o /dev/null --connect-timeout 5 --max-time 10 " +
                        "-w 'archlinux.org: HTTP %{http_code} IP %{remote_ip}\\n' https://archlinux.org/ 2>&1; " +
                        "printf '\\n=== Meo domain ===\\n'; " +
                        "curl -sS -o /dev/null --connect-timeout 5 --max-time 10 " +
                        "-w 'packages.meoarch.org: HTTP %{http_code} IP %{remote_ip}\\n' https://packages.meoarch.org/ 2>&1; " +
                        "printf '\\n=== Meo repository ===\\n'; " +
                        "curl -sS -r 0-0 -o /dev/null --connect-timeout 5 --max-time 10 " +
                        "-w 'meo.db: HTTP %{http_code} IP %{remote_ip}\\n' " +
                        "https://packages.meoarch.org/meo/os/x86_64/meo.db 2>&1"
                    )
                }
                MeoButton {
                    text: qsTr("List disks")
                    icon.name: "hard_drive"
                    type: "tonal"
                    Accessible.description: qsTr("Shows disks, partitions, filesystems and mount points")
                    onClicked: diagnosticPopup.runQuick("lsblk -o NAME,SIZE,TYPE,FSTYPE,LABEL,MOUNTPOINTS,MODEL 2>&1")
                }
                MeoButton {
                    text: qsTr("Stop command")
                    icon.name: "stop"
                    type: "text"
                    enabled: diagnosticPopup.shellRunning
                    Accessible.description: qsTr("Sends Ctrl+C to the running command")
                    onClicked: {
                        frame.controller.interruptDiagnosticConsole()
                        commandField.forceActiveFocus()
                    }
                }
            }

            MeoMotionSurface {
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: frame.dp(160)
                radius: MeoTheme.shapeLarge
                color: MeoTheme.surfaceContainerLowest
                elevation: 0

                ScrollView {
                    id: outputScroll
                    anchors.fill: parent
                    anchors.margins: frame.dp(12)
                    clip: true

                    TextArea {
                        id: diagnosticOutput
                        readOnly: true
                        selectByMouse: true
                        wrapMode: TextEdit.WrapAnywhere
                        text: frame.controller ? frame.controller.diagnosticConsoleOutput : ""
                        placeholderText: qsTr("Output appears here. Type a command below or use a quick check above.")
                        placeholderTextColor: MeoTheme.contentOnSurfaceVariant
                        color: MeoTheme.contentOnSurface
                        selectionColor: MeoTheme.primaryContainer
                        selectedTextColor: MeoTheme.contentOnPrimaryContainer
                        font: consoleMetrics.font
                        background: null
                        onWidthChanged: diagnosticPopup.syncSize()
                        onHeightChanged: diagnosticPopup.syncSize()
                        onTextChanged: cursorPosition = length
                        // Clicking the output keeps typing in the command line.
                        TapHandler { onTapped: commandField.forceActiveFocus() }
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: frame.dp(8)

                MeoTextField {
                    id: commandField
                    Layout.fillWidth: true
                    type: "outlined"
                    size: "m"
                    leadingIcon: "chevron_right"
                    placeholder: qsTr("Type a command and press Enter")
                    font.family: "monospace"
                    inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhNoPredictiveText
                    Accessible.name: qsTr("Command")
                    Accessible.description: qsTr("Up and Down recall earlier commands. Ctrl+C stops the running command.")
                    onAccepted: diagnosticPopup.submit()
                    Keys.onUpPressed: diagnosticPopup.recall(-1)
                    Keys.onDownPressed: diagnosticPopup.recall(1)
                    Keys.onPressed: function(event) {
                        if (event.key === Qt.Key_C && (event.modifiers & Qt.ControlModifier)
                                && commandField.selectedText.length === 0 && frame.controller) {
                            frame.controller.interruptDiagnosticConsole()
                            event.accepted = true
                        } else if (event.key === Qt.Key_L && (event.modifiers & Qt.ControlModifier) && frame.controller) {
                            frame.controller.clearDiagnosticConsole()
                            event.accepted = true
                        }
                    }
                }
                MeoButton {
                    text: qsTr("Run")
                    icon.name: "play_arrow"
                    type: "filled"
                    onClicked: {
                        diagnosticPopup.submit()
                        commandField.forceActiveFocus()
                    }
                }
            }

            RowLayout {
                Layout.fillWidth: true
                spacing: frame.dp(8)
                MeoButton {
                    text: qsTr("Copy all")
                    icon.name: "content_copy"
                    type: "text"
                    onClicked: {
                        diagnosticOutput.selectAll()
                        diagnosticOutput.copy()
                        diagnosticOutput.deselect()
                    }
                }
                MeoButton {
                    text: qsTr("Clear")
                    type: "text"
                    onClicked: frame.controller.clearDiagnosticConsole()
                }
                Item { Layout.fillWidth: true }
                MeoButton {
                    text: qsTr("Close")
                    type: "tonal"
                    onClicked: diagnosticPopup.close()
                }
            }
        }
    }

    MeoMotionPopup {
        id: helpPopup
        presentation: MeoMotionPopup.Dialog
        centerInViewport: true
        x: (frame.width - width) / 2
        y: (frame.height - height) / 2
        width: Math.min(frame.dp(400), frame.width - frame.pageMargin * 2)
        height: Math.min(frame.dp(360), frame.height - frame.pageMargin * 2)
        padding: frame.dp(12)
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        contentItem: Flickable {
            id: helpFlick
            contentWidth: width
            contentHeight: helpContent.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height
            ScrollBar.vertical: MeoScrollBar {
                policy: helpFlick.interactive ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
            }

            Column {
                id: helpContent
                width: parent.width
                spacing: frame.dp(6)
                MeoText {
                    width: parent.width
                    text: qsTr("Current step")
                    typeRole: "title"
                    typeSize: "small"
                    emphasized: true
                    color: MeoTheme.contentOnSurface
                }
                MeoText {
                    width: parent.width
                    text: frame.currentStepHelp
                    typeRole: "body"
                    typeSize: "small"
                    color: MeoTheme.contentOnSurfaceVariant
                    wrapMode: Text.WordWrap
                }
                MeoDivider { width: parent.width }
                MeoText {
                    width: parent.width
                    visible: frame.controller && frame.controller.liveAssistAvailable
                    text: qsTr("Need more help?")
                    typeRole: "label"
                    typeSize: "large"
                    emphasized: true
                    color: MeoTheme.contentOnSurface
                }
                MeoText {
                    width: parent.width
                    visible: frame.controller && frame.controller.liveAssistAvailable
                    text: qsTr("Ask Meo AI about this step, or let it check a problem and propose a fix. The AI only suggests: this installer and Quick Repair make every change after you confirm.")
                    typeRole: "body"
                    typeSize: "small"
                    color: MeoTheme.contentOnSurfaceVariant
                    wrapMode: Text.WordWrap
                }
                Flow {
                    width: parent.width
                    spacing: frame.dp(8)
                    visible: frame.controller && frame.controller.liveAssistAvailable
                    MeoButton {
                        text: qsTr("Ask Meo AI")
                        icon.name: "auto_awesome"
                        type: "tonal"
                        onClicked: { helpPopup.close(); frame.controller.openLiveAi() }
                    }
                    MeoButton {
                        text: qsTr("Quick Repair")
                        icon.name: "build"
                        type: "outlined"
                        onClicked: { helpPopup.close(); frame.controller.openLiveQuickRepair() }
                    }
                }
                MeoDivider { width: parent.width; visible: frame.controller && frame.controller.liveAssistAvailable }
                MeoText {
                    width: parent.width
                    text: qsTr("More reference")
                    typeRole: "label"
                    typeSize: "large"
                    emphasized: true
                    color: MeoTheme.contentOnSurface
                }
                MeoListItem {
                    width: parent.width
                    implicitHeight: frame.dp(62)
                    headline: qsTr("ArchWiki: Installation guide")
                    supportingText: "https://wiki.archlinux.org/title/Installation_guide"
                    leadingIcon: "description"
                    interactive: false
                }
                MeoListItem {
                    width: parent.width
                    implicitHeight: frame.dp(62)
                    headline: qsTr("ArchWiki: Network configuration")
                    supportingText: "https://wiki.archlinux.org/title/Network_configuration"
                    leadingIcon: "wifi"
                    interactive: false
                }
                MeoListItem {
                    width: parent.width
                    implicitHeight: frame.dp(44)
                    headline: frame.desktopLive
                              ? qsTr("Live environment: KDE Plasma desktop")
                              : qsTr("Live environment: Cage kiosk, not KDE Plasma")
                    leadingIcon: "fullscreen"
                    interactive: false
                }
            }
        }
    }

    MeoMotionPopup {
        id: languagePopup
        presentation: MeoMotionPopup.Dialog
        centerInViewport: true
        x: (frame.width - width) / 2
        y: (frame.height - height) / 2
        width: Math.min(frame.dp(300), frame.width - frame.pageMargin * 2)
        height: Math.min(frame.dp(544),
                         frame.dp(16) + frame.dp(48) * (frame.controller ? frame.controller.uiLanguages.length : 0),
                         frame.height - frame.pageMargin * 2)
        padding: frame.dp(8)
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        contentItem: ListView {
            id: languageList
            clip: true
            model: frame.controller ? frame.controller.uiLanguages : []
            keyNavigationEnabled: true
            boundsBehavior: Flickable.StopAtBounds

            delegate: MeoListItem {
                id: languageOption
                required property var modelData
                width: ListView.view.width
                implicitHeight: frame.dp(48)
                headline: languageOption.modelData.nativeName
                interactive: true
                isDense: true
                isSegmented: true
                roundingStrategy: "all"
                selected: frame.controller && frame.controller.uiLanguage === modelData.id
                Accessible.role: Accessible.MenuItem
                Accessible.name: modelData.nativeName
                Accessible.selected: frame.controller && frame.controller.uiLanguage === modelData.id

                function choose() {
                    frame.controller.setUiLanguage(modelData.id)
                    languagePopup.close()
                }

                trailingComponent: Component {
                    MeoIcon {
                        icon: languageOption.selected ? "check" : ""
                        size: frame.dp(20)
                        color: MeoTheme.contentOnSecondaryContainer
                    }
                }
                onClicked: choose()
            }
        }
    }

    MeoMotionPopup {
        id: powerPopup
        // Caelestia's session surface is the interaction reference: large
        // rounded actions, vertical focus navigation, and state-driven shape.
        // This is an independent MeoUI implementation; no Quickshell service
        // or upstream GPL QML is embedded in the installer.
        presentation: MeoMotionPopup.Dialog
        centerInViewport: true
        x: (frame.width - width) / 2
        y: (frame.height - height) / 2
        width: Math.min(frame.dp(420), frame.width - frame.pageMargin * 2)
        height: powerContent.implicitHeight + frame.dp(48)
        padding: frame.dp(24)
        initialFocusItem: restartAction
        closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutside

        contentItem: Column {
            id: powerContent
            width: parent.width
            spacing: frame.dp(14)

            Row {
                width: parent.width
                spacing: frame.dp(12)
                MeoMotionSurface {
                    width: frame.dp(48)
                    height: width
                    radius: width / 2
                    color: MeoTheme.secondaryContainer
                    elevation: 0
                    MeoIcon {
                        anchors.centerIn: parent
                        icon: "power_settings_new"
                        size: frame.dp(24)
                        color: MeoTheme.contentOnSecondaryContainer
                    }
                }
                Column {
                    width: parent.width - frame.dp(60)
                    spacing: frame.dp(2)
                    MeoText {
                        width: parent.width
                        text: qsTr("Power options")
                        typeRole: "title"
                        typeSize: "small"
                        emphasized: true
                        color: MeoTheme.contentOnSurface
                    }
                    MeoText {
                        width: parent.width
                        text: qsTr("Choose an action below. The live session will end immediately.")
                        typeRole: "body"
                        typeSize: "small"
                        color: MeoTheme.contentOnSurfaceVariant
                        wrapMode: Text.WordWrap
                    }
                }
            }

            MeoButton {
                id: restartAction
                width: parent.width
                text: qsTr("Restart")
                icon.name: "restart_alt"
                type: "tonal"
                KeyNavigation.down: shutdownAction
                onClicked: {
                    powerPopup.close()
                    frame.controller.requestRestart()
                }
            }
            MeoButton {
                id: shutdownAction
                width: parent.width
                text: qsTr("Shut down")
                icon.name: "power_settings_new"
                type: "tonal"
                KeyNavigation.up: restartAction
                KeyNavigation.down: cancelPowerAction
                onClicked: {
                    powerPopup.close()
                    frame.controller.requestShutdown()
                }
            }
            MeoButton {
                id: cancelPowerAction
                anchors.right: parent.right
                text: qsTr("Cancel")
                type: "text"
                KeyNavigation.up: shutdownAction
                onClicked: powerPopup.close()
            }
        }
    }

    MeoMotionSurface {
        id: card
        anchors.horizontalCenter: parent.horizontalCenter
        y: frame.cardTop
        width: frame.mainCardWidth
        height: frame.mainCardHeight
        radius: windowMetrics.isExtraLargeWidth ? MeoTheme.shapeExtraLargeIncreased
                                                : MeoTheme.shapeExtraLarge
        color: MeoTheme.surfaceContainerLowest
        elevation: 3

        Flickable {
            id: contentFlick
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.bottom: footer.top
            anchors.leftMargin: frame.cardInset
            anchors.rightMargin: frame.cardInset
            anchors.topMargin: frame.cardInset
            anchors.bottomMargin: frame.compactHeight ? frame.dp(8) : frame.dp(16)
            contentWidth: width
            contentHeight: bodyHost.height
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            interactive: contentHeight > height
            // A persistent, narrow affordance is important on the compact
            // installer window: otherwise a clipped review page looks like a
            // broken layout instead of content that can be scrolled.
            ScrollBar.vertical: MeoScrollBar {
                policy: contentFlick.interactive ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
            }

            Item {
                id: bodyHost
                width: contentFlick.width
                height: Math.max(contentFlick.height,
                                 children.length && children[0].implicitHeight !== undefined
                                 ? children[0].implicitHeight : contentFlick.height)
            }
        }

        Item {
            id: footer
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.bottom: parent.bottom
            height: frame.footerHeight

            MeoDivider {
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                height: Math.max(1, MeoTheme.strokeWidthThin)
                opacity: 0.72
            }

            MeoButton {
                visible: frame.showBackButton
                anchors.left: parent.left
                anchors.leftMargin: frame.dp(24)
                anchors.verticalCenter: parent.verticalCenter
                text: qsTr("Back")
                type: "text"
                size: "m"
                onClicked: frame.previousRequested()
            }
            Row {
                anchors.centerIn: parent
                spacing: frame.showFooterPageIndicator ? frame.dp(12) : 0

                MeoText {
                    anchors.verticalCenter: parent.verticalCenter
                    text: qsTr("Step %1 of %2").arg(frame.pageIndex + 1).arg(frame.pageCount)
                    typeRole: "label"
                    typeSize: "small"
                    color: MeoTheme.contentOnSurfaceVariant
                }
                MeoPageIndicator {
                    visible: frame.showFooterPageIndicator
                    anchors.verticalCenter: parent.verticalCenter
                    count: frame.pageCount
                    currentIndex: frame.pageIndex
                    dotSize: frame.dp(6)
                    activeDotWidth: frame.dp(18)
                    spacing: frame.dp(6)
                }
            }
            MeoButton {
                visible: frame.showPrimaryButton
                enabled: frame.primaryEnabled
                anchors.right: parent.right
                anchors.rightMargin: frame.dp(24)
                anchors.verticalCenter: parent.verticalCenter
                implicitWidth: Math.max(frame.dp(136), contentItem.implicitWidth + leftPadding + rightPadding)
                text: frame.primaryLabel
                loading: frame.primaryLoading
                type: "filled"
                size: "m"
                isEmphasized: true
                Accessible.description: frame.primaryAccessibleDescription
                onClicked: frame.firePrimary()
            }
        }
    }

    MeoSnackbar {
        id: snackbar
        message: frame.controller && frame.controller.errorMessage.length
                 ? frame.controller.errorMessage : frame.statusMessage
    }
    Connections {
        target: frame.controller || null
        ignoreUnknownSignals: true
        function onErrorMessageChanged() {
            if (frame.controller.errorMessage.length)
                snackbar.open()
        }
    }
}
