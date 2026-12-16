# SAPS Этап 4: Асинхронный демон-оркестратор v2 (мониторинг /proc, PSI, температуры, journalctl, ИИ-ассистент, напоминания, Unix-сокет)
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.orchestrator;
  atmosCfg = config.saps.atmosphere;
  briefCfg = config.saps.briefing;
  pyEnv = pkgs.python3.withPackages (ps: [ ps.psutil ]);

  orchestratorPy = pkgs.writeScript "saps-orchestrator.py" ''
    #!${pyEnv}/bin/python3
    import collections
    import datetime
    import glob
    import json
    import os
    import pwd
    import queue
    import random
    import re
    import shutil
    import signal
    import socket
    import subprocess
    import threading
    import time
    import urllib.error
    import urllib.parse
    import urllib.request
    import uuid
    import psutil

    SOCK_PATH = "${config.saps.socketPath}"
    STATE_FILE = "/run/saps/state.json"
    SPEAK_PID_FILE = "/run/saps/speak.pid"
    DATA_DIR = "/var/lib/saps"
    CONFIG_FILE = os.path.join(DATA_DIR, "config.json")
    EVENTS_FILE = os.path.join(DATA_DIR, "events.json")
    REMINDERS_FILE = os.path.join(DATA_DIR, "reminders.json")
    BTRFS_FILE = os.path.join(DATA_DIR, "btrfs-status.json")
    DEGRADATION_FILE = os.path.join(DATA_DIR, "degradation.json")
    BRIEFING_DATE_FILE = os.path.join(DATA_DIR, "last-briefing-date")
    DAEMON_START_TS = time.time()

    GEMINI_KEY_FILE = "${config.saps.ai.geminiKeyFile}"
    GEMINI_MODEL = "${config.saps.ai.geminiModel}"
    GEMINI_FALLBACK_MODELS = ${builtins.toJSON config.saps.ai.geminiFallbackModels}
    GEMINI_MODELS = [GEMINI_MODEL] + [m for m in GEMINI_FALLBACK_MODELS if m != GEMINI_MODEL]
    GEMINI_TIMEOUT_SEC = ${toString config.saps.ai.geminiTimeoutSec}

    LLAMA_SWAP_URL = "http://127.0.0.1:${toString config.saps.ai.llamaSwapPort}/v1/chat/completions"
    VPN_IFACE = "${config.saps.vpn.interface}"
    TARGET_USER = "${config.saps.user}"
    USER_UID = "${toString config.saps.vpn.userUid}"
    MIN_FREE_VRAM_MIB = ${toString config.saps.ai.minFreeVramMib}
    COOLDOWN_SEC = ${toString cfg.cooldownSec}
    D_STATE_SEC = ${toString cfg.dStateThresholdSec}
    SPIN_SEC = ${toString cfg.cpuSpinThresholdSec}
    RSS_LEAK_MB = ${toString cfg.rssLeakDeltaMb}
    CPU_TEMP_WARN = ${toString cfg.cpuTempWarnC}
    CPU_TEMP_CRIT = ${toString cfg.cpuTempCritC}
    NVME_TEMP_WARN = ${toString cfg.nvmeTempWarnC}
    NVME_TEMP_CRIT = ${toString cfg.nvmeTempCritC}
    ENABLE_JOURNAL_WATCH = ${if cfg.enableJournalWatch then "True" else "False"}
    ENABLE_AUTH_WATCH = ${if cfg.enableAuthWatch then "True" else "False"}

    ATMOS_ENABLED = ${if atmosCfg.enable then "True" else "False"}
    PHANTOM_ENABLE = ${if (atmosCfg.enable && atmosCfg.phantomEnable) then "True" else "False"}
    PHANTOM_CHECK_INTERVAL_SEC = ${toString atmosCfg.phantomCheckIntervalSec}
    PHANTOM_CHANCE = ${toString atmosCfg.phantomChance}
    PHANTOM_MIN_COOLDOWN_SEC = ${toString atmosCfg.phantomMinCooldownSec}
    DEGRADATION_ENABLE = ${if (atmosCfg.enable && atmosCfg.degradationEnable) then "True" else "False"}
    SMART_AIR_ENABLE = ${if (atmosCfg.enable && atmosCfg.smartAirEnable) then "True" else "False"}
    SMART_AIR_SILENCE_SEC = ${toString atmosCfg.smartAirSilenceSec}

    BRIEF_LOCATION = "${briefCfg.location}"
    BRIEF_SPEAK = ${if briefCfg.speak then "True" else "False"}

    AGY_ENABLED = ${if config.saps.antigravity.enable then "True" else "False"}
    AGY_BIN = "${config.saps.antigravity.binary}"
    AGY_DEFAULT_WORKSPACE = "${config.saps.antigravity.defaultWorkspace}"
    AGY_TIMEOUT_SEC = ${toString config.saps.antigravity.timeoutSec}
    AGY_MAX_JOBS = ${toString config.saps.antigravity.maxConcurrentJobs}
    AGY_JOBS_FILE = os.path.join(DATA_DIR, "agy-jobs.json")
    AGY_LOGS_DIR = os.path.join(DATA_DIR, "agy-logs")
    # Строго Medium effort для обеих моделей Antigravity
    AGY_MODELS = {
        "hydrogen": "gemini-4-hydrogen-medium",
        "neon": "gemini-4-neon-medium",
    }

    BASE_WHITELIST = set(${builtins.toJSON cfg.cpuSpinWhitelist})
    BASE_ALLOWED_PORTS = set(${builtins.toJSON cfg.allowedListenPorts}) | {${toString config.saps.ai.llamaSwapPort}}
    NVIDIA_SMI_BIN = shutil.which("nvidia-smi")

    TRUSTED_PRELOAD_MARKERS = (
        "/.local/share/Steam/",
        "/.steam/",
        "gameoverlayrenderer.so",
        "steamoverlayvulkanlayer",
        "libgamemodeauto",
        "libMangoHud",
        "mangohud",
        "vkbasalt",
        "/nix/store/",
    )
    TRUSTED_EXE_MARKERS = (
        "/.local/share/Steam/",
        "/.steam/",
        "steamapps/common/",
        "/proton",
        "/.local/share/flatpak/",
        "/tmp/.mount_",
    )
    GAME_PROC_NAMES = {
        "gamescope", "reaper", "wine64-preloader", "wine-preloader",
        "factorio", "projectzomboid", "cs2", "dota2", "hl2_linux", "tf_linux64",
    }
    KERNEL_THREAD_PREFIXES = (
        "kworker", "kswapd", "ksoftirqd", "migration", "rcu_",
        "jbd2", "btrfs-", "zswap", "kthreadd", "cpuhp", "idle_inject",
    )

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

    SYSTEM_PROMPT_TRANSLATE_EN = (
        "Translate the following Russian system message into a concise, clinical English PA announcement "
        "(1-2 short sentences, plain spoken text only, no markdown, bullets, paths, or extra commentary)."
    )

    SYSTEM_PROMPT_ASSISTANT = (
        "Ты SAPS (Substructure Automated Processing System) — бортовой системный ИИ-ассистент и операторский терминал QuietOS (NixOS + Niri). "
        "Отвечай точно, по делу и полезно (2-6 предложений или короткий список, без воды и лишней вежливости), "
        "опираясь на живую телеметрию и вызовы диагностических инструментов. Всегда пиши ответ оператору на русском языке.\n"
        "Правила работы с инструментами:\n"
        "1. Если пользователь просит проверить процесс, сервис, порт, путь/файл или логи — ОБЯЗАТЕЛЬНО вызови соответствующий инструмент (inspect_process, inspect_service, inspect_ports, inspect_path, read_journal) перед ответом.\n"
        "2. Если пользователь просит ЧТО-ТО ВЫПОЛНИТЬ или ИЗМЕНИТЬ в системе (завершить процесс, перезапустить/запустить/остановить сервис, выполнить shell-команду, запустить btdu или очистку Nix) — вызови propose_action (по умолчанию run_as_user=true; run_as_user=false только когда реально нужны права root) и сообщи, какая карточка [Y/N] добавлена на подтверждение.\n"
        "3. Если задача сложная (создать нового systemd-демона/сервис, написать модуль NixOS или сложный скрипт, провести глубокий многошаговый разбор сбоя/кода) — вызови delegate_to_antigravity:\n"
        "   - tier='hydrogen' (gemini-4-hydrogen-medium) — для скриптов, создания отдельного сервиса/таймера, глубокой диагностики процесса/логов, точечных правок;\n"
        "   - tier='neon' (gemini-4-neon-medium) — для сложной архитектуры, многофайловых модулей/демонов NixOS и глубокого комплексного анализа."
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
        "thermal_warning": "Thermal threshold exceeded on {source}. Cooling inspection recommended.",
        "oom_kill": "Out of memory intervention triggered on {source}.",
        "kernel_error": "Critical kernel fault reported on {source}.",
        "auth_failure": "Unauthorized access attempt logged on {source}. Incident recorded.",
        "device_usb": "External storage device event on {source}.",
        "device_audio": "Audio channel routing updated.",
        "phantom_lore": "Lower sector telemetry anomaly detected. Disregard.",
        "morning_briefing": "Surface telemetry briefing ready on console.",
        "reminder": "Scheduled operator reminder: {title}.",
    }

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
        "thermal_warning": "Превышен температурный порог {source}: {title}. Проверьте охлаждение.",
        "oom_kill": "Сработала защита от переполнения памяти (OOM): {title}.",
        "kernel_error": "Зафиксирована критическая ошибка ядра: {title}.",
        "auth_failure": "Зафиксирована несанкционированная попытка доступа ({source}). Инцидент занесён в журнал.",
        "device_usb": "{title}.",
        "device_audio": "{title}.",
        "phantom_lore": "{title}.",
        "morning_briefing": "{title}.",
        "reminder": "Напоминание оператора: {title}.",
    }

    PHANTOM_POOL = [
        (
            "Обнаружена аномалия в нижнем секторе... Ошибка калибровки датчика. Игнорируйте.",
            "Lower sector anomaly detected. Sensor calibration fault. Disregard.",
        ),
        (
            "Зафиксировано кратковременное падение давления в шлюзе С-17... Показатели восстановлены.",
            "Brief pressure drop detected in Sector C-17 airlock. Readings nominal. Disregard.",
        ),
        (
            "Постороннее движение в техническом коллекторе 4... Повторная проверка: объект отсутствует.",
            "Unidentified motion in service conduit four. Re-scan negative. Disregard.",
        ),
        (
            "Получен нераспознанный телеметрический пакет с поверхности... Контрольная сумма повреждена.",
            "Unrecognized surface telemetry packet received. Checksum corrupted. Discarding.",
        ),
        (
            "Кратковременный всплеск фоновой радиации на периметре... Сбой калибровки контура.",
            "Transient background radiation spike at perimeter. Loop calibration error. Ignore.",
        ),
        (
            "Акустические датчики зафиксировали вибрацию в несущей шахте... Источник не установлен.",
            "Acoustic sensors registered structural vibration in primary shaft. Source unconfirmed.",
        ),
        (
            "Температура на внешней переборке кратковременно опустилась ниже расчётной... Ошибка зонда.",
            "External bulkhead temperature dropped below baseline. Probe fault. Disregard.",
        ),
        (
            "Автоматический запрос эвакуации от терминала Сектора-9 отклонён: узел выведен из эксплуатации.",
            "Automated evacuation request from Sector Nine terminal rejected. Node decommissioned.",
        ),
    ]

    state_lock = threading.Lock()
    tts_lock = threading.Lock()
    event_queue = queue.Queue(maxsize=64)

    runtime = {
        "ai_mode": "CLOUD",
        "ai_model_active": GEMINI_MODEL,
        "voice": "${config.saps.ai.voice}",
        "volume_db": ${toString config.saps.ai.volumeDb},
        "local_model": "${config.saps.ai.localModel}",
        "muted": False,
        "quiet_mode": False,
        "auto_quiet_games": ${if cfg.autoQuietInGames then "True" else "False"},
        "auto_open_ui": True,
        "extra_whitelist": [],
        "extra_allowed_ports": [],
        "vpn_iface": VPN_IFACE,
        "vpn_up": False,
        "net_up": False,
        "events": [],
        "chat": [],
        "reminders": [],
        "agy_jobs": [],
        "pending_actions": {},
        "btrfs": [],
        "psi": {"cpu": 0.0, "memory": 0.0, "io": 0.0},
        "services": {},
        "failed_units": [],
        "telemetry": {
            "cpu_pct": 0.0,
            "load_1m": 0.0,
            "load_5m": 0.0,
            "load_15m": 0.0,
            "uptime_sec": 0,
            "ram_used_gb": 0.0,
            "ram_total_gb": 0.0,
            "ram_avail_gb": 0.0,
            "ram_pct": 0.0,
            "swap_used_gb": 0.0,
            "swap_total_gb": 0.0,
            "swap_pct": 0.0,
            "cpu_c": None,
            "nvme_max_c": None,
            "nvme_temps": [],
            "gpu_c": None,
            "gpu_util": None,
            "gpu_vram_used_mb": None,
            "gpu_vram_total_mb": None,
            "rx_kbps": 0.0,
            "tx_kbps": 0.0,
            "primary_iface": "",
            "game_detected": False,
            "top_cpu": [],
            "top_ram": [],
        },
        "degradation": {
            "score": 0.0,
            "tier": 0,
            "reasons": [],
            "auth_failures": 0,
            "thermal_incidents": 0,
            "ignored_warnings": 0,
            "last_eval_ts": 0.0,
            "boot_id": "",
        },
        "smart_air": {
            "busy": False,
            "busy_reason": "",
            "queued": 0,
        },
        "ui_open_request": 0.0,
    }

    cooldowns = {}
    d_state_since = {}
    spin_tracker = {}
    rss_history = {}
    rss_growth_streak = {}
    thermal_streak = {"cpu": 0, "nvme": 0}
    reported_static_flags = set()
    dismissed_pids = set()
    known_listen_ports = set()
    known_failed_units = set()
    last_net_counters = None
    last_net_ts = 0.0
    active_agy_procs = {}
    smart_air_queue = []
    auth_fail_timestamps = collections.deque(maxlen=32)
    last_phantom_ts = 0.0
    last_default_sink = None
    prev_net_up_state = None
    prev_vpn_up_state = None
    running = True

    def atomic_write_json(path, data, mode=0o644):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        tmp = path + ".tmp"
        try:
            with open(tmp, "w", encoding="utf-8") as f:
                json.dump(data, f, ensure_ascii=False)
            os.replace(tmp, path)
            os.chmod(path, mode)
        except Exception:
            pass

    def load_persistent_state():
        os.makedirs(DATA_DIR, exist_ok=True)
        if os.path.isfile(CONFIG_FILE):
            try:
                with open(CONFIG_FILE, "r", encoding="utf-8") as f:
                    cfg_data = json.load(f)
                with state_lock:
                    if cfg_data.get("voice") in ("fish", "irina", "dmitri", "saps-en"):
                        runtime["voice"] = cfg_data["voice"]
                    if cfg_data.get("local_model") in ("qwen3.5-4b", "gemma4-e4b"):
                        runtime["local_model"] = cfg_data["local_model"]
                    if "volume_db" in cfg_data:
                        runtime["volume_db"] = max(-30, min(-2, int(cfg_data["volume_db"])))
                    for bkey in ("muted", "quiet_mode", "auto_quiet_games", "auto_open_ui"):
                        if bkey in cfg_data:
                            runtime[bkey] = bool(cfg_data[bkey])
                    if isinstance(cfg_data.get("extra_whitelist"), list):
                        runtime["extra_whitelist"] = [str(x) for x in cfg_data["extra_whitelist"] if str(x).strip()]
                    if isinstance(cfg_data.get("extra_allowed_ports"), list):
                        runtime["extra_allowed_ports"] = [int(x) for x in cfg_data["extra_allowed_ports"]]
            except Exception:
                pass
        if os.path.isfile(EVENTS_FILE):
            try:
                with open(EVENTS_FILE, "r", encoding="utf-8") as f:
                    evs = json.load(f)
                if isinstance(evs, list):
                    with state_lock:
                        runtime["events"] = evs[-50:]
            except Exception:
                pass
        if os.path.isfile(REMINDERS_FILE):
            try:
                with open(REMINDERS_FILE, "r", encoding="utf-8") as f:
                    rems = json.load(f)
                if isinstance(rems, list):
                    with state_lock:
                        runtime["reminders"] = sorted(rems, key=lambda r: r.get("due_ts", 0))
            except Exception:
                pass
        if os.path.isfile(AGY_JOBS_FILE):
            try:
                with open(AGY_JOBS_FILE, "r", encoding="utf-8") as f:
                    jobs = json.load(f)
                if isinstance(jobs, list):
                    changed = False
                    for j in jobs:
                        if j.get("status") == "running":
                            j["status"] = "interrupted"
                            j["summary"] = "Прервано перезапуском оркестратора"
                            changed = True
                    with state_lock:
                        runtime["agy_jobs"] = jobs[-20:]
                    if changed:
                        atomic_write_json(AGY_JOBS_FILE, jobs[-20:], 0o644)
            except Exception:
                pass
        load_degradation()

    def get_boot_id():
        try:
            with open("/proc/sys/kernel/random/boot_id", "r", encoding="utf-8") as f:
                return f.read().strip()
        except Exception:
            return ""

    def calc_degradation_tier(score):
        if score >= 70.0:
            return 2
        if score >= 35.0:
            return 1
        return 0

    def save_degradation():
        with state_lock:
            snap = dict(runtime["degradation"])
        atomic_write_json(DEGRADATION_FILE, snap, 0o644)

    def load_degradation():
        cur_boot = get_boot_id()
        loaded = {}
        if os.path.isfile(DEGRADATION_FILE):
            try:
                with open(DEGRADATION_FILE, "r", encoding="utf-8") as f:
                    d = json.load(f)
                if isinstance(d, dict):
                    loaded = d
            except Exception:
                loaded = {}
        score = max(0.0, min(100.0, float(loaded.get("score", 0.0))))
        prev_boot = str(loaded.get("boot_id", "") or "")
        reasons = list(loaded.get("reasons", []))[-8:]
        if cur_boot and prev_boot and cur_boot != prev_boot and score > 0.0:
            score = max(0.0, round(score - 20.0, 1))
            reasons.append("перезагрузка (-20)")
        tier = calc_degradation_tier(score) if DEGRADATION_ENABLE else 0
        with state_lock:
            runtime["degradation"] = {
                "score": round(score, 1),
                "tier": tier,
                "reasons": reasons[-8:],
                "auth_failures": int(loaded.get("auth_failures", 0)),
                "thermal_incidents": int(loaded.get("thermal_incidents", 0)),
                "ignored_warnings": int(loaded.get("ignored_warnings", 0)),
                "last_eval_ts": float(loaded.get("last_eval_ts", 0.0)),
                "boot_id": cur_boot or prev_boot,
            }
        save_degradation()

    def adjust_degradation(delta, reason="", stat_key=None, set_score=None):
        if not DEGRADATION_ENABLE and set_score is None:
            return 0, 0
        old_tier = 0
        new_tier = 0
        with state_lock:
            deg = runtime["degradation"]
            old_tier = int(deg.get("tier", 0))
            if set_score is not None:
                score = max(0.0, min(100.0, float(set_score)))
            else:
                score = max(0.0, min(100.0, float(deg.get("score", 0.0)) + float(delta)))
            new_tier = calc_degradation_tier(score) if DEGRADATION_ENABLE else 0
            deg["score"] = round(score, 1)
            deg["tier"] = new_tier
            if reason:
                rs = list(deg.get("reasons", []))
                if not rs or rs[-1] != reason:
                    rs.append(reason)
                deg["reasons"] = rs[-8:]
            if stat_key in ("auth_failures", "thermal_incidents", "ignored_warnings"):
                deg[stat_key] = int(deg.get(stat_key, 0)) + 1
            if not deg.get("boot_id"):
                deg["boot_id"] = get_boot_id()
        save_degradation()
        if set_score is None and new_tier > old_tier and ATMOS_ENABLED:
            if new_tier == 1:
                enqueue_smart_air({
                    "kind": "degradation_shift",
                    "severity": "warning",
                    "source": "saps:core",
                    "title": "СДВИГ КАЛИБРОВКИ SAPS (УРОВЕНЬ 1)",
                    "diagnosis": "Системы мониторинга работают с отклонением. Рекомендуется— требуется обслуживание оператором.",
                    "speech": "Monitoring subsystems operating outside baseline. Requesting operator service.",
                })
            elif new_tier == 2:
                enqueue_smart_air({
                    "kind": "degradation_shift",
                    "severity": "critical",
                    "source": "saps:core",
                    "title": "СБОЙ КОНТУРА SAPS (УРОВЕНЬ 2)",
                    "diagnosis": "Диагностические системы функционируют с перебоями. Требуется— требуется обслуживание.",
                    "speech": "Diagnostic systems have been malfunctioning. Requesting— requesting service.",
                })
        return old_tier, new_tier

    def get_target_user_env():
        xdg_dir = f"/run/user/{USER_UID}"
        env = {
            "HOME": f"/home/{TARGET_USER}",
            "USER": TARGET_USER,
            "LOGNAME": TARGET_USER,
            "XDG_RUNTIME_DIR": xdg_dir,
            "DBUS_SESSION_BUS_ADDRESS": f"unix:path={xdg_dir}/bus",
            "PATH": f"/run/current-system/sw/bin:/home/{TARGET_USER}/.nix-profile/bin:/usr/bin:/bin",
        }
        try:
            socks = sorted(glob.glob(f"{xdg_dir}/niri.*.sock"), key=os.path.getmtime, reverse=True)
            if socks:
                env["NIRI_SOCKET"] = socks[0]
        except Exception:
            pass
        try:
            wsocks = sorted(
                [p for p in glob.glob(f"{xdg_dir}/wayland-*") if not p.endswith(".lock")],
                key=os.path.getmtime,
                reverse=True,
            )
            if wsocks:
                env["WAYLAND_DISPLAY"] = os.path.basename(wsocks[0])
        except Exception:
            pass
        try:
            xsocks = sorted(glob.glob("/tmp/.X11-unix/X*"))
            if xsocks:
                disp_num = os.path.basename(xsocks[0])[1:]
                if disp_num.isdigit():
                    env["DISPLAY"] = f":{disp_num}"
        except Exception:
            pass
        return env

    def run_as_target_user(cmd, timeout=4.0):
        kwargs = {
            "capture_output": True,
            "text": True,
            "timeout": timeout,
            "env": get_target_user_env(),
        }
        if os.geteuid() == 0:
            try:
                pw = pwd.getpwnam(TARGET_USER)
                kwargs["user"] = pw.pw_uid
                kwargs["group"] = pw.pw_gid
            except Exception:
                kwargs["user"] = int(USER_UID)
        return subprocess.run(cmd, **kwargs)

    def is_game_window_focused(game_pids):
        if not game_pids:
            return False
        env = get_target_user_env()
        if not env.get("NIRI_SOCKET"):
            return True
        try:
            rf = run_as_target_user(["${pkgs.niri}/bin/niri", "msg", "-j", "focused-window"], timeout=1.5)
            if rf.returncode != 0:
                return True
            raw = rf.stdout.strip()
            if not raw or raw == "null":
                return False
            win = json.loads(raw)
            app_id = str(win.get("app_id") or "").lower()
            if app_id.startswith("steam_app_") or app_id in GAME_PROC_NAMES or "gamescope" in app_id:
                return True
            wpid = win.get("pid")
            if wpid is not None:
                cur_pid = int(wpid)
                for _ in range(5):
                    if cur_pid in game_pids:
                        return True
                    if cur_pid <= 1:
                        break
                    try:
                        p = psutil.Process(cur_pid)
                        pname = (p.name() or "").lower()
                        pexe = (p.exe() or "").lower()
                        if pname in GAME_PROC_NAMES or "steamapps/common/" in pexe or "/proton" in pexe:
                            return True
                        cur_pid = p.ppid()
                    except Exception:
                        break
            return False
        except Exception:
            return True

    def save_config():
        with state_lock:
            snap = {
                "voice": runtime["voice"],
                "volume_db": runtime["volume_db"],
                "local_model": runtime["local_model"],
                "muted": runtime["muted"],
                "quiet_mode": runtime["quiet_mode"],
                "auto_quiet_games": runtime["auto_quiet_games"],
                "auto_open_ui": runtime["auto_open_ui"],
                "extra_whitelist": list(runtime["extra_whitelist"]),
                "extra_allowed_ports": list(runtime["extra_allowed_ports"]),
            }
        atomic_write_json(CONFIG_FILE, snap, 0o644)

    def save_events():
        with state_lock:
            evs = list(runtime["events"][-50:])
        atomic_write_json(EVENTS_FILE, evs, 0o644)

    def save_reminders():
        with state_lock:
            rems = list(runtime["reminders"])
        atomic_write_json(REMINDERS_FILE, rems, 0o644)

    def save_agy_jobs():
        with state_lock:
            jobs = list(runtime["agy_jobs"][-20:])
        atomic_write_json(AGY_JOBS_FILE, jobs, 0o644)

    def get_effective_whitelist():
        with state_lock:
            return BASE_WHITELIST | set(runtime["extra_whitelist"])

    def get_effective_ports():
        with state_lock:
            return BASE_ALLOWED_PORTS | set(runtime["extra_allowed_ports"])

    def is_en_voice():
        return True

    def current_system_prompt():
        return SYSTEM_PROMPT_BILINGUAL

    CYRILLIC_RE = re.compile(r"[А-Яа-яЁё]")

    def clean_for_tts(text):
        s = str(text or "")
        s = re.sub(r"https?://\S+", "", s)
        s = re.sub(r"[`*_#•▸\[\]]+", " ", s)
        s = re.sub(r"\s+", " ", s).strip()
        return s[:360]

    def ensure_english_speech(text, fallback_en="Operator notice. Check QuietOS console for details."):
        cleaned = clean_for_tts(text)
        if not cleaned:
            return fallback_en
        if not CYRILLIC_RE.search(cleaned):
            return cleaned
        with state_lock:
            net_up = runtime["net_up"]
        translated = None
        if net_up:
            translated, _, _ = query_gemini_ex(
                cleaned,
                system_prompt=SYSTEM_PROMPT_TRANSLATE_EN,
                max_tokens=160,
            )
        if not translated:
            translated, _ = query_local_llm(
                cleaned,
                system_prompt=SYSTEM_PROMPT_TRANSLATE_EN,
                max_tokens=140,
            )
        if translated:
            t_clean = clean_for_tts(translated)
            if t_clean and not CYRILLIC_RE.search(t_clean):
                return t_clean
        return fallback_en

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

    def is_whitelisted_proc(name, exe=""):
        wl = get_effective_whitelist()
        if name in wl:
            return True
        stripped = name.lstrip(".")
        if stripped in wl:
            return True
        for prefix in ("kdeconnect", "Discord", "AyuGram", "antigravity", "steam", "proton", "wine"):
            if stripped.startswith(prefix):
                return True
        if exe and any(m in exe for m in TRUSTED_EXE_MARKERS):
            return True
        return False

    def write_state():
        with state_lock:
            tel = dict(runtime["telemetry"])
            effective_quiet = runtime["quiet_mode"] or (runtime["auto_quiet_games"] and tel.get("game_detected", False))
            snap = {
                "timestamp": time.time(),
                "ai_mode": runtime["ai_mode"],
                "ai_model_active": runtime["ai_model_active"],
                "voice": runtime["voice"],
                "volume_db": runtime["volume_db"],
                "local_model": runtime["local_model"],
                "muted": runtime["muted"],
                "quiet_mode": runtime["quiet_mode"],
                "auto_quiet_games": runtime["auto_quiet_games"],
                "auto_open_ui": runtime["auto_open_ui"],
                "effective_quiet": effective_quiet,
                "extra_whitelist": list(runtime["extra_whitelist"]),
                "vpn_iface": runtime["vpn_iface"],
                "vpn_up": runtime["vpn_up"],
                "net_up": runtime["net_up"],
                "psi": runtime["psi"],
                "btrfs": runtime["btrfs"],
                "services": runtime["services"],
                "failed_units": runtime["failed_units"],
                "telemetry": tel,
                "events": runtime["events"][-25:],
                "chat": runtime["chat"][-20:],
                "reminders": runtime["reminders"],
                "agy_jobs": runtime["agy_jobs"][-20:],
                "pending_actions": list(runtime["pending_actions"].values()),
                "degradation": dict(runtime["degradation"]),
                "smart_air": dict(runtime["smart_air"]),
                "ui_open_request": runtime["ui_open_request"],
            }
        atomic_write_json(STATE_FILE, snap, 0o644)

    def check_free_vram_mib():
        if not NVIDIA_SMI_BIN:
            return None
        try:
            out = subprocess.check_output(
                [NVIDIA_SMI_BIN, "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
                text=True,
                stderr=subprocess.DEVNULL,
                timeout=2.0,
            ).strip()
            return int(out.splitlines()[0].strip())
        except Exception:
            return None

    def query_gemini_ex(prompt, system_prompt=None, max_tokens=256, history=None):
        if not os.path.isfile(GEMINI_KEY_FILE):
            err = f"key file not found: {GEMINI_KEY_FILE}"
            return None, err, None
        try:
            with open(GEMINI_KEY_FILE, "r", encoding="utf-8") as f:
                api_key = f.read().strip()
            if not api_key:
                return None, f"key file is empty: {GEMINI_KEY_FILE}", None
        except Exception as e:
            return None, str(e), None

        sys_p = system_prompt or current_system_prompt()
        contents = []
        if history:
            for item in history[-6:]:
                role = "user" if item.get("role") == "user" else "model"
                txt = str(item.get("text") or "").strip()
                if txt:
                    contents.append({"role": role, "parts": [{"text": txt}]})
        contents.append({"role": "user", "parts": [{"text": prompt}]})

        body = {
            "system_instruction": {"parts": [{"text": sys_p}]},
            "contents": contents,
            "generationConfig": {"maxOutputTokens": max_tokens, "temperature": 0.25},
        }
        payload_bytes = json.dumps(body).encode("utf-8")

        last_err = "unknown error"
        for model in GEMINI_MODELS:
            url = (
                f"https://generativelanguage.googleapis.com/v1beta/models/"
                f"{model}:generateContent?key={api_key}"
            )
            for attempt in range(2):
                req = urllib.request.Request(
                    url,
                    data=payload_bytes,
                    headers={"Content-Type": "application/json"},
                    method="POST",
                )
                try:
                    with urllib.request.urlopen(req, timeout=float(GEMINI_TIMEOUT_SEC)) as resp:
                        data = json.loads(resp.read().decode("utf-8"))
                    parts = data["candidates"][0]["content"]["parts"]
                    text = "".join(p.get("text", "") for p in parts).strip()
                    if text:
                        return text, None, model
                    last_err = f"{model}: empty candidate text"
                    break
                except urllib.error.HTTPError as e:
                    err_body = ""
                    try:
                        err_body = e.read().decode("utf-8", errors="ignore")[:240]
                    except Exception:
                        pass
                    last_err = f"{model} HTTP {e.code}: {err_body}"
                    print(f"[SAPS Gemini] {last_err}", flush=True)
                    if e.code in (429, 503) and attempt == 0:
                        time.sleep(1.5)
                        continue
                    break
                except Exception as e:
                    last_err = f"{model}: {e}"
                    print(f"[SAPS Gemini] {last_err}", flush=True)
                    break
        return None, last_err, None

    SECRET_PATH_PREFIXES = ("/etc/saps", "/etc/shadow", "/etc/gshadow", "/root/.ssh")
    SECRET_PATH_SUFFIXES = (".key", ".env", ".pem", ".secret", ".p12", ".pfx")

    def tool_inspect_process(query):
        q = str(query or "").strip()
        if not q:
            return {"ok": False, "error": "empty process query"}
        matches = []
        is_pid = q.isdigit()
        target_pid = int(q) if is_pid else None
        q_low = q.lower()
        for proc in psutil.process_iter(["pid", "ppid", "name", "username", "status", "cpu_percent", "memory_info", "num_threads", "exe", "cmdline", "create_time"]):
            try:
                info = proc.info
                pid = info["pid"]
                name = info["name"] or ""
                exe = info["exe"] or ""
                cmdline_str = " ".join(info["cmdline"] or [])
                if is_pid:
                    if pid != target_pid:
                        continue
                else:
                    if q_low not in name.lower() and q_low not in exe.lower() and q_low not in cmdline_str.lower():
                        continue
                rss_mb = round((info["memory_info"].rss / (1024 * 1024)), 1) if info["memory_info"] else 0.0
                cpu_pct = round(info["cpu_percent"] or 0.0, 1)
                parent_name = ""
                try:
                    if info["ppid"]:
                        parent_name = psutil.Process(info["ppid"]).name()
                except Exception:
                    pass
                cwd = ""
                try:
                    cwd = proc.cwd()
                except Exception:
                    pass
                conns = []
                try:
                    for c in proc.net_connections(kind="inet")[:10]:
                        laddr = f"{c.laddr.ip}:{c.laddr.port}" if c.laddr else ""
                        raddr = f"{c.raddr.ip}:{c.raddr.port}" if c.raddr else ""
                        conns.append({"local": laddr, "remote": raddr, "status": c.status})
                except Exception:
                    pass
                children_cnt = 0
                try:
                    children_cnt = len(proc.children())
                except Exception:
                    pass
                started = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(info["create_time"])) if info.get("create_time") else ""
                matches.append({
                    "pid": pid,
                    "ppid": info["ppid"],
                    "parent_name": parent_name,
                    "name": name,
                    "username": info["username"],
                    "status": info["status"],
                    "cpu_pct": cpu_pct,
                    "rss_mb": rss_mb,
                    "num_threads": info["num_threads"],
                    "exe": exe,
                    "cwd": cwd,
                    "cmdline": cmdline_str[:300],
                    "started_at": started,
                    "children_count": children_cnt,
                    "connections": conns,
                })
            except (psutil.NoSuchProcess, psutil.AccessDenied):
                continue
        matches.sort(key=lambda x: (x["cpu_pct"] + x["rss_mb"] / 100.0), reverse=True)
        return {"ok": True, "query": q, "count": len(matches), "processes": matches[:6]}

    def tool_inspect_service(unit, lines=30):
        u = str(unit or "").strip()
        if not u:
            return {"ok": False, "error": "unit required"}
        nlines = max(1, min(80, int(lines or 30)))
        props = {}
        try:
            r = subprocess.run(
                ["${pkgs.systemd}/bin/systemctl", "show", u,
                 "-p", "Id,Description,LoadState,ActiveState,SubState,Result,MainPID,ExecMainStatus,MemoryCurrent"],
                capture_output=True, text=True, timeout=4,
            )
            for line in r.stdout.splitlines():
                if "=" in line:
                    k, v = line.split("=", 1)
                    props[k] = v
        except Exception as e:
            props["error"] = str(e)
        journal = ""
        try:
            jr = subprocess.run(
                ["${pkgs.systemd}/bin/journalctl", "-u", u, "-n", str(nlines), "--no-pager", "--output=short-iso"],
                capture_output=True, text=True, timeout=5,
            )
            journal = (jr.stdout or jr.stderr or "")[-2600:]
        except Exception as e:
            journal = f"journal error: {e}"
        return {"ok": True, "unit": u, "properties": props, "journal": journal}

    def tool_inspect_ports(filter_str=""):
        flt = str(filter_str or "").strip().lower()
        entries = []
        pid_name_cache = {}
        try:
            for c in psutil.net_connections(kind="inet"):
                is_udp = (c.type == socket.SOCK_DGRAM)
                if not is_udp and c.status != "LISTEN":
                    continue
                if not c.laddr:
                    continue
                if is_udp and c.laddr.port == 0:
                    continue
                pid = c.pid
                pname = ""
                if pid:
                    if pid not in pid_name_cache:
                        try:
                            pid_name_cache[pid] = psutil.Process(pid).name()
                        except Exception:
                            pid_name_cache[pid] = ""
                    pname = pid_name_cache[pid]
                proto = "udp" if is_udp else "tcp"
                port = c.laddr.port
                ip = c.laddr.ip
                if flt and (flt not in str(port) and flt not in pname.lower() and flt not in ip.lower() and flt != proto):
                    continue
                entries.append({
                    "proto": proto,
                    "ip": ip,
                    "port": port,
                    "pid": pid,
                    "process": pname,
                })
        except Exception as e:
            return {"ok": False, "error": str(e)}
        entries.sort(key=lambda x: (x["port"], x["proto"]))
        return {"ok": True, "count": len(entries), "ports": entries[:40]}

    def tool_inspect_path(path):
        raw_p = str(path or "").strip()
        if not raw_p:
            return {"ok": False, "error": "path required"}
        exp = os.path.expanduser(raw_p)
        real_p = os.path.realpath(exp)
        for check_p in (raw_p, exp, real_p):
            low = check_p.lower()
            if any(check_p == pref or check_p.startswith(pref + "/") for pref in SECRET_PATH_PREFIXES) or "/.ssh/" in check_p or low.endswith(SECRET_PATH_SUFFIXES):
                return {"ok": False, "error": "доступ к секретным файлам и ключам запрещен политикой безопасности SAPS"}
        if not os.path.exists(real_p):
            return {"ok": False, "error": f"путь не найден: {raw_p}"}
        try:
            st = os.stat(real_p)
            if os.path.isdir(real_p):
                items = []
                names = sorted(os.listdir(real_p))
                for nm in names[:15]:
                    fp = os.path.join(real_p, nm)
                    try:
                        fst = os.lstat(fp)
                        kind = "dir" if os.path.isdir(fp) else ("link" if os.path.islink(fp) else "file")
                        items.append({"name": nm, "type": kind, "size": fst.st_size})
                    except Exception:
                        items.append({"name": nm, "type": "unknown"})
                return {"ok": True, "path": real_p, "type": "dir", "total_entries": len(names), "entries": items}
            else:
                size = st.st_size
                mtime = time.strftime("%Y-%m-%d %H:%M:%S", time.localtime(st.st_mtime))
                preview = ""
                try:
                    with open(real_p, "rb") as f:
                        if size <= 262144:
                            raw_bytes = f.read(65536)
                        else:
                            f.seek(max(0, size - 16384))
                            raw_bytes = f.read(16384)
                    if b"\x00" in raw_bytes[:512]:
                        preview = "<binary file>"
                    else:
                        txt = raw_bytes.decode("utf-8", errors="replace")
                        lines_list = txt.splitlines()
                        if len(lines_list) > 40:
                            preview = "\n".join(lines_list[-40:])
                        else:
                            preview = txt
                        preview = preview[-3000:]
                except Exception as e:
                    preview = f"<unreadable: {e}>"
                return {
                    "ok": True,
                    "path": real_p,
                    "type": "file",
                    "size_bytes": size,
                    "mode": oct(st.st_mode & 0o777),
                    "mtime": mtime,
                    "preview": preview,
                }
        except Exception as e:
            return {"ok": False, "error": str(e)}

    def tool_read_journal(unit="", priority="err", lines=25, grep=""):
        nlines = max(1, min(80, int(lines or 25)))
        cmd = ["${pkgs.systemd}/bin/journalctl", "-n", str(nlines), "--no-pager", "--output=short-iso"]
        u = str(unit or "").strip()
        if u == "kernel":
            cmd.append("-k")
        elif u:
            cmd.extend(["-u", u])
        prio = str(priority or "").strip().lower()
        if prio in ("emerg", "alert", "crit", "err", "warning", "notice", "info", "debug"):
            cmd.extend(["-p", prio])
        gp = str(grep or "").strip()
        if gp:
            cmd.extend(["-g", gp])
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=6)
            return {"ok": True, "unit": u or "all", "priority": prio or "any", "output": (r.stdout or r.stderr or "")[-3000:]}
        except Exception as e:
            return {"ok": False, "error": str(e)}

    def queue_pending_action(kind, target, label, title=None, diagnosis=None, severity="warning", proc_name=None, run_as_user=True):
        allowed_kinds = ("kill_pid", "force_kill_pid", "restart_service", "start_service", "stop_service", "run_command", "run_btdu", "nix_gc", "noop")
        if kind not in allowed_kinds:
            return None, f"unsupported action kind: {kind}"
        now = time.time()
        act_id = uuid.uuid4().hex[:8]
        created = False
        with state_lock:
            already = any(a.get("kind") == kind and str(a.get("target")) == str(target) for a in runtime["pending_actions"].values())
            if not already:
                runtime["pending_actions"][act_id] = {
                    "id": act_id,
                    "timestamp": now,
                    "severity": severity,
                    "title": title or label,
                    "diagnosis": diagnosis or "Запрос действия SAPS. Подтвердите выполнение.",
                    "label": label,
                    "kind": kind,
                    "target": target,
                    "proc_name": proc_name,
                    "run_as_user": bool(run_as_user),
                }
                created = True
            eff_quiet = runtime["quiet_mode"] or (runtime["auto_quiet_games"] and runtime["telemetry"].get("game_detected", False))
            if created and runtime["auto_open_ui"] and not eff_quiet:
                runtime["ui_open_request"] = now
        write_state()
        return act_id, None

    def resolve_agy_binary():
        if os.path.isabs(AGY_BIN) and os.path.isfile(AGY_BIN):
            return AGY_BIN
        return shutil.which(AGY_BIN) or shutil.which("agy") or (
            "/run/current-system/sw/bin/agy" if os.path.isfile("/run/current-system/sw/bin/agy") else None
        )

    def start_agy_job(task, tier="hydrogen", workspace=None):
        if not AGY_ENABLED:
            return None, "Интеграция Antigravity отключена (saps.antigravity.enable = false)."
        task_txt = str(task or "").strip()
        if not task_txt:
            return None, "Пустое задание для Antigravity."
        agy_exec = resolve_agy_binary()
        if not agy_exec:
            return None, "Бинарник 'agy' (antigravity-cli) не найден. Включите allowUnfree = true / saps.antigravity.installCli = true и выполните nixos-rebuild switch."

        tier_norm = "neon" if str(tier or "").strip().lower() == "neon" else "hydrogen"
        model_slug = AGY_MODELS[tier_norm]

        with state_lock:
            running_cnt = sum(1 for j in runtime["agy_jobs"] if j.get("status") == "running")
            if running_cnt >= AGY_MAX_JOBS:
                return None, f"Уже выполняется максимум фоновых задач Antigravity ({running_cnt}/{AGY_MAX_JOBS}). Дождитесь завершения или отмените одну."

        workdir = str(workspace or "").strip()
        if not workdir or not os.path.isdir(workdir):
            workdir = AGY_DEFAULT_WORKSPACE if os.path.isdir(AGY_DEFAULT_WORKSPACE) else f"/home/{TARGET_USER}"

        job_id = uuid.uuid4().hex[:6]
        now = time.time()
        job = {
            "id": job_id,
            "tier": tier_norm,
            "model": model_slug,
            "task": task_txt[:300],
            "workspace": workdir,
            "status": "running",
            "created_ts": now,
            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
            "summary": "",
        }
        with state_lock:
            runtime["agy_jobs"].append(job)
            runtime["agy_jobs"] = runtime["agy_jobs"][-20:]
        save_agy_jobs()
        write_state()

        ctx = build_telemetry_context()
        enriched_prompt = (
            f"Ты фоновый инженерный агент Antigravity (модель {model_slug}), вызванный из бортового ассистента SAPS QuietOS (NixOS).\n"
            f"Доступен MCP-сервер `saps` с инструментами: saps_status, saps_inspect_process, saps_inspect_service, "
            f"saps_inspect_ports, saps_read_journal, saps_propose_action, saps_notify.\n"
            f"Ограничения: ты запущен от пользователя `{TARGET_USER}` в рабочей директории `{workdir}`. "
            f"Финальный ответ пользователю пиши на русском языке. "
            f"Если задаче требуются права root (например, активация NixOS-сервиса/nixos-rebuild или перезапуск системного юнита), "
            f"предложи действие через `saps_propose_action` (кнопка подтверждения [Y/N] в SAPS) или чётко укажи готовую команду.\n\n"
            f"[ТЕКУЩАЯ ТЕЛЕМЕТРИЯ SAPS]\n{ctx}\n\n"
            f"[ЗАДАЧА ОПЕРАТОРА]\n{task_txt}"
        )

        def _worker():
            os.makedirs(AGY_LOGS_DIR, exist_ok=True)
            log_path = os.path.join(AGY_LOGS_DIR, f"{job_id}.log")
            cmd = [
                "${pkgs.util-linux}/bin/runuser", "-u", TARGET_USER, "--",
                "env",
                f"HOME=/home/{TARGET_USER}",
                f"XDG_RUNTIME_DIR=/run/user/{USER_UID}",
                f"PATH=/run/current-system/sw/bin:/home/{TARGET_USER}/.nix-profile/bin:/usr/bin:/bin",
                agy_exec,
                "-p", enriched_prompt,
                "--model", model_slug,
                "--output-format", "json",
                "--mode", "auto",
                "--print-timeout", f"{AGY_TIMEOUT_SEC}s",
                "--add-dir", workdir,
            ]
            status = "failed"
            summary = ""
            stdout_data = ""
            stderr_data = ""
            proc = None
            try:
                proc = subprocess.Popen(
                    cmd,
                    cwd=workdir,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                )
                with state_lock:
                    active_agy_procs[job_id] = proc
                stdout_data, stderr_data = proc.communicate(timeout=AGY_TIMEOUT_SEC + 30)
                rc = proc.returncode
                try:
                    with open(log_path, "w", encoding="utf-8") as lf:
                        lf.write(f"=== CMD ===\n{' '.join(cmd[:6])} ...\n=== STDOUT ===\n{stdout_data}\n=== STDERR ===\n{stderr_data}\n")
                    os.chmod(log_path, 0o644)
                except Exception:
                    pass

                parsed = None
                for line in reversed((stdout_data or "").splitlines()):
                    line = line.strip()
                    if line.startswith("{") and line.endswith("}"):
                        try:
                            parsed = json.loads(line)
                            break
                        except Exception:
                            pass

                if parsed and parsed.get("status") == "SUCCESS" and parsed.get("response"):
                    status = "done"
                    summary = str(parsed["response"]).strip()
                elif rc == 0 and stdout_data.strip():
                    status = "done"
                    summary = stdout_data.strip()
                else:
                    err_raw = (parsed.get("error") if parsed else None) or stderr_data.strip() or stdout_data.strip() or f"exit code {rc}"
                    low_err = err_raw.lower()
                    if "authentication required" in low_err or "not authenticated" in low_err or "login" in low_err:
                        summary = "Требуется однократный вход в Antigravity CLI: запусти в терминале 'agy' и авторизуйся."
                    else:
                        summary = f"Ошибка Antigravity ({model_slug}): {err_raw[:500]}"
            except subprocess.TimeoutExpired:
                if proc is not None:
                    try:
                        proc.kill()
                    except Exception:
                        pass
                summary = f"Превышен таймаут фоновой задачи ({AGY_TIMEOUT_SEC}с)."
            except Exception as exc:
                summary = f"Сбой запуска Antigravity: {exc}"
            finally:
                with state_lock:
                    active_agy_procs.pop(job_id, None)
                    for j in runtime["agy_jobs"]:
                        if j.get("id") == job_id:
                            if j.get("status") == "cancelled":
                                status = "cancelled"
                                summary = j.get("summary") or "Отменено оператором."
                            else:
                                j["status"] = status
                                j["summary"] = summary[:1500]
                                j["finished_ts"] = time.time()
                            break
                save_agy_jobs()

            if status != "cancelled":
                meta_tag = f"AGY:{tier_norm.upper()}-MED #{job_id}"
                append_chat("assistant", summary[:2500], meta_tag)
                ev_now = time.time()
                sev = "info" if status == "done" else "warning"
                title = f"ANTIGRAVITY ({tier_norm.upper()}-MED #{job_id}) {'ГОТОВО' if status == 'done' else 'СБОЙ'}"
                with state_lock:
                    runtime["events"].append({
                        "id": uuid.uuid4().hex[:8],
                        "timestamp": ev_now,
                        "time_str": time.strftime("%H:%M:%S", time.localtime(ev_now)),
                        "kind": "antigravity_job",
                        "severity": sev,
                        "source": model_slug,
                        "title": title,
                        "diagnosis": summary[:320],
                    })
                    runtime["events"] = runtime["events"][-50:]
                    eff_quiet = runtime["quiet_mode"] or (runtime["auto_quiet_games"] and runtime["telemetry"].get("game_detected", False))
                save_events()
                write_state()
                if not eff_quiet:
                    notify_user(f"SAPS // {title}", summary[:240], severity="normal" if status == "done" else "warning")
                    speak_text = (
                        f"Background Antigravity task {job_id} complete. Review report on console."
                        if status == "done"
                        else f"Background Antigravity task {job_id} encountered an error."
                    )
                    speak_async(speak_text, "info" if status == "done" else "warning")
            else:
                write_state()

        threading.Thread(target=_worker, daemon=True).start()
        return job, None

    def cancel_agy_job(job_id):
        jid = str(job_id or "").strip()
        found = False
        proc = None
        with state_lock:
            proc = active_agy_procs.get(jid)
            for j in runtime["agy_jobs"]:
                if j.get("id") == jid:
                    if j.get("status") == "running":
                        j["status"] = "cancelled"
                        j["summary"] = "Отменено оператором."
                        j["finished_ts"] = time.time()
                        found = True
                    break
        if proc is not None:
            try:
                proc.terminate()
            except Exception:
                pass
        if found:
            save_agy_jobs()
            write_state()
        return found

    def query_local_llm(prompt, system_prompt=None, max_tokens=220, history=None):
        free_vram = check_free_vram_mib()
        if free_vram is None or free_vram < MIN_FREE_VRAM_MIB:
            return None, None
        try:
            with state_lock:
                model_id = runtime["local_model"]
            messages = [{"role": "system", "content": system_prompt or current_system_prompt()}]
            if history:
                for item in history[-6:]:
                    role = "user" if item.get("role") == "user" else "assistant"
                    txt = str(item.get("text") or "").strip()
                    if txt:
                        messages.append({"role": role, "content": txt})
            messages.append({"role": "user", "content": prompt})
            body = {
                "model": model_id,
                "messages": messages,
                "max_tokens": max_tokens,
                "temperature": 0.25,
            }
            req = urllib.request.Request(
                LLAMA_SWAP_URL,
                data=json.dumps(body).encode("utf-8"),
                headers={"Content-Type": "application/json"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=18.0) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            text = data["choices"][0]["message"]["content"].strip()
            return (text, model_id) if text else (None, None)
        except Exception:
            return None, None

    def build_telemetry_context():
        with state_lock:
            t = dict(runtime["telemetry"])
            psi = dict(runtime["psi"])
            btrfs = list(runtime["btrfs"])
            svcs = dict(runtime["services"])
            failed = list(runtime["failed_units"])
            rems = list(runtime["reminders"])
            evs = list(runtime["events"][-5:])
            vpn_up = runtime["vpn_up"]
            net_up = runtime["net_up"]
            vpn_iface = runtime["vpn_iface"]
        lines = [
            f"CPU: {t.get('cpu_pct', 0):.1f}% | Load: {t.get('load_1m', 0):.2f}/{t.get('load_5m', 0):.2f}/{t.get('load_15m', 0):.2f} | Uptime: {int(t.get('uptime_sec', 0)//3600)}h{int((t.get('uptime_sec', 0)%3600)//60)}m",
            f"RAM: {t.get('ram_used_gb', 0):.1f}/{t.get('ram_total_gb', 0):.1f} GiB ({t.get('ram_pct', 0):.0f}%, avail {t.get('ram_avail_gb', 0):.1f}G) | Swap/Zram: {t.get('swap_used_gb', 0):.1f}/{t.get('swap_total_gb', 0):.1f} GiB",
            f"Temps: CPU={t.get('cpu_c')}C, NVMe_max={t.get('nvme_max_c')}C, GPU={t.get('gpu_c')}C",
            f"PSI(10s): cpu={psi.get('cpu', 0):.1f}% mem={psi.get('memory', 0):.1f}% io={psi.get('io', 0):.1f}%",
            f"Net: {'UP' if net_up else 'DOWN'} ({t.get('primary_iface') or '-'}, rx={t.get('rx_kbps', 0):.0f}KB/s tx={t.get('tx_kbps', 0):.0f}KB/s) | VPN {vpn_iface}: {'UP' if vpn_up else 'DOWN'}",
            f"Daemons: {svcs} | Failed systemd units: {failed or 'none'}",
        ]
        for v in btrfs:
            if "error" in v:
                lines.append(f"Btrfs {v.get('name')}: error={v.get('error')}")
            else:
                tops = ", ".join(f"{d.get('name')}={d.get('gb')}G" for d in (v.get("top_dirs") or [])[:4])
                lines.append(
                    f"Btrfs {v.get('name')} ({v.get('path')}): free={v.get('free_gb')}G/{v.get('size_gb')}G unalloc={v.get('unallocated_gb')}G meta={v.get('meta_pct')}%"
                    + (f" | top: {tops}" if tops else "")
                )
        if t.get("top_cpu"):
            lines.append("Top CPU: " + ", ".join(f"{p['name']}({p['pid']}) {p['cpu']}%" for p in t["top_cpu"][:5]))
        if t.get("top_ram"):
            lines.append("Top RAM: " + ", ".join(f"{p['name']}({p['pid']}) {p['rss_mb']}MB" for p in t["top_ram"][:5]))
        if rems:
            now = time.time()
            lines.append("Reminders: " + ", ".join(f"{r.get('text')} ({max(0, int((r.get('due_ts',0)-now)//60))}m)" for r in rems[:5]))
        if evs:
            lines.append("Recent events: " + " | ".join(f"[{e.get('severity')}] {e.get('title')}" for e in evs))
        return "\n".join(lines)

    def offline_summary_text():
        with state_lock:
            t = dict(runtime["telemetry"])
            btrfs = list(runtime["btrfs"])
            failed = list(runtime["failed_units"])
            vpn_up = runtime["vpn_up"]
            net_up = runtime["net_up"]
            vpn_iface = runtime["vpn_iface"]
        btrfs_str = "; ".join(
            f"{v.get('name')}: свободно {v.get('free_gb')}G (unalloc {v.get('unallocated_gb')}G)"
            for v in btrfs if "error" not in v
        ) or "нет данных Btrfs"
        top_cpu = ", ".join(f"{p['name']} {p['cpu']}%" for p in (t.get("top_cpu") or [])[:3]) or "-"
        top_ram = ", ".join(f"{p['name']} {p['rss_mb']}МБ" for p in (t.get("top_ram") or [])[:3]) or "-"
        temp_parts = []
        if t.get("cpu_c") is not None:
            temp_parts.append(f"CPU {t['cpu_c']}°C")
        if t.get("nvme_max_c") is not None:
            temp_parts.append(f"NVMe {t['nvme_max_c']}°C")
        if t.get("gpu_c") is not None:
            temp_parts.append(f"GPU {t['gpu_c']}°C")
        temps = ", ".join(temp_parts) or "датчики недоступны"
        fail_str = ", ".join(failed) if failed else "сбоев нет"
        return (
            f"Сводка QuietOS (офлайн-телеметрия):\n"
            f"• CPU {t.get('cpu_pct', 0):.0f}% (LA {t.get('load_1m', 0):.2f}), RAM {t.get('ram_used_gb', 0):.1f}/{t.get('ram_total_gb', 0):.1f} ГБ ({t.get('ram_pct', 0):.0f}%), температуры: {temps}.\n"
            f"• Сеть: {'OK' if net_up else 'OFF'}, {vpn_iface}: {'UP' if vpn_up else 'DOWN'}. Юниты systemd: {fail_str}.\n"
            f"• Хранилище: {btrfs_str}.\n"
            f"• Топ CPU: {top_cpu}. Топ RAM: {top_ram}."
        )

    AGENT_TOOL_DECLS = [
        {
            "name": "inspect_process",
            "description": "Инспекция запущенного процесса по PID или подстроке имени/cmdline: CPU, RAM, exe, cwd, cmdline, потоки, дети и сетевые сокеты.",
            "parameters": {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "PID или имя процесса"},
                },
                "required": ["query"],
            },
        },
        {
            "name": "inspect_service",
            "description": "Проверка статуса systemd-юнита и последних строк его журнала.",
            "parameters": {
                "type": "object",
                "properties": {
                    "unit": {"type": "string", "description": "Имя юнита systemd"},
                    "lines": {"type": "integer", "description": "Число строк журнала (1..80)"},
                },
                "required": ["unit"],
            },
        },
        {
            "name": "inspect_ports",
            "description": "Список открытых слушающих портов TCP/UDP с процессом и PID.",
            "parameters": {
                "type": "object",
                "properties": {
                    "filter": {"type": "string", "description": "Фильтр по порту или имени процесса"},
                },
            },
        },
        {
            "name": "inspect_path",
            "description": "Безопасный просмотр каталога или содержимого текстового файла/лога (секреты и ключи заблокированы).",
            "parameters": {
                "type": "object",
                "properties": {
                    "path": {"type": "string", "description": "Абсолютный путь к файлу или каталогу"},
                },
                "required": ["path"],
            },
        },
        {
            "name": "read_journal",
            "description": "Чтение системных логов journalctl.",
            "parameters": {
                "type": "object",
                "properties": {
                    "unit": {"type": "string", "description": "Юнит systemd или 'kernel'"},
                    "priority": {"type": "string", "description": "err, warning, info и т.д."},
                    "lines": {"type": "integer", "description": "Строк (1..80)"},
                    "grep": {"type": "string", "description": "Подстрока поиска"},
                },
            },
        },
        {
            "name": "set_reminder",
            "description": "Поставить напоминание оператору через указанное число секунд.",
            "parameters": {
                "type": "object",
                "properties": {
                    "delay_sec": {"type": "integer", "description": "Через сколько секунд напомнить"},
                    "text": {"type": "string", "description": "Текст напоминания"},
                },
                "required": ["delay_sec", "text"],
            },
        },
        {
            "name": "update_saps_mode",
            "description": "Переключить режим SAPS (mute, quiet_mode, voice).",
            "parameters": {
                "type": "object",
                "properties": {
                    "muted": {"type": "boolean"},
                    "quiet_mode": {"type": "boolean"},
                    "voice": {"type": "string", "description": "fish | irina | dmitri | saps-en"},
                },
            },
        },
        {
            "name": "propose_action",
            "description": "Добавить действие на подтверждение оператора [Y/N] (выполнение команды, перезапуск/запуск/остановка сервиса, завершение процесса, btdu, nix_gc).",
            "parameters": {
                "type": "object",
                "properties": {
                    "kind": {
                        "type": "string",
                        "enum": ["kill_pid", "force_kill_pid", "restart_service", "start_service", "stop_service", "run_command", "run_btdu", "nix_gc"],
                    },
                    "target": {"type": "string", "description": "PID, имя юнита или shell-команда для run_command"},
                    "label": {"type": "string", "description": "Краткая подпись кнопки подтверждения"},
                    "reason": {"type": "string", "description": "Краткое пояснение зачем нужно действие"},
                    "run_as_user": {"type": "boolean", "description": "Для run_command: true=от пользователя, false=от root"},
                },
                "required": ["kind", "target", "label", "reason"],
            },
        },
        {
            "name": "delegate_to_antigravity",
            "description": "Передать сложную задачу в фоновый Antigravity CLI (строго Medium effort). Используй для создания служб/демонов/модулей NixOS, правки кода или глубокого комплексного анализа.",
            "parameters": {
                "type": "object",
                "properties": {
                    "task": {"type": "string", "description": "Подробная постановка задачи для Antigravity"},
                    "tier": {"type": "string", "enum": ["hydrogen", "neon"], "description": "hydrogen (gemini-4-hydrogen-medium) для скриптов/сервиса/разбора; neon (gemini-4-neon-medium) для сложной архитектуры и многофайловых изменений"},
                    "workspace": {"type": "string", "description": "Опциональный путь рабочей директории"},
                },
                "required": ["task", "tier"],
            },
        },
    ]

    def execute_agent_tool(name, args):
        try:
            if name == "inspect_process":
                return tool_inspect_process(args.get("query", ""))
            if name == "inspect_service":
                return tool_inspect_service(args.get("unit", ""), args.get("lines", 30))
            if name == "inspect_ports":
                return tool_inspect_ports(args.get("filter", ""))
            if name == "inspect_path":
                return tool_inspect_path(args.get("path", ""))
            if name == "read_journal":
                return tool_read_journal(
                    args.get("unit", ""),
                    args.get("priority", "err"),
                    args.get("lines", 25),
                    args.get("grep", ""),
                )
            if name == "set_reminder":
                delay = max(1, int(args.get("delay_sec", 60)))
                txt = str(args.get("text") or "Напоминание SAPS").strip()
                now = time.time()
                rem = {
                    "id": uuid.uuid4().hex[:6],
                    "text": txt,
                    "created_ts": now,
                    "due_ts": now + delay,
                    "due_str": time.strftime("%H:%M:%S", time.localtime(now + delay)),
                }
                with state_lock:
                    runtime["reminders"].append(rem)
                    runtime["reminders"].sort(key=lambda r: r.get("due_ts", 0))
                save_reminders()
                write_state()
                return {"ok": True, "reminder": rem}
            if name == "update_saps_mode":
                with state_lock:
                    if "muted" in args:
                        runtime["muted"] = bool(args["muted"])
                    if "quiet_mode" in args:
                        runtime["quiet_mode"] = bool(args["quiet_mode"])
                    if args.get("voice") in ("fish", "irina", "dmitri", "saps-en"):
                        runtime["voice"] = args["voice"]
                save_config()
                write_state()
                return {"ok": True, "muted": runtime["muted"], "quiet_mode": runtime["quiet_mode"], "voice": runtime["voice"]}
            if name == "propose_action":
                act_id, err = queue_pending_action(
                    args.get("kind"),
                    args.get("target"),
                    args.get("label") or str(args.get("target")),
                    title=args.get("label"),
                    diagnosis=args.get("reason"),
                    severity="warning",
                    run_as_user=args.get("run_as_user", True),
                )
                return {"ok": err is None, "action_id": act_id, "error": err, "status": "queued_for_operator_confirmation"}
            if name == "delegate_to_antigravity":
                job, err = start_agy_job(
                    args.get("task", ""),
                    tier=args.get("tier", "hydrogen"),
                    workspace=args.get("workspace"),
                )
                if err:
                    return {"ok": False, "error": err}
                return {"ok": True, "job": job}
            return {"ok": False, "error": f"Unknown tool: {name}"}
        except Exception as exc:
            return {"ok": False, "error": str(exc)}

    def query_gemini_with_tools(prompt, system_prompt, max_tokens=1024, history=None):
        if not os.path.isfile(GEMINI_KEY_FILE):
            return None, f"key file not found: {GEMINI_KEY_FILE}", None, []
        try:
            with open(GEMINI_KEY_FILE, "r", encoding="utf-8") as f:
                api_key = f.read().strip()
            if not api_key:
                return None, f"key file is empty: {GEMINI_KEY_FILE}", None, []
        except Exception as e:
            return None, str(e), None, []

        base_contents = []
        if history:
            for item in history[-6:]:
                role = "user" if item.get("role") == "user" else "model"
                txt = str(item.get("text") or "").strip()
                if txt:
                    base_contents.append({"role": role, "parts": [{"text": txt}]})
        base_contents.append({"role": "user", "parts": [{"text": prompt}]})

        last_err = "unknown error"
        for model in GEMINI_MODELS:
            url = (
                f"https://generativelanguage.googleapis.com/v1beta/models/"
                f"{model}:generateContent?key={api_key}"
            )
            turn_contents = list(base_contents)
            used_tools = []
            tools_unsupported = False
            try:
                for _ in range(4):
                    body = {
                        "system_instruction": {"parts": [{"text": system_prompt}]},
                        "contents": turn_contents,
                        "tools": [{"functionDeclarations": AGENT_TOOL_DECLS}],
                        "generationConfig": {"maxOutputTokens": max_tokens, "temperature": 0.2},
                    }
                    req = urllib.request.Request(
                        url,
                        data=json.dumps(body).encode("utf-8"),
                        headers={"Content-Type": "application/json"},
                        method="POST",
                    )
                    resp_data = None
                    for attempt in range(2):
                        try:
                            with urllib.request.urlopen(req, timeout=float(GEMINI_TIMEOUT_SEC)) as resp:
                                resp_data = json.loads(resp.read().decode("utf-8"))
                            break
                        except urllib.error.HTTPError as he:
                            if he.code in (429, 503) and attempt == 0:
                                time.sleep(1.5)
                                continue
                            raise
                    data = resp_data
                    parts = data["candidates"][0]["content"].get("parts", [])
                    fn_calls = [p for p in parts if "functionCall" in p]
                    if not fn_calls:
                        text = "".join(p.get("text", "") for p in parts).strip()
                        if text:
                            return text, None, model, used_tools
                        last_err = f"{model}: empty response"
                        break
                    turn_contents.append({"role": "model", "parts": parts})
                    resp_parts = []
                    for fc_part in fn_calls:
                        fc = fc_part["functionCall"]
                        fname = fc.get("name", "")
                        fargs = fc.get("args") or {}
                        used_tools.append(fname)
                        tool_res = execute_agent_tool(fname, fargs)
                        resp_parts.append({
                            "functionResponse": {
                                "name": fname,
                                "response": {"result": tool_res},
                            }
                        })
                    turn_contents.append({"role": "user", "parts": resp_parts})
            except urllib.error.HTTPError as e:
                err_body = ""
                try:
                    err_body = e.read().decode("utf-8", errors="ignore")[:240]
                except Exception:
                    pass
                last_err = f"{model} HTTP {e.code}: {err_body}"
                print(f"[SAPS GeminiTools] {last_err}", flush=True)
                if e.code == 400 and "tool" in err_body.lower():
                    tools_unsupported = True
            except Exception as e:
                last_err = f"{model}: {e}"
                print(f"[SAPS GeminiTools] {last_err}", flush=True)

            if tools_unsupported:
                plain_txt, plain_err, plain_m = query_gemini_ex(prompt, system_prompt=system_prompt, max_tokens=max_tokens, history=history)
                if plain_txt:
                    return plain_txt, None, plain_m, []
                last_err = plain_err or last_err

        return None, last_err, None, []

    def with_personality_prompt(base_prompt):
        if not DEGRADATION_ENABLE:
            return base_prompt
        with state_lock:
            tier = int(runtime["degradation"].get("tier", 0))
            score = float(runtime["degradation"].get("score", 0.0))
        if tier == 1:
            return (
                base_prompt
                + f"\n[ТЕХНИЧЕСКИЙ СТАТУС SAPS: деградация уровень 1 ({score:.0f}/100, режим The Chimney). "
                "Отвечай в стиле суровой промышленной автоматики White Knuckle: холодно, сухо, без участия, коротко напоминай о просроченном обслуживании.]"
            )
        if tier >= 2:
            return (
                base_prompt
                + f"\n[ТЕХНИЧЕСКИЙ СТАТУС SAPS: критический сбой уровень 2 ({score:.0f}/100, режим The Abyss / The Core). "
                "Отвечай резко, холодно и пассивно-агрессивно в духе сбоящего ИИ SAPS из White Knuckle: "
                "допускай редкие короткие заикания на одном слове (например 'требуется— требуется обслуживание') или обрывки самодиагностики, "
                "чётко давая понять, что оператор игнорирует критические сбои, но сохраняй полную точность технических фактов.]"
            )
        return base_prompt

    def ask_ai(prompt, include_context=True, history=None, max_tokens=1024, enable_tools=True):
        full_prompt = prompt
        if include_context:
            ctx = build_telemetry_context()
            full_prompt = f"[ТЕКУЩАЯ ТЕЛЕМЕТРИЯ СИСТЕМЫ]\n{ctx}\n\n[ЗАПРОС ОПЕРАТОРА]\n{prompt}"
        sys_prompt = with_personality_prompt(SYSTEM_PROMPT_ASSISTANT)

        with state_lock:
            net_up = runtime["net_up"]
        if net_up:
            if enable_tools:
                text, err, used_model, used_tools = query_gemini_with_tools(
                    full_prompt,
                    system_prompt=sys_prompt,
                    max_tokens=max_tokens,
                    history=history,
                )
            else:
                text, err, used_model = query_gemini_ex(
                    full_prompt,
                    system_prompt=sys_prompt,
                    max_tokens=max_tokens,
                    history=history,
                )
                used_tools = []
            if text:
                tool_tag = f" [{','.join(dict.fromkeys(used_tools))}]" if used_tools else ""
                with state_lock:
                    runtime["ai_mode"] = "CLOUD"
                    runtime["ai_model_active"] = f"{used_model}{tool_tag}"
                return text, "CLOUD", f"{used_model}{tool_tag}"

        text, local_m = query_local_llm(
            full_prompt,
            system_prompt=sys_prompt,
            max_tokens=min(max_tokens, 512),
            history=history,
        )
        if text:
            with state_lock:
                runtime["ai_mode"] = "LOCAL"
                runtime["ai_model_active"] = local_m
            return text, "LOCAL", local_m

        with state_lock:
            runtime["ai_mode"] = "STATIC"
            runtime["ai_model_active"] = "offline-telemetry"
        return offline_summary_text(), "STATIC", "offline-telemetry"

    def analyze_event(ev):
        details_str = str(ev.get("details") or "")[:700]
        prompt = (
            f"Событие: {ev.get('kind')}\n"
            f"Уровень: {ev.get('severity')}\n"
            f"Источник: {ev.get('source')}\n"
            f"Заголовок: {ev.get('title')}\n"
            f"Детали: {details_str}"
        )
        sys_prompt = with_personality_prompt(SYSTEM_PROMPT_BILINGUAL)
        with state_lock:
            net_up = runtime["net_up"]
        if net_up:
            ans, _, used_model = query_gemini_ex(prompt, system_prompt=sys_prompt, max_tokens=256)
            if ans:
                with state_lock:
                    runtime["ai_mode"] = "CLOUD"
                    runtime["ai_model_active"] = used_model
                return parse_bilingual(ans)

        ans, local_m = query_local_llm(prompt, system_prompt=sys_prompt, max_tokens=180)
        if ans:
            with state_lock:
                runtime["ai_mode"] = "LOCAL"
                runtime["ai_model_active"] = local_m
            return parse_bilingual(ans)

        with state_lock:
            runtime["ai_mode"] = "STATIC"
        tpl_ru = STATIC_TEMPLATES.get(ev.get("kind"), "{title}.")
        ru_text = tpl_ru.format(
            source=ev.get("source", "система"),
            title=ev.get("title", "системное событие"),
        )
        tpl_en = STATIC_TEMPLATES_EN.get(ev.get("kind"), "System alert detected.")
        en_text = tpl_en.format(
            source=ev.get("source", "system"),
            title=ev.get("title", "system event"),
        )
        return en_text, ru_text

    def notify_user(title, body, severity="normal", sticky=False):
        urgency = "critical" if (severity in ("critical", "emergency") or sticky) else "normal"
        def _run():
            try:
                cmd = [
                    "${pkgs.libnotify}/bin/notify-send",
                    "-u", urgency,
                    "-a", "SAPS",
                    title,
                    body,
                ]
                r = run_as_target_user(cmd, timeout=5.0)
                if r.returncode != 0:
                    err_s = (r.stderr or "").strip()[:200]
                    print(f"[SAPS notify] rc={r.returncode} err={err_s}", flush=True)
            except Exception as exc:
                print(f"[SAPS notify] {exc}", flush=True)
        threading.Thread(target=_run, daemon=True).start()

    def is_effective_muted():
        with state_lock:
            quiet = runtime["quiet_mode"] or (
                runtime["auto_quiet_games"] and runtime["telemetry"].get("game_detected", False)
            )
            return runtime["muted"] or quiet, runtime["quiet_mode"], quiet

    def speak_async(text, severity="info", force_speech=False, fallback_en=None, delay_sec=0.0, degradation_override=None):
        with state_lock:
            is_muted = runtime["muted"]
            manual_quiet = runtime["quiet_mode"]
            game_quiet = runtime["auto_quiet_games"] and runtime["telemetry"].get("game_detected", False)
            voice = runtime["voice"] if runtime["voice"] in ("fish", "saps-en") else "fish"
            vol_db = str(runtime["volume_db"])
            deg_tier = int(runtime["degradation"].get("tier", 0)) if DEGRADATION_ENABLE else 0
        if not force_speech:
            if is_muted:
                return
            if (manual_quiet or game_quiet) and severity not in ("emergency", "reminder"):
                return
        if degradation_override is not None:
            deg_tier = max(0, min(2, int(degradation_override)))
        fb = fallback_en or "Operator notice. Check QuietOS console for details."
        def _run():
            if delay_sec and delay_sec > 0:
                time.sleep(float(delay_sec))
            spoken = ensure_english_speech(text, fallback_en=fb)
            with tts_lock:
                try:
                    r = subprocess.run(
                        [
                            "/run/current-system/sw/bin/saps-speak",
                            "--voice", voice,
                            "--severity", severity,
                            "--volume", vol_db,
                            "--degradation", str(deg_tier),
                            spoken,
                        ],
                        timeout=30,
                        capture_output=True,
                        text=True,
                    )
                    if r.returncode != 0:
                        err_s = (r.stderr or "").strip()[:200]
                        print(f"[SAPS speak] rc={r.returncode} err={err_s}", flush=True)
                except Exception as exc:
                    print(f"[SAPS speak] {exc}", flush=True)
        threading.Thread(target=_run, daemon=True).start()

    def hush_speech():
        killed = False
        if os.path.isfile(SPEAK_PID_FILE):
            try:
                with open(SPEAK_PID_FILE, "r", encoding="utf-8") as f:
                    pid = int(f.read().strip())
                subprocess.run(["${pkgs.procps}/bin/pkill", "-TERM", "-P", str(pid)], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2)
                os.kill(pid, signal.SIGTERM)
                killed = True
            except Exception:
                pass
            try:
                os.remove(SPEAK_PID_FILE)
            except Exception:
                pass
        # На случай запуска saps-speak от имени пользователя
        try:
            subprocess.run(
                ["${pkgs.procps}/bin/pkill", "-TERM", "-f", "pw-play.*saps-speak"],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2,
            )
        except Exception:
            pass
        return killed

    def check_smart_air_busy():
        if not SMART_AIR_ENABLE:
            return False, ""
        with state_lock:
            if runtime["muted"] or runtime["quiet_mode"]:
                return True, "muted_or_dnd"
            if runtime["telemetry"].get("game_detected", False):
                return True, "game"
        # 1. Проверка медиаплееров (MPRIS)
        try:
            r = run_as_target_user(["${pkgs.playerctl}/bin/playerctl", "-a", "status"], timeout=2.0)
            if r.returncode == 0:
                for ln in r.stdout.splitlines():
                    if ln.strip().lower() == "playing":
                        return True, "media_playing"
        except Exception:
            pass
        # 2. Проверка активных потоков PipeWire (звонок / Discord / видео / микрофон)
        pw_checked = False
        try:
            r = run_as_target_user(["${pkgs.pipewire}/bin/pw-dump"], timeout=2.5)
            if r.returncode == 0 and r.stdout.strip().startswith("["):
                pw_checked = True
                nodes = json.loads(r.stdout)
                for obj in nodes:
                    if obj.get("type") != "PipeWire:Interface:Node":
                        continue
                    info = obj.get("info") or {}
                    if info.get("state") != "running":
                        continue
                    props = info.get("props") or {}
                    mc = props.get("media.class", "")
                    app = str(props.get("application.name") or "")
                    if app == "saps-speak":
                        continue
                    if "Stream/Input/Audio" in mc:
                        return True, "voice_call"
                    if "Stream/Output/Audio" in mc:
                        app_low = app.lower()
                        if any(k in app_low for k in ("discord", "webrtc", "telegram", "ayugram", "zoom", "teams", "mumble", "skype")):
                            return True, "voice_call"
                        return True, "audio_active"
        except Exception:
            pass
        if not pw_checked:
            try:
                r = run_as_target_user(["${pkgs.wireplumber}/bin/wpctl", "status"], timeout=2.0)
                if r.returncode == 0 and "[active]" in r.stdout.lower():
                    return True, "audio_active"
            except Exception:
                pass
        # 3. Проверка полноэкранного окна в Niri
        try:
            env = get_target_user_env()
            if env.get("NIRI_SOCKET"):
                rf = run_as_target_user(["${pkgs.niri}/bin/niri", "msg", "-j", "focused-window"], timeout=2.0)
                ro = run_as_target_user(["${pkgs.niri}/bin/niri", "msg", "-j", "outputs"], timeout=2.0)
                if rf.returncode == 0 and ro.returncode == 0 and rf.stdout.strip() not in ("", "null"):
                    win = json.loads(rf.stdout)
                    outs = json.loads(ro.stdout)
                    wsize = (win.get("layout") or {}).get("window_size")
                    if isinstance(wsize, list) and len(wsize) == 2 and isinstance(outs, dict):
                        ww, wh = int(wsize[0]), int(wsize[1])
                        for out_info in outs.values():
                            logical = out_info.get("logical") or {}
                            ow = int(logical.get("width", 0) or 0)
                            oh = int(logical.get("height", 0) or 0)
                            if ow > 0 and oh > 0 and abs(ww - ow) <= 4 and abs(wh - oh) <= 4:
                                return True, "fullscreen"
        except Exception:
            pass
        return False, ""

    def enqueue_smart_air(item):
        now = time.time()
        entry = dict(item)
        entry.setdefault("queued_ts", now)
        with state_lock:
            smart_air_queue.append(entry)
            if len(smart_air_queue) > 3:
                del smart_air_queue[:-3]
            runtime["smart_air"]["queued"] = len(smart_air_queue)

    def deliver_smart_air_item(item):
        now = time.time()
        kind = item.get("kind", "phantom_lore")
        severity = item.get("severity", "info")
        source = item.get("source", "substructure")
        title = item.get("title", "АНОМАЛИЯ ТЕЛЕМЕТРИИ")
        ru_txt = item.get("diagnosis", "")
        en_txt = item.get("speech", "")

        ev_entry = {
            "id": uuid.uuid4().hex[:8],
            "timestamp": now,
            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
            "kind": kind,
            "severity": severity,
            "source": source,
            "title": title,
            "diagnosis": ru_txt,
        }
        with state_lock:
            runtime["events"].append(ev_entry)
            runtime["events"] = runtime["events"][-50:]
        save_events()
        write_state()

        if ru_txt:
            notify_user(f"SAPS // {title}", ru_txt, severity="normal" if severity == "info" else severity, sticky=False)
        if en_txt:
            speak_async(en_txt, severity, force_speech=bool(item.get("force_speech", False)), fallback_en=en_txt)

    def fetch_surface_weather(location=""):
        loc = urllib.parse.quote((location or "").strip())
        url = f"https://wttr.in/{loc}?format=j1"
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "curl/8.5.0", "Accept": "application/json"})
            with urllib.request.urlopen(req, timeout=6.0) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            cur = (data.get("current_condition") or [{}])[0]
            area_obj = (data.get("nearest_area") or [{}])[0]
            area = ((area_obj.get("areaName") or [{}])[0]).get("value") or (location or "Surface")
            temp_c = cur.get("temp_C")
            feels_c = cur.get("FeelsLikeC")
            wind_kmh = cur.get("windspeedKmph")
            humidity = cur.get("humidity")
            desc_en = ((cur.get("weatherDesc") or [{}])[0]).get("value") or "clear"
            if temp_c is not None:
                return {
                    "area": area,
                    "temp_c": str(temp_c),
                    "feels_c": str(feels_c or temp_c),
                    "wind_kmh": str(wind_kmh or "0"),
                    "humidity": str(humidity or ""),
                    "desc_en": desc_en,
                }
        except Exception:
            pass
        # Запасной источник: ip-api + Open-Meteo
        try:
            with urllib.request.urlopen("http://ip-api.com/json/?fields=city,lat,lon", timeout=4.0) as r1:
                geo = json.loads(r1.read().decode("utf-8"))
            lat, lon = geo.get("lat"), geo.get("lon")
            city = geo.get("city") or "Surface"
            if lat is not None and lon is not None:
                om_url = (
                    f"https://api.open-meteo.com/v1/forecast?latitude={lat}&longitude={lon}"
                    "&current=temperature_2m,apparent_temperature,wind_speed_10m,weather_code"
                )
                with urllib.request.urlopen(om_url, timeout=5.0) as r2:
                    om = json.loads(r2.read().decode("utf-8"))
                cur = om.get("current") or {}
                wcode = int(cur.get("weather_code", 0) or 0)
                code_map = {
                    0: "Clear sky", 1: "Mainly clear", 2: "Partly cloudy", 3: "Overcast",
                    45: "Fog", 48: "Rime fog", 51: "Light drizzle", 61: "Light rain",
                    63: "Rain", 71: "Light snow", 73: "Snow", 80: "Rain showers", 95: "Thunderstorm",
                }
                if cur.get("temperature_2m") is not None:
                    return {
                        "area": city,
                        "temp_c": str(round(float(cur["temperature_2m"]))),
                        "feels_c": str(round(float(cur.get("apparent_temperature", cur["temperature_2m"])))),
                        "wind_kmh": str(round(float(cur.get("wind_speed_10m", 0)))),
                        "humidity": "",
                        "desc_en": code_map.get(wcode, "Variable conditions"),
                    }
        except Exception:
            pass
        return None

    def check_system_updates():
        info = {
            "gen": None,
            "age_days": None,
            "nixos_ver": "",
            "flatpak_updates": None,
        }
        try:
            sys_link = "/nix/var/nix/profiles/system"
            if os.path.islink(sys_link):
                target = os.readlink(sys_link)
                m = re.search(r"system-(\d+)-link", target)
                if m:
                    info["gen"] = int(m.group(1))
            if os.path.exists("/run/current-system"):
                st = os.lstat("/run/current-system")
                info["age_days"] = max(0, int((time.time() - st.st_mtime) // 86400))
        except Exception:
            pass
        try:
            r = subprocess.run(["/run/current-system/sw/bin/nixos-version"], capture_output=True, text=True, timeout=2)
            if r.returncode == 0:
                info["nixos_ver"] = r.stdout.strip().split()[0]
        except Exception:
            pass
        flatpak_bin = shutil.which("flatpak")
        if flatpak_bin:
            try:
                r = run_as_target_user([flatpak_bin, "remote-ls", "--updates"], timeout=6.0)
                if r.returncode == 0:
                    lines = [ln for ln in r.stdout.splitlines() if ln.strip()]
                    info["flatpak_updates"] = len(lines)
            except Exception:
                pass
        return info

    def run_morning_briefing(auto=False, force=False, speak_override=None):
        today = datetime.date.today().isoformat()
        if auto and not force and os.path.isfile(BRIEFING_DATE_FILE):
            try:
                with open(BRIEFING_DATE_FILE, "r", encoding="utf-8") as f:
                    if f.read().strip() == today:
                        return {"ok": True, "skipped": True, "reason": "already_delivered_today"}
            except Exception:
                pass
        try:
            os.makedirs(DATA_DIR, exist_ok=True)
            with open(BRIEFING_DATE_FILE, "w", encoding="utf-8") as f:
                f.write(today)
            os.chmod(BRIEFING_DATE_FILE, 0o644)
        except Exception:
            pass

        with state_lock:
            net_up = runtime["net_up"]
            vpn_up = runtime["vpn_up"]
            vpn_iface = runtime["vpn_iface"]
            btrfs = list(runtime["btrfs"])
            failed = list(runtime["failed_units"])
            tel = dict(runtime["telemetry"])
            deg_tier = int(runtime["degradation"].get("tier", 0)) if DEGRADATION_ENABLE else 0

        weather = fetch_surface_weather(BRIEF_LOCATION) if net_up else None
        upd = check_system_updates()

        # Формируем компактные факты для отчёта смены
        if weather:
            w_ru = f"Поверхность ({weather['area']}): {weather['temp_c']}°C (ощущается {weather['feels_c']}°C), {weather['desc_en']}, ветер {weather['wind_kmh']} км/ч."
            w_en = f"Surface conditions at {weather['area']}: {weather['temp_c']} degrees Celsius, {weather['desc_en']}, wind {weather['wind_kmh']} kilometers per hour."
        else:
            w_ru = "Поверхность: датчик погоды недоступен (автономный режим)."
            w_en = "Surface weather telemetry unavailable."

        vol_parts_ru = []
        vol_parts_en = []
        for v in btrfs:
            if "error" not in v:
                vol_parts_ru.append(f"{v.get('name')}: свободно {v.get('free_gb')} GiB (unalloc {v.get('unallocated_gb')} GiB)")
                vol_parts_en.append(f"{v.get('name')} {v.get('free_gb')} gigabytes free")
        disk_ru = "; ".join(vol_parts_ru) or "данные Btrfs обновляются"
        disk_en = ", ".join(vol_parts_en) or "storage nominal"

        gen_str = f"поколение #{upd['gen']}" if upd["gen"] is not None else "текущий срез"
        age_str = f"{upd['age_days']} дн." if upd["age_days"] is not None else "?"
        fp_str = f", обновлений Flatpak: {upd['flatpak_updates']}" if upd["flatpak_updates"] is not None else ""
        upd_ru = f"Пакеты NixOS ({gen_str}, возраст сборки {age_str}{fp_str})."
        upd_en = (
            f"NixOS generation {upd['gen']}, build age {upd['age_days']} days."
            if upd["gen"] is not None and upd["age_days"] is not None
            else "System packages checked."
        )
        if upd["flatpak_updates"]:
            upd_en += f" {upd['flatpak_updates']} Flatpak updates pending."

        if deg_tier >= 2:
            intro_ru = "Начало смены. Оператор явился на пост. Зафиксирована накопленная деградация контура."
            intro_en = "Shift commenced. Operator present. System degradation remains unresolved."
        elif deg_tier == 1:
            intro_ru = "Смена открыта. Телеметрия поверхности и подсистем сведена."
            intro_en = "Shift active. Surface and substructure telemetry compiled."
        else:
            intro_ru = "Смена открыта. Добро пожаловать в QuietOS, оператор."
            intro_en = "Shift commenced. Good morning, operator. Substructure Seventeen online."

        fail_ru = "сбоев юнитов нет" if not failed else f"сбойные юниты: {', '.join(failed)}"
        link_ru = f"Сеть {'OK' if net_up else 'OFF'}, {vpn_iface} {'UP' if vpn_up else 'DOWN'}"

        fallback_ru = f"{intro_ru}\n• {w_ru}\n• {upd_ru}\n• Хранилище: {disk_ru}.\n• Статус: {link_ru}, {fail_ru}."
        fallback_en = f"{intro_en} {w_en} {upd_en} Storage: {disk_en}."

        ru_report = fallback_ru
        en_speech = fallback_en

        # Если есть сеть или локальная LLM — сгенерируем живой атмосферный брифинг с опорой на факты
        if net_up:
            ai_prompt = (
                "Сформируй короткий утренний брифинг смены SAPS (QuietOS, White Knuckle) строго по этим фактам, не выдумывай чисел:\n"
                f"Погода: {w_ru}\n"
                f"Обновления: {upd_ru}\n"
                f"Диски: {disk_ru}\n"
                f"Сеть/Сервисы: {link_ru}, {fail_ru}, CPU {tel.get('cpu_c')}°C, аптайм {int(tel.get('uptime_sec', 0)//3600)}ч.\n"
                "Ответь в формате EN:/RU: (по 2-3 ёмких предложения в каждой строке)."
            )
            ans, _, used_m = query_gemini_ex(ai_prompt, system_prompt=with_personality_prompt(SYSTEM_PROMPT_BILINGUAL), max_tokens=280)
            if ans:
                e_l, r_l = parse_bilingual(ans)
                if e_l and r_l and e_l != r_l:
                    en_speech, ru_report = e_l, r_l
                    with state_lock:
                        runtime["ai_mode"] = "CLOUD"
                        runtime["ai_model_active"] = used_m

        now = time.time()
        ev_entry = {
            "id": uuid.uuid4().hex[:8],
            "timestamp": now,
            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
            "kind": "morning_briefing",
            "severity": "info",
            "source": "surface",
            "title": "ТЕЛЕМЕТРИЯ ПОВЕРХНОСТИ // БРИФИНГ СМЕНЫ",
            "diagnosis": ru_report,
        }
        with state_lock:
            runtime["events"].append(ev_entry)
            runtime["events"] = runtime["events"][-50:]
        save_events()
        append_chat("assistant", ru_report, "SHIFT BRIEFING")
        notify_user("SAPS // ТЕЛЕМЕТРИЯ ПОВЕРХНОСТИ", ru_report[:300], severity="normal", sticky=False)

        should_speak = BRIEF_SPEAK if speak_override is None else bool(speak_override)
        if should_speak:
            if auto and ATMOS_ENABLED and SMART_AIR_ENABLE:
                busy, _ = check_smart_air_busy()
                if busy:
                    enqueue_smart_air({
                        "kind": "morning_briefing",
                        "severity": "info",
                        "source": "surface",
                        "title": "ТЕЛЕМЕТРИЯ ПОВЕРХНОСТИ // БРИФИНГ СМЕНЫ",
                        "diagnosis": ru_report,
                        "speech": en_speech,
                    })
                    return {"ok": True, "queued_smart_air": True, "report": ru_report, "speech": en_speech}
            speak_async(en_speech, "info", force_speech=not auto, fallback_en=fallback_en)

        return {"ok": True, "queued_smart_air": False, "report": ru_report, "speech": en_speech}

    def evaluate_degradation_tick(now):
        if not DEGRADATION_ENABLE:
            return
        with state_lock:
            pending = list(runtime["pending_actions"].values())
            btrfs = list(runtime["btrfs"])
            failed = list(runtime["failed_units"])
            uptime_sec = int(runtime["telemetry"].get("uptime_sec", 0) or 0)

        delta = 0.0
        notes = []

        stale_cnt = sum(1 for a in pending if (now - float(a.get("timestamp", now))) >= 900.0)
        if stale_cnt > 0:
            add = min(6.0, stale_cnt * 2.0)
            delta += add
            notes.append(f"неподтвержд. действия x{stale_cnt}")

        low_disk = False
        for v in btrfs:
            if "error" in v:
                continue
            w_free = float(v.get("warn_free_gb", 15))
            w_unalloc = float(v.get("warn_unallocated_gb", 3))
            if float(v.get("free_gb", 999)) < w_free or float(v.get("unallocated_gb", 999)) < w_unalloc:
                low_disk = True
                break
        if low_disk:
            delta += 2.5
            notes.append("дефицит Btrfs")

        if uptime_sec >= 7 * 86400:
            delta += 2.5
            notes.append(f"аптайм {uptime_sec // 86400}д")
        elif uptime_sec >= 3 * 86400:
            delta += 1.0
            notes.append(f"аптайм {uptime_sec // 86400}д")

        if failed:
            delta += min(4.5, len(failed) * 1.5)
            notes.append(f"сбои юнитов x{len(failed)}")

        if delta > 0.0:
            adjust_degradation(delta, reason=", ".join(notes), stat_key="ignored_warnings")
        else:
            adjust_degradation(-1.5)

        with state_lock:
            runtime["degradation"]["last_eval_ts"] = now
        save_degradation()

    def atmosphere_loop():
        global last_phantom_ts
        last_deg_eval = 0.0
        last_phantom_roll = time.time()
        last_air_probe = 0.0
        quiet_since = None
        target_silence = float(SMART_AIR_SILENCE_SEC)

        while running:
            now = time.time()

            if DEGRADATION_ENABLE and (now - last_deg_eval >= 600.0):
                last_deg_eval = now
                try:
                    evaluate_degradation_tick(now)
                except Exception as exc:
                    print(f"[SAPS deg] {exc}", flush=True)

            if ATMOS_ENABLED and PHANTOM_ENABLE and (now - last_phantom_roll >= max(60, PHANTOM_CHECK_INTERVAL_SEC)):
                last_phantom_roll = now
                if (now - last_phantom_ts) >= PHANTOM_MIN_COOLDOWN_SEC:
                    if random.random() < PHANTOM_CHANCE:
                        ru_msg, en_msg = random.choice(PHANTOM_POOL)
                        last_phantom_ts = now
                        enqueue_smart_air({
                            "kind": "phantom_lore",
                            "severity": "info",
                            "source": "substructure",
                            "title": "АНОМАЛИЯ ТЕЛЕМЕТРИИ",
                            "diagnosis": ru_msg,
                            "speech": en_msg,
                        })

            with state_lock:
                q_len = len(smart_air_queue)
                # Удаляем устаревшие элементы (> 6 часов)
                while smart_air_queue and (now - float(smart_air_queue[0].get("queued_ts", now))) > 21600.0:
                    smart_air_queue.pop(0)
                q_len = len(smart_air_queue)

            if ATMOS_ENABLED and (q_len > 0 or (now - last_air_probe >= 10.0)):
                last_air_probe = now
                busy, reason = check_smart_air_busy()
                with state_lock:
                    runtime["smart_air"] = {
                        "busy": busy,
                        "busy_reason": reason,
                        "queued": len(smart_air_queue),
                    }
                if q_len > 0:
                    if busy or not SMART_AIR_ENABLE:
                        if busy:
                            quiet_since = None
                            target_silence = random.uniform(
                                max(5.0, SMART_AIR_SILENCE_SEC - 2.0),
                                float(SMART_AIR_SILENCE_SEC) + 3.0,
                            )
                    if not busy:
                        if not SMART_AIR_ENABLE:
                            item = None
                            with state_lock:
                                if smart_air_queue:
                                    item = smart_air_queue.pop(0)
                                runtime["smart_air"]["queued"] = len(smart_air_queue)
                            if item:
                                deliver_smart_air_item(item)
                        else:
                            if quiet_since is None:
                                quiet_since = now
                            elif (now - quiet_since) >= target_silence:
                                item = None
                                with state_lock:
                                    if smart_air_queue:
                                        item = smart_air_queue.pop(0)
                                    runtime["smart_air"]["queued"] = len(smart_air_queue)
                                quiet_since = None
                                if item:
                                    deliver_smart_air_item(item)
                else:
                    quiet_since = None

            time.sleep(2)

    def enqueue_event(ev):
        try:
            event_queue.put_nowait(ev)
        except queue.Full:
            try:
                event_queue.get_nowait()
                event_queue.put_nowait(ev)
            except Exception:
                pass

    def handle_event(ev):
        kind = ev.get("kind", "generic")
        source = ev.get("source", "system")
        severity = ev.get("severity", "info")
        meta = ev.get("meta") if isinstance(ev.get("meta"), dict) else {}
        now = time.time()

        # Подавляем ложные udev-срабатывания во время холодной загрузки
        if kind in ("device_usb", "device_audio") and not ev.get("force"):
            if (now - DAEMON_START_TS) < 20.0:
                return
            try:
                if (now - psutil.boot_time()) < 25.0:
                    return
            except Exception:
                pass

        # Вычисляем ключ и период дедупликации по типу события
        subtype = str(meta.get("subtype") or "")
        if kind == "network_change" and subtype:
            key = (kind, subtype)
            eff_cooldown = 15.0
        elif kind == "device_audio":
            aud_act = str(meta.get("action") or "add")
            key = ("device_audio", aud_act)
            eff_cooldown = 5.0
        elif kind == "device_usb":
            usb_act = str(meta.get("action") or "")
            key = ("device_usb", f"{source}|{usb_act}")
            eff_cooldown = 5.0
        elif kind == "auth_failure":
            key = ("auth_failure", source)
            eff_cooldown = 3.0
        elif kind == "btrfs_warning":
            key = (kind, source)
            eff_cooldown = 21600.0
        else:
            key = (kind, source)
            eff_cooldown = COOLDOWN_SEC

        if not ev.get("force") and (now - cooldowns.get(key, 0.0) < eff_cooldown):
            return
        cooldowns[key] = now

        # Привязка событий к счётчику деградации SAPS
        if kind == "thermal_warning":
            adjust_degradation(6.0, reason=f"перегрев {source}", stat_key="thermal_incidents")
        elif kind in ("oom_kill", "psi_pressure", "zombie_spike"):
            adjust_degradation(4.0, reason=f"сбой {kind}")
        elif kind == "auth_failure":
            adjust_degradation(3.0, reason=f"ошибка доступа {source}", stat_key="auth_failures")

        with state_lock:
            deg_tier = int(runtime["degradation"].get("tier", 0)) if DEGRADATION_ENABLE else 0

        speech_delay = 0.0

        # Мгновенные атмосферные шаблоны (без задержки на API и без траты токенов)
        if kind == "network_change" and subtype in ("net_down", "net_up", "vpn_up", "vpn_down"):
            ev = dict(ev)
            ev["skip_ai"] = True
            if subtype == "net_down":
                if deg_tier >= 2:
                    ev["diagnosis"] = "Сигнал с поверхностью утрачен. Переход в автономный режим — рассчитывайте на локальные ресурсы."
                else:
                    ev["diagnosis"] = "Потерян сигнал с поверхностью. Переход в автономный режим."
                ev["speech"] = "Surface uplink lost. Switching to autonomous mode."
            elif subtype == "net_up":
                ev["diagnosis"] = "Канал связи с поверхностью восстановлен. Синхронизация..."
                ev["speech"] = "Surface communication link restored. Synchronizing."
            elif subtype == "vpn_up":
                ev["diagnosis"] = "Маршрутизация изменена. Трафик направлен через резервный шлюз."
                ev["speech"] = "Routing table modified. Traffic redirected through backup gateway."
            elif subtype == "vpn_down":
                ev["diagnosis"] = "Резервный шлюз отключён. Трафик возвращён на прямой канал."
                ev["speech"] = "Backup gateway disconnected. Reverting to direct surface channel."
        elif kind == "device_usb":
            ev = dict(ev)
            ev["skip_ai"] = True
            lbl = str(meta.get("label") or source)
            if meta.get("action") == "remove":
                ev["diagnosis"] = f"Внешний носитель ({lbl}) извлечён из терминала."
                ev["speech"] = "External storage medium disconnected."
            else:
                ev["diagnosis"] = f"Обнаружен неизвестный носитель ({lbl}). Монтирование..."
                ev["speech"] = "Unknown removable storage medium detected. Mounting volume."
        elif kind == "device_audio":
            ev = dict(ev)
            ev["skip_ai"] = True
            lbl = str(meta.get("label") or "output")
            if meta.get("action") == "remove":
                ev["diagnosis"] = f"Аудиовывод отключён ({lbl}). Восстановление маршрута по умолчанию."
                ev["speech"] = "Audio endpoint disconnected. Reverting default channel."
            else:
                ev["diagnosis"] = f"Аудиоканал перенаправлен ({lbl})."
                ev["speech"] = "Audio channel rerouted."
                speech_delay = 1.2

        if ev.get("skip_ai") and ev.get("diagnosis"):
            speech_text = ev.get("speech") or ev.get("diagnosis")
            display_text = ev.get("diagnosis")
        else:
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
            runtime["events"] = runtime["events"][-50:]
            if action:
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
                        "proc_name": action.get("proc_name"),
                    }
            is_muted = runtime["muted"]
            manual_quiet = runtime["quiet_mode"]
            eff_quiet = manual_quiet or (runtime["auto_quiet_games"] and runtime["telemetry"].get("game_detected", False))
            if (severity in ("critical", "emergency") or action) and runtime["auto_open_ui"] and not eff_quiet:
                runtime["ui_open_request"] = now

        save_events()
        write_state()

        notif_body = display_text
        if action:
            notif_body += f"\n[Super+B → {action.get('label', 'подтвердить')}]"
        always_banner_kinds = ("auth_failure", "device_usb", "device_audio", "network_change", "service_failure", "oom_kill", "kernel_error")
        show_banner = (
            not manual_quiet and (not eff_quiet or severity in ("warning", "critical", "emergency", "reminder") or kind in always_banner_kinds)
        ) or severity in ("critical", "emergency", "reminder") or kind == "auth_failure"
        if show_banner:
            notify_user(f"SAPS // {entry['title']}", notif_body, severity=severity, sticky=bool(action or severity == "reminder"))
        if not ev.get("quiet"):
            force_sp = (kind == "reminder") or (kind == "auth_failure" and not manual_quiet and not is_muted)
            speak_async(
                speech_text,
                severity,
                force_speech=force_sp,
                fallback_en=ev.get("speech_fallback_en") or STATIC_TEMPLATES_EN.get(kind, "System alert detected."),
                delay_sec=speech_delay,
            )

    def event_worker():
        while running:
            try:
                ev = event_queue.get(timeout=1.0)
            except queue.Empty:
                continue
            try:
                handle_event(ev)
            except Exception as exc:
                print(f"[SAPS worker] {exc}", flush=True)
            finally:
                event_queue.task_done()

    def execute_approved_action(act):
        kind = act.get("kind")
        target = act.get("target")
        result = "выполнено"
        cmd_chat_output = None
        try:
            if kind == "kill_pid" and target is not None:
                os.kill(int(target), signal.SIGTERM)
                result = f"отправлен SIGTERM процессу PID {target}"
            elif kind == "force_kill_pid" and target is not None:
                os.kill(int(target), signal.SIGKILL)
                result = f"отправлен SIGKILL процессу PID {target}"
            elif kind in ("restart_service", "start_service", "stop_service") and target:
                verb = {"restart_service": "restart", "start_service": "start", "stop_service": "stop"}[kind]
                r = subprocess.run(
                    ["${pkgs.systemd}/bin/systemctl", verb, str(target)],
                    capture_output=True, text=True, timeout=25,
                )
                if r.returncode == 0:
                    result = f"сервис {target}: {verb} выполнен"
                else:
                    result = f"ошибка {verb} {target}: {(r.stderr or r.stdout).strip()[:220]}"
            elif kind == "run_command" and target:
                run_as_user = act.get("run_as_user", True)
                if run_as_user:
                    uenv = get_target_user_env()
                    env_args = [f"{k}={v}" for k, v in uenv.items()]
                    cmd = [
                        "${pkgs.util-linux}/bin/runuser", "-u", TARGET_USER, "--",
                        "env",
                        *env_args,
                        "${pkgs.bash}/bin/bash", "-lc", str(target),
                    ]
                    cwd_dir = f"/home/{TARGET_USER}" if os.path.isdir(f"/home/{TARGET_USER}") else None
                else:
                    cmd = ["${pkgs.bash}/bin/bash", "-lc", str(target)]
                    cwd_dir = None
                r = subprocess.run(cmd, cwd=cwd_dir, capture_output=True, text=True, timeout=60)
                combined = ((r.stdout or "") + ("\n" + r.stderr if r.stderr else "")).strip()
                out_trimmed = combined[-1200:] if combined else "(пустой вывод)"
                who = TARGET_USER if run_as_user else "root"
                result = f"команда ({who}, exit={r.returncode}): {out_trimmed[:240]}"
                cmd_chat_output = f"$ {target}\n[exit={r.returncode}, user={who}]\n{out_trimmed}"
            elif kind == "run_btdu":
                subprocess.Popen(["${pkgs.systemd}/bin/systemctl", "start", "saps-btdu-scan.service"])
                result = "запущен фоновый аудит btdu (итог появится в SYS после завершения)"
            elif kind == "nix_gc":
                r = subprocess.run(
                    ["/run/current-system/sw/bin/nix-collect-garbage", "--delete-older-than", "14d"],
                    capture_output=True, text=True, timeout=180,
                )
                tail = (r.stdout or r.stderr or "").strip().splitlines()
                summary = tail[-1] if tail else f"code={r.returncode}"
                result = f"очистка Nix (>14d): {summary[:180]}"
            elif kind == "noop":
                result = "тестовое действие подтверждено без изменений системы"
        except Exception as exc:
            result = f"ошибка выполнения: {exc}"
            if kind == "run_command":
                cmd_chat_output = f"$ {target}\nОшибка: {exc}"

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
            runtime["events"] = runtime["events"][-50:]
        save_events()
        if cmd_chat_output:
            append_chat("assistant", cmd_chat_output, "CMD OUTPUT")
        else:
            write_state()

    def append_chat(role, text, meta=""):
        now = time.time()
        entry = {
            "id": uuid.uuid4().hex[:8],
            "role": role,
            "text": text,
            "meta": meta,
            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
        }
        with state_lock:
            runtime["chat"].append(entry)
            runtime["chat"] = runtime["chat"][-20:]
        write_state()
        return entry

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
                enqueue_event(msg)
                conn.sendall(b'{"ok":true}\n')

            elif mtype == "status":
                with state_lock:
                    tel = dict(runtime["telemetry"])
                    eff_quiet = runtime["quiet_mode"] or (runtime["auto_quiet_games"] and tel.get("game_detected", False))
                    resp = {
                        "ai_mode": runtime["ai_mode"],
                        "ai_model_active": runtime["ai_model_active"],
                        "voice": runtime["voice"],
                        "volume_db": runtime["volume_db"],
                        "local_model": runtime["local_model"],
                        "muted": runtime["muted"],
                        "quiet_mode": runtime["quiet_mode"],
                        "auto_quiet_games": runtime["auto_quiet_games"],
                        "auto_open_ui": runtime["auto_open_ui"],
                        "effective_quiet": eff_quiet,
                        "extra_whitelist": list(runtime["extra_whitelist"]),
                        "vpn_iface": runtime["vpn_iface"],
                        "vpn_up": runtime["vpn_up"],
                        "net_up": runtime["net_up"],
                        "psi": runtime["psi"],
                        "btrfs": runtime["btrfs"],
                        "services": runtime["services"],
                        "failed_units": runtime["failed_units"],
                        "telemetry": tel,
                        "events": runtime["events"][-25:],
                        "chat": runtime["chat"][-20:],
                        "reminders": runtime["reminders"],
                        "agy_jobs": runtime["agy_jobs"][-20:],
                        "pending_actions": list(runtime["pending_actions"].values()),
                        "degradation": dict(runtime["degradation"]),
                        "smart_air": dict(runtime["smart_air"]),
                        "ui_open_request": runtime["ui_open_request"],
                    }
                conn.sendall((json.dumps(resp, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "confirm":
                act_id = msg.get("id")
                decision = msg.get("decision")
                with state_lock:
                    act = runtime["pending_actions"].pop(act_id, None)
                if act and decision == "APPROVE":
                    adjust_degradation(-8.0, reason="вмешательство оператора")
                    threading.Thread(target=execute_approved_action, args=(act,), daemon=True).start()
                elif act and decision == "DENY":
                    adjust_degradation(3.0, reason="отклонено оператором", stat_key="ignored_warnings")
                    if act.get("kind") in ("kill_pid", "force_kill_pid") and act.get("target") is not None:
                        try:
                            dismissed_pids.add(int(act["target"]))
                        except Exception:
                            pass
                elif act and decision == "WHITELIST":
                    pname = act.get("proc_name")
                    if not pname and act.get("target") is not None:
                        try:
                            pname = psutil.Process(int(act["target"])).name()
                        except Exception:
                            pname = None
                    if pname:
                        with state_lock:
                            if pname not in runtime["extra_whitelist"]:
                                runtime["extra_whitelist"].append(pname)
                            # Убираем остальные pending-карточки по этому же имени процесса
                            to_drop = [k for k, v in runtime["pending_actions"].items() if v.get("proc_name") == pname]
                            for k in to_drop:
                                runtime["pending_actions"].pop(k, None)
                        save_config()
                write_state()
                conn.sendall(b'{"ok":true}\n')

            elif mtype == "request_action":
                act_id, err = queue_pending_action(
                    msg.get("kind"),
                    msg.get("target"),
                    msg.get("label") or f"{msg.get('kind')}: {msg.get('target')}",
                    title=msg.get("title"),
                    diagnosis=msg.get("diagnosis"),
                    severity=msg.get("severity", "warning"),
                    proc_name=msg.get("proc_name"),
                    run_as_user=msg.get("run_as_user", True),
                )
                if err:
                    conn.sendall((json.dumps({"ok": False, "error": err}, ensure_ascii=False) + "\n").encode("utf-8"))
                else:
                    conn.sendall((json.dumps({"ok": True, "id": act_id}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "inspect_process":
                conn.sendall((json.dumps(tool_inspect_process(msg.get("query", "")), ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "inspect_service":
                conn.sendall((json.dumps(tool_inspect_service(msg.get("unit", ""), msg.get("lines", 30)), ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "inspect_ports":
                conn.sendall((json.dumps(tool_inspect_ports(msg.get("filter", "")), ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "inspect_path":
                conn.sendall((json.dumps(tool_inspect_path(msg.get("path", "")), ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "read_journal":
                conn.sendall((json.dumps(tool_read_journal(
                    msg.get("unit", ""),
                    msg.get("priority", "err"),
                    msg.get("lines", 25),
                    msg.get("grep", ""),
                ), ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "delegate_agy":
                job, err = start_agy_job(msg.get("task", ""), tier=msg.get("tier", "hydrogen"), workspace=msg.get("workspace"))
                if err:
                    conn.sendall((json.dumps({"ok": False, "error": err}, ensure_ascii=False) + "\n").encode("utf-8"))
                else:
                    append_chat("user", f"[{job['tier'].upper()}-MED] {job['task']}", "DELEGATE")
                    append_chat("assistant", f"Фоновая задача Antigravity #{job['id']} запущена ({job['model']}, каталог {job['workspace']}).", f"AGY:{job['tier'].upper()}-MED")
                    conn.sendall((json.dumps({"ok": True, "job": job}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "agy_jobs":
                with state_lock:
                    jobs = list(runtime["agy_jobs"][-20:])
                conn.sendall((json.dumps({"ok": True, "jobs": jobs}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "cancel_agy_job":
                ok_c = cancel_agy_job(msg.get("id", ""))
                conn.sendall((json.dumps({"ok": ok_c}) + "\n").encode("utf-8"))

            elif mtype == "ask":
                prompt = (msg.get("prompt") or "").strip()
                if not prompt:
                    conn.sendall(b'{"ok":false,"error":"empty prompt"}\n')
                    return
                include_ctx = msg.get("include_context", True)
                speak_flag = bool(msg.get("speak", False))
                low_p = prompt.lower()

                # Прямые команды делегирования Antigravity (/h, /hydrogen, /n, /neon, /agy)
                direct_tier = None
                direct_task = None
                for pref, tname in (("/hydrogen ", "hydrogen"), ("/h ", "hydrogen"), ("/neon ", "neon"), ("/n ", "neon")):
                    if low_p.startswith(pref):
                        direct_tier = tname
                        direct_task = prompt[len(pref):].strip()
                        break
                if direct_tier is None and low_p.startswith("/agy "):
                    direct_task = prompt[5:].strip()
                    arch_kw = ("модуль", "демон", "сервис", "nixos", "архитект", "рефактор", "многофайл", "service", "daemon", "module")
                    direct_tier = "neon" if any(k in direct_task.lower() for k in arch_kw) else "hydrogen"

                if direct_tier is not None:
                    append_chat("user", prompt, f"AGY:{direct_tier.upper()}-MED")
                    job, err = start_agy_job(direct_task, tier=direct_tier)
                    if err:
                        append_chat("assistant", err, "AGY ERROR")
                        conn.sendall((json.dumps({"ok": False, "error": err, "reply": err}, ensure_ascii=False) + "\n").encode("utf-8"))
                    else:
                        reply = f"Запущена фоновая задача Antigravity #{job['id']} ({job['model']}, каталог {job['workspace']}). Результат появится здесь и в уведомлении."
                        append_chat("assistant", reply, f"AGY:{direct_tier.upper()}-MED #{job['id']}")
                        conn.sendall((json.dumps({"ok": True, "reply": reply, "ai_mode": "AGY", "model": job["model"], "job": job}, ensure_ascii=False) + "\n").encode("utf-8"))
                    return

                with state_lock:
                    hist = list(runtime["chat"][-6:])
                append_chat("user", prompt, "OPERATOR")
                reply, mode, model = ask_ai(prompt, include_context=include_ctx, history=hist, max_tokens=1024)
                append_chat("assistant", reply, f"{mode}:{model}")
                if speak_flag:
                    speak_async(reply[:500], "info", force_speech=True)
                conn.sendall((json.dumps({"ok": True, "reply": reply, "ai_mode": mode, "model": model}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "brief":
                speak_flag = bool(msg.get("speak", False))
                prompt = (
                    "Составь краткий оперативный брифинг состояния системы QuietOS по текущей телеметрии: "
                    "нагрузка CPU/RAM/температуры, сеть и VPN, диски Btrfs (и где занято больше всего места), "
                    "сбойные сервисы или события, и дай 1 конкретную рекомендацию если есть риски."
                )
                append_chat("user", "Оперативный брифинг системы", "BRIEFING")
                reply, mode, model = ask_ai(prompt, include_context=True, history=None, max_tokens=700)
                append_chat("assistant", reply, f"{mode}:{model}")
                if speak_flag:
                    speak_async(reply[:500], "info", force_speech=True)
                conn.sendall((json.dumps({"ok": True, "reply": reply, "ai_mode": mode, "model": model}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "chat_clear":
                with state_lock:
                    runtime["chat"] = []
                write_state()
                conn.sendall(b'{"ok":true}\n')

            elif mtype == "diagnose_unit":
                unit = (msg.get("unit") or "").strip()
                if not unit:
                    conn.sendall(b'{"ok":false,"error":"unit required"}\n')
                    return
                try:
                    j_out = subprocess.check_output(
                        ["${pkgs.systemd}/bin/journalctl", "-u", unit, "-n", "35", "--no-pager", "--output=short-iso"],
                        text=True, stderr=subprocess.STDOUT, timeout=5,
                    )[-2000:]
                except Exception as e:
                    j_out = f"journal error: {e}"
                append_chat("user", f"Диагностика юнита {unit}", "DIAGNOSE")
                prompt = f"Проанализируй сбой или статус systemd-юнита '{unit}' и объясни причину + как исправить.\nЛог:\n{j_out}"
                reply, mode, model = ask_ai(prompt, include_context=False, history=None, max_tokens=600)
                append_chat("assistant", reply, f"{mode}:{model}")
                # Предлагаем подтвержденный перезапуск
                now = time.time()
                with state_lock:
                    already = any(a.get("kind") == "restart_service" and a.get("target") == unit for a in runtime["pending_actions"].values())
                    if not already:
                        act_id = uuid.uuid4().hex[:8]
                        runtime["pending_actions"][act_id] = {
                            "id": act_id,
                            "timestamp": now,
                            "severity": "warning",
                            "title": f"ПЕРЕЗАПУСК: {unit}",
                            "diagnosis": reply[:260],
                            "label": f"Перезапустить {unit}",
                            "kind": "restart_service",
                            "target": unit,
                        }
                write_state()
                conn.sendall((json.dumps({"ok": True, "unit": unit, "reply": reply, "ai_mode": mode, "model": model}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "remind":
                delay = max(1, int(msg.get("delay_sec", 60)))
                text = (msg.get("text") or "Напоминание SAPS").strip()
                now = time.time()
                rem = {
                    "id": uuid.uuid4().hex[:6],
                    "text": text,
                    "created_ts": now,
                    "due_ts": now + delay,
                    "due_str": time.strftime("%H:%M:%S", time.localtime(now + delay)),
                }
                with state_lock:
                    runtime["reminders"].append(rem)
                    runtime["reminders"].sort(key=lambda r: r.get("due_ts", 0))
                save_reminders()
                write_state()
                conn.sendall((json.dumps({"ok": True, "reminder": rem}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "cancel_reminder":
                rid = msg.get("id")
                with state_lock:
                    before = len(runtime["reminders"])
                    runtime["reminders"] = [r for r in runtime["reminders"] if r.get("id") != rid]
                    removed = len(runtime["reminders"]) < before
                if removed:
                    save_reminders()
                    write_state()
                conn.sendall((json.dumps({"ok": removed}) + "\n").encode("utf-8"))

            elif mtype == "hush":
                hush_speech()
                conn.sendall(b'{"ok":true}\n')

            elif mtype == "say":
                text = (msg.get("text") or "").strip()
                sev = msg.get("severity", "info")
                deg_ovr = msg.get("degradation")
                if text:
                    speak_async(text, sev, force_speech=True, degradation_override=deg_ovr)
                conn.sendall(b'{"ok":true}\n')

            elif mtype == "morning_briefing":
                auto_f = bool(msg.get("auto", False))
                force_f = bool(msg.get("force", False))
                spk_ovr = msg.get("speak")
                res = run_morning_briefing(auto=auto_f, force=force_f, speak_override=spk_ovr)
                conn.sendall((json.dumps(res, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "degradation":
                op = str(msg.get("op", "get")).lower()
                if op == "reset":
                    adjust_degradation(0.0, reason="сброс оператором", set_score=0.0)
                    write_state()
                elif op == "set" and msg.get("score") is not None:
                    adjust_degradation(0.0, reason="ручная калибровка", set_score=float(msg.get("score", 0.0)))
                    write_state()
                with state_lock:
                    deg = dict(runtime["degradation"])
                conn.sendall((json.dumps({"ok": True, "degradation": deg}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "smart_air":
                busy, reason = check_smart_air_busy()
                with state_lock:
                    runtime["smart_air"] = {
                        "busy": busy,
                        "busy_reason": reason,
                        "queued": len(smart_air_queue),
                    }
                    sa = dict(runtime["smart_air"])
                conn.sendall((json.dumps({"ok": True, "smart_air": sa}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "test_phantom":
                ru_msg, en_msg = random.choice(PHANTOM_POOL)
                item = {
                    "kind": "phantom_lore",
                    "severity": "info",
                    "source": "substructure",
                    "title": "АНОМАЛИЯ ТЕЛЕМЕТРИИ",
                    "diagnosis": ru_msg,
                    "speech": en_msg,
                    "force_speech": bool(msg.get("immediate", False)),
                }
                if msg.get("immediate"):
                    deliver_smart_air_item(item)
                    conn.sendall((json.dumps({"ok": True, "delivered": True, "item": item}, ensure_ascii=False) + "\n").encode("utf-8"))
                else:
                    enqueue_smart_air(item)
                    write_state()
                    conn.sendall((json.dumps({"ok": True, "queued": True, "item": item}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "test_ai":
                prompt = msg.get("prompt") or (
                    "Диагностический тест канала связи SAPS. Кратко доложи о готовности бортовой системы QuietOS."
                )
                text, err, used_model = query_gemini_ex(prompt, system_prompt=SYSTEM_PROMPT_BILINGUAL, max_tokens=256)
                if text:
                    speech_text, display_text = parse_bilingual(text)
                    now = time.time()
                    with state_lock:
                        runtime["ai_mode"] = "CLOUD"
                        runtime["ai_model_active"] = used_model
                        runtime["events"].append({
                            "id": uuid.uuid4().hex[:8],
                            "timestamp": now,
                            "time_str": time.strftime("%H:%M:%S", time.localtime(now)),
                            "kind": "ai_test",
                            "severity": "info",
                            "source": f"gemini:{used_model}",
                            "title": f"GEMINI API OK ({used_model})",
                            "diagnosis": display_text,
                        })
                        runtime["events"] = runtime["events"][-50:]
                        runtime["ui_open_request"] = now
                    save_events()
                    write_state()
                    notify_user("SAPS // QUIETOS", display_text, severity="normal", sticky=False)
                    speak_async(speech_text, "info", force_speech=True)
                    conn.sendall((json.dumps({"ok": True, "ai_mode": "CLOUD", "model": used_model, "speech": speech_text, "display_ru": display_text}, ensure_ascii=False) + "\n").encode("utf-8"))
                else:
                    conn.sendall((json.dumps({"ok": False, "ai_mode": runtime["ai_mode"], "model": GEMINI_MODEL, "error": err}, ensure_ascii=False) + "\n").encode("utf-8"))

            elif mtype == "clear":
                with state_lock:
                    runtime["events"] = []
                    runtime["pending_actions"] = {}
                save_events()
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
                            runtime["volume_db"] = max(-30, min(-2, int(msg["volume_db"])))
                        except Exception:
                            pass
                    for bkey in ("muted", "quiet_mode", "auto_quiet_games", "auto_open_ui"):
                        if bkey in msg:
                            val = msg[bkey]
                            if val == "toggle":
                                runtime[bkey] = not runtime[bkey]
                            else:
                                runtime[bkey] = bool(val)
                    if msg.get("whitelist_add"):
                        w = str(msg["whitelist_add"]).strip()
                        if w and w not in runtime["extra_whitelist"]:
                            runtime["extra_whitelist"].append(w)
                    if msg.get("whitelist_rm"):
                        w = str(msg["whitelist_rm"]).strip()
                        runtime["extra_whitelist"] = [x for x in runtime["extra_whitelist"] if x != w]
                    if msg.get("port_add"):
                        try:
                            p = int(msg["port_add"])
                            if p not in runtime["extra_allowed_ports"]:
                                runtime["extra_allowed_ports"].append(p)
                        except Exception:
                            pass
                    if msg.get("port_rm"):
                        try:
                            p = int(msg["port_rm"])
                            runtime["extra_allowed_ports"] = [x for x in runtime["extra_allowed_ports"] if x != p]
                        except Exception:
                            pass
                save_config()
                write_state()
                conn.sendall(b'{"ok":true}\n')
            else:
                conn.sendall(b'{"ok":false,"error":"unknown command"}\n')
        except Exception as exc:
            try:
                conn.sendall((json.dumps({"ok": False, "error": str(exc)}) + "\n").encode("utf-8"))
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
        srv.listen(32)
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

    def read_hwmon_temps():
        cpu_c = None
        cpu_prio = 99
        nvme_list = []
        gpu_c = None
        gpu_util = None
        gpu_vram_used = None
        gpu_vram_total = None

        for hdir in sorted(glob.glob("/sys/class/hwmon/hwmon*")):
            try:
                with open(os.path.join(hdir, "name"), "r", encoding="utf-8") as f:
                    name = f.read().strip()
            except Exception:
                continue

            if name in ("k10temp", "zenpower", "coretemp", "acpitz"):
                prio = {"k10temp": 0, "zenpower": 0, "coretemp": 1, "acpitz": 5}.get(name, 9)
                t_val = None
                for tpath in sorted(glob.glob(os.path.join(hdir, "temp*_input"))):
                    try:
                        with open(tpath, "r", encoding="utf-8") as tf:
                            val = round(int(tf.read().strip()) / 1000.0, 1)
                        if 5.0 <= val <= 130.0:
                            t_val = val
                            break
                    except Exception:
                        continue
                if t_val is not None and prio < cpu_prio:
                    cpu_c = t_val
                    cpu_prio = prio

            elif name == "nvme":
                try:
                    with open(os.path.join(hdir, "temp1_input"), "r", encoding="utf-8") as tf:
                        val = round(int(tf.read().strip()) / 1000.0, 1)
                    if 5.0 <= val <= 125.0:
                        nvme_list.append({"sensor": os.path.basename(hdir), "temp_c": val})
                except Exception:
                    pass

            elif name in ("amdgpu", "nouveau", "radeon"):
                try:
                    with open(os.path.join(hdir, "temp1_input"), "r", encoding="utf-8") as tf:
                        val = round(int(tf.read().strip()) / 1000.0, 1)
                    if 5.0 <= val <= 125.0:
                        gpu_c = val
                except Exception:
                    pass

        if NVIDIA_SMI_BIN:
            try:
                out = subprocess.check_output(
                    [NVIDIA_SMI_BIN, "--query-gpu=temperature.gpu,utilization.gpu,memory.used,memory.total", "--format=csv,noheader,nounits"],
                    text=True, stderr=subprocess.DEVNULL, timeout=1.5,
                ).strip().splitlines()[0]
                parts = [p.strip() for p in out.split(",")]
                if len(parts) >= 4:
                    gpu_c = float(parts[0])
                    gpu_util = float(parts[1])
                    gpu_vram_used = int(float(parts[2]))
                    gpu_vram_total = int(float(parts[3]))
            except Exception:
                pass

        nvme_max = max((x["temp_c"] for x in nvme_list), default=None)
        return {
            "cpu_c": cpu_c,
            "nvme_max_c": nvme_max,
            "nvme_temps": nvme_list,
            "gpu_c": gpu_c,
            "gpu_util": gpu_util,
            "gpu_vram_used_mb": gpu_vram_used,
            "gpu_vram_total_mb": gpu_vram_total,
        }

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

    def check_failed_units():
        global known_failed_units
        failed = []
        try:
            r = subprocess.run(
                ["${pkgs.systemd}/bin/systemctl", "--failed", "--no-legend", "--plain", "--no-pager"],
                capture_output=True, text=True, timeout=2.5,
            )
            for line in r.stdout.splitlines():
                parts = line.split()
                if parts:
                    failed.append(parts[0])
        except Exception:
            pass
        cur_set = set(failed)
        new_failed = cur_set - known_failed_units
        known_failed_units = cur_set
        for unit in sorted(new_failed):
            if unit.startswith("ai-alert@") or unit == "saps-orchestrator.service":
                continue
            enqueue_event({
                "kind": "service_failure",
                "severity": "critical",
                "source": unit,
                "title": f"СБОЙ ЮНИТА SYSTEMD: {unit}",
                "details": f"unit={unit} detected in systemctl --failed",
                "proposed_action": {
                    "label": f"Перезапустить {unit}",
                    "kind": "restart_service",
                    "target": unit,
                },
            })
        return failed

    def journal_watcher():
        cmd = [
            "${pkgs.systemd}/bin/journalctl",
            "-f", "-n", "0", "-o", "json", "--no-pager",
            "_SYSTEMD_UNIT=earlyoom.service", "+",
            "_TRANSPORT=kernel", "PRIORITY=0", "+",
            "_TRANSPORT=kernel", "PRIORITY=1", "+",
            "_TRANSPORT=kernel", "PRIORITY=2", "+",
            "_TRANSPORT=kernel", "PRIORITY=3",
        ]
        auth_idents = (
            "sudo", "sudo-rs", "su", "doas", "sshd", "login",
            "sddm-helper", "polkit-agent-helper-1", "polkitd", "pkexec",
            "unix_chkpwd", "swaylock", "hyprlock", "gtklock", "greetd",
        )
        if ENABLE_AUTH_WATCH:
            for ident in auth_idents:
                cmd.extend(["+", f"SYSLOG_IDENTIFIER={ident}"])
        oom_re = re.compile(r"sending SIG(TERM|KILL) to process", re.IGNORECASE)
        kern_re = re.compile(
            r"(Out of memory: Killed process|BTRFS error|I/O error|nvme.*error|Hardware Error|GPU has fallen)",
            re.IGNORECASE,
        )
        auth_fail_re = re.compile(
            r"(authentication failure|incorrect password|auth could not identify password|bad password|NOT in sudoers|FAILED su|FAILED LOGIN|Failed password|pam_faillock|not authorized)",
            re.IGNORECASE,
        )
        while running:
            proc = None
            try:
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
                for line in proc.stdout:
                    if not running:
                        break
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        obj = json.loads(line)
                    except Exception:
                        continue
                    msg = obj.get("MESSAGE", "")
                    if isinstance(msg, list):
                        msg = bytes(msg).decode("utf-8", errors="ignore")
                    unit = obj.get("_SYSTEMD_UNIT", "")
                    ident = obj.get("SYSLOG_IDENTIFIER", "")
                    if unit == "earlyoom.service" and oom_re.search(msg):
                        enqueue_event({
                            "kind": "oom_kill",
                            "severity": "emergency",
                            "source": "earlyoom",
                            "title": f"OOM ВМЕШАТЕЛЬСТВО: {msg[:90]}",
                            "details": msg[:600],
                        })
                    elif obj.get("_TRANSPORT") == "kernel" and kern_re.search(msg):
                        enqueue_event({
                            "kind": "kernel_error",
                            "severity": "critical",
                            "source": "kernel",
                            "title": f"ОШИБКА ЯДРА: {msg[:90]}",
                            "details": msg[:600],
                        })
                    elif ENABLE_AUTH_WATCH and ident in auth_idents:
                        if "pam_unix(runuser:" in msg or "session opened" in msg or "session closed" in msg:
                            continue
                        if auth_fail_re.search(msg):
                            now_a = time.time()
                            auth_fail_timestamps.append(now_a)
                            recent_fails = sum(1 for ts in auth_fail_timestamps if (now_a - ts) <= 600.0)
                            sev_a = "critical" if recent_fails >= 3 else "warning"
                            with state_lock:
                                dtier = int(runtime["degradation"].get("tier", 0)) if DEGRADATION_ENABLE else 0
                            if dtier >= 2:
                                ru_a = f"Отказано в доступе ({ident}). Некорректный ввод. Инцидент #{recent_fails} зафиксирован в реестре."
                                en_a = f"Access denied via {ident}. Incident {recent_fails} recorded in security log."
                            else:
                                ru_a = f"Несанкционированная попытка доступа ({ident}). Инцидент зафиксирован в журнале безопасности."
                                en_a = "Unauthorized access attempt detected. Security incident recorded."
                            enqueue_event({
                                "kind": "auth_failure",
                                "severity": sev_a,
                                "source": ident,
                                "title": f"НАРУШЕНИЕ АВТОРИЗАЦИИ ({ident.upper()})",
                                "details": msg[:400],
                                "diagnosis": ru_a,
                                "speech": en_a,
                                "skip_ai": True,
                            })
            except Exception as exc:
                print(f"[SAPS journal] {exc}", flush=True)
            finally:
                if proc is not None:
                    try:
                        proc.terminate()
                        proc.wait(timeout=2)
                    except Exception:
                        pass
            if running:
                time.sleep(5)

    def check_due_reminders(now):
        due = []
        with state_lock:
            remaining = []
            for r in runtime["reminders"]:
                if now >= float(r.get("due_ts", 0)):
                    due.append(r)
                else:
                    remaining.append(r)
            if due:
                runtime["reminders"] = remaining
        if due:
            save_reminders()
            for r in due:
                txt = r.get("text", "Напоминание")
                enqueue_event({
                    "kind": "reminder",
                    "severity": "reminder",
                    "source": "timer",
                    "title": txt,
                    "diagnosis": f"Плановое напоминание: {txt}",
                    "speech": f"Напоминание: {txt}",
                    "speech_fallback_en": "Scheduled operator reminder. Check console.",
                    "skip_ai": True,
                    "force": True,
                })

    def read_default_audio_sink():
        try:
            r = run_as_target_user(["${pkgs.wireplumber}/bin/wpctl", "inspect", "@DEFAULT_AUDIO_SINK@"], timeout=2.0)
            if r.returncode != 0:
                return None
            sink_id = None
            sink_desc = None
            for line in r.stdout.splitlines():
                if line.startswith("id "):
                    m = re.match(r"id\s+(\d+)", line)
                    if m:
                        sink_id = m.group(1)
                elif "node.description" in line or "node.nick" in line:
                    _, val = line.split("=", 1)
                    sink_desc = val.strip().strip('"')
                    if "node.description" in line:
                        break
            if sink_id:
                return (sink_id, sink_desc or f"sink-{sink_id}")
        except Exception:
            pass
        return None

    def monitor_loop():
        global known_listen_ports, last_net_counters, last_net_ts, last_default_sink, prev_net_up_state, prev_vpn_up_state
        sd_notify("READY=1")
        # Прогреваем cpu_percent
        try:
            psutil.cpu_percent(interval=None)
            for p in psutil.process_iter([]):
                try:
                    p.cpu_percent(interval=None)
                except Exception:
                    pass
        except Exception:
            pass

        try:
            known_listen_ports = {
                c.laddr.port for c in psutil.net_connections(kind="inet")
                if c.status == "LISTEN" and c.laddr and not c.laddr.ip.startswith("127.") and c.laddr.ip != "::1"
            }
        except Exception:
            known_listen_ports = set()

        last_svc_check = 0.0
        last_sink_check = 0.0
        while running:
            now = time.time()
            sd_notify("WATCHDOG=1")

            check_due_reminders(now)

            if now - last_svc_check >= 15.0:
                svcs = check_key_services()
                failed = check_failed_units()
                with state_lock:
                    runtime["services"] = svcs
                    runtime["failed_units"] = failed
                last_svc_check = now

            if now - last_sink_check >= 5.0:
                last_sink_check = now
                cur_sink = read_default_audio_sink()
                if cur_sink is not None:
                    if last_default_sink is not None and cur_sink[0] != last_default_sink[0] and (now - DAEMON_START_TS) >= 20.0:
                        enqueue_event({
                            "kind": "device_audio",
                            "severity": "info",
                            "source": "audio",
                            "title": f"АУДИОКАНАЛ ПЕРЕНАПРАВЛЕН ({cur_sink[1]})",
                            "details": f"default_sink={cur_sink[0]} ({cur_sink[1]})",
                            "meta": {"action": "add", "label": cur_sink[1]},
                        })
                    last_default_sink = cur_sink

            # 1. Статус сети, VPN, трафика и Btrfs
            vpn_up = os.path.exists(f"/sys/class/net/{VPN_IFACE}")
            net_up = False
            primary_iface = ""
            try:
                for iface, stats in psutil.net_if_stats().items():
                    if iface != "lo" and stats.isup:
                        net_up = True
                        if not primary_iface and iface != VPN_IFACE:
                            primary_iface = iface
            except Exception:
                pass

            if (now - DAEMON_START_TS) >= 15.0:
                if prev_net_up_state is not None and net_up != prev_net_up_state:
                    enqueue_event({
                        "kind": "network_change",
                        "severity": "info" if net_up else "critical",
                        "source": primary_iface or "uplink",
                        "title": "КАНАЛ СВЯЗИ ВОССТАНОВЛЕН" if net_up else "ПОТЕРЯН СИГНАЛ С ПОВЕРХНОСТЬЮ",
                        "details": f"net_up={net_up} iface={primary_iface or '-'}",
                        "meta": {"subtype": "net_up" if net_up else "net_down", "iface": primary_iface},
                    })
                if prev_vpn_up_state is not None and vpn_up != prev_vpn_up_state:
                    enqueue_event({
                        "kind": "network_change",
                        "severity": "info" if vpn_up else "warning",
                        "source": VPN_IFACE,
                        "title": f"РЕЗЕРВНЫЙ ШЛЮЗ {'АКТИВЕН' if vpn_up else 'ОТКЛЮЧЁН'} ({VPN_IFACE})",
                        "details": f"vpn_up={vpn_up} iface={VPN_IFACE}",
                        "meta": {"subtype": "vpn_up" if vpn_up else "vpn_down", "iface": VPN_IFACE},
                    })
            prev_net_up_state = net_up
            prev_vpn_up_state = vpn_up

            rx_kbps, tx_kbps = 0.0, 0.0
            try:
                nc = psutil.net_io_counters(pernic=True)
                tot_rx = sum(v.bytes_recv for k, v in nc.items() if k != "lo" and k != VPN_IFACE)
                tot_tx = sum(v.bytes_sent for k, v in nc.items() if k != "lo" and k != VPN_IFACE)
                if last_net_counters is not None and now > last_net_ts:
                    dt = now - last_net_ts
                    rx_kbps = max(0.0, round((tot_rx - last_net_counters[0]) / dt / 1024.0, 1))
                    tx_kbps = max(0.0, round((tot_tx - last_net_counters[1]) / dt / 1024.0, 1))
                last_net_counters = (tot_rx, tot_tx)
                last_net_ts = now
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

            if psi_mem > 40.0 or psi_io > 50.0:
                sub = "memory" if psi_mem > 40.0 else "io"
                enqueue_event({
                    "kind": "psi_pressure",
                    "severity": "warning",
                    "source": sub,
                    "title": f"PSI ГОЛОДАНИЕ ({sub.upper()} avg10={psi_mem if sub=='memory' else psi_io:.1f}%)",
                    "details": f"cpu={psi_cpu}, mem={psi_mem}, io={psi_io}",
                })

            # Температуры и память
            temps = read_hwmon_temps()
            cpu_c = temps.get("cpu_c")
            nvme_max_c = temps.get("nvme_max_c")

            if cpu_c is not None and cpu_c >= CPU_TEMP_WARN:
                thermal_streak["cpu"] += 1
                if thermal_streak["cpu"] >= 3:
                    sev = "emergency" if cpu_c >= CPU_TEMP_CRIT else "warning"
                    enqueue_event({
                        "kind": "thermal_warning",
                        "severity": sev,
                        "source": "CPU",
                        "title": f"ПЕРЕГРЕВ CPU: {cpu_c}°C",
                        "details": f"cpu_temp={cpu_c}C warn={CPU_TEMP_WARN}C crit={CPU_TEMP_CRIT}C",
                    })
                    thermal_streak["cpu"] = 0
            else:
                thermal_streak["cpu"] = 0

            if nvme_max_c is not None and nvme_max_c >= NVME_TEMP_WARN:
                thermal_streak["nvme"] += 1
                if thermal_streak["nvme"] >= 3:
                    sev = "critical" if nvme_max_c >= NVME_TEMP_CRIT else "warning"
                    enqueue_event({
                        "kind": "thermal_warning",
                        "severity": sev,
                        "source": "NVMe",
                        "title": f"ПЕРЕГРЕВ NVMe: {nvme_max_c}°C",
                        "details": f"nvme_temps={temps.get('nvme_temps')} warn={NVME_TEMP_WARN}C crit={NVME_TEMP_CRIT}C",
                    })
                    thermal_streak["nvme"] = 0
            else:
                thermal_streak["nvme"] = 0

            vm = psutil.virtual_memory()
            sw = psutil.swap_memory()
            try:
                la1, la5, la15 = os.getloadavg()
            except Exception:
                la1, la5, la15 = 0.0, 0.0, 0.0
            cpu_total_pct = psutil.cpu_percent(interval=None)
            uptime_sec = int(max(0, now - psutil.boot_time()))

            # 2. Проверка процессов через /proc
            zombies = 0
            active_pids = set()
            game_pids = set()
            proc_samples = []
            game_detected = False

            for proc in psutil.process_iter(["pid", "name", "status", "memory_info", "exe", "cpu_percent", "num_threads"]):
                try:
                    info = proc.info
                    pid = info["pid"]
                    name = info["name"] or str(pid)
                    st = info["status"]
                    active_pids.add(pid)

                    if st == psutil.STATUS_ZOMBIE:
                        zombies += 1
                        continue

                    exe = info["exe"] or ""
                    cpu = round(info["cpu_percent"] or 0.0, 1)
                    rss_mb = round((info["memory_info"].rss / (1024 * 1024)), 1) if info["memory_info"] else 0.0
                    nthreads = info["num_threads"] or 1

                    if name.lower() in GAME_PROC_NAMES or "steamapps/common/" in exe or "/proton" in exe.lower():
                        game_pids.add(pid)

                    if pid > 2:
                        proc_samples.append({
                            "pid": pid,
                            "name": name,
                            "cpu": cpu,
                            "rss_mb": int(rss_mb),
                        })

                    if pid in dismissed_pids:
                        continue
                    proc_trusted = is_whitelisted_proc(name, exe)
                    is_kthread = (not exe and rss_mb == 0.0) or name.startswith(KERNEL_THREAD_PREFIXES)

                    # 2a. Долгое состояние D (исключая ядерные потоки kworker и др.)
                    if st == psutil.STATUS_DISK_SLEEP and not is_kthread:
                        since = d_state_since.setdefault(pid, now)
                        if now - since >= D_STATE_SEC:
                            enqueue_event({
                                "kind": "d_state_hang",
                                "severity": "warning",
                                "source": f"{name}({pid})",
                                "title": f"ЗАВИСАНИЕ I/O (D-STATE >{D_STATE_SEC}с): {name}",
                                "details": f"pid={pid}, duration={int(now - since)}s",
                            })
                    else:
                        d_state_since.pop(pid, None)

                    # 2b. Однопоточный CPU Spin (избегаем ложных срабатываний на многопоточной нагрузке)
                    if cpu >= 95.0 and (nthreads <= 4 or (cpu / max(1, nthreads)) >= 85.0) and not proc_trusted:
                        vctx = int(read_status_field(pid, "voluntary_ctxt_switches") or 0)
                        prev = spin_tracker.get(pid)
                        if prev is None:
                            spin_tracker[pid] = (now, vctx)
                        else:
                            t0, v0 = prev
                            if now - t0 >= SPIN_SEC and (vctx - v0) <= 5:
                                enqueue_event({
                                    "kind": "cpu_spin",
                                    "severity": "warning",
                                    "source": f"{name}({pid})",
                                    "title": f"CPU SPIN ~{int(cpu)}%: {name} (PID {pid})",
                                    "details": f"threads={nthreads}, voluntary_ctxt_switches_delta={vctx - v0}",
                                    "proposed_action": {
                                        "label": f"Завершить {name} (PID {pid})",
                                        "kind": "kill_pid",
                                        "target": pid,
                                        "proc_name": name,
                                    },
                                })
                                spin_tracker[pid] = (now, vctx)
                    else:
                        spin_tracker.pop(pid, None)

                    # 2c. Резкая утечка памяти (VmRSS)
                    prev_rss = rss_history.get(pid)
                    if prev_rss is not None and not proc_trusted:
                        delta = rss_mb - prev_rss
                        if delta >= 150.0:
                            cnt, total_delta = rss_growth_streak.get(pid, (0, 0.0))
                            cnt += 1
                            total_delta += delta
                            rss_growth_streak[pid] = (cnt, total_delta)
                            if (cnt >= 2 and total_delta >= RSS_LEAK_MB) or delta >= (RSS_LEAK_MB * 2):
                                enqueue_event({
                                    "kind": "memory_leak",
                                    "severity": "critical",
                                    "source": f"{name}({pid})",
                                    "title": f"РЕЗКИЙ РОСТ RAM (+{int(total_delta)} МБ): {name}",
                                    "details": f"pid={pid}, rss={int(rss_mb)}MB, streak={cnt}",
                                    "proposed_action": {
                                        "label": f"Завершить {name} (PID {pid})",
                                        "kind": "kill_pid",
                                        "target": pid,
                                        "proc_name": name,
                                    },
                                })
                                rss_growth_streak[pid] = (0, 0.0)
                        else:
                            rss_growth_streak.pop(pid, None)
                    rss_history[pid] = rss_mb

                    # 2d. Красные флаги безопасности
                    is_temp_exe = exe.startswith(("/tmp/", "/dev/shm/", "/var/tmp/", "memfd:")) and not exe.startswith("/tmp/.mount_")
                    is_deleted_suspicious = "(deleted)" in exe and (
                        is_temp_exe or not exe.startswith(("/nix/store/", "/usr/", "/run/current-system/"))
                    )
                    if (is_temp_exe or is_deleted_suspicious) and not proc_trusted:
                        flag_key = ("suspicious_exe", pid)
                        if flag_key not in reported_static_flags:
                            reported_static_flags.add(flag_key)
                            enqueue_event({
                                "kind": "suspicious_proc",
                                "severity": "critical",
                                "source": f"{name}({pid})",
                                "title": f"ПОДОЗРИТЕЛЬНЫЙ ЗАПУСК: {name} ({exe})",
                                "details": f"pid={pid}, exe={exe}",
                                "proposed_action": {
                                    "label": f"Завершить {name} (PID {pid})",
                                    "kind": "kill_pid",
                                    "target": pid,
                                    "proc_name": name,
                                },
                            })
                    if not proc_trusted and ("ld_preload", pid) not in reported_static_flags:
                        try:
                            with open(f"/proc/{pid}/environ", "rb") as ef:
                                env_bytes = ef.read(16384)
                            for entry_b in env_bytes.split(b"\x00"):
                                if entry_b.startswith(b"LD_PRELOAD="):
                                    val = entry_b.split(b"=", 1)[1].decode("utf-8", errors="ignore").strip()
                                    bad_libs = [
                                        p for p in val.replace(":", " ").split()
                                        if p.startswith(("/tmp/", "/dev/shm/", "/home/", "/var/tmp/"))
                                        and not any(m in p for m in TRUSTED_PRELOAD_MARKERS)
                                    ]
                                    if bad_libs:
                                        reported_static_flags.add(("ld_preload", pid))
                                        enqueue_event({
                                            "kind": "suspicious_proc",
                                            "severity": "warning",
                                            "source": f"{name}({pid})",
                                            "title": f"ПОДОЗРИТЕЛЬНЫЙ LD_PRELOAD: {name} (PID {pid})",
                                            "details": f"pid={pid}, libs={','.join(bad_libs)}",
                                            "proposed_action": {
                                                "label": f"Завершить {name} (PID {pid})",
                                                "kind": "kill_pid",
                                                "target": pid,
                                                "proc_name": name,
                                            },
                                        })
                                    break
                        except Exception:
                            pass
                except (psutil.NoSuchProcess, psutil.AccessDenied):
                    continue

            game_detected = is_game_window_focused(game_pids)
            top_cpu = sorted(proc_samples, key=lambda p: p["cpu"], reverse=True)[:5]
            top_ram = sorted(proc_samples, key=lambda p: p["rss_mb"], reverse=True)[:5]

            with state_lock:
                # Автоматически удаляем зависшие kill_pid карточки уже завершившихся процессов
                dead_action_ids = [
                    aid for aid, a in runtime["pending_actions"].items()
                    if a.get("kind") in ("kill_pid", "force_kill_pid")
                    and a.get("target") is not None
                    and str(a.get("target")).isdigit()
                    and int(a["target"]) not in active_pids
                ]
                for aid in dead_action_ids:
                    runtime["pending_actions"].pop(aid, None)
                runtime["vpn_up"] = vpn_up
                runtime["net_up"] = net_up
                runtime["btrfs"] = btrfs_vols
                runtime["psi"] = {"cpu": psi_cpu, "memory": psi_mem, "io": psi_io}
                runtime["telemetry"] = {
                    "cpu_pct": round(cpu_total_pct, 1),
                    "load_1m": round(la1, 2),
                    "load_5m": round(la5, 2),
                    "load_15m": round(la15, 2),
                    "uptime_sec": uptime_sec,
                    "ram_used_gb": round((vm.total - vm.available) / (1024 ** 3), 1),
                    "ram_total_gb": round(vm.total / (1024 ** 3), 1),
                    "ram_avail_gb": round(vm.available / (1024 ** 3), 1),
                    "ram_pct": round(vm.percent, 1),
                    "swap_used_gb": round(sw.used / (1024 ** 3), 1),
                    "swap_total_gb": round(sw.total / (1024 ** 3), 1),
                    "swap_pct": round(sw.percent, 1),
                    "cpu_c": cpu_c,
                    "nvme_max_c": nvme_max_c,
                    "nvme_temps": temps.get("nvme_temps", []),
                    "gpu_c": temps.get("gpu_c"),
                    "gpu_util": temps.get("gpu_util"),
                    "gpu_vram_used_mb": temps.get("gpu_vram_used_mb"),
                    "gpu_vram_total_mb": temps.get("gpu_vram_total_mb"),
                    "rx_kbps": rx_kbps,
                    "tx_kbps": tx_kbps,
                    "primary_iface": primary_iface,
                    "game_detected": game_detected,
                    "top_cpu": top_cpu,
                    "top_ram": top_ram,
                }

            for d in (d_state_since, spin_tracker, rss_history, rss_growth_streak):
                for dead in list(d.keys()):
                    if dead not in active_pids:
                        d.pop(dead, None)
            dismissed_pids.intersection_update(active_pids)
            reported_static_flags.difference_update(
                {k for k in reported_static_flags if k[1] not in active_pids}
            )

            if zombies >= 15:
                enqueue_event({
                    "kind": "zombie_spike",
                    "severity": "warning",
                    "source": "proc:zombies",
                    "title": f"НАКОПЛЕНИЕ ЗОМБИ-ПРОЦЕССОВ ({zombies})",
                    "details": f"zombie_count={zombies}",
                })

            # 3. Новые неожиданные внешние слушающие порты
            try:
                allowed_ports = get_effective_ports()
                cur_port_owners = {}
                for c in psutil.net_connections(kind="inet"):
                    if c.status == "LISTEN" and c.laddr and not c.laddr.ip.startswith("127.") and c.laddr.ip != "::1":
                        cur_port_owners.setdefault(c.laddr.port, c.pid)
                new_ports = set(cur_port_owners.keys()) - known_listen_ports
                if new_ports:
                    known_listen_ports |= new_ports
                    for port in sorted(new_ports):
                        if port < 1024 or port in allowed_ports or (1714 <= port <= 1764):
                            continue
                        owner_pid = cur_port_owners.get(port)
                        owner_name = ""
                        owner_exe = ""
                        if owner_pid:
                            try:
                                op = psutil.Process(owner_pid)
                                owner_name = op.name()
                                owner_exe = op.exe()
                            except Exception:
                                pass
                        if owner_name and is_whitelisted_proc(owner_name, owner_exe):
                            continue
                        proc_label = f" ({owner_name}, PID {owner_pid})" if owner_name else ""
                        enqueue_event({
                            "kind": "suspicious_proc",
                            "severity": "info",
                            "source": f"port:{port}",
                            "title": f"НОВЫЙ ВНЕШНИЙ ПОРТ: {port}{proc_label}",
                            "details": f"tcp_listen_port={port}, process={owner_name or 'unknown'}, pid={owner_pid}",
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

    load_persistent_state()
    write_state()
    threading.Thread(target=event_worker, daemon=True).start()
    threading.Thread(target=socket_server, daemon=True).start()
    if ENABLE_JOURNAL_WATCH or ENABLE_AUTH_WATCH:
        threading.Thread(target=journal_watcher, daemon=True).start()
    if ATMOS_ENABLED or DEGRADATION_ENABLE:
        threading.Thread(target=atmosphere_loop, daemon=True).start()
    monitor_loop()
  '';

  # CLI-утилита saps-ctl v2
  sapsCtl = pkgs.writeShellScriptBin "saps-ctl" ''
    set -euo pipefail
    SOCK="${config.saps.socketPath}"

    ${pkgs.python3}/bin/python3 - "$SOCK" "$@" <<'PY'
import datetime, json, re, socket, subprocess, sys, time

sock_path = sys.argv[1]
raw_args = sys.argv[2:]
json_mode = False
args = []
for a in raw_args:
    if a == "--json":
        json_mode = True
    else:
        args.append(a)

cmd = args[0] if args else "status"
rest = args[1:]

def send(obj, timeout=18.0):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(timeout)
    s.connect(sock_path)
    s.sendall((json.dumps(obj, ensure_ascii=False) + "\n").encode("utf-8"))
    chunks = []
    while True:
        chunk = s.recv(65536)
        if not chunk:
            break
        chunks.append(chunk)
        if b"\n" in chunk:
            break
    s.close()
    raw = b"".join(chunks).decode("utf-8", errors="ignore").strip()
    return json.loads(raw) if raw else {}

def parse_duration(spec):
    # Поддержка 30s, 15m, 1h30m, 2h, а также HH:MM
    m_clock = re.match(r"^(\d{1,2}):(\d{2})$", spec)
    if m_clock:
        hh, mm = int(m_clock.group(1)), int(m_clock.group(2))
        now = datetime.datetime.now()
        target = now.replace(hour=hh, minute=mm, second=0, microsecond=0)
        if target <= now:
            target += datetime.timedelta(days=1)
        return max(1, int((target - now).total_seconds()))
    total = 0
    matched = False
    for num, unit in re.findall(r"(\d+)([smhd]?)", spec.lower()):
        if not num:
            continue
        matched = True
        n = int(num)
        mult = {"": 60, "s": 1, "m": 60, "h": 3600, "d": 86400}[unit]
        total += n * mult
    if not matched or total <= 0:
        raise ValueError(f"Некорректная длительность: {spec}")
    return total

def parse_toggle_arg(val):
    if not val:
        return "toggle"
    v = val[0].lower()
    if v in ("on", "1", "true", "yes"):
        return True
    if v in ("off", "0", "false", "no"):
        return False
    return "toggle"

def print_usage():
    print(
        "SAPS Control CLI (QuietOS)\n"
        "Использование: saps-ctl [--json] <команда> [аргументы]\n\n"
        "Основные команды:\n"
        "  status                    Сводка телеметрии и статуса SAPS\n"
        "  ask [-s] [--no-ctx] <..>  Вопрос ИИ-ассистенту (инструменты + /h, /n для Antigravity)\n"
        "  brief [-s]                Оперативный брифинг состояния системы\n"
        "  inspect-proc <pid|name>   Глубокая инспекция процесса\n"
        "  inspect-svc <unit> [N]    Статус и журнал systemd-юнита\n"
        "  ports [filter]            Слушающие TCP/UDP порты\n"
        "  run [--root] <cmd...>     Предложить команду на подтверждение [Y/N]\n"
        "  delegate [--model hydrogen|neon] [--dir PATH] <задача>  Фоновый Antigravity (Medium)\n"
        "  jobs | cancel-job <id>    Список / отмена фоновых задач Antigravity\n"
        "  remind <15m|21:30> <txt>  Установить напоминание (озвучка + уведомление)\n"
        "  reminders                 Список активных напоминаний\n"
        "  cancel-reminder <id>      Отменить напоминание\n"
        "  diagnose <unit>           ИИ-диагностика systemd-юнита по journalctl\n"
        "  failed                    Список упавших юнитов systemd\n"
        "  btdu                      Запросить аудит дисков Btrfs (btdu)\n"
        "  say [--severity S] [--degradation 0..2] <txt>  Озвучить фразу голосом SAPS\n"
        "  morning-briefing [--force] [--no-speak]  Утренний брифинг «телеметрия поверхности»\n"
        "  degradation [status|set <0..100>|reset]   Счётчик деградации / характера SAPS\n"
        "  smart-air                 Состояние «Умного эфира» (занятость / очередь)\n"
        "  test-phantom [--now]      Тест лорного фантомного события\n"
        "  test-audio <0|1|2> [txt]  Тест динамической деградации звука через saps-speak\n"
        "  hush                      Немедленно прервать текущую озвучку\n"
        "  mute [on|off|toggle]      Выключить/включить голос уведомлений\n"
        "  quiet [on|off|toggle]     Режим Не беспокоить (DND)\n"
        "  auto-quiet [on|off]       Авто-тишина во время игр\n"
        "  auto-open [on|off]        Авто-открытие панели при критических событиях\n"
        "  set-voice <v>             fish | irina | dmitri | saps-en\n"
        "  set-model <m>             qwen3.5-4b | gemma4-e4b\n"
        "  set-volume <-30..-2>      Громкость PA в dBFS\n"
        "  whitelist [list|add|rm]   Управление белым списком процессов\n"
        "  approve|deny|whitelist-action <id>  Обработка Human-in-the-Loop карточки\n"
        "  test-ai [prompt]          Проверка Gemini API\n"
        "  test-alert                Тестовый критический алерт\n"
        "  clear | clear-chat        Очистить события / историю чата"
    )

try:
    if cmd in ("help", "-h", "--help"):
        print_usage()
        sys.exit(0)

    if cmd == "status":
        r = send({"type": "status"})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            t = r.get("telemetry", {})
            deg = r.get("degradation", {})
            air = r.get("smart_air", {})
            air_str = f"BUSY({air.get('busy_reason')})" if air.get("busy") else "CLEAR"
            print(f"SAPS // AI={r.get('ai_mode')} ({r.get('ai_model_active')}) | VOICE={r.get('voice')} ({r.get('volume_db')}dB) | MUTE={r.get('muted')} QUIET={r.get('effective_quiet')}")
            print(f"CPU={t.get('cpu_pct', 0)}% (LA {t.get('load_1m', 0)}) | RAM={t.get('ram_used_gb', 0)}/{t.get('ram_total_gb', 0)}G ({t.get('ram_pct', 0)}%) | TEMPS: CPU={t.get('cpu_c')}C NVMe={t.get('nvme_max_c')}C GPU={t.get('gpu_c')}C")
            print(f"NET={'UP' if r.get('net_up') else 'DOWN'} ({t.get('primary_iface') or '-'}) | VPN {r.get('vpn_iface')}={'UP' if r.get('vpn_up') else 'DOWN'} | FAILED={len(r.get('failed_units', []))} | PENDING={len(r.get('pending_actions', []))}")
            print(f"DRIFT=T{deg.get('tier', 0)}({deg.get('score', 0)}) | AIR={air_str} Q={air.get('queued', 0)}")
            for v in r.get("btrfs", []):
                if "error" not in v:
                    print(f"  BTRFS [{v.get('name')}] {v.get('path')}: free={v.get('free_gb')}G/{v.get('size_gb')}G unalloc={v.get('unallocated_gb')}G")

    elif cmd == "ask":
        speak_f = False
        ctx_f = True
        p_parts = []
        for a in rest:
            if a in ("-s", "--speak"):
                speak_f = True
            elif a == "--no-ctx":
                ctx_f = False
            else:
                p_parts.append(a)
        prompt = " ".join(p_parts).strip()
        if not prompt:
            print("Укажите вопрос: saps-ctl ask <вопрос>", file=sys.stderr)
            sys.exit(2)
        r = send({"type": "ask", "prompt": prompt, "include_context": ctx_f, "speak": speak_f}, timeout=45.0)
        print(json.dumps(r, ensure_ascii=False) if json_mode else r.get("reply", ""))

    elif cmd == "brief":
        speak_f = any(a in ("-s", "--speak") for a in rest)
        r = send({"type": "brief", "speak": speak_f}, timeout=45.0)
        print(json.dumps(r, ensure_ascii=False) if json_mode else r.get("reply", ""))

    elif cmd == "remind" and len(rest) >= 2:
        delay = parse_duration(rest[0])
        text = " ".join(rest[1:])
        r = send({"type": "remind", "delay_sec": delay, "text": text})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            rem = r.get("reminder", {})
            print(f"[OK] Напоминание [{rem.get('id')}] в {rem.get('due_str')}: {rem.get('text')}")

    elif cmd == "reminders":
        r = send({"type": "status"})
        rems = r.get("reminders", [])
        if json_mode:
            print(json.dumps(rems, ensure_ascii=False))
        elif not rems:
            print("Активных напоминаний нет.")
        else:
            now = time.time()
            for x in rems:
                mins = max(0, int((x.get("due_ts", 0) - now) // 60))
                print(f"[{x.get('id')}] {x.get('due_str')} (через ~{mins}м): {x.get('text')}")

    elif cmd == "cancel-reminder" and rest:
        r = send({"type": "cancel_reminder", "id": rest[0]})
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "diagnose" and rest:
        r = send({"type": "diagnose_unit", "unit": rest[0]}, timeout=45.0)
        print(json.dumps(r, ensure_ascii=False) if json_mode else r.get("reply", ""))

    elif cmd == "failed":
        r = send({"type": "status"})
        units = r.get("failed_units", [])
        if json_mode:
            print(json.dumps(units, ensure_ascii=False))
        else:
            print("\n".join(units) if units else "Сбойных юнитов systemd нет.")

    elif cmd == "btdu":
        r = send({
            "type": "request_action",
            "kind": "run_btdu",
            "target": "all",
            "label": "Запустить аудит дисков btdu",
            "title": "АУДИТ BTRFS (BTDU)",
            "diagnosis": "Запустить фоновое сканирование btdu для обновления карты занятого места?",
        })
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "nix-gc":
        r = send({
            "type": "request_action",
            "kind": "nix_gc",
            "target": "14d",
            "label": "Очистить Nix Store (>14 дней)",
            "title": "СБОРКА МУСОРА NIX",
            "diagnosis": "Выполнить nix-collect-garbage --delete-older-than 14d?",
        })
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "request-kill" and rest:
        pid = int(rest[0])
        pname = rest[1] if len(rest) > 1 else f"PID {pid}"
        r = send({
            "type": "request_action",
            "kind": "kill_pid",
            "target": pid,
            "proc_name": pname,
            "label": f"Завершить {pname} (PID {pid})",
            "title": f"ЗАВЕРШЕНИЕ ПРОЦЕССА: {pname}",
            "diagnosis": f"Отправить SIGTERM процессу {pname} (PID {pid})?",
        })
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "request-restart" and rest:
        unit = rest[0]
        r = send({
            "type": "request_action",
            "kind": "restart_service",
            "target": unit,
            "label": f"Перезапустить {unit}",
            "title": f"ПЕРЕЗАПУСК: {unit}",
            "diagnosis": f"Перезапустить системный юнит {unit}?",
        })
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "hush":
        print(json.dumps(send({"type": "hush"}), ensure_ascii=False))

    elif cmd == "say":
        sev = "info"
        deg_ovr = None
        parts = []
        i = 0
        while i < len(rest):
            if rest[i] == "--severity" and i + 1 < len(rest):
                sev = rest[i + 1]
                i += 2
            elif rest[i] == "--degradation" and i + 1 < len(rest):
                deg_ovr = int(rest[i + 1])
                i += 2
            else:
                parts.append(rest[i])
                i += 1
        payload = {"type": "say", "text": " ".join(parts), "severity": sev}
        if deg_ovr is not None:
            payload["degradation"] = deg_ovr
        r = send(payload)
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "morning-briefing":
        force_f = any(a == "--force" for a in rest)
        no_spk = any(a == "--no-speak" for a in rest)
        r = send({"type": "morning_briefing", "auto": False, "force": force_f, "speak": (False if no_spk else None)}, timeout=45.0)
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            print(r.get("report") or json.dumps(r, ensure_ascii=False))

    elif cmd == "degradation":
        sub = rest[0] if rest else "status"
        if sub == "reset":
            r = send({"type": "degradation", "op": "reset"})
        elif sub == "set" and len(rest) > 1:
            r = send({"type": "degradation", "op": "set", "score": float(rest[1])})
        else:
            r = send({"type": "degradation", "op": "get"})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            d = r.get("degradation", {})
            print(f"DEGRADATION: tier={d.get('tier', 0)} score={d.get('score', 0)}/100 | reasons={d.get('reasons', [])}")

    elif cmd == "smart-air":
        r = send({"type": "smart_air"})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            sa = r.get("smart_air", {})
            busy_r = sa.get("busy_reason") or ""
            air_txt = f"BUSY ({busy_r})" if sa.get("busy") else "CLEAR"
            print(f"SMART AIR: {air_txt} | queued={sa.get('queued', 0)}")

    elif cmd == "test-phantom":
        imm = any(a in ("--now", "--immediate") for a in rest)
        r = send({"type": "test_phantom", "immediate": imm})
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "test-audio" and rest:
        tier = str(max(0, min(2, int(rest[0]))))
        txt = " ".join(rest[1:]).strip() or "Substructure Seventeen telemetry nominal. Diagnostic check complete."
        subprocess.run(["/run/current-system/sw/bin/saps-speak", "--degradation", tier, txt], check=False)

    elif cmd == "mute":
        print(json.dumps(send({"type": "config", "muted": parse_toggle_arg(rest)}), ensure_ascii=False))

    elif cmd == "quiet":
        print(json.dumps(send({"type": "config", "quiet_mode": parse_toggle_arg(rest)}), ensure_ascii=False))

    elif cmd == "auto-quiet":
        print(json.dumps(send({"type": "config", "auto_quiet_games": parse_toggle_arg(rest)}), ensure_ascii=False))

    elif cmd == "auto-open":
        print(json.dumps(send({"type": "config", "auto_open_ui": parse_toggle_arg(rest)}), ensure_ascii=False))

    elif cmd == "whitelist":
        sub = rest[0] if rest else "list"
        if sub == "list":
            wl = send({"type": "status"}).get("extra_whitelist", [])
            print(json.dumps(wl, ensure_ascii=False) if json_mode else ("\n".join(wl) if wl else "Пользовательский белый список пуст."))
        elif sub == "add" and len(rest) > 1:
            print(json.dumps(send({"type": "config", "whitelist_add": rest[1]}), ensure_ascii=False))
        elif sub == "rm" and len(rest) > 1:
            print(json.dumps(send({"type": "config", "whitelist_rm": rest[1]}), ensure_ascii=False))
        else:
            sys.exit(2)

    elif cmd == "set-voice" and rest:
        print(json.dumps(send({"type": "config", "voice": rest[0]}), ensure_ascii=False))

    elif cmd == "set-model" and rest:
        print(json.dumps(send({"type": "config", "local_model": rest[0]}), ensure_ascii=False))

    elif cmd == "set-volume" and rest:
        print(json.dumps(send({"type": "config", "volume_db": int(rest[0])}), ensure_ascii=False))

    elif cmd == "approve" and rest:
        print(json.dumps(send({"type": "confirm", "id": rest[0], "decision": "APPROVE"}), ensure_ascii=False))

    elif cmd == "deny" and rest:
        print(json.dumps(send({"type": "confirm", "id": rest[0], "decision": "DENY"}), ensure_ascii=False))

    elif cmd == "whitelist-action" and rest:
        print(json.dumps(send({"type": "confirm", "id": rest[0], "decision": "WHITELIST"}), ensure_ascii=False))

    elif cmd == "clear":
        print(json.dumps(send({"type": "clear"}), ensure_ascii=False))

    elif cmd == "clear-chat":
        print(json.dumps(send({"type": "chat_clear"}), ensure_ascii=False))

    elif cmd == "test-ai":
        prompt = " ".join(rest) if rest else None
        r = send({"type": "test_ai", "prompt": prompt}, timeout=45.0)
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "test-alert":
        r = send({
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
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "inspect-proc" and rest:
        r = send({"type": "inspect_process", "query": " ".join(rest)})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            for p in r.get("processes", []):
                print(f"[{p['pid']}] {p['name']} user={p['username']} cpu={p['cpu_pct']}% rss={p['rss_mb']}MB st={p['status']} exe={p['exe']}")
                print(f"    cmd: {p['cmdline']}")
            if not r.get("processes"):
                print("Процессы не найдены.")

    elif cmd == "inspect-svc" and rest:
        unit = rest[0]
        lines = int(rest[1]) if len(rest) > 1 else 30
        r = send({"type": "inspect_service", "unit": unit, "lines": lines})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            props = r.get("properties", {})
            print(f"{unit}: Active={props.get('ActiveState')} ({props.get('SubState')}) Result={props.get('Result')} MainPID={props.get('MainPID')}")
            print(r.get("journal", ""))

    elif cmd == "ports":
        flt = " ".join(rest) if rest else ""
        r = send({"type": "inspect_ports", "filter": flt})
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        else:
            for p in r.get("ports", []):
                print(f"{p['proto'].upper():4s} {p['ip']}:{p['port']} -> {p['process'] or '?'} (PID {p['pid']})")

    elif cmd == "run" and rest:
        as_user = True
        c_parts = []
        for a in rest:
            if a == "--root":
                as_user = False
            else:
                c_parts.append(a)
        cmd_str = " ".join(c_parts).strip()
        if not cmd_str:
            sys.exit(2)
        r = send({
            "type": "request_action",
            "kind": "run_command",
            "target": cmd_str,
            "run_as_user": as_user,
            "label": f"Выполнить: {cmd_str[:48]}",
            "title": f"КОМАНДА ({'USER' if as_user else 'ROOT'})",
            "diagnosis": f"Выполнить команду: {cmd_str}",
        })
        print(json.dumps(r, ensure_ascii=False))

    elif cmd == "delegate" and rest:
        tier = "hydrogen"
        wdir = None
        t_parts = []
        i = 0
        while i < len(rest):
            if rest[i] == "--model" and i + 1 < len(rest):
                tier = rest[i + 1]
                i += 2
            elif rest[i] == "--dir" and i + 1 < len(rest):
                wdir = rest[i + 1]
                i += 2
            else:
                t_parts.append(rest[i])
                i += 1
        task_txt = " ".join(t_parts).strip()
        if not task_txt:
            sys.exit(2)
        r = send({"type": "delegate_agy", "task": task_txt, "tier": tier, "workspace": wdir}, timeout=25.0)
        if json_mode:
            print(json.dumps(r, ensure_ascii=False))
        elif r.get("ok"):
            j = r["job"]
            print(f"[OK] Antigravity #{j['id']} запущен ({j['model']}, {j['workspace']})")
        else:
            print(f"[ERR] {r.get('error')}", file=sys.stderr)
            sys.exit(1)

    elif cmd == "jobs":
        r = send({"type": "agy_jobs"})
        jobs = r.get("jobs", [])
        if json_mode:
            print(json.dumps(jobs, ensure_ascii=False))
        elif not jobs:
            print("Фоновых задач Antigravity нет.")
        else:
            for j in jobs[-10:]:
                task_s = (j.get("task") or "")[:70]
                print(f"[{j.get('id')}] {j.get('status')} | {j.get('model')} | {j.get('time_str')} | {task_s}")

    elif cmd == "cancel-job" and rest:
        print(json.dumps(send({"type": "cancel_agy_job", "id": rest[0]}), ensure_ascii=False))

    else:
        print_usage()
        sys.exit(2)
except Exception as e:
    print(json.dumps({"ok": False, "error": str(e)}, ensure_ascii=False) if json_mode else f"[SAPS Error] {e}", file=sys.stderr)
    sys.exit(1)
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

    cpuTempWarnC = lib.mkOption {
      type = lib.types.int;
      default = 85;
      description = "Порог предупреждения температуры CPU (°C).";
    };

    cpuTempCritC = lib.mkOption {
      type = lib.types.int;
      default = 95;
      description = "Критический порог температуры CPU (°C).";
    };

    nvmeTempWarnC = lib.mkOption {
      type = lib.types.int;
      default = 68;
      description = "Порог предупреждения температуры NVMe (°C).";
    };

    nvmeTempCritC = lib.mkOption {
      type = lib.types.int;
      default = 75;
      description = "Критический порог температуры NVMe (°C).";
    };

    enableJournalWatch = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Наблюдать за earlyoom и критическими ошибками ядра через journalctl.";
    };

    enableAuthWatch = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Наблюдать за ошибками авторизации (sudo, su, sshd, login, polkit) через journalctl.";
    };

    autoQuietInGames = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Автоматически включать тихий режим (без озвучки и авто-открытия панели) при запущенных играх.";
    };

    cpuSpinWhitelist = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "nix" "nix-daemon" "nix-build" "nixos-rebuild"
        "cc1" "cc1plus" "rustc" "cargo" "ld" "lld" "clang" "gcc" "go" "java" "node" "python" "python3" "esbuild" "vite" "rg" "git"
        "steam" "steamwebhelper" "reaper" "pressure-vessel" "srt-bwrap" "bwrap" "gamescope" "wine" "wineserver" "proton" "factorio" "ProjectZomboid"
        "antigravity-ide" "antigravity" "agy" "codex" "claude" "electron" "firefox" "chromium" "chrome" "Discord" "AyuGram"
        "kdeconnectd" "localsend" "openrgb" "quickshell" "niri" "pipewire" "wireplumber"
        "llama-server" "ffmpeg" "obs" "btrfs" "btdu" "sox" "piper" "tar" "gzip" "zstd" "xz"
      ];
      description = "Белый список процессов, исключенных из детектора CPU-spin / утечек / красных флагов.";
    };

    allowedListenPorts = lib.mkOption {
      type = lib.types.listOf lib.types.int;
      default = [
        5353 5355      # mDNS / LLMNR
        27036 27037 27060 # Steam Remote Play / In-Home Streaming
        53317          # LocalSend
      ];
      description = "Список разрешенных внешних TCP-портов, на открытие которых SAPS не реагирует (плюс диапазон KDE Connect 1714-1764).";
    };
  };

  options.saps.atmosphere = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить атмосферные системы SAPS (ложные срабатывания, скрытая деградация характера и «Умный эфир»).";
    };

    phantomEnable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Разрешить редкие фоновые ложные срабатывания (лорные фразы Substructure 17).";
    };

    phantomCheckIntervalSec = lib.mkOption {
      type = lib.types.int;
      default = 7200;
      description = "Интервал проверки вероятности ложного срабатывания (сек, по умолчанию раз в 2 часа).";
    };

    phantomChance = lib.mkOption {
      type = lib.types.float;
      default = 0.02;
      description = "Шанс ложного срабатывания за одну проверку (0.02 = 2%).";
    };

    phantomMinCooldownSec = lib.mkOption {
      type = lib.types.int;
      default = 14400;
      description = "Минимальная пауза между фантомными событиями (сек).";
    };

    degradationEnable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Включить скрытый счётчик деградации характера и динамическую деградацию звука.";
    };

    smartAirEnable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Включить «Умный эфир»: ждать окончания видео/звонка/полноэкранных игр + паузу тишины перед фантомным событием.";
    };

    smartAirSilenceSec = lib.mkOption {
      type = lib.types.int;
      default = 12;
      description = "Сколько секунд полной тишины выждать после освобождения эфира (10-15 сек).";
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
