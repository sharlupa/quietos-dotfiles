# SAPS Этап 4: Легкий демон-оркестратор (мониторинг /proc, PSI, красные флаги, Human-in-the-Loop, Unix-сокет)
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.orchestrator;
  pyEnv = pkgs.python3.withPackages (ps: [ ps.psutil ]);

  orchestratorPy = pkgs.writeScript "saps-orchestrator.py" ''
    #!${pyEnv}/bin/python3
    import collections
    import json
    import os
    import signal
    import socket
    import subprocess
    import threading
    import time
    import urllib.error
    import urllib.request
    import uuid
    import psutil

    SOCK_PATH = "${config.saps.socketPath}"
    STATE_FILE = "/run/saps/state.json"
    BTRFS_FILE = "/var/lib/saps/btrfs-status.json"
    GEMINI_KEY_FILE = "${config.saps.ai.geminiKeyFile}"
    GEMINI_MODEL = "${config.saps.ai.geminiModel}"
    LLAMA_SWAP_URL = "http://127.0.0.1:${toString config.saps.ai.llamaSwapPort}/v1/chat/completions"
    VPN_IFACE = "${config.saps.vpn.interface}"
    TARGET_USER = "${config.saps.user}"
    MIN_FREE_VRAM_MIB = ${toString config.saps.ai.minFreeVramMib}
    COOLDOWN_SEC = ${toString cfg.cooldownSec}
    D_STATE_SEC = ${toString cfg.dStateThresholdSec}
    SPIN_SEC = ${toString cfg.cpuSpinThresholdSec}
    RSS_LEAK_MB = ${toString cfg.rssLeakDeltaMb}
    WHITELIST = set(${builtins.toJSON cfg.cpuSpinWhitelist})

    SYSTEM_PROMPT_RU = (
        "Ты SAPS — бортовая промышленная система мониторинга QuietOS. "
        "Отвечай строго на русском языке, предельно лаконично (1-2 коротких предложения), "
        "без приветствий, извинений и воды. Формулируй суть сбоя и предлагаемое действие."
    )

    SYSTEM_PROMPT_BILINGUAL = (
        "You are SAPS (Substructure Automated Processing System) for QuietOS. "
        "Respond strictly in TWO lines only, with no markdown or extra text:\n"
        "EN: <cold, terse clinical English PA announcement, 1-2 short sentences, like late-80s industrial facility AI>\n"
        "RU: <точный, предельно лаконичный перевод этой же фразы на русский язык>"
    )

    STATIC_TEMPLATES_EN = {
        "service_failure": "System service {source} has failed. Operator confirmation required for restart.",
        "network_change": "Network telemetry change detected on {source}. Check uplink status.",
        "btrfs_warning": "Storage volume {source} warning. Space audit recommended.",
        "d_state_hang": "Process {source} is blocked in uninterruptible sleep. Awaiting operator directive.",
        "cpu_spin": "Processor spin loop detected in {source}. Confirmation required to terminate.",
        "memory_leak": "Rapid memory growth detected in {source}. Awaiting operator confirmation.",
        "zombie_spike": "Zombie process accumulation detected. Inspect parent process.",
        "psi_pressure": "Resource starvation detected in subsystem {source}.",
        "suspicious_proc": "Anomalous process activity detected in {source}. Confirmation required.",
    }

    def is_en_voice():
        with state_lock:
            return runtime["voice"] in ("fish", "saps-en")

    def current_system_prompt():
        return SYSTEM_PROMPT_BILINGUAL if is_en_voice() else SYSTEM_PROMPT_RU

    def parse_bilingual(raw_text):
        en_line, ru_line = None, None
        for line in (raw_text or "").splitlines():
            s = line.strip()
            if s.upper().startswith("EN:"):
                en_line = s[3:].strip()
            elif s.upper().startswith("RU:"):
                ru_line = s[3:].strip()
        if en_line and ru_line:
            return en_line, ru_line
        return raw_text, raw_text

    STATIC_TEMPLATES = {
        "service_failure": "Зафиксирован отказ системного сервиса {source}. Требуется подтверждение перезапуска.",
        "network_change": "{title}. Проверьте состояние сетевого канала.",
        "btrfs_warning": "Предупреждение хранилища Btrfs: {title}. Рекомендуется аудит занятого пространства.",
        "d_state_hang": "Процесс {source} заблокирован в состоянии ввода-вывода D. Ожидаю подтверждение вмешательства.",
        "cpu_spin": "Обнаружено зацикливание процессора в процессе {source}. Требуется подтверждение завершения.",
        "memory_leak": "Зафиксирован резкий рост памяти в процессе {source}. Требуется подтверждение оператора.",
        "zombie_spike": "Накопление зомби-процессов в системе. Проверьте родительский процесс.",
        "psi_pressure": "Зафиксировано ресурсное голодание подсистемы {source}.",
        "suspicious_proc": "Обнаружена подозрительная активность процесса {source}. Ожидаю подтверждение блокировки.",
    }

    state_lock = threading.Lock()
    tts_lock = threading.Lock()
    runtime = {
        "ai_mode": "CLOUD",
        "voice": "${config.saps.ai.voice}",
        "volume_db": ${toString config.saps.ai.volumeDb},
        "local_model": "${config.saps.ai.localModel}",
        "vpn_iface": VPN_IFACE,
        "vpn_up": False,
        "net_up": False,
        "events": [],
        "pending_actions": {},
        "btrfs": [],
        "psi": {"cpu": 0.0, "memory": 0.0, "io": 0.0},
        "services": {},
        "ui_open_request": 0.0,
    }

    cooldowns = {}
    d_state_since = {}
    spin_tracker = {}
    rss_history = {}
    known_listen_ports = set()
    running = True

    def write_state():
        with state_lock:
            snap = {
                "timestamp": time.time(),
                "ai_mode": runtime["ai_mode"],
                "voice": runtime["voice"],
                "volume_db": runtime["volume_db"],
                "local_model": runtime["local_model"],
                "vpn_iface": runtime["vpn_iface"],
                "vpn_up": runtime["vpn_up"],
                "net_up": runtime["net_up"],
                "psi": runtime["psi"],
                "btrfs": runtime["btrfs"],
                "services": runtime["services"],
                "events": runtime["events"][-20:],
                "pending_actions": list(runtime["pending_actions"].values()),
                "ui_open_request": runtime["ui_open_request"],
            }
        tmp = STATE_FILE + ".tmp"
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(snap, f, ensure_ascii=False)
            os.replace(tmp, STATE_FILE)
            os.chmod(STATE_FILE, 0o644)
        except Exception:
            pass

    def check_free_vram_mib():
        try:
            out = subprocess.check_output(
                ["nvidia-smi", "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=2.0,
            ).strip()
            return int(out.splitlines()[0].strip())
        except Exception:
            return None

    def query_gemini(prompt, return_error=False):
        if not os.path.isfile(GEMINI_KEY_FILE):
            err = f"key file not found: {GEMINI_KEY_FILE}"
            print(f"[SAPS Gemini] {err}", flush=True)
            return (None, err) if return_error else None
        try:
            with open(GEMINI_KEY_FILE, "r", encoding="utf-8") as f:
                api_key = f.read().strip()
            if not api_key:
                err = f"key file is empty: {GEMINI_KEY_FILE}"
                print(f"[SAPS Gemini] {err}", flush=True)
                return (None, err) if return_error else None
            url = (
                f"https://generativelanguage.googleapis.com/v1beta/models/"
                f"{GEMINI_MODEL}:generateContent?key={api_key}"
            )
            body = {
                "system_instruction": {"parts": [{"text": current_system_prompt()}]},
                "contents": [{"parts": [{"text": prompt}]}],
                "generationConfig": {"maxOutputTokens": 120, "temperature": 0.2},
            }
            req = urllib.request.Request(
                url,
                data=json.dumps(body).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=12.0) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            text = data["candidates"][0]["content"]["parts"][0]["text"].strip()
            return (text, None) if return_error else text
        except urllib.error.HTTPError as e:
            err_body = ""
            try:
                err_body = e.read().decode("utf-8", errors="ignore")[:300]
            except Exception:
                pass
            err = f"HTTP {e.code}: {err_body}"
            print(f"[SAPS Gemini] {err}", flush=True)
            return (None, err) if return_error else None
        except Exception as e:
            err = str(e)
            print(f"[SAPS Gemini] {err}", flush=True)
            return (None, err) if return_error else None

    def query_local_llm(prompt):
        free_vram = check_free_vram_mib()
        if free_vram is None or free_vram < MIN_FREE_VRAM_MIB:
            return None
        try:
            with state_lock:
                model_id = runtime["local_model"]
            body = {
                "model": model_id,
                "messages": [
                    {"role": "system", "content": current_system_prompt()},
                    {"role": "user", "content": prompt},
                ],
                "max_tokens": 90,
                "temperature": 0.2,
            }
            req = urllib.request.Request(
                LLAMA_SWAP_URL,
                data=json.dumps(body).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=15.0) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            return data["choices"][0]["message"]["content"].strip()
        except Exception:
            return None

    def analyze_event(ev):
        details_str = str(ev.get("details") or "")[:600]
        prompt = (
            f"Событие: {ev.get('kind')}\n"
            f"Уровень: {ev.get('severity')}\n"
            f"Источник: {ev.get('source')}\n"
            f"Заголовок: {ev.get('title')}\n"
            f"Детали: {details_str}"
        )
        # 1. Облачный Gemini (при наличии сети и ключа)
        if runtime["net_up"]:
            ans = query_gemini(prompt)
            if ans:
                with state_lock:
                    runtime["ai_mode"] = "CLOUD"
                return parse_bilingual(ans) if is_en_voice() else (ans, ans)

        # 2. Локальный llama-swap (только если VRAM свободна >= MIN_FREE_VRAM_MIB)
        ans = query_local_llm(prompt)
        if ans:
            with state_lock:
                runtime["ai_mode"] = "LOCAL"
            return parse_bilingual(ans) if is_en_voice() else (ans, ans)

        # 3. Статические шаблоны (Zero VRAM / игра запущена / нет сети и GPU)
        with state_lock:
            runtime["ai_mode"] = "STATIC"
        tpl_ru = STATIC_TEMPLATES.get(ev.get("kind"), "{title}.")
        ru_text = tpl_ru.format(
            source=ev.get("source", "система"),
            title=ev.get("title", "системное событие"),
        )
        if is_en_voice():
            tpl_en = STATIC_TEMPLATES_EN.get(ev.get("kind"), "System alert detected.")
            en_text = tpl_en.format(
                source=ev.get("source", "system"),
                title=ev.get("title", "system event"),
            )
            return en_text, ru_text
        return ru_text, ru_text

    def notify_user(title, body, severity="normal", sticky=False):
        urgency = "critical" if (severity == "critical" or sticky) else "normal"
        uid = "${toString config.saps.vpn.userUid}"
        def _run():
            try:
                cmd = [
                    "${pkgs.util-linux}/bin/runuser", "-u", TARGET_USER, "--",
                    "env",
                    f"XDG_RUNTIME_DIR=/run/user/{uid}",
                    f"DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/{uid}/bus",
                    "${pkgs.libnotify}/bin/notify-send",
                    "-u", urgency,
                    "-a", "SAPS",
                    title,
                    body,
                ]
                subprocess.run(cmd, timeout=5, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            except Exception:
                pass
        threading.Thread(target=_run, daemon=True).start()

    def speak_async(text, severity):
        with state_lock:
            voice = runtime["voice"]
            vol_db = str(runtime["volume_db"])
        def _run():
            with tts_lock:
                try:
                    subprocess.run(
                        ["/run/current-system/sw/bin/saps-speak", "--voice", voice, "--severity", severity, "--volume", vol_db, text],
                        timeout=25,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                    )
                except Exception:
                    pass
        threading.Thread(target=_run, daemon=True).start()

    def handle_event(ev):
        kind = ev.get("kind", "generic")
        source = ev.get("source", "system")
        severity = ev.get("severity", "info")
        now = time.time()

        # Дедупликация (cooldown): для btrfs_warning 6 часов, для остальных COOLDOWN_SEC
        key = (kind, source)
        eff_cooldown = 21600 if kind == "btrfs_warning" else COOLDOWN_SEC
        if not ev.get("force") and (now - cooldowns.get(key, 0.0) < eff_cooldown):
            return
        cooldowns[key] = now

        speech_text, display_text = analyze_event(ev)
        entry = {
            "id": uuid.uuid4().hex[:8],
            "timestamp": now,
            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
            "kind": kind,
            "severity": severity,
            "source": source,
            "title": ev.get("title", kind),
            "diagnosis": display_text,
        }

        action = ev.get("proposed_action")
        with state_lock:
            runtime["events"].append(entry)
            runtime["events"] = runtime["events"][-40:]
            if action:
                # Не дублируем одинаковые pending-карточки по (kind, target)
                already = any(
                    a.get("kind") == action.get("kind") and a.get("target") == action.get("target")
                    for a in runtime["pending_actions"].values()
                )
                if not already:
                    act_id = uuid.uuid4().hex[:8]
                    runtime["pending_actions"][act_id] = {
                        "id": act_id,
                        "timestamp": now,
                        "severity": severity,
                        "title": entry["title"],
                        "diagnosis": display_text,
                        "label": action.get("label", "Выполнить действие"),
                        "kind": action.get("kind"),
                        "target": action.get("target"),
                    }
            if severity == "critical" or action:
                runtime["ui_open_request"] = now

        write_state()
        notif_body = display_text
        if action:
            notif_body += f"\n[Super+B → {action.get('label', 'подтвердить')}]"
        notify_user(f"SAPS // {entry['title']}", notif_body, severity=severity, sticky=bool(action))
        speak_async(speech_text, severity)

    def execute_approved_action(act):
        kind = act.get("kind")
        target = act.get("target")
        result = "выполнено"
        try:
            if kind == "kill_pid" and target is not None:
                os.kill(int(target), signal.SIGTERM)
                result = f"отправлен SIGTERM процессу PID {target}"
            elif kind == "restart_service" and target:
                subprocess.run(["${pkgs.systemd}/bin/systemctl", "restart", str(target)], check=False, timeout=15)
                result = f"сервис {target} перезапущен"
            elif kind == "run_btdu":
                subprocess.Popen(["${pkgs.systemd}/bin/systemctl", "start", "saps-btdu-scan.service"])
                result = "запущен аудит btdu"
        except Exception as exc:
            result = f"ошибка выполнения: {exc}"

        now = time.time()
        with state_lock:
            runtime["events"].append({
                "id": uuid.uuid4().hex[:8],
                "timestamp": now,
                "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
                "kind": "action_result",
                "severity": "info",
                "source": "operator",
                "title": f"ПОДТВЕРЖДЕНО: {act.get('label')}",
                "diagnosis": f"Команда оператора: {result}.",
            })
        write_state()

    def handle_client(conn):
        try:
            data = b""
            while b"\n" not in data and len(data) < 65536:
                chunk = conn.recv(4096)
                if not chunk:
                    break
                data += chunk
            if not data:
                return
            msg = json.loads(data.decode("utf-8").strip())
            mtype = msg.get("type")

            if mtype == "event":
                threading.Thread(target=handle_event, args=(msg,), daemon=True).start()
                conn.sendall(b'{"ok":true}\n')
            elif mtype == "status":
                with state_lock:
                    resp = dict(runtime)
                    resp["pending_actions"] = list(runtime["pending_actions"].values())
                conn.sendall((json.dumps(resp, ensure_ascii=False) + "\n").encode("utf-8"))
            elif mtype == "confirm":
                act_id = msg.get("id")
                decision = msg.get("decision")
                with state_lock:
                    act = runtime["pending_actions"].pop(act_id, None)
                write_state()
                if act and decision == "APPROVE":
                    threading.Thread(target=execute_approved_action, args=(act,), daemon=True).start()
                conn.sendall(b'{"ok":true}\n')
            elif mtype == "test_ai":
                prompt = msg.get("prompt") or (
                    "Диагностический тест канала связи SAPS. Кратко доложи о готовности бортовой системы QuietOS."
                )
                text, err = query_gemini(prompt, return_error=True)
                if text:
                    speech_text, display_text = parse_bilingual(text) if is_en_voice() else (text, text)
                    now = time.time()
                    with state_lock:
                        runtime["ai_mode"] = "CLOUD"
                        runtime["events"].append({
                            "id": uuid.uuid4().hex[:8],
                            "timestamp": now,
                            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
                            "kind": "ai_test",
                            "severity": "info",
                            "source": f"gemini:{GEMINI_MODEL}",
                            "title": f"GEMINI API OK ({GEMINI_MODEL})",
                            "diagnosis": display_text,
                        })
                        runtime["events"] = runtime["events"][-40:]
                        runtime["ui_open_request"] = now
                    write_state()
                    notify_user("SAPS // QUIETOS", display_text, severity="normal", sticky=False)
                    speak_async(speech_text, "info")
                    conn.sendall((json.dumps({"ok": True, "ai_mode": "CLOUD", "model": GEMINI_MODEL, "speech": speech_text, "display_ru": display_text}, ensure_ascii=False) + "\n").encode("utf-8"))
                else:
                    conn.sendall((json.dumps({"ok": False, "ai_mode": runtime["ai_mode"], "model": GEMINI_MODEL, "error": err}, ensure_ascii=False) + "\n").encode("utf-8"))
            elif mtype == "clear":
                with state_lock:
                    runtime["events"] = []
                    runtime["pending_actions"] = {}
                write_state()
                conn.sendall(b'{"ok":true}\n')
            elif mtype == "config":
                with state_lock:
                    if msg.get("voice") in ("fish", "irina", "dmitri", "saps-en"):
                        runtime["voice"] = msg["voice"]
                    if msg.get("local_model") in ("qwen3.5-4b", "gemma4-e4b"):
                        runtime["local_model"] = msg["local_model"]
                    if "volume_db" in msg:
                        try:
                            v = int(msg["volume_db"])
                            runtime["volume_db"] = max(-30, min(-2, v))
                        except Exception:
                            pass
                write_state()
                conn.sendall(b'{"ok":true}\n')
        except Exception:
            pass
        finally:
            conn.close()

    def socket_server():
        os.makedirs(os.path.dirname(SOCK_PATH), exist_ok=True)
        if os.path.exists(SOCK_PATH):
            os.unlink(SOCK_PATH)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(SOCK_PATH)
        os.chmod(SOCK_PATH, 0o666)
        srv.listen(16)
        srv.settimeout(1.0)
        while running:
            try:
                conn, _ = srv.accept()
                threading.Thread(target=handle_client, args=(conn,), daemon=True).start()
            except socket.timeout:
                continue
            except Exception:
                break
        srv.close()

    def read_psi_avg10(kind):
        try:
            with open(f"/proc/pressure/{kind}", "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith("some"):
                        for part in line.split():
                            if part.startswith("avg10="):
                                return float(part.split("=")[1])
        except Exception:
            pass
        return 0.0

    def read_status_field(pid, prefix):
        try:
            with open(f"/proc/{pid}/status", "r", encoding="utf-8") as f:
                for line in f:
                    if line.startswith(prefix):
                        return line.split(":", 1)[1].strip()
        except Exception:
            pass
        return None

    def sd_notify(msg):
        addr = os.environ.get("NOTIFY_SOCKET")
        if not addr:
            return
        if addr.startswith("@"):
            addr = "\0" + addr[1:]
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM)
            s.sendto(msg.encode("utf-8"), addr)
            s.close()
        except Exception:
            pass

    def check_key_services():
        out = {}
        for short, unit in [
            ("EOOM", "earlyoom.service"),
            ("BTRFS", "saps-btrfs-monitor.timer"),
            ("NM", "NetworkManager.service"),
            ("LLM", "llama-swap.service"),
        ]:
            try:
                r = subprocess.run(
                    ["${pkgs.systemd}/bin/systemctl", "is-active", unit],
                    capture_output=True, text=True, timeout=2,
                )
                out[short] = r.stdout.strip() or "inactive"
            except Exception:
                out[short] = "unknown"
        return out

    def monitor_loop():
        global known_listen_ports
        sd_notify("READY=1")
        # Инициализируем список известных слушающих портов при старте
        try:
            known_listen_ports = {
                c.laddr.port for c in psutil.net_connections(kind="inet")
                if c.status == "LISTEN" and c.laddr and c.laddr.ip not in ("127.0.0.1", "::1")
            }
        except Exception:
            known_listen_ports = set()

        last_svc_check = 0.0
        while running:
            now = time.time()
            sd_notify("WATCHDOG=1")
            if now - last_svc_check >= 15.0:
                svcs = check_key_services()
                with state_lock:
                    runtime["services"] = svcs
                last_svc_check = now
            # 1. Статус сети, VPN и Btrfs
            vpn_up = os.path.exists(f"/sys/class/net/{VPN_IFACE}")
            net_up = False
            try:
                for iface, stats in psutil.net_if_stats().items():
                    if iface != "lo" and stats.isup:
                        net_up = True
                        break
            except Exception:
                pass

            btrfs_vols = []
            if os.path.isfile(BTRFS_FILE):
                try:
                    with open(BTRFS_FILE, "r", encoding="utf-8") as f:
                        btrfs_vols = json.load(f).get("volumes", [])
                except Exception:
                    pass

            psi_cpu = read_psi_avg10("cpu")
            psi_mem = read_psi_avg10("memory")
            psi_io = read_psi_avg10("io")

            with state_lock:
                runtime["vpn_up"] = vpn_up
                runtime["net_up"] = net_up
                runtime["btrfs"] = btrfs_vols
                runtime["psi"] = {"cpu": psi_cpu, "memory": psi_mem, "io": psi_io}

            if psi_mem > 40.0 or psi_io > 50.0:
                sub = "memory" if psi_mem > 40.0 else "io"
                handle_event({
                    "kind": "psi_pressure",
                    "severity": "warning",
                    "source": sub,
                    "title": f"PSI ГОЛОДАНИЕ ({sub.upper()} avg10={psi_mem if sub=='memory' else psi_io:.1f}%)",
                    "details": f"cpu={psi_cpu}, mem={psi_mem}, io={psi_io}",
                })

            # 2. Проверка процессов через /proc (без запуска top)
            zombies = 0
            active_pids = set()
            for proc in psutil.process_iter(["pid", "name", "status", "memory_info", "exe", "cpu_percent"]):
                try:
                    info = proc.info
                    pid = info["pid"]
                    name = info["name"] or str(pid)
                    st = info["status"]
                    active_pids.add(pid)

                    if st == psutil.STATUS_ZOMBIE:
                        zombies += 1
                        continue

                    # 2a. Долгое состояние D (Uninterruptible Sleep)
                    if st == psutil.STATUS_DISK_SLEEP:
                        since = d_state_since.setdefault(pid, now)
                        if now - since >= D_STATE_SEC:
                            handle_event({
                                "kind": "d_state_hang",
                                "severity": "warning",
                                "source": f"{name}({pid})",
                                "title": f"ЗАВИСАНИЕ I/O (D-STATE >{D_STATE_SEC}с): {name}",
                                "details": f"pid={pid}, duration={int(now - since)}s",
                            })
                    else:
                        d_state_since.pop(pid, None)

                    # 2b. CPU Spin (с белым списком игр/компиляторов/nix)
                    cpu = info["cpu_percent"] or 0.0
                    if cpu >= 95.0 and name not in WHITELIST:
                        vctx = int(read_status_field(pid, "voluntary_ctxt_switches") or 0)
                        prev = spin_tracker.get(pid)
                        if prev is None:
                            spin_tracker[pid] = (now, vctx)
                        else:
                            t0, v0 = prev
                            if now - t0 >= SPIN_SEC and (vctx - v0) <= 5:
                                handle_event({
                                    "kind": "cpu_spin",
                                    "severity": "warning",
                                    "source": f"{name}({pid})",
                                    "title": f"CPU SPIN ~{int(cpu)}%: {name} (PID {pid})",
                                    "details": f"voluntary_ctxt_switches_delta={vctx - v0}",
                                    "proposed_action": {
                                        "label": f"Завершить {name} (PID {pid})",
                                        "kind": "kill_pid",
                                        "target": pid,
                                    },
                                })
                                spin_tracker[pid] = (now, vctx)
                    else:
                        spin_tracker.pop(pid, None)

                    # 2c. Резкая утечка памяти (VmRSS)
                    rss_mb = (info["memory_info"].rss / (1024 * 1024)) if info["memory_info"] else 0.0
                    prev_rss = rss_history.get(pid)
                    if prev_rss is not None and (rss_mb - prev_rss) >= RSS_LEAK_MB and name not in WHITELIST:
                        handle_event({
                            "kind": "memory_leak",
                            "severity": "critical",
                            "source": f"{name}({pid})",
                            "title": f"РЕЗКИЙ РОСТ RAM (+{int(rss_mb - prev_rss)} МБ): {name}",
                            "details": f"pid={pid}, rss={int(rss_mb)}MB",
                            "proposed_action": {
                                "label": f"Завершить {name} (PID {pid})",
                                "kind": "kill_pid",
                                "target": pid,
                            },
                        })
                    rss_history[pid] = rss_mb

                    # 2d. Красные флаги безопасности: /tmp, /dev/shm, (deleted), LD_PRELOAD
                    exe = info["exe"] or ""
                    if exe.startswith(("/tmp/", "/dev/shm/")) or "(deleted)" in exe:
                        if name not in WHITELIST:
                            handle_event({
                                "kind": "suspicious_proc",
                                "severity": "critical",
                                "source": f"{name}({pid})",
                                "title": f"ПОДОЗРИТЕЛЬНЫЙ ЗАПУСК: {name} ({exe})",
                                "details": f"pid={pid}, exe={exe}",
                                "proposed_action": {
                                    "label": f"Завершить {name} (PID {pid})",
                                    "kind": "kill_pid",
                                    "target": pid,
                                },
                            })
                    try:
                        with open(f"/proc/{pid}/environ", "rb") as ef:
                            env_bytes = ef.read(16384)
                        for entry_b in env_bytes.split(b"\x00"):
                            if entry_b.startswith(b"LD_PRELOAD="):
                                val = entry_b.split(b"=", 1)[1].decode("utf-8", errors="ignore").strip()
                                bad_libs = [
                                    p for p in val.replace(":", " ").split()
                                    if p.startswith(("/tmp/", "/dev/shm/", "/home/", "/var/tmp/"))
                                ]
                                if bad_libs and name not in WHITELIST:
                                    handle_event({
                                        "kind": "suspicious_proc",
                                        "severity": "warning",
                                        "source": f"{name}({pid})",
                                        "title": f"ПОДОЗРИТЕЛЬНЫЙ LD_PRELOAD: {name} (PID {pid})",
                                        "details": f"pid={pid}, libs={','.join(bad_libs)}",
                                        "proposed_action": {
                                            "label": f"Завершить {name} (PID {pid})",
                                            "kind": "kill_pid",
                                            "target": pid,
                                        },
                                    })
                                break
                    except Exception:
                        pass
                except (psutil.NoSuchProcess, psutil.AccessDenied):
                    continue

            # Очистка словарей от завершившихся PID
            for d in (d_state_since, spin_tracker, rss_history):
                for dead in list(d.keys()):
                    if dead not in active_pids:
                        d.pop(dead, None)

            if zombies >= 15:
                handle_event({
                    "kind": "zombie_spike",
                    "severity": "warning",
                    "source": "proc:zombies",
                    "title": f"НАКОПЛЕНИЕ ЗОМБИ-ПРОЦЕССОВ ({zombies})",
                    "details": f"zombie_count={zombies}",
                })

            # 3. Новые неожиданные ВНЕШНИЕ слушающие порты (игнорируем локальные 127.0.0.1 / ::1 IPC-порты)
            try:
                cur_ports = {
                    c.laddr.port for c in psutil.net_connections(kind="inet")
                    if c.status == "LISTEN" and c.laddr and c.laddr.ip not in ("127.0.0.1", "::1")
                }
                new_ports = cur_ports - known_listen_ports
                if new_ports:
                    known_listen_ports |= new_ports
                    for port in sorted(new_ports):
                        if port >= 1024 and port not in (${toString config.saps.ai.llamaSwapPort}, 53317):
                            handle_event({
                                "kind": "suspicious_proc",
                                "severity": "info",
                                "source": f"port:{port}",
                                "title": f"НОВЫЙ ВНЕШНИЙ ПОРТ: {port}",
                                "details": f"tcp_listen_port={port}",
                            })
            except Exception:
                pass

            write_state()
            time.sleep(5)

    def stop_handler(_sig, _frame):
        global running
        running = False

    signal.signal(signal.SIGTERM, stop_handler)
    signal.signal(signal.SIGINT, stop_handler)

    t_sock = threading.Thread(target=socket_server, daemon=True)
    t_sock.start()
    monitor_loop()
  '';

  # CLI-утилита saps-ctl для проверки, тестовых событий и переключения голоса/модели
  sapsCtl = pkgs.writeShellScriptBin "saps-ctl" ''
    set -euo pipefail
    SOCK="${config.saps.socketPath}"
    CMD="''${1:-status}"
    shift || true

    ${pkgs.python3}/bin/python3 - "$SOCK" "$CMD" "$@" <<'PY'
import json, socket, sys, time

sock_path, cmd = sys.argv[1], sys.argv[2]
args = sys.argv[3:]

def send(obj):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(18.0)
    s.connect(sock_path)
    s.sendall((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
    resp = s.recv(65536).decode("utf-8").strip()
    s.close()
    print(resp)

if cmd == "status":
    send({"type": "status"})
elif cmd == "set-voice" and args:
    send({"type": "config", "voice": args[0]})
elif cmd == "set-model" and args:
    send({"type": "config", "local_model": args[0]})
elif cmd == "set-volume" and args:
    send({"type": "config", "volume_db": int(args[0])})
elif cmd == "approve" and args:
    send({"type": "confirm", "id": args[0], "decision": "APPROVE"})
elif cmd == "deny" and args:
    send({"type": "confirm", "id": args[0], "decision": "DENY"})
elif cmd == "clear":
    send({"type": "clear"})
elif cmd == "test-ai":
    prompt = " ".join(args) if args else None
    send({"type": "test_ai", "prompt": prompt})
elif cmd == "test-alert":
    send({
        "type": "event",
        "kind": "service_failure",
        "severity": "critical",
        "source": "saps-self-test",
        "title": "ТЕСТОВЫЙ КРИТИЧЕСКИЙ АЛЕРТ SAPS",
        "details": "Проверка канала ИИ, голоса и Human-in-the-Loop панели.",
        "timestamp": time.time(),
        "force": True,
        "proposed_action": {
            "label": "Тестовое действие (безвредно)",
            "kind": "noop",
            "target": "test",
        },
    })
else:
    print("Usage: saps-ctl [status | test-ai [prompt] | test-alert | set-voice dmitri|irina | set-model qwen3.5-4b|gemma4-e4b | approve <id> | deny <id>]")
    sys.exit(2)
PY
  '';
in
{
  options.saps.orchestrator = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить фоновый демон-оркестратор SAPS.";
    };

    cooldownSec = lib.mkOption {
      type = lib.types.int;
      default = 120;
      description = "Пауза дедупликации одинаковых событий (секунды).";
    };

    dStateThresholdSec = lib.mkOption {
      type = lib.types.int;
      default = 25;
      description = "Порог длительности D-state (секунды) до предупреждения.";
    };

    cpuSpinThresholdSec = lib.mkOption {
      type = lib.types.int;
      default = 20;
      description = "Порог CPU-spin ~100% (секунды).";
    };

    rssLeakDeltaMb = lib.mkOption {
      type = lib.types.int;
      default = 700;
      description = "Порог резкого скачка VmRSS за один цикл опроса (МБ).";
    };

    cpuSpinWhitelist = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "nix" "nix-daemon" "cc1" "cc1plus" "rustc" "cargo" "ld" "lld" "clang" "gcc"
        "steam" "gamescope" "wine" "wineserver" "proton" "factorio" "ProjectZomboid"
        "llama-server" "ffmpeg" "obs" "btrfs" "btdu"
      ];
      description = "Белый список процессов, исключенных из детектора CPU-spin / утечек / красных флагов.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ sapsCtl ];

    systemd.tmpfiles.rules = [
      "d /etc/saps 0700 root root -"
      "d /var/lib/saps 0755 root root -"
      "d /var/lib/saps/voices 0755 root root -"
      "d /var/lib/saps/models 0755 root root -"
      "d /run/saps 0755 root root -"
    ];

    systemd.services."saps-orchestrator" = {
      description = "SAPS (Substructure Automated Processing System) Orchestrator";
      after = [ "network.target" ];
      wantedBy = [ "multi-user.target" ];
      unitConfig.OnFailure = [ "ai-alert@%n.service" ];
      serviceConfig = {
        Type = "notify";
        WatchdogSec = "60s";
        ExecStart = "${orchestratorPy}";
        Restart = "on-failure";
        RestartSec = "3s";
        RuntimeDirectory = "saps";
        RuntimeDirectoryMode = "0755";
        Nice = 5;
      };
    };
  };
}
