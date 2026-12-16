# SAPS Этап 6: Командная консоль SAPS на Quickshell (wlr-layer-shell)
# 4 вкладки: [1:OPS] [2:AI] [3:SYS] [4:TOOLS] в стиле ретро-терминала QuietOS (White Knuckle)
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
        property int activeTab: 0
        property string lastToggleStamp: ""
        property real lastUiOpenStamp: -1

        property string aiMode: "CLOUD"
        property string aiModelActive: "gemini"
        property string voiceName: "fish"
        property int volumeDb: -10
        property string localModel: "qwen3.5-4b"
        property bool muted: false
        property bool quietMode: false
        property bool autoQuietGames: true
        property bool autoOpenUi: true
        property bool effectiveQuiet: false
        property var extraWhitelist: []

        property string vpnIface: "amn0"
        property bool vpnUp: false
        property bool netUp: false
        property var psiData: ({ cpu: 0, memory: 0, io: 0 })
        property var svcData: ({})
        property var failedUnits: []
        property var telemetry: ({
            cpu_pct: 0, load_1m: 0, uptime_sec: 0,
            ram_used_gb: 0, ram_total_gb: 0, ram_pct: 0,
            swap_used_gb: 0, swap_total_gb: 0,
            cpu_c: null, nvme_max_c: null, gpu_c: null,
            gpu_util: null, gpu_vram_used_mb: null, gpu_vram_total_mb: null,
            rx_kbps: 0, tx_kbps: 0, primary_iface: "",
            game_detected: false, top_cpu: [], top_ram: []
        })
        property var btrfsList: []
        property var eventList: []
        property var chatList: []
        property var reminderList: []
        property var agyJobs: []
        property var runningAgyJobs: []
        property var pendingList: []
        property var degradation: ({ score: 0, tier: 0 })
        property var smartAir: ({ busy: false, busy_reason: "", queued: 0 })

        // Настройки вкладки AI и SYS
        property bool aiIncludeCtx: true
        property bool aiSpeakReply: false
        property bool procSortRam: false

        // Очередь быстрых команд + отдельный процесс для долгих ИИ-запросов
        property var ctlQueue: []
        property bool ctlBusy: false
        property bool aiBusy: false

        function runCtl(args) {
            ctlQueue.push(args);
            drainCtlQueue();
        }

        function drainCtlQueue() {
            if (ctlBusy || ctlQueue.length === 0) return;
            var nextArgs = ctlQueue.shift();
            ctlBusy = true;
            ctlProc.command = ["/run/current-system/sw/bin/saps-ctl"].concat(nextArgs);
            ctlProc.running = true;
        }

        function runAi(args) {
            if (aiBusy) return;
            aiBusy = true;
            askProc.command = ["/run/current-system/sw/bin/saps-ctl"].concat(args);
            askProc.running = true;
        }

        function sendAiPrompt(text) {
            var q = (text || "").trim();
            if (!q || aiBusy) return;
            var args = ["ask"];
            if (aiSpeakReply) args.push("-s");
            if (!aiIncludeCtx) args.push("--no-ctx");
            args.push(q);
            runAi(args);
        }

        function approveFirst() {
            if (pendingList.length > 0) runCtl(["approve", pendingList[0].id]);
        }

        function denyFirst() {
            if (pendingList.length > 0) runCtl(["deny", pendingList[0].id]);
        }

        function whitelistFirst() {
            if (pendingList.length > 0) runCtl(["whitelist-action", pendingList[0].id]);
        }

        function fmtTemp(v) {
            return (v === null || v === undefined) ? "--" : (Math.round(v) + "°C");
        }

        function fmtRemaining(dueTs) {
            var diff = Math.max(0, Math.round(dueTs - (Date.now() / 1000.0)));
            var h = Math.floor(diff / 3600);
            var m = Math.floor((diff % 3600) / 60);
            var s = diff % 60;
            if (h > 0) return h + "ч " + m + "м";
            if (m > 0) return m + "м " + s + "с";
            return s + "с";
        }

        Process {
            id: ctlProc
            running: false
            onExited: {
                root.ctlBusy = false;
                stateFile.reload();
                root.drainCtlQueue();
            }
        }

        Process {
            id: askProc
            running: false
            onExited: {
                root.aiBusy = false;
                stateFile.reload();
            }
        }

        FileView {
            id: stateFile
            path: "/run/saps/state.json"
            onLoaded: {
                try {
                    var d = JSON.parse(stateFile.text());
                    root.aiMode = d.ai_mode || "STATIC";
                    root.aiModelActive = d.ai_model_active || "gemini";
                    root.voiceName = d.voice || "fish";
                    if (d.volume_db !== undefined) root.volumeDb = d.volume_db;
                    root.localModel = d.local_model || "qwen3.5-4b";
                    root.muted = !!d.muted;
                    root.quietMode = !!d.quiet_mode;
                    if (d.auto_quiet_games !== undefined) root.autoQuietGames = !!d.auto_quiet_games;
                    if (d.auto_open_ui !== undefined) root.autoOpenUi = !!d.auto_open_ui;
                    root.effectiveQuiet = !!d.effective_quiet;
                    root.extraWhitelist = d.extra_whitelist || [];

                    root.vpnIface = d.vpn_iface || "amn0";
                    root.vpnUp = !!d.vpn_up;
                    root.netUp = !!d.net_up;
                    root.psiData = d.psi || { cpu: 0, memory: 0, io: 0 };
                    root.svcData = d.services || {};
                    root.failedUnits = d.failed_units || [];
                    if (d.telemetry) root.telemetry = d.telemetry;
                    root.btrfsList = d.btrfs || [];
                    root.eventList = (d.events || []).slice().reverse();
                    root.chatList = d.chat || [];
                    root.reminderList = d.reminders || [];
                    root.agyJobs = d.agy_jobs || [];
                    root.runningAgyJobs = root.agyJobs.filter(function(j) { return j.status === "running"; });
                    root.pendingList = d.pending_actions || [];
                    if (d.degradation) root.degradation = d.degradation;
                    if (d.smart_air) root.smartAir = d.smart_air;

                    var reqTs = Number(d.ui_open_request || 0);
                    if (root.lastUiOpenStamp < 0) {
                        root.lastUiOpenStamp = reqTs;
                    } else if (reqTs > root.lastUiOpenStamp) {
                        root.lastUiOpenStamp = reqTs;
                        if (root.autoOpenUi && !root.effectiveQuiet) {
                            root.panelOpen = true;
                        }
                    }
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
            implicitWidth: 500
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.namespace: "saps-sidebar"
            WlrLayershell.keyboardFocus: (root.pendingList.length > 0 && !aiInput.activeFocus && !remInput.activeFocus)
                ? WlrKeyboardFocus.Exclusive
                : WlrKeyboardFocus.OnDemand

            Rectangle {
                id: shell
                anchors.fill: parent
                color: root.cBgBar
                radius: 0
                focus: true

                Rectangle {
                    anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                    width: 2
                    color: root.pendingList.length > 0 ? root.cCritical : root.cAmber
                }

                Keys.onPressed: (event) => {
                    var typing = aiInput.activeFocus || remInput.activeFocus;
                    if (event.key === Qt.Key_Escape) {
                        if (typing) {
                            aiInput.focus = false;
                            remInput.focus = false;
                            shell.focus = true;
                        } else {
                            root.panelOpen = false;
                        }
                        event.accepted = true;
                    } else if ((event.modifiers & Qt.AltModifier) && event.key >= Qt.Key_1 && event.key <= Qt.Key_4) {
                        root.activeTab = event.key - Qt.Key_1;
                        event.accepted = true;
                    } else if (!typing && event.key === Qt.Key_Y && root.pendingList.length > 0) {
                        root.approveFirst();
                        event.accepted = true;
                    } else if (!typing && event.key === Qt.Key_N && root.pendingList.length > 0) {
                        root.denyFirst();
                        event.accepted = true;
                    }
                }

                ColumnLayout {
                    anchors.fill: parent
                    anchors.leftMargin: 2
                    spacing: 0

                    // ============================================================
                    // 1. ВЕРХНИЙ БАННЕР ТЕРМИНАЛА SAPS + БЫСТРЫЕ ПЕРЕКЛЮЧАТЕЛИ
                    // ============================================================
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 46
                        color: root.cBgWindow

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 12
                            anchors.rightMargin: 10
                            spacing: 6

                            Text {
                                text: "▣ SAPS"
                                color: root.cAmber
                                font.family: root.fMono
                                font.pixelSize: 16
                                font.bold: true
                                Layout.fillWidth: true
                            }

                            // Кнопка SND / MUTE
                            Rectangle {
                                implicitWidth: muteTxt.implicitWidth + 10; height: 22
                                color: root.muted ? root.cCritical : (muteMouse.containsMouse ? root.cAmber : root.cBgDesktop)
                                border.color: root.muted ? root.cCritical : root.cMuted
                                border.width: 1
                                Text {
                                    id: muteTxt
                                    anchors.centerIn: parent
                                    text: root.muted ? "MUTE" : "SND"
                                    color: root.muted ? root.cBgDesktop : (muteMouse.containsMouse ? root.cBgDesktop : root.cAmber)
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: muteMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runCtl(["mute", "toggle"])
                                }
                            }

                            // Кнопка DND / GAME
                            Rectangle {
                                id: dndBtn
                                property bool isDnd: root.quietMode || root.effectiveQuiet
                                implicitWidth: dndTxt.implicitWidth + 10; height: 22
                                color: dndBtn.isDnd ? root.cAmberBright : (dndMouse.containsMouse ? root.cAmber : root.cBgDesktop)
                                border.color: dndBtn.isDnd ? root.cAmberBright : root.cMuted
                                border.width: 1
                                Text {
                                    id: dndTxt
                                    anchors.centerIn: parent
                                    text: (!root.quietMode && root.telemetry.game_detected && root.autoQuietGames) ? "GAME" : "DND"
                                    color: dndBtn.isDnd ? root.cBgDesktop : (dndMouse.containsMouse ? root.cBgDesktop : root.cMuted)
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: dndMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runCtl(["quiet", "toggle"])
                                }
                            }

                            // Кнопка HUSH (прервать текущую речь)
                            Rectangle {
                                implicitWidth: hushTxt.implicitWidth + 10; height: 22
                                color: hushMouse.containsMouse ? root.cAmber : root.cBgDesktop
                                border.color: root.cMuted; border.width: 1
                                Text {
                                    id: hushTxt
                                    anchors.centerIn: parent
                                    text: "HUSH"
                                    color: hushMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: hushMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runCtl(["hush"])
                                }
                            }

                            // Индикатор фоновых задач Antigravity
                            Rectangle {
                                visible: root.runningAgyJobs.length > 0
                                implicitWidth: agyBadgeTxt.implicitWidth + 10
                                implicitHeight: 22
                                color: agyBadgeMouse.containsMouse ? root.cAmberBright : root.cBgWindowAlt
                                border.color: root.cAmberBright; border.width: 1
                                Text {
                                    id: agyBadgeTxt
                                    anchors.centerIn: parent
                                    text: "AGY:" + root.runningAgyJobs.length
                                    color: agyBadgeMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: agyBadgeMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.activeTab = 1
                                }
                            }

                            // Индикатор статуса
                            Rectangle {
                                implicitWidth: stBadge.implicitWidth + 10
                                implicitHeight: 22
                                color: root.pendingList.length > 0 ? root.cCritical : root.cBgDesktop
                                border.color: root.pendingList.length > 0 ? root.cCritical : root.cAmber
                                border.width: 1
                                Text {
                                    id: stBadge
                                    anchors.centerIn: parent
                                    text: root.pendingList.length > 0 ? ("ACT[" + root.pendingList.length + "]") : "NOMINAL"
                                    color: root.pendingList.length > 0 ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                            }

                            // Закрыть
                            Rectangle {
                                width: 28; height: 22
                                color: closeMouse.containsMouse ? root.cAmber : root.cBgDesktop
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: "×"
                                    color: closeMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono; font.pixelSize: 15; font.bold: true
                                }
                                MouseArea {
                                    id: closeMouse; anchors.fill: parent; hoverEnabled: true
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
                    // 2. ПОЛОСА ВКЛАДОК [1:OPS] [2:AI] [3:SYS] [4:TOOLS]
                    // ============================================================
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: 32
                        color: root.cBgDesktop

                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 10
                            anchors.rightMargin: 10
                            anchors.topMargin: 4
                            anchors.bottomMargin: 4
                            spacing: 6

                            Repeater {
                                model: ["1:OPS", "2:AI", "3:SYS", "4:TOOLS"]
                                Rectangle {
                                    property bool isCur: root.activeTab === index
                                    property bool hasBadge: (index === 0 && root.pendingList.length > 0) || (index === 2 && root.failedUnits.length > 0)
                                    Layout.fillWidth: true
                                    Layout.fillHeight: true
                                    color: isCur ? root.cAmber : (tabMouse.containsMouse ? root.cBgWindowAlt : root.cBgTerminal)
                                    border.color: hasBadge && !isCur ? root.cCritical : (isCur ? root.cAmber : root.cMuted)
                                    border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: modelData + (index === 3 && root.reminderList.length > 0 ? (" (" + root.reminderList.length + ")") : "")
                                        color: isCur ? root.cBgDesktop : (hasBadge ? root.cCritical : root.cAmber)
                                        font.family: root.fMono
                                        font.pixelSize: 12
                                        font.bold: isCur || hasBadge
                                    }
                                    MouseArea {
                                        id: tabMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: root.activeTab = index
                                    }
                                }
                            }
                        }

                        Rectangle {
                            anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                            height: 1
                            color: root.cMuted
                        }
                    }

                    // ============================================================
                    // ВКЛАДКА 0: OPS (ТЕЛЕМЕТРИЯ, БЫСТРЫЕ ДЕЙСТВИЯ, HITL, ЛЕНТА)
                    // ============================================================
                    ColumnLayout {
                        visible: root.activeTab === 0
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: 12
                        spacing: 10

                        // Сетка 2x2
                        GridLayout {
                            Layout.fillWidth: true
                            columns: 2
                            columnSpacing: 8
                            rowSpacing: 8

                            // Плитка 1: CPU / TEMP
                            Rectangle {
                                property bool hot: root.telemetry.cpu_c !== null && root.telemetry.cpu_c >= 85
                                Layout.fillWidth: true; implicitHeight: 54
                                color: root.cBgTerminal
                                border.color: hot ? root.cCritical : root.cMuted; border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent; anchors.margins: 8; spacing: 3
                                    Text { text: "CPU / TEMP"; color: root.cMuted; font.family: root.fMono; font.pixelSize: 11 }
                                    Text {
                                        text: Math.round(root.telemetry.cpu_pct || 0) + "%  " + root.fmtTemp(root.telemetry.cpu_c) + "  LA:" + (root.telemetry.load_1m || 0).toFixed(1)
                                        color: parent.parent.hot ? root.cCritical : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 13; font.bold: true
                                        elide: Text.ElideRight; Layout.fillWidth: true
                                    }
                                }
                            }

                            // Плитка 2: RAM / SWAP
                            Rectangle {
                                property bool high: (root.telemetry.ram_pct || 0) >= 88
                                Layout.fillWidth: true; implicitHeight: 54
                                color: root.cBgTerminal
                                border.color: high ? root.cCritical : root.cMuted; border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent; anchors.margins: 8; spacing: 3
                                    Text { text: "RAM / ZRAM"; color: root.cMuted; font.family: root.fMono; font.pixelSize: 11 }
                                    Text {
                                        text: (root.telemetry.ram_used_gb || 0).toFixed(1) + "/" + (root.telemetry.ram_total_gb || 0).toFixed(0) + "G (" + Math.round(root.telemetry.ram_pct || 0) + "%) Z:" + (root.telemetry.swap_used_gb || 0).toFixed(1) + "G"
                                        color: parent.parent.high ? root.cCritical : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 13; font.bold: true
                                        elide: Text.ElideRight; Layout.fillWidth: true
                                    }
                                }
                            }

                            // Плитка 3: UPLINK / TUNNEL
                            Rectangle {
                                Layout.fillWidth: true; implicitHeight: 54
                                color: root.cBgTerminal
                                border.color: (root.netUp && root.vpnUp) ? root.cMuted : root.cCritical; border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent; anchors.margins: 8; spacing: 3
                                    Text {
                                        text: "UPLINK // ↓" + Math.round(root.telemetry.rx_kbps || 0) + " ↑" + Math.round(root.telemetry.tx_kbps || 0) + " KB/s"
                                        color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                        elide: Text.ElideRight; Layout.fillWidth: true
                                    }
                                    Text {
                                        text: (root.netUp ? "■ NET OK" : "■ NET OFF") + "  " + root.vpnIface + ":" + (root.vpnUp ? "UP" : "DN")
                                        color: (root.netUp && root.vpnUp) ? root.cAmber : root.cCritical
                                        font.family: root.fMono; font.pixelSize: 13; font.bold: true
                                    }
                                }
                            }

                            // Плитка 4: AI & DAEMONS
                            Rectangle {
                                Layout.fillWidth: true; implicitHeight: 54
                                color: root.cBgTerminal
                                border.color: root.failedUnits.length > 0 ? root.cCritical : root.cMuted; border.width: 1
                                ColumnLayout {
                                    anchors.fill: parent; anchors.margins: 8; spacing: 4
                                    RowLayout {
                                        Layout.fillWidth: true
                                        Text {
                                            text: "AI:" + root.aiMode
                                            color: root.cAmber; font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                        }
                                        Item { Layout.fillWidth: true }
                                        Text {
                                            text: root.failedUnits.length > 0 ? ("FAIL:" + root.failedUnits.length) : "UNITS:OK"
                                            color: root.failedUnits.length > 0 ? root.cCritical : root.cMuted
                                            font.family: root.fMono; font.pixelSize: 11; font.bold: root.failedUnits.length > 0
                                        }
                                    }
                                    RowLayout {
                                        Layout.fillWidth: true; spacing: 4
                                        Repeater {
                                            model: ["EOOM", "BTRFS", "NM", "LLM"]
                                            Rectangle {
                                                property string st: root.svcData[modelData] || "off"
                                                Layout.fillWidth: true; height: 18
                                                color: st === "active" ? root.cBgWindowAlt : (st === "failed" ? root.cCritical : root.cBgDesktop)
                                                border.color: st === "active" ? root.cAmber : (st === "failed" ? root.cCritical : root.cMuted)
                                                border.width: 1
                                                Text {
                                                    anchors.centerIn: parent; text: modelData
                                                    color: st === "active" ? root.cAmber : (st === "failed" ? root.cBgDesktop : root.cMuted)
                                                    font.family: root.fMono; font.pixelSize: 10; font.bold: st === "active" || st === "failed"
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Быстрые операции
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 6
                            Rectangle {
                                Layout.fillWidth: true; height: 28
                                color: brMouse.containsMouse ? root.cAmber : root.cBgWindow
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: root.aiBusy ? "▸ ANALYZING..." : "▸ BRIEFING"
                                    color: brMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: brMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: {
                                        root.activeTab = 1;
                                        root.runAi(["brief"]);
                                    }
                                }
                            }
                            Rectangle {
                                Layout.fillWidth: true; height: 28
                                color: scMouse.containsMouse ? root.cAmber : root.cBgWindow
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "▸ SCAN BTRFS"
                                    color: scMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: scMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runCtl(["btdu"])
                                }
                            }
                            Rectangle {
                                width: 96; height: 28
                                color: taMouse.containsMouse ? root.cAmberBright : root.cBgWindowAlt
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "▸ TEST AI"
                                    color: taMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: taMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runAi(["test-ai"])
                                }
                            }
                        }

                        // Блок Human-in-the-Loop
                        Rectangle {
                            visible: root.pendingList.length > 0
                            Layout.fillWidth: true
                            implicitHeight: confirmCol.implicitHeight + 18
                            color: root.cBgTerminal
                            border.color: root.cCritical; border.width: 2

                            ColumnLayout {
                                id: confirmCol
                                anchors.fill: parent; anchors.margins: 9; spacing: 6

                                Text {
                                    text: "[!] CONFIRMATION REQUIRED (1/" + root.pendingList.length + ")"
                                    color: root.cCritical; font.family: root.fMono; font.pixelSize: 13; font.bold: true
                                }
                                Text {
                                    Layout.fillWidth: true; wrapMode: Text.WordWrap
                                    text: root.pendingList.length > 0 ? root.pendingList[0].title : ""
                                    color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 13; font.bold: true
                                }
                                Text {
                                    Layout.fillWidth: true; wrapMode: Text.WordWrap
                                    text: root.pendingList.length > 0 ? root.pendingList[0].diagnosis : ""
                                    color: root.cAmber; font.family: root.fMono; font.pixelSize: 12
                                }
                                Text {
                                    Layout.fillWidth: true; wrapMode: Text.WordWrap
                                    text: {
                                        if (root.pendingList.length === 0) return "";
                                        var p = root.pendingList[0];
                                        var priv = (p.kind === "run_command") ? ((p.run_as_user !== false) ? " [USER]" : " [ROOT]") : "";
                                        return "▸ " + p.label + priv;
                                    }
                                    color: root.cMuted; font.family: root.fMono; font.pixelSize: 12
                                }
                                RowLayout {
                                    Layout.fillWidth: true; spacing: 6
                                    Rectangle {
                                        Layout.fillWidth: true; height: 32
                                        color: yesMouse.containsMouse ? root.cAmberBright : root.cAmber
                                        Text {
                                            anchors.centerIn: parent; text: "[ Y / ВЫПОЛНИТЬ ]"
                                            color: root.cBgDesktop; font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                        }
                                        MouseArea {
                                            id: yesMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: root.approveFirst()
                                        }
                                    }
                                    Rectangle {
                                        Layout.fillWidth: true; height: 32
                                        color: noMouse.containsMouse ? root.cCritical : root.cBgWindow
                                        border.color: root.cCritical; border.width: 1
                                        Text {
                                            anchors.centerIn: parent; text: "[ N / ОТМЕНА ]"
                                            color: noMouse.containsMouse ? root.cBgDesktop : root.cCritical
                                            font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                        }
                                        MouseArea {
                                            id: noMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: root.denyFirst()
                                        }
                                    }
                                    Rectangle {
                                        visible: root.pendingList.length > 0 && root.pendingList[0].kind === "kill_pid"
                                        width: 54; height: 32
                                        color: wlActMouse.containsMouse ? root.cAmber : root.cBgDesktop
                                        border.color: root.cAmber; border.width: 1
                                        Text {
                                            anchors.centerIn: parent; text: "[WL]"
                                            color: wlActMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                            font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                        }
                                        MouseArea {
                                            id: wlActMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: root.whitelistFirst()
                                        }
                                    }
                                }
                            }
                        }

                        // Лента событий
                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                text: "── EVENT FEED ───────────────────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                width: 58; height: 20
                                color: clrMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                border.color: root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "CLEAR"
                                    color: clrMouse.containsMouse ? root.cBgDesktop : root.cMuted
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: clrMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runCtl(["clear"])
                                }
                            }
                        }

                        Rectangle {
                            Layout.fillWidth: true; Layout.fillHeight: true
                            color: root.cBgDesktop; border.color: root.cMuted; border.width: 1; clip: true

                            Text {
                                anchors.centerIn: parent
                                visible: root.eventList.length === 0
                                text: "NO ACTIVE EVENTS // SECTOR NOMINAL"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 12
                            }

                            ListView {
                                anchors.fill: parent; anchors.margins: 8; spacing: 8
                                model: root.eventList
                                delegate: Rectangle {
                                    width: ListView.view.width
                                    implicitHeight: evCol.implicitHeight + 14
                                    color: root.cBgTerminal; border.color: root.cBgWindowAlt; border.width: 1
                                    Rectangle {
                                        anchors { left: parent.left; top: parent.top; bottom: parent.bottom }
                                        width: 3
                                        color: (modelData.severity === "critical" || modelData.severity === "emergency") ? root.cCritical
                                             : (modelData.severity === "warning" ? root.cAmberBright : root.cAmber)
                                    }
                                    ColumnLayout {
                                        id: evCol
                                        anchors.fill: parent; anchors.leftMargin: 10; anchors.rightMargin: 8; anchors.topMargin: 7; anchors.bottomMargin: 7
                                        spacing: 3
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: modelData.title || ""
                                                color: (modelData.severity === "critical" || modelData.severity === "emergency") ? root.cCritical : root.cAmber
                                                font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                                elide: Text.ElideRight; Layout.fillWidth: true
                                            }
                                            Text {
                                                text: modelData.time_str || ""
                                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                            }
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.diagnosis || ""
                                            color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 12
                                            wrapMode: Text.WordWrap; lineHeight: 1.2
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ============================================================
                    // ВКЛАДКА 1: AI (ИНТЕРАКТИВНЫЙ ОПЕРАТОРСКИЙ АССИСТЕНТ)
                    // ============================================================
                    ColumnLayout {
                        visible: root.activeTab === 1
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: 12
                        spacing: 8

                        RowLayout {
                            Layout.fillWidth: true
                            Text {
                                text: "AI LINK: " + root.aiMode + " (" + root.aiModelActive + ")" + (root.aiBusy ? "  [BUSY...]" : "")
                                color: root.aiBusy ? root.cAmberBright : root.cAmber
                                font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                width: 52; height: 22
                                color: clrChatMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                border.color: root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "CLR"
                                    color: clrChatMouse.containsMouse ? root.cBgDesktop : root.cMuted
                                    font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: clrChatMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: root.runCtl(["clear-chat"])
                                }
                            }
                        }

                        // Лента диалога
                        Rectangle {
                            Layout.fillWidth: true; Layout.fillHeight: true
                            color: root.cBgDesktop; border.color: root.cMuted; border.width: 1; clip: true

                            Text {
                                anchors.centerIn: parent
                                visible: root.chatList.length === 0
                                text: "SAPS ASSISTANT READY // ASK A QUESTION OR RUN BRIEFING"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 12
                                wrapMode: Text.WordWrap
                                horizontalAlignment: Text.AlignHCenter
                                width: parent.width - 24
                            }

                            ListView {
                                id: chatView
                                anchors.fill: parent; anchors.margins: 8; spacing: 8
                                model: root.chatList
                                onCountChanged: positionViewAtEnd()

                                delegate: Rectangle {
                                    property bool isUser: modelData.role === "user"
                                    width: ListView.view.width
                                    implicitHeight: chatCol.implicitHeight + 14
                                    color: isUser ? root.cBgWindow : root.cBgTerminal
                                    border.color: isUser ? root.cMuted : root.cAmber
                                    border.width: 1

                                    ColumnLayout {
                                        id: chatCol
                                        anchors.fill: parent; anchors.margins: 8; spacing: 4
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: isUser ? "> OPERATOR" : ("▣ SAPS // " + (modelData.meta || ""))
                                                color: isUser ? root.cMuted : root.cAmber
                                                font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                                elide: Text.ElideRight; Layout.fillWidth: true
                                            }
                                            Text {
                                                text: modelData.time_str || ""
                                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 10
                                            }
                                            Rectangle {
                                                visible: !isUser
                                                width: 26; height: 18
                                                color: spkMsgMouse.containsMouse ? root.cAmber : root.cBgDesktop
                                                border.color: root.cMuted; border.width: 1
                                                Text {
                                                    anchors.centerIn: parent; text: "🔊"
                                                    color: spkMsgMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                                    font.family: root.fMono; font.pixelSize: 10
                                                }
                                                MouseArea {
                                                    id: spkMsgMouse; anchors.fill: parent; hoverEnabled: true
                                                    onClicked: root.runCtl(["say", modelData.text || ""])
                                                }
                                            }
                                        }
                                        Text {
                                            Layout.fillWidth: true
                                            text: modelData.text || ""
                                            color: isUser ? root.cAmber : root.cAmberBright
                                            font.family: root.fMono; font.pixelSize: 12
                                            wrapMode: Text.WordWrap; lineHeight: 1.25
                                        }
                                    }
                                }
                            }
                        }

                        // Встроенный блок подтверждения [Y/N] прямо во вкладке AI
                        Rectangle {
                            visible: root.pendingList.length > 0
                            Layout.fillWidth: true
                            implicitHeight: aiConfirmRow.implicitHeight + 10
                            color: root.cBgTerminal
                            border.color: root.cCritical; border.width: 1
                            RowLayout {
                                id: aiConfirmRow
                                anchors.fill: parent; anchors.margins: 6; spacing: 6
                                Text {
                                    Layout.fillWidth: true
                                    wrapMode: Text.WordWrap
                                    text: {
                                        if (root.pendingList.length === 0) return "";
                                        var p = root.pendingList[0];
                                        var priv = (p.kind === "run_command") ? ((p.run_as_user !== false) ? "[USER] " : "[ROOT] ") : "";
                                        return "[!] " + priv + p.label;
                                    }
                                    color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                Rectangle {
                                    width: 34; height: 24
                                    color: aiYesMouse.containsMouse ? root.cAmberBright : root.cAmber
                                    Text { anchors.centerIn: parent; text: "Y"; color: root.cBgDesktop; font.family: root.fMono; font.pixelSize: 11; font.bold: true }
                                    MouseArea { id: aiYesMouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.approveFirst() }
                                }
                                Rectangle {
                                    width: 34; height: 24
                                    color: aiNoMouse.containsMouse ? root.cCritical : root.cBgWindow
                                    border.color: root.cCritical; border.width: 1
                                    Text { anchors.centerIn: parent; text: "N"; color: aiNoMouse.containsMouse ? root.cBgDesktop : root.cCritical; font.family: root.fMono; font.pixelSize: 11; font.bold: true }
                                    MouseArea { id: aiNoMouse; anchors.fill: parent; hoverEnabled: true; onClicked: root.denyFirst() }
                                }
                            }
                        }

                        // Активные фоновые задачи Antigravity (Medium)
                        Repeater {
                            model: root.runningAgyJobs
                            Rectangle {
                                Layout.fillWidth: true; height: 26
                                color: root.cBgWindowAlt; border.color: root.cAmberBright; border.width: 1
                                RowLayout {
                                    anchors.fill: parent; anchors.margins: 5; spacing: 6
                                    Text {
                                        text: "● AGY:" + (modelData.tier || "").toUpperCase() + "-MED #" + modelData.id + ": " + (modelData.task || "")
                                        color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                        elide: Text.ElideRight; Layout.fillWidth: true
                                    }
                                    Rectangle {
                                        width: 22; height: 18
                                        color: agyCancelMouse.containsMouse ? root.cCritical : root.cBgDesktop
                                        border.color: root.cCritical; border.width: 1
                                        Text { anchors.centerIn: parent; text: "×"; color: agyCancelMouse.containsMouse ? root.cBgDesktop : root.cCritical; font.family: root.fMono; font.pixelSize: 11; font.bold: true }
                                        MouseArea {
                                            id: agyCancelMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: root.runCtl(["cancel-job", modelData.id])
                                        }
                                    }
                                }
                            }
                        }

                        // Быстрые вопросы
                        RowLayout {
                            Layout.fillWidth: true; spacing: 6
                            Repeater {
                                model: [
                                    { label: "Процессы?", q: "Проверь самые прожорливые процессы по CPU и RAM через inspect_process и скажи, есть ли что-то подозрительное." },
                                    { label: "Порты?",    q: "Проверь открытые слушающие порты через inspect_ports и поясни, какие процессы их держат." },
                                    { label: "Ошибки?",   q: "Проверь системный журнал ошибок (read_journal) и статус сбойных юнитов systemd." },
                                    { label: "Сводка",    q: "__BRIEF__" }
                                ]
                                Rectangle {
                                    Layout.fillWidth: true; height: 26
                                    color: chipMouse.containsMouse ? root.cAmber : root.cBgWindow
                                    border.color: root.cMuted; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: modelData.label
                                        color: chipMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                    MouseArea {
                                        id: chipMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: {
                                            if (modelData.q === "__BRIEF__") root.runAi(["brief"]);
                                            else root.sendAiPrompt(modelData.q);
                                        }
                                    }
                                }
                            }
                        }

                        // Строка ввода
                        RowLayout {
                            Layout.fillWidth: true; spacing: 5

                            Rectangle {
                                Layout.fillWidth: true; height: 34
                                color: root.cBgDesktop
                                border.color: aiInput.activeFocus ? root.cAmberBright : root.cAmber
                                border.width: 1

                                TextInput {
                                    id: aiInput
                                    anchors.fill: parent; anchors.margins: 8
                                    color: root.cAmberBright
                                    font.family: root.fMono; font.pixelSize: 13
                                    clip: true
                                    verticalAlignment: TextInput.AlignVCenter
                                    onAccepted: {
                                        var txt = aiInput.text;
                                        aiInput.text = "";
                                        root.sendAiPrompt(txt);
                                    }
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter; anchors.left: parent.left; anchors.leftMargin: 8
                                    visible: aiInput.text === "" && !aiInput.activeFocus
                                    text: "Запрос, /h или /n (Antigravity)..."
                                    color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    propagateComposedEvents: true
                                    onClicked: (mouse) => { aiInput.forceActiveFocus(); mouse.accepted = false; }
                                }
                            }

                            Rectangle {
                                width: 36; height: 34
                                color: root.aiIncludeCtx ? root.cBgWindowAlt : root.cBgDesktop
                                border.color: root.aiIncludeCtx ? root.cAmber : root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "CTX"
                                    color: root.aiIncludeCtx ? root.cAmberBright : root.cMuted
                                    font.family: root.fMono; font.pixelSize: 10; font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: root.aiIncludeCtx = !root.aiIncludeCtx
                                }
                            }

                            Rectangle {
                                width: 30; height: 34
                                color: root.aiSpeakReply ? root.cAmber : root.cBgDesktop
                                border.color: root.aiSpeakReply ? root.cAmber : root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "🔊"
                                    color: root.aiSpeakReply ? root.cBgDesktop : root.cMuted
                                    font.family: root.fMono; font.pixelSize: 12
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: root.aiSpeakReply = !root.aiSpeakReply
                                }
                            }

                            Rectangle {
                                width: 28; height: 34
                                color: hBtnMouse.containsMouse ? root.cAmberBright : root.cBgWindow
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "H"
                                    color: hBtnMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: hBtnMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: {
                                        var txt = aiInput.text.trim();
                                        if (!txt) return;
                                        aiInput.text = "";
                                        root.runCtl(["delegate", "--model", "hydrogen", txt]);
                                    }
                                }
                            }

                            Rectangle {
                                width: 28; height: 34
                                color: nBtnMouse.containsMouse ? root.cAmberBright : root.cBgWindow
                                border.color: root.cAmber; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "N"
                                    color: nBtnMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                    font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                }
                                MouseArea {
                                    id: nBtnMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: {
                                        var txt = aiInput.text.trim();
                                        if (!txt) return;
                                        aiInput.text = "";
                                        root.runCtl(["delegate", "--model", "neon", txt]);
                                    }
                                }
                            }

                            Rectangle {
                                width: 48; height: 34
                                color: sendMouse.containsMouse ? root.cAmberBright : root.cAmber
                                Text {
                                    anchors.centerIn: parent; text: "SEND"
                                    color: root.cBgDesktop; font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                }
                                MouseArea {
                                    id: sendMouse; anchors.fill: parent; hoverEnabled: true
                                    onClicked: {
                                        var txt = aiInput.text;
                                        aiInput.text = "";
                                        root.sendAiPrompt(txt);
                                    }
                                }
                            }
                        }
                    }

                    // ============================================================
                    // ВКЛАДКА 2: SYS (ДАТЧИКИ, BTRFS + BTDU, ЮНИТЫ, ПРОЦЕССЫ)
                    // ============================================================
                    Flickable {
                        visible: root.activeTab === 2
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: 12
                        contentWidth: width
                        contentHeight: sysCol.implicitHeight
                        clip: true

                        ColumnLayout {
                            id: sysCol
                            width: parent.width
                            spacing: 10

                            // Температуры и PSI
                            Text {
                                text: "── HARDWARE TELEMETRY & PSI ─────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                Layout.fillWidth: true; implicitHeight: hwCol.implicitHeight + 14
                                color: root.cBgTerminal; border.color: root.cMuted; border.width: 1
                                ColumnLayout {
                                    id: hwCol
                                    anchors.fill: parent; anchors.margins: 8; spacing: 4
                                    Text {
                                        text: "CPU: " + root.fmtTemp(root.telemetry.cpu_c) + "   NVMe MAX: " + root.fmtTemp(root.telemetry.nvme_max_c) + "   GPU: " + root.fmtTemp(root.telemetry.gpu_c)
                                        color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                        elide: Text.ElideRight; Layout.fillWidth: true
                                    }
                                    Text {
                                        visible: root.telemetry.gpu_vram_total_mb !== null && root.telemetry.gpu_vram_total_mb !== undefined
                                        text: "GPU UTIL: " + (root.telemetry.gpu_util || 0) + "%   VRAM: " + (root.telemetry.gpu_vram_used_mb || 0) + "/" + (root.telemetry.gpu_vram_total_mb || 0) + " MiB"
                                        color: root.cAmber; font.family: root.fMono; font.pixelSize: 11
                                    }
                                    Text {
                                        text: "PSI (10s): CPU " + (root.psiData.cpu || 0).toFixed(1) + "%  |  MEM " + (root.psiData.memory || 0).toFixed(1) + "%  |  I/O " + (root.psiData.io || 0).toFixed(1) + "%"
                                        color: root.cAmber; font.family: root.fMono; font.pixelSize: 11
                                    }
                                    Text {
                                        visible: (root.degradation.tier || 0) >= 1
                                        text: "SYSTEM DRIFT: TIER " + (root.degradation.tier || 0) + " (" + Math.round(root.degradation.score || 0) + "%)"
                                        color: (root.degradation.tier || 0) >= 2 ? root.cCritical : root.cAmberBright
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                }
                            }

                            // Btrfs + btdu top dirs
                            Text {
                                text: "── BTRFS VOLUMES & TOP STORAGE ──────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Repeater {
                                model: root.btrfsList
                                Rectangle {
                                    property int warnUnalloc: modelData.warn_unallocated_gb || 3
                                    property int warnFree: modelData.warn_free_gb || 15
                                    property bool isWarn: (modelData.unallocated_gb < warnUnalloc || modelData.free_gb < warnFree)
                                    property real usedRatio: modelData.size_gb > 0
                                        ? Math.max(0.02, Math.min(1.0, (modelData.size_gb - modelData.free_gb) / modelData.size_gb))
                                        : 0.0
                                    property var topDirs: modelData.top_dirs || []
                                    Layout.fillWidth: true
                                    implicitHeight: volCol.implicitHeight + 14
                                    color: root.cBgTerminal
                                    border.color: isWarn ? root.cCritical : root.cMuted; border.width: 1

                                    ColumnLayout {
                                        id: volCol
                                        anchors.fill: parent; anchors.margins: 8; spacing: 5
                                        RowLayout {
                                            Layout.fillWidth: true
                                            Text {
                                                text: (modelData.name || "VOL") + " (" + (modelData.size_gb || 0) + "G)"
                                                color: isWarn ? root.cCritical : root.cAmber
                                                font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                            }
                                            Item { Layout.fillWidth: true }
                                            Text {
                                                text: "FREE " + (modelData.free_gb || 0) + "G | UNALLOC " + (modelData.unallocated_gb || 0) + "G"
                                                color: isWarn ? root.cCritical : root.cAmberBright
                                                font.family: root.fMono; font.pixelSize: 11
                                            }
                                        }
                                        Rectangle {
                                            Layout.fillWidth: true; height: 6
                                            color: root.cBgDesktop; border.color: root.cMuted; border.width: 1
                                            Rectangle {
                                                anchors { left: parent.left; top: parent.top; bottom: parent.bottom; margins: 1 }
                                                width: Math.max(2, (parent.width - 2) * usedRatio)
                                                color: isWarn ? root.cCritical : root.cAmber
                                            }
                                        }
                                        Repeater {
                                            model: topDirs.slice(0, 4)
                                            Text {
                                                Layout.fillWidth: true
                                                text: "  ▸ " + modelData.name + "  —  " + modelData.gb + " GiB"
                                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                                elide: Text.ElideRight
                                            }
                                        }
                                    }
                                }
                            }

                            // Сбойные юниты systemd
                            Text {
                                text: "── SYSTEMD UNITS ────────────────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                visible: root.failedUnits.length === 0
                                Layout.fillWidth: true; implicitHeight: 28
                                color: root.cBgTerminal; border.color: root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "ALL SYSTEMD UNITS NOMINAL"
                                    color: root.cAmber; font.family: root.fMono; font.pixelSize: 11
                                }
                            }
                            Repeater {
                                model: root.failedUnits
                                Rectangle {
                                    Layout.fillWidth: true; height: 32
                                    color: root.cBgTerminal; border.color: root.cCritical; border.width: 1
                                    RowLayout {
                                        anchors.fill: parent; anchors.margins: 6; spacing: 6
                                        Text {
                                            text: "● " + modelData
                                            color: root.cCritical; font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                            elide: Text.ElideRight; Layout.fillWidth: true
                                        }
                                        Rectangle {
                                            width: 52; height: 20
                                            color: dgMouse.containsMouse ? root.cAmber : root.cBgWindow
                                            border.color: root.cAmber; border.width: 1
                                            Text {
                                                anchors.centerIn: parent; text: "DIAG"
                                                color: dgMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                                font.family: root.fMono; font.pixelSize: 10; font.bold: true
                                            }
                                            MouseArea {
                                                id: dgMouse; anchors.fill: parent; hoverEnabled: true
                                                onClicked: {
                                                    root.activeTab = 1;
                                                    root.runAi(["diagnose", modelData]);
                                                }
                                            }
                                        }
                                        Rectangle {
                                            width: 68; height: 20
                                            color: rsMouse.containsMouse ? root.cCritical : root.cBgDesktop
                                            border.color: root.cCritical; border.width: 1
                                            Text {
                                                anchors.centerIn: parent; text: "RESTART"
                                                color: rsMouse.containsMouse ? root.cBgDesktop : root.cCritical
                                                font.family: root.fMono; font.pixelSize: 10; font.bold: true
                                            }
                                            MouseArea {
                                                id: rsMouse; anchors.fill: parent; hoverEnabled: true
                                                onClicked: {
                                                    root.activeTab = 0;
                                                    root.runCtl(["request-restart", modelData]);
                                                }
                                            }
                                        }
                                    }
                                }
                            }

                            // Топ процессов
                            RowLayout {
                                Layout.fillWidth: true
                                Text {
                                    text: "── TOP PROCESSES ───────────────────────────"
                                    color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                    elide: Text.ElideRight; Layout.fillWidth: true
                                }
                                Rectangle {
                                    width: 64; height: 20
                                    color: root.procSortRam ? root.cBgWindow : root.cAmber
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent
                                        text: root.procSortRam ? "BY RAM" : "BY CPU"
                                        color: root.procSortRam ? root.cAmber : root.cBgDesktop
                                        font.family: root.fMono; font.pixelSize: 10; font.bold: true
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: root.procSortRam = !root.procSortRam
                                    }
                                }
                            }
                            Repeater {
                                model: root.procSortRam ? (root.telemetry.top_ram || []) : (root.telemetry.top_cpu || [])
                                Rectangle {
                                    Layout.fillWidth: true; height: 30
                                    color: root.cBgTerminal; border.color: root.cBgWindowAlt; border.width: 1
                                    RowLayout {
                                        anchors.fill: parent; anchors.margins: 6; spacing: 6
                                        Text {
                                            text: (modelData.name || "?") + " (" + modelData.pid + ")"
                                            color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                            elide: Text.ElideRight; Layout.fillWidth: true
                                        }
                                        Text {
                                            text: Math.round(modelData.cpu || 0) + "%  " + (modelData.rss_mb || 0) + "M"
                                            color: root.cAmber; font.family: root.fMono; font.pixelSize: 11
                                        }
                                        Rectangle {
                                            width: 42; height: 18
                                            color: kpMouse.containsMouse ? root.cCritical : root.cBgDesktop
                                            border.color: root.cCritical; border.width: 1
                                            Text {
                                                anchors.centerIn: parent; text: "KILL"
                                                color: kpMouse.containsMouse ? root.cBgDesktop : root.cCritical
                                                font.family: root.fMono; font.pixelSize: 10; font.bold: true
                                            }
                                            MouseArea {
                                                id: kpMouse; anchors.fill: parent; hoverEnabled: true
                                                onClicked: {
                                                    root.activeTab = 0;
                                                    root.runCtl(["request-kill", String(modelData.pid), modelData.name || "proc"]);
                                                }
                                            }
                                        }
                                        Rectangle {
                                            width: 30; height: 18
                                            color: wlPMouse.containsMouse ? root.cAmber : root.cBgDesktop
                                            border.color: root.cMuted; border.width: 1
                                            Text {
                                                anchors.centerIn: parent; text: "WL"
                                                color: wlPMouse.containsMouse ? root.cBgDesktop : root.cMuted
                                                font.family: root.fMono; font.pixelSize: 10; font.bold: true
                                            }
                                            MouseArea {
                                                id: wlPMouse; anchors.fill: parent; hoverEnabled: true
                                                onClicked: root.runCtl(["whitelist", "add", modelData.name || ""])
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // ============================================================
                    // ВКЛАДКА 3: TOOLS (НАПОМИНАНИЯ, ГОЛОС/ГРОМКОСТЬ, РЕЖИМЫ, ОБСЛУЖИВАНИЕ)
                    // ============================================================
                    Flickable {
                        visible: root.activeTab === 3
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        Layout.margins: 12
                        contentWidth: width
                        contentHeight: toolsCol.implicitHeight
                        clip: true

                        ColumnLayout {
                            id: toolsCol
                            width: parent.width
                            spacing: 10

                            // Напоминания / таймеры
                            Text {
                                text: "── REMINDERS & TIMERS ───────────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                Layout.fillWidth: true; height: 32
                                color: root.cBgDesktop
                                border.color: remInput.activeFocus ? root.cAmberBright : root.cAmber
                                border.width: 1
                                TextInput {
                                    id: remInput
                                    anchors.fill: parent; anchors.margins: 7
                                    color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 12
                                    clip: true; verticalAlignment: TextInput.AlignVCenter
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter; anchors.left: parent.left; anchors.leftMargin: 7
                                    visible: remInput.text === "" && !remInput.activeFocus
                                    text: "Текст напоминания (по умолч. Проверка)..."
                                    color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                }
                                MouseArea {
                                    anchors.fill: parent; propagateComposedEvents: true
                                    onClicked: (mouse) => { remInput.forceActiveFocus(); mouse.accepted = false; }
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true; spacing: 6
                                Repeater {
                                    model: ["5m", "15m", "25m", "1h"]
                                    Rectangle {
                                        Layout.fillWidth: true; height: 26
                                        color: rBtnMouse.containsMouse ? root.cAmber : root.cBgWindow
                                        border.color: root.cAmber; border.width: 1
                                        Text {
                                            anchors.centerIn: parent; text: "+" + modelData
                                            color: rBtnMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                            font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                        }
                                        MouseArea {
                                            id: rBtnMouse; anchors.fill: parent; hoverEnabled: true
                                            onClicked: {
                                                var txt = remInput.text.trim() || "Плановая проверка";
                                                remInput.text = "";
                                                root.runCtl(["remind", modelData, txt]);
                                            }
                                        }
                                    }
                                }
                            }
                            Repeater {
                                model: root.reminderList
                                Rectangle {
                                    Layout.fillWidth: true; height: 28
                                    color: root.cBgTerminal; border.color: root.cMuted; border.width: 1
                                    RowLayout {
                                        anchors.fill: parent; anchors.margins: 6; spacing: 6
                                        Text {
                                            text: "[" + (modelData.due_str || "") + "] " + (modelData.text || "")
                                            color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 11
                                            elide: Text.ElideRight; Layout.fillWidth: true
                                        }
                                        Text {
                                            text: root.fmtRemaining(modelData.due_ts || 0)
                                            color: root.cAmber; font.family: root.fMono; font.pixelSize: 11
                                        }
                                        Rectangle {
                                            width: 22; height: 18
                                            color: rDelMouse.containsMouse ? root.cCritical : root.cBgDesktop
                                            border.color: root.cCritical; border.width: 1
                                            Text {
                                                anchors.centerIn: parent; text: "×"
                                                color: rDelMouse.containsMouse ? root.cBgDesktop : root.cCritical
                                                font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                            }
                                            MouseArea {
                                                id: rDelMouse; anchors.fill: parent; hoverEnabled: true
                                                onClicked: root.runCtl(["cancel-reminder", modelData.id])
                                            }
                                        }
                                    }
                                }
                            }

                            // Голос, модель и громкость
                            Text {
                                text: "── PA AUDIO & LOCAL LLM ─────────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            RowLayout {
                                Layout.fillWidth: true; spacing: 6
                                Rectangle {
                                    Layout.fillWidth: true; height: 30
                                    color: voiceMouse.containsMouse ? root.cAmber : root.cBgWindow
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "VOICE: " + root.voiceName.toUpperCase()
                                        color: voiceMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                    }
                                    MouseArea {
                                        id: voiceMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: root.runCtl([
                                            "set-voice",
                                            root.voiceName === "fish" ? "saps-en" : "fish"
                                        ])
                                    }
                                }
                                Rectangle {
                                    Layout.fillWidth: true; height: 30
                                    color: llmMouse.containsMouse ? root.cAmber : root.cBgWindow
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "LLM: " + (root.localModel === "qwen3.5-4b" ? "QWEN3.5" : "GEMMA4")
                                        color: llmMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 12; font.bold: true
                                    }
                                    MouseArea {
                                        id: llmMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: root.runCtl(["set-model", root.localModel === "qwen3.5-4b" ? "gemma4-e4b" : "qwen3.5-4b"])
                                    }
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true; spacing: 6
                                Rectangle {
                                    width: 52; height: 28
                                    color: volMinusMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "VOL -"
                                        color: volMinusMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                    MouseArea {
                                        id: volMinusMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: root.runCtl(["set-volume", String(Math.max(-30, root.volumeDb - 2))])
                                    }
                                }
                                Rectangle {
                                    Layout.fillWidth: true; height: 28
                                    color: root.cBgDesktop; border.color: root.cMuted; border.width: 1
                                    Rectangle {
                                        anchors { left: parent.left; top: parent.top; bottom: parent.bottom; margins: 2 }
                                        width: Math.max(4, (parent.width - 4) * ((root.volumeDb + 30) / 28.0))
                                        color: root.cBgWindowAlt; border.color: root.cAmber; border.width: 1
                                    }
                                    Text {
                                        anchors.centerIn: parent
                                        text: "SAPS GAIN: " + root.volumeDb + " dB (" + Math.round(((root.volumeDb + 30) / 28.0) * 100) + "%)"
                                        color: root.cAmberBright; font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                }
                                Rectangle {
                                    width: 52; height: 28
                                    color: volPlusMouse.containsMouse ? root.cAmber : root.cBgTerminal
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "VOL +"
                                        color: volPlusMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                    MouseArea {
                                        id: volPlusMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: root.runCtl(["set-volume", String(Math.min(-2, root.volumeDb + 2))])
                                    }
                                }
                            }

                            // Переключатели поведения
                            Text {
                                text: "── BEHAVIOR & AUTOMATION ────────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            GridLayout {
                                Layout.fillWidth: true; columns: 2; columnSpacing: 6; rowSpacing: 6
                                Repeater {
                                    model: [
                                        { label: "VOICE MUTE",       cmd: "mute",       on: root.muted },
                                        { label: "QUIET / DND",      cmd: "quiet",      on: root.quietMode },
                                        { label: "AUTO-QUIET GAMES", cmd: "auto-quiet", on: root.autoQuietGames },
                                        { label: "AUTO-OPEN ALERTS", cmd: "auto-open",  on: root.autoOpenUi }
                                    ]
                                    Rectangle {
                                        Layout.fillWidth: true; height: 28
                                        color: modelData.on ? root.cBgWindowAlt : root.cBgTerminal
                                        border.color: modelData.on ? root.cAmber : root.cMuted; border.width: 1
                                        Text {
                                            anchors.centerIn: parent
                                            text: (modelData.on ? "[■] " : "[ ] ") + modelData.label
                                            color: modelData.on ? root.cAmberBright : root.cMuted
                                            font.family: root.fMono; font.pixelSize: 11; font.bold: modelData.on
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: root.runCtl([modelData.cmd, "toggle"])
                                        }
                                    }
                                }
                            }

                            // Обслуживание (через Human-in-the-Loop) + Умный эфир + Брифинг
                            Text {
                                text: "── MAINTENANCE & SURFACE BRIEFING ───────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                Layout.fillWidth: true; height: 24
                                color: root.cBgTerminal; border.color: root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent
                                    text: root.smartAir.busy
                                        ? ("SMART AIR: WAITING (" + (root.smartAir.busy_reason || "busy") + ") [Q:" + (root.smartAir.queued || 0) + "]")
                                        : ("SMART AIR: CLEAR [Q:" + (root.smartAir.queued || 0) + "]")
                                    color: root.smartAir.busy ? root.cAmberBright : root.cMuted
                                    font.family: root.fMono; font.pixelSize: 10; font.bold: !!root.smartAir.busy
                                }
                            }
                            RowLayout {
                                Layout.fillWidth: true; spacing: 6
                                Rectangle {
                                    Layout.fillWidth: true; height: 28
                                    color: btduBtnMouse.containsMouse ? root.cAmber : root.cBgWindow
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "▸ BTDU AUDIT"
                                        color: btduBtnMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                    MouseArea {
                                        id: btduBtnMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: { root.activeTab = 0; root.runCtl(["btdu"]); }
                                    }
                                }
                                Rectangle {
                                    Layout.fillWidth: true; height: 28
                                    color: gcBtnMouse.containsMouse ? root.cAmber : root.cBgWindow
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "▸ NIX GC (>14D)"
                                        color: gcBtnMouse.containsMouse ? root.cBgDesktop : root.cAmber
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                    MouseArea {
                                        id: gcBtnMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: { root.activeTab = 0; root.runCtl(["nix-gc"]); }
                                    }
                                }
                                Rectangle {
                                    Layout.fillWidth: true; height: 28
                                    color: sbBtnMouse.containsMouse ? root.cAmberBright : root.cBgWindowAlt
                                    border.color: root.cAmber; border.width: 1
                                    Text {
                                        anchors.centerIn: parent; text: "▸ SURFACE BRIEF"
                                        color: sbBtnMouse.containsMouse ? root.cBgDesktop : root.cAmberBright
                                        font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                    }
                                    MouseArea {
                                        id: sbBtnMouse; anchors.fill: parent; hoverEnabled: true
                                        onClicked: { root.activeTab = 1; root.runAi(["morning-briefing", "--force"]); }
                                    }
                                }
                            }

                            // Пользовательский белый список
                            Text {
                                text: "── CUSTOM PROCESS WHITELIST ─────────────────────"
                                color: root.cMuted; font.family: root.fMono; font.pixelSize: 11
                                elide: Text.ElideRight; Layout.fillWidth: true
                            }
                            Rectangle {
                                visible: root.extraWhitelist.length === 0
                                Layout.fillWidth: true; height: 26
                                color: root.cBgTerminal; border.color: root.cMuted; border.width: 1
                                Text {
                                    anchors.centerIn: parent; text: "EMPTY (USE [WL] ON PROCESSES OR ALERTS)"
                                    color: root.cMuted; font.family: root.fMono; font.pixelSize: 10
                                }
                            }
                            Repeater {
                                model: root.extraWhitelist
                                Rectangle {
                                    Layout.fillWidth: true; height: 26
                                    color: root.cBgTerminal; border.color: root.cMuted; border.width: 1
                                    RowLayout {
                                        anchors.fill: parent; anchors.margins: 5; spacing: 6
                                        Text {
                                            text: modelData
                                            color: root.cAmber; font.family: root.fMono; font.pixelSize: 11
                                            elide: Text.ElideRight; Layout.fillWidth: true
                                        }
                                        Rectangle {
                                            width: 22; height: 16
                                            color: wlRmMouse.containsMouse ? root.cCritical : root.cBgDesktop
                                            border.color: root.cCritical; border.width: 1
                                            Text {
                                                anchors.centerIn: parent; text: "×"
                                                color: wlRmMouse.containsMouse ? root.cBgDesktop : root.cCritical
                                                font.family: root.fMono; font.pixelSize: 11; font.bold: true
                                            }
                                            MouseArea {
                                                id: wlRmMouse; anchors.fill: parent; hoverEnabled: true
                                                onClicked: root.runCtl(["whitelist", "rm", modelData])
                                            }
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
                            anchors.leftMargin: 12
                            anchors.rightMargin: 12
                            Text {
                                text: "QUIETOS // SUBSTRUCTURE 17"
                                color: root.cMuted
                                font.family: root.fMono
                                font.pixelSize: 11
                                Layout.fillWidth: true
                            }
                            Text {
                                text: "[SUPER+B] PANEL  [ALT+1-4] TABS  [ESC] CLOSE"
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
