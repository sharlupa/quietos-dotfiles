# SAPS Этап 7: Интеграция с Antigravity CLI (Hydrogen/Neon Medium) и встроенный MCP-сервер saps-mcp
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.antigravity;
  targetUser = config.saps.user;

  sapsMcpPy = pkgs.writeScript "saps-mcp.py" ''
    #!${pkgs.python3}/bin/python3
    import json, socket, sys

    SOCK_PATH = "${config.saps.socketPath}"

    TOOLS = [
        {
            "name": "saps_status",
            "description": "Получить текущую телеметрию SAPS: CPU, RAM/ZRAM, температуры CPU/NVMe/GPU, PSI, сеть/VPN, тома Btrfs и топ btdu, сбойные юниты systemd, недавние события и фоновые задачи Antigravity.",
            "inputSchema": {
                "type": "object",
                "properties": {},
            },
        },
        {
            "name": "saps_inspect_process",
            "description": "Глубокая инспекция процесса по PID или подстроке имени/cmdline: пути exe/cwd, cmdline, CPU, RSS, потоки, дочерние процессы и сетевые сокеты.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "query": {"type": "string", "description": "PID (число) или имя/подстрока процесса"},
                },
                "required": ["query"],
            },
        },
        {
            "name": "saps_inspect_service",
            "description": "Проверка статуса systemd-юнита (systemctl show) и последних строк его журнала (journalctl).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "unit": {"type": "string", "description": "Имя systemd-юнита, например NetworkManager.service"},
                    "lines": {"type": "integer", "description": "Число строк журнала (1..80, по умолчанию 30)"},
                },
                "required": ["unit"],
            },
        },
        {
            "name": "saps_inspect_ports",
            "description": "Список открытых слушающих TCP/UDP-портов с владельцем процесса и PID.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "filter": {"type": "string", "description": "Необязательный фильтр по номеру порта или имени процесса"},
                },
            },
        },
        {
            "name": "saps_read_journal",
            "description": "Чтение системного журнала journalctl (фильтрация по юниту или 'kernel', приоритету, подстроке grep).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "unit": {"type": "string", "description": "Юнит systemd, 'kernel' или пусто для всех"},
                    "priority": {"type": "string", "description": "Приоритет (emerg, alert, crit, err, warning, notice, info, debug)"},
                    "lines": {"type": "integer", "description": "Количество строк (1..80, по умолчанию 25)"},
                    "grep": {"type": "string", "description": "Фильтр текста (-g)"},
                },
            },
        },
        {
            "name": "saps_propose_action",
            "description": "Предложить оператору действие через Human-in-the-Loop [Y/N] в консоли SAPS (завершение процесса, перезапуск/запуск/остановка сервиса, выполнение команды, аудит btdu, очистка Nix).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "kind": {
                        "type": "string",
                        "enum": ["kill_pid", "force_kill_pid", "restart_service", "start_service", "stop_service", "run_command", "run_btdu", "nix_gc"],
                        "description": "Тип предлагаемого действия",
                    },
                    "target": {"type": "string", "description": "PID, имя юнита или shell-команда для run_command"},
                    "label": {"type": "string", "description": "Короткая подпись кнопки подтверждения"},
                    "reason": {"type": "string", "description": "Понятное объяснение, зачем нужно действие"},
                    "run_as_user": {"type": "boolean", "description": "Для run_command: true = от пользователя, false = от root (по умолчанию true)"},
                },
                "required": ["kind", "target", "label", "reason"],
            },
        },
        {
            "name": "saps_notify",
            "description": "Отправить уведомление оператору в ленту SAPS и Mako (опционально с голосовой озвучкой).",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "title": {"type": "string", "description": "Заголовок уведомления"},
                    "message": {"type": "string", "description": "Текст сообщения"},
                    "severity": {"type": "string", "enum": ["info", "warning", "critical", "emergency", "reminder"]},
                    "speak": {"type": "boolean", "description": "Озвучить ли сообщение голосом SAPS (по умолчанию false)"},
                },
                "required": ["title", "message"],
            },
        },
    ]

    def query_saps(payload, timeout=15.0):
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(timeout)
        s.connect(SOCK_PATH)
        s.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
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

    def handle_tool(name, args):
        if name == "saps_status":
            return query_saps({"type": "status"})
        if name == "saps_inspect_process":
            return query_saps({"type": "inspect_process", "query": str(args.get("query", ""))})
        if name == "saps_inspect_service":
            return query_saps({"type": "inspect_service", "unit": str(args.get("unit", "")), "lines": int(args.get("lines", 30))})
        if name == "saps_inspect_ports":
            return query_saps({"type": "inspect_ports", "filter": str(args.get("filter", ""))})
        if name == "saps_read_journal":
            return query_saps({
                "type": "read_journal",
                "unit": str(args.get("unit", "")),
                "priority": str(args.get("priority", "err")),
                "lines": int(args.get("lines", 25)),
                "grep": str(args.get("grep", "")),
            })
        if name == "saps_propose_action":
            return query_saps({
                "type": "request_action",
                "kind": args.get("kind"),
                "target": args.get("target"),
                "label": args.get("label"),
                "diagnosis": args.get("reason"),
                "title": args.get("label"),
                "run_as_user": bool(args.get("run_as_user", True)),
            })
        if name == "saps_notify":
            return query_saps({
                "type": "event",
                "kind": "agent_notice",
                "severity": args.get("severity", "info"),
                "source": "antigravity",
                "title": str(args.get("title", "SAPS // ANTIGRAVITY")),
                "diagnosis": str(args.get("message", "")),
                "speech": str(args.get("message", "")),
                "skip_ai": True,
                "quiet": not bool(args.get("speak", False)),
                "force": True,
            })
        return {"ok": False, "error": f"Unknown tool: {name}"}

    def write_resp(obj):
        sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\n")
        sys.stdout.flush()

    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except Exception as exc:
            print(f"[saps-mcp] invalid JSON: {exc}", file=sys.stderr, flush=True)
            continue

        req_id = req.get("id")
        method = req.get("method", "")
        params = req.get("params") or {}

        if method == "notifications/initialized" or req_id is None:
            continue

        try:
            if method == "initialize":
                result = {
                    "protocolVersion": params.get("protocolVersion", "2024-11-05"),
                    "capabilities": {"tools": {"listChanged": False}},
                    "serverInfo": {"name": "saps-mcp", "version": "2.1.0"},
                }
                write_resp({"jsonrpc": "2.0", "id": req_id, "result": result})
            elif method == "ping":
                write_resp({"jsonrpc": "2.0", "id": req_id, "result": {}})
            elif method == "tools/list":
                write_resp({"jsonrpc": "2.0", "id": req_id, "result": {"tools": TOOLS}})
            elif method == "tools/call":
                tname = params.get("name", "")
                targs = params.get("arguments") or {}
                res = handle_tool(tname, targs)
                is_err = (res.get("ok") is False)
                write_resp({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [{"type": "text", "text": json.dumps(res, ensure_ascii=False, indent=2)}],
                        "isError": is_err,
                    },
                })
            else:
                write_resp({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32601, "message": f"Method not found: {method}"},
                })
        except Exception as exc:
            if method == "tools/call":
                write_resp({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "result": {
                        "content": [{"type": "text", "text": json.dumps({"ok": False, "error": str(exc)}, ensure_ascii=False)}],
                        "isError": True,
                    },
                })
            else:
                write_resp({
                    "jsonrpc": "2.0",
                    "id": req_id,
                    "error": {"code": -32603, "message": str(exc)},
                })
  '';

  sapsMcp = pkgs.writeShellScriptBin "saps-mcp" ''
    exec ${sapsMcpPy} "$@"
  '';
