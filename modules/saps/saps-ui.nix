# SAPS Этап 6: Выдвижная боковая панель SAPS на Quickshell (wlr-layer-shell)
# Полностью в стиле ретро-терминала QuietOS (White Knuckle): 0px углы, четкая сетка, шкалы Btrfs, тактильные кнопки
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.ui;
  palette = import ../quietos-rice/palette.nix;

  toggleBin = lib.hiPrio (pkgs.writeShellScriptBin "quietos-sidebar-toggle" ''
    set -euo pipefail
    date +%s%N > /tmp/saps-ui-toggle
  '');

  shellQml = pkgs.writeTextDir "shell.qml" ''
    import QtQuick
    import QtQuick.Layouts
    import Quickshell
    import Quickshell.Wayland
    import Quickshell.Io

    ShellRoot {
        id: root

        // Единая палитра QuietOS из palette.nix
        readonly property color cBgDesktop:   "${palette.bgDesktop}"
        readonly property color cBgBar:       "${palette.bgBar}"
        readonly property color cBgTerminal:  "${palette.bgTerminal}"
        readonly property color cBgWindow:    "${palette.bgWindow}"
        readonly property color cBgWindowAlt: "${palette.bgWindowAlt}"
        readonly property color cAmber:       "${palette.amber}"
        readonly property color cAmberBright: "${palette.amberBright}"
        readonly property color cMuted:       "${palette.muted}"
        readonly property color cCritical:    "${palette.critical}"
        readonly property string fMono:       "${palette.fontPrimary}"

        property bool panelOpen: false
        property string lastToggleStamp: ""

        property string aiMode: "CLOUD"
        property string voiceName: "fish"
        property int volumeDb: -10
        property string localModel: "qwen3.5-4b"
        property string vpnIface: "amn0"
        property bool vpnUp: false
        property bool netUp: false
        property var psiData: ({ cpu: 0, memory: 0, io: 0 })
        property var svcData: ({})
        property var btrfsList: []
        property var eventList: []
        property var pendingList: []

        function runCtl(args) {
            ctlProc.command = ["/run/current-system/sw/bin/saps-ctl"].concat(args);
            ctlProc.running = true;
        }

        function approveFirst() {
            if (pendingList.length > 0) runCtl(["approve", pendingList[0].id]);
        }

        function denyFirst() {
            if (pendingList.length > 0) runCtl(["deny", pendingList[0].id]);
        }

        Process { id: ctlProc; running: false }

        FileView {
            id: stateFile
            path: "/run/saps/state.json"
            onLoaded: {
                try {
                    var d = JSON.parse(stateFile.text());
                    root.aiMode = d.ai_mode || "STATIC";
                    root.voiceName = d.voice || "fish";
                    if (d.volume_db !== undefined) root.volumeDb = d.volume_db;
                    root.localModel = d.local_model || "qwen3.5-4b";
                    root.vpnIface = d.vpn_iface || "amn0";
                    root.vpnUp = !!d.vpn_up;
                    root.netUp = !!d.net_up;
                    root.psiData = d.psi || { cpu: 0, memory: 0, io: 0 };
                    root.svcData = d.services || {};
                    root.btrfsList = d.btrfs || [];
                    root.eventList = (d.events || []).slice().reverse();
                    root.pendingList = d.pending_actions || [];
                } catch (e) {}
            }
        }

        FileView {
            id: toggleFile
            path: "/tmp/saps-ui-toggle"
            onLoaded: {
                var stamp = toggleFile.text().trim();
                if (stamp !== "" && stamp !== root.lastToggleStamp) {
                    if (root.lastToggleStamp !== "") {
                        root.panelOpen = !root.panelOpen;
                    }
                    root.lastToggleStamp = stamp;
                }
            }
        }

        Timer {
            interval: 700
            running: true
            repeat: true
            onTriggered: {
                stateFile.reload();
                toggleFile.reload();
            }
        }

        PanelWindow {
            id: sidebarWin
            visible: root.panelOpen
            anchors { right: true; top: true; bottom: true }
            margins { top: 36 }
            implicitWidth: 460
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "saps-sidebar"
            WlrLayershell.keyboardFocus: root.pendingList.length > 0 ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.OnDemand

            Rectangle {
                id: shell
                anchors.fill: parent
                color: root.cBgBar
                radius: 0
                focus: true

                // Четкая левая граница терминала (2px янтарная, либо красная при ожидании подтверждения)
                Rectangle {
                    anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                    width: 2
                    color: root.pendingList.length > 0 ? root.cCritical : root.cAmber
                }

                Keys.onPressed: (event) => {
                    if (event.key === Qt.Key_Escape) {
                        root.panelOpen = false;
                        event.accepted = true;
                    } else if (event.key === Qt.Key_Y && root.pendingList.length > 0) {
                        root.approveFirst();
                        event.accepted = true;
                    } else if (event.key === Qt.Key_N && root.pendingList.length > 0) {
                        root.denyFirst();
                        event.accepted = true;
                    }
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 2
                    spacing: 0

                    // ============================================================
                    // 1. ВЕРХНИЙ БАННЕР ТЕРМИНАЛА SAPS
                    // ============================================================
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 46
                        color: root.cBgWindow

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 12
                            spacing: 10

                            Text {
                                text: "▣ SAPS // CONSOLE"
                                color: root.cAmber
                                font.family: root.fMono
                                font.pixelSize: 16
                                font.bold: true
                                Layout.fillWidth: true
                            }

                            Rectangle {
                                implicitWidth: stBadge.implicitWidth + 12
                                implicitHeight: 22
                                color: root.pendingList.length > 0 ? root.cCritical : root.cBgDesktop
                                border.color: root.pendingList.length > 0 ? root.cCritical : root.cAmber
                                border.width: 1
                                Text {
                                    id: stBadge
                                    anchors.centerIn: parent
                                    text: root.pendingList.length > 0 ? ("ACTION [" + root.pendingList.length + "]") : "NOMINAL"
                                    color: root.pendingList.length > 0 ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono
                                    font.pixelSize: 12
                                    font.bold: true
                                }
                            }

                            Rectangle {
                                id: closeBtn
                                width: 32; height: 24
                                color: closeMouse.containsMouse ? root.cAmber : root.cBgDesktop
                                border.color: root.cAmber
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "×"
                                    color: closeMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono
                                    font.pixelSize: 16
                                    font.bold: true
                                }
                                MouseArea {
                                    id: closeMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.panelOpen = false
                                }
                            }
                        }

                        Rectangle {
                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                            height: 2
                            color: root.pendingList.length > 0 ? root.cCritical : root.cAmber
                        }
                    }

                    // ============================================================
                    // ОСНОВНОЕ ТЕЛО ПАНЕЛИ
                    // ============================================================
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: 14
                        spacing: 12

                        // ── СЕТКА ТЕЛЕМЕТРИИ 2x2 ──
                        GridLayout {
                            Layout.fillWidth: true
                            columns: 2
                            columnSpacing: 8
                            rowSpacing: 8

                            // Плитка 1: Сеть и VPN
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 58
                                color: root.cBgTerminal
                                border.color: (root.netUp && root.vpnUp) ? root.cMuted : root.cCritical
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 4
                                    Text {
                                        text: "UPLINK / TUNNEL"
                                        color: root.cMuted
                                        font.family: root.fMono
                                        font.pixelSize: 12
                                    }
                                    Text {
                                        text: (root.netUp ? "■ NET OK" : "■ NET OFF") + "  " + root.vpnIface + ":" + (root.vpnUp ? "UP" : "DN")
                                        color: (root.netUp && root.vpnUp) ? root.cAmber : root.cCritical
                                        font.family: root.fMono
                                        font.pixelSize: 14
                                        font.bold: true
                                    }
                                }
                            }

                            // Плитка 2: ИИ-аналитик
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 58
                                color: root.cBgTerminal
                                border.color: root.cMuted
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 4
                                    Text {
                                        text: "AI ANALYST"
                                        color: root.cMuted
                                        font.family: root.fMono
                                        font.pixelSize: 12
                                    }
                                    Text {
                                        text: root.aiMode === "CLOUD" ? "■ CLOUD / GEMINI"
                                            : (root.aiMode === "LOCAL" ? ("■ LOCAL / " + root.localModel.toUpperCase()) : "■ STATIC FALLBACK")
                                        color: root.cAmber
                                        font.family: root.fMono
                                        font.pixelSize: 14
                                        font.bold: true
                                        elide: Text.ElideRight
                                        Layout.fillWidth: true
                                    }
                                }
                            }

                            // Плитка 3: PSI Pressure
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 58
                                color: root.cBgTerminal
                                border.color: root.cMuted
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 4
                                    Text {
                                        text: "PSI PRESSURE (10s)"
                                        color: root.cMuted
                                        font.family: root.fMono
                                        font.pixelSize: 12
                                    }
                                    Text {
                                        text: "C:" + (root.psiData.cpu || 0).toFixed(0) + "%  M:" + (root.psiData.memory || 0).toFixed(0) + "%  I:" + (root.psiData.io || 0).toFixed(0) + "%"
                                        color: root.cAmber
                                        font.family: root.fMono
                                        font.pixelSize: 14
                                        font.bold: true
                                    }
                                }
                            }

                            // Плитка 4: Системные демоны
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: 58
                                color: root.cBgTerminal
                                border.color: root.cMuted
                                border.width: 1

                                ColumnLayout {
                                    anchors.fill: parent
                                    anchors.margins: 8
                                    spacing: 5
                                    Text {
                                        text: "CORE DAEMONS"
                                        color: root.cMuted
                                        font.family: root.fMono
                                        font.pixelSize: 12
                                    }
                                    RowLayout {
                                        Layout.fillWidth: true
                                        spacing: 4
                                        Repeater {
                                            model: ["EOOM", "BTRFS", "NM", "LLM"]
                                            Rectangle {
                                                property string st: root.svcData[modelData] || "off"
                                                Layout.fillWidth: true
                                                height: 20
                                                color: st === "active" ? root.cBgWindowAlt : (st === "failed" ? root.cCritical : root.cBgDesktop)
                                                border.color: st === "active" ? root.cAmber : (st === "failed" ? root.cCritical : root.cMuted)
                                                border.width: 1
                                                Text {
                                                    anchors.centerIn: parent
                                                    text: modelData
                                                    color: st === "active" ? root.cAmber : (st === "failed" ? root.cBgDesktop : root.cMuted)
                                                    font.family: root.fMono
                                                    font.pixelSize: 11
                                                    font.bold: st === "active" || st === "failed"
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // ── ХРАНИЛИЩЕ BTRFS (СО ШКАЛАМИ) ──
                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 6

                            Text {
                                text: "── STORAGE // BTRFS VOLUMES ────────────────────────"
                                color: root.cMuted
                                font.family: root.fMono
                                font.pixelSize: 12
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }

                            Repeater {
                                model: root.btrfsList
                                Rectangle {
                                    property bool isWarn: (modelData.unallocated_gb < 3 || modelData.free_gb < 15)
                                    property real usedRatio: modelData.size_gb > 0
                                        ? Math.max(0.02, Math.min(1.0, (modelData.size_gb - modelData.free_gb) / modelData.size_gb))
                                        : 0.0
                                    Layout.fillWidth: true
                                    implicitHeight: 46
                                    color: root.cBgTerminal
                                    border.color: isWarn ? root.cCritical : root.cMuted
                                    border.width: 1

                                    ColumnLayout {
                                        anchors.fill: parent
                                        anchors.margins: 8
                                        spacing: 6

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: (modelData.name || "VOL") + " (" + (modelData.size_gb || 0) + "G)"
                                                color: isWarn ? root.cCritical : root.cAmber
                                                font.family: root.fMono
                                                font.pixelSize: 13
                                                font.bold: true
                                            }
                                            Item { Layout.fillWidth: true }
                                            Text {
                                                text: "FREE " + (modelData.free_gb || 0) + "G  |  UNALLOC " + (modelData.unallocated_gb || 0) + "G"
                                                color: isWarn ? root.cCritical : root.cAmberBright
                                                font.family: root.fMono
                                                font.pixelSize: 12
                                            }
                                        }

                                        // Прогресс-бар заполнения тома
                                        Rectangle {
                                            Layout.fillWidth: true
                                            height: 6
                                            color: root.cBgDesktop
                                            border.color: root.cMuted
                                            border.width: 1

                                            Rectangle {
                                                anchors { left: parent.left; top: parent.top; bottom: parent.bottom; margins: 1 }
                                                width: Math.max(2, (parent.width - 2) * usedRatio)
                                                color: isWarn ? root.cCritical : root.cAmber
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // ── КНОПКИ УПРАВЛЕНИЯ ОПЕРАТОРА ──
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            Rectangle {
                                Layout.fillWidth: true
                                height: 30
                                color: voiceMouse.containsMouse ? root.cAmber : root.cBgWindow
                                border.color: root.cAmber
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "VOICE: " + root.voiceName.toUpperCase()
                                    color: voiceMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono
                                    font.pixelSize: 13
                                    font.bold: true
                                }
                                MouseArea {
                                    id: voiceMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.runCtl([
                                        "set-voice",
                                        root.voiceName === "fish" ? "irina" : (root.voiceName === "irina" ? "dmitri" : (root.voiceName === "dmitri" ? "saps-en" : "fish"))
                                    ])
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 30
                                color: llmMouse.containsMouse ? root.cAmber : root.cBgWindow
                                border.color: root.cAmber
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "LLM: " + (root.localModel === "qwen3.5-4b" ? "QWEN3.5" : "GEMMA4")
                                    color: llmMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono
                                    font.pixelSize: 13
                                    font.bold: true
                                }
                                MouseArea {
                                    id: llmMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.runCtl([
                                        "set-model",
                                        root.localModel === "qwen3.5-4b" ? "gemma4-e4b" : "qwen3.5-4b"
                                    ])
                                }
                            }

                            Rectangle {
                                width: 106
                                height: 30
                                color: testMouse.containsMouse ? root.cAmberBright : root.cBgWindowAlt
                                border.color: root.cAmber
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "▸ TEST AI"
                                    color: testMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                    font.family: root.fMono
                                    font.pixelSize: 13
                                    font.bold: true
                                }
                                MouseArea {
                                    id: testMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.runCtl(["test-ai"])
                                }
                            }
                        }

                        // ── РЕГУЛИРОВКА ГРОМКОСТИ SAPS ──
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8

                            Rectangle {
                                width: 52; height: 28
                                color: volMinusMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "VOL -"
                                    color: volMinusMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: volMinusMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.runCtl(["set-volume", String(Math.max(-30, root.volumeDb - 2))])
                                }
                            }

                            Rectangle {
                                Layout.fillWidth: true
                                height: 28
                                color: root.cBgDesktop
                                border.color: root.cMuted
                                border.width: 1

                                Rectangle {
                                    anchors { left: parent.left; top: parent.top; bottom: parent.bottom; margins: 2 }
                                    width: Math.max(4, (parent.width - 4) * ((root.volumeDb + 30) / 28.0))
                                    color: root.cBgWindowAlt
                                    border.color: root.cAmber
                                    border.width: 1
                                }

                                Text {
                                    anchors.centerIn: parent
                                    text: "SAPS GAIN: " + root.volumeDb + " dB  (" + Math.round(((root.volumeDb + 30) / 28.0) * 100) + "%)"
                                    color: root.cAmberBright
                                    font.family: root.fMono
                                    font.pixelSize: 12
                                    font.bold: true
                                }
                            }

                            Rectangle {
                                width: 52; height: 28
                                color: volPlusMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "VOL +"
                                    color: volPlusMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: volPlusMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.runCtl(["set-volume", String(Math.min(-2, root.volumeDb + 2))])
                                }
                            }
                        }

                        // ── БЛОК ПОДТВЕРЖДЕНИЯ (HUMAN-IN-THE-LOOP) ──
                        Rectangle {
                            visible: root.pendingList.length > 0
                            Layout.fillWidth: true
                            implicitHeight: confirmCol.implicitHeight + 20
                            color: root.cBgTerminal
                            border.color: root.cCritical
                            border.width: 2

                            ColumnLayout {
                                id: confirmCol
                                anchors.fill: parent
                                anchors.margins: 10
                                spacing: 7

                                Text {
                                    text: "[!] CONFIRMATION REQUIRED"
                                    color: root.cCritical
                                    font.family: root.fMono
                                    font.pixelSize: 14
                                    font.bold: true
                                }
                                Text {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: root.pendingList.length > 0 ? root.pendingList[0].title : ""
                                    color: root.cAmberBright
                                    font.family: root.fMono
                                    font.pixelSize: 14
                                    font.bold: true
                                }
                                Text {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: root.pendingList.length > 0 ? root.pendingList[0].diagnosis : ""
                                    color: root.cAmber
                                    font.family: root.fMono
                                    font.pixelSize: 13
                                }
                                Text {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: root.pendingList.length > 0 ? ("▸ " + root.pendingList[0].label) : ""
                                    color: root.cMuted
                                    font.family: root.fMono
                                    font.pixelSize: 13
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Rectangle {
                                        Layout.fillWidth: true; height: 34
                                        color: yesMouse.containsMouse ? root.cAmberBright : root.cAmber
                                        Text {
                                            anchors.centerIn: parent
                                            text: "[ Y / ВЫПОЛНИТЬ ]"
                                            color: root.cBgDesktop
                                            font.family: root.fMono
                                            font.pixelSize: 13
                                            font.bold: true
                                        }
                                        MouseArea {
                                            id: yesMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: root.approveFirst()
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true; height: 34
                                        color: noMouse.containsMouse ? root.cCritical : root.cBgWindow
                                        border.color: root.cCritical
                                        border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: "[ N / ОТМЕНА ]"
                                            color: noMouse.containsMouse ? root.cBgDesktop : root.cCritical
                                            font.family: root.fMono
                                            font.pixelSize: 13
                                            font.bold: true
                                        }
                                        MouseArea {
                                            id: noMouse
                                            anchors.fill: parent
                                            hoverEnabled: true
                                            onClicked: root.denyFirst()
                                        }
                                    }
                                }
                            }
                        }

                        // ── ЛЕНТА СОБЫТИЙ SAPS ──
                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                text: "── EVENT FEED ────────────────────────────────"
                                color: root.cMuted
                                font.family: root.fMono
                                font.pixelSize: 12
                                elide: Text.ElideRight
                                Layout.fillWidth: true
                            }
                            Rectangle {
                                width: 62; height: 22
                                color: clrMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                border.color: root.cMuted
                                border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "CLEAR"
                                    color: clrMouse.containsMouse ? root.cBgDesktop : root.cMuted
                                    font.family: root.fMono
                                    font.pixelSize: 11
                                    font.bold: true
                                }
                                MouseArea {
                                    id: clrMouse
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    onClicked: root.runCtl(["clear"])
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true
                            Layout.fillHeight: true
                            color: root.cBgDesktop
                            border.color: root.cMuted
                            border.width: 1
                            clip: true

                            Text {
                                anchors.centerIn: parent
                                visible: root.eventList.length === 0
                                text: "NO ACTIVE EVENTS // SECTOR NOMINAL"
                                color: root.cMuted
                                font.family: root.fMono
                                font.pixelSize: 13
                            }

                            ListView {
                                anchors.fill: parent
                                anchors.margins: 8
                                spacing: 8
                                model: root.eventList

                                delegate: Rectangle {
                                    width: ListView.view.width
                                    implicitHeight: evCol.implicitHeight + 16
                                    color: root.cBgTerminal
                                    border.color: root.cBgWindowAlt
                                    border.width: 1

                                    // Левая цветная полоска уровня события
                                    Rectangle {
                                        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                                        width: 3
                                        color: modelData.severity === "critical" ? root.cCritical
                                             : (modelData.severity === "warning" ? root.cAmberBright : root.cAmber)
                                    }

                                    ColumnLayout {
                                        id: evCol
                                        anchors.fill: parent
                                        anchors.leftMargin: 12
                                        anchors.rightMargin: 10
                                        anchors.topMargin: 8
                                        anchors.bottomMargin: 8
                                        spacing: 4

                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: modelData.title || ""
                                                color: modelData.severity === "critical" ? root.cCritical : root.cAmber
                                                font.family: root.fMono
                                                font.pixelSize: 13
                                                font.bold: true
                                                elide: Text.ElideRight
                                                Layout.fillWidth: true
                                            }
                                            Text {
                                                text: modelData.time_str || ""
                                                color: root.cMuted
                                                font.family: root.fMono
                                                font.pixelSize: 12
                                            }
                                        }

                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.diagnosis || ""
                                            color: root.cAmberBright
                                            font.family: root.fMono
                                            font.pixelSize: 13
                                            wrapMode: Text.WordWrap
                                            lineHeight: 1.2
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ============================================================
                    // НИЖНЯЯ СТРОКА ПОДСКАЗОК
                    // ============================================================
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 28
                        color: root.cBgWindow

                        Rectangle {
                            anchors { left: parent.left; right: parent.right; top: parent.top }
                            height: 1
                            color: root.cMuted
                        }

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 14
                            anchors.rightMargin: 14
                            Text {
                                text: "QUIETOS // SUBSTRUCTURE 17"
                                color: root.cMuted
                                font.family: root.fMono
                                font.pixelSize: 11
                                Layout.fillWidth: true
                            }
                            Text {
                                text: "[SUPER+B] PANEL  [ESC] CLOSE"
                                color: root.cMuted
                                font.family: root.fMono
                                font.pixelSize: 11
                            }
                        }
                    }
                }
            }
        }
    }
  '';
in
{
  options.saps.ui = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить выдвижную боковую панель SAPS на Quickshell в стиле QuietOS.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.quickshell
      toggleBin
    ];

    systemd.user.services."saps-ui" = {
      description = "SAPS QuietOS Quickshell Sidebar";
      partOf = [ "graphical-session.target" ];
      after = [ "graphical-session.target" ];
      wantedBy = [ "graphical-session.target" ];
      serviceConfig = {
        ExecStartPre = "${pkgs.bash}/bin/bash -c 'test -f /tmp/saps-ui-toggle || echo init > /tmp/saps-ui-toggle'";
        ExecStart = "${pkgs.quickshell}/bin/quickshell -p ${shellQml}";
        Restart = "on-failure";
        RestartSec = "3s";
      };
    };
  };
}
