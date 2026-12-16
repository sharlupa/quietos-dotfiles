# SAPS Этап 1: Защита 16 ГБ ОЗУ (zram + earlyoom + лимиты Nix) и самовосстановление сервисов
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.memory;

  alertSender = pkgs.writeShellScript "saps-ai-alert" ''
    set -euo pipefail
    UNIT="''${1:-unknown}"
    SOCK="${config.saps.socketPath}"
    UNIT_META=$(${pkgs.systemd}/bin/systemctl show -p Result,ExecMainStatus,ActiveState,SubState "$UNIT" 2>/dev/null | tr '\n' ' ' || echo "meta=unavailable")
    JOURNAL=$(${pkgs.systemd}/bin/journalctl -u "$UNIT" -n 30 --no-pager --output=short-iso 2>/dev/null || echo "journal unavailable")

    SEVERITY="critical"
    case "$UNIT" in
      earlyoom|earlyoom.service|NetworkManager|NetworkManager.service)
        SEVERITY="emergency"
        ;;
    esac

    if [ -S "$SOCK" ]; then
      ${pkgs.python3}/bin/python3 - "$UNIT" "$SOCK" "$SEVERITY" "$UNIT_META" "$JOURNAL" <<'PY'
import json, socket, sys, time
unit, sock_path, severity, meta, journal = sys.argv[1:6]
details = f"[{meta.strip()}]\n{journal[-1800:]}"
payload = {
    "type": "event",
    "kind": "service_failure",
    "severity": severity,
    "source": unit,
    "title": f"СБОЙ СЕРВИСА: {unit}",
    "details": details[-2200:],
    "timestamp": time.time(),
    "proposed_action": {
        "label": f"Перезапустить {unit}",
        "kind": "restart_service",
        "target": unit,
    },
}
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(3.0)
try:
    s.connect(sock_path)
    s.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
finally:
    s.close()
PY
    else
      echo "[SAPS ai-alert] Service failed: $UNIT ($UNIT_META) (orchestrator socket $SOCK not active)" >&2
    fi
  '';
in
{
  options.saps.memory = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить защиту 16 ГБ ОЗУ (earlyoom, zramSwap, лимиты Nix) и ai-alert@.";
    };

    maxJobs = lib.mkOption {
      type = lib.types.int;
      default = 2;
      description = "Лимит параллельных сборок Nix (nix.settings.max-jobs).";
    };

    cores = lib.mkOption {
      type = lib.types.int;
      default = 4;
      description = "Лимит потоков на одну сборку Nix (nix.settings.cores).";
    };

    watchedServices = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "NetworkManager"
        "earlyoom"
      ];
      description = "Системные сервисы, к которым подключается OnFailure=ai-alert@%n.service.";
    };
  };

  config = lib.mkIf cfg.enable {
    # 1. Быстрый сжатый zram-своп поверх дискового swap (приоритет 100 > -2)
    zramSwap = {
      enable = true;
      algorithm = "zstd";
      memoryPercent = 50;
      priority = 100;
    };

    # 2. Защита 16 ГБ ОЗУ: спасаем композитор и системные демоны, первыми снимаем браузеры/Electron
    services.earlyoom = {
      enable = true;
      freeMemThreshold = 5;
      freeSwapThreshold = 10;
      enableNotifications = false; # Оповещения идут через SAPS, без дублей
      extraArgs = [
        "-g"
        "--avoid" "(^|/)(niri|waybar|mako|quickshell|systemd|dbus-daemon|dbus-broker|pipewire|wireplumber|saps-orchestrat|NetworkManager|sshd)$"
        "--prefer" "(^|/)(firefox|chromium|chrome|electron|Discord|discord|Web Content|Isolated Web Co|antigravity)$"
      ];
    };

    # 3. Ограничение параллелизма сборок Nix (экономия 16 ГБ ОЗУ на Ryzen 5 5500)
    nix.settings = {
      max-jobs = lib.mkDefault cfg.maxJobs;
      cores = lib.mkDefault cfg.cores;
    };

    # 4. Шаблонный юнит оповещения + подключение OnFailure к ключевым системным сервисам
    systemd.services = {
      "ai-alert@" = {
        description = "SAPS Failure Alert Handler for %i";
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${alertSender} %i";
        };
      };
    } // (lib.listToAttrs (map (svc: {
      name = svc;
      value = {
        unitConfig.OnFailure = [ "ai-alert@%n.service" ];
        serviceConfig = {
          Restart = lib.mkDefault "on-failure";
          RestartSec = lib.mkDefault "3s";
        };
      };
    }) cfg.watchedServices));
  };
}