in
{
  options.saps.antigravity = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить фоновую эскалацию сложных задач в Antigravity CLI (Hydrogen/Neon Medium) и MCP-сервер saps-mcp.";
    };

    installCli = lib.mkOption {
      type = lib.types.bool;
      default = config.nixpkgs.config.allowUnfree or false;
      description = "Установить пакет antigravity-cli (agy) в систему (требует allowUnfree = true).";
    };

    binary = lib.mkOption {
      type = lib.types.str;
      default = if cfg.installCli then "${pkgs.antigravity-cli}/bin/agy" else "agy";
      description = "Путь или имя исполняемого файла Antigravity CLI (agy).";
    };

    defaultWorkspace = lib.mkOption {
      type = lib.types.str;
      default = "/home/${targetUser}/rice";
      description = "Рабочий каталог по умолчанию для фоновых задач Antigravity (при отсутствии используется домашний каталог).";
    };

    timeoutSec = lib.mkOption {
      type = lib.types.int;
      default = 300;
      description = "Максимальный таймаут фонового запуска Antigravity CLI в секундах (--print-timeout).";
    };

    maxConcurrentJobs = lib.mkOption {
      type = lib.types.int;
      default = 2;
      description = "Максимум одновременных фоновых задач Antigravity CLI для защиты 16 ГБ ОЗУ.";
    };

    registerMcp = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Автоматически регистрировать MCP-сервер saps в ~/.gemini/config/mcp_config.json при сборке NixOS.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      sapsMcp
    ] ++ lib.optionals cfg.installCli [
      pkgs.antigravity-cli
    ];

    systemd.tmpfiles.rules = [
      "d /var/lib/saps/agy-logs 0755 root root -"
    ];

    system.activationScripts.saps-mcp-register = lib.mkIf cfg.registerMcp {
      deps = [ "users" ];
      text = ''
        USER_HOME="/home/${targetUser}"
        if [ -d "$USER_HOME" ]; then
          CFG_DIR="$USER_HOME/.gemini/config"
          MCP_FILE="$CFG_DIR/mcp_config.json"
          install -d -o ${targetUser} -g users "$CFG_DIR"
          ${pkgs.python3}/bin/python3 - "$MCP_FILE" <<'PY'
import json, os, sys

path = sys.argv[1]
entry = {
    "command": "/run/current-system/sw/bin/saps-mcp",
    "args": [],
    "timeoutSeconds": 60,
}

data = {}
if os.path.isfile(path) and os.path.getsize(path) > 0:
    try:
        with open(path, "r", encoding="utf-8") as f:
            parsed = json.load(f)
        if not isinstance(parsed, dict):
            print(f"[SAPS] Warning: {path} is not a JSON object, skipping saps-mcp registration.", file=sys.stderr)
            sys.exit(0)
        data = parsed
    except Exception as exc:
        print(f"[SAPS] Warning: {path} has invalid JSON ({exc}), skipping saps-mcp registration.", file=sys.stderr)
        sys.exit(0)

servers = data.get("mcpServers")
if not isinstance(servers, dict):
    servers = {}
servers["saps"] = entry
data["mcpServers"] = servers

tmp = path + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write("\n")
os.replace(tmp, path)
PY
          chown ${targetUser}:users "$MCP_FILE"
          chmod 644 "$MCP_FILE"
        fi
      '';
    };
  };
}
