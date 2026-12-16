# SAPS Этап 9: Утренний брифинг «телеметрия поверхности» при первом входе в графическую сессию
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.briefing;

  briefingTrigger = pkgs.writeShellScript "saps-morning-briefing-trigger" ''
    SOCK="${config.saps.socketPath}"
    DELAY="${toString cfg.delaySec}"

    if [ "$DELAY" -gt 0 ] 2>/dev/null; then
      sleep "$DELAY"
    fi

    # Дожидаемся появления сокета оркестратора (до 20 секунд)
    i=0
    while [ ! -S "$SOCK" ] && [ "$i" -lt 20 ]; do
      sleep 1
      i=$((i + 1))
    done

    if [ ! -S "$SOCK" ]; then
      exit 0
    fi

    ${pkgs.python3}/bin/python3 - "$SOCK" <<'PY' >/dev/null 2>&1 || true
import json, socket, sys

sock_path = sys.argv[1]
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(30.0)
try:
    s.connect(sock_path)
    s.sendall((json.dumps({"type": "morning_briefing", "auto": True}, ensure_ascii=False) + "\n").encode("utf-8"))
    s.recv(4096)
except Exception:
    pass
finally:
    try:
        s.close()
    except Exception:
        pass
PY
    exit 0
  '';
in
{
  options.saps.briefing = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить утренний брифинг SAPS («телеметрия поверхности») при первом логине в сутки.";
    };

    location = lib.mkOption {
      type = lib.types.str;
      default = "";
      description = "Город для сводки погоды wttr.in (пусто = автоопределение по IP).";
    };

    speak = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Озвучивать утренний брифинг голосом SAPS.";
    };

    delaySec = lib.mkOption {
      type = lib.types.int;
      default = 10;
      description = "Пауза (сек) после запуска графической сессии перед запросом брифинга (ожидание сети и аудио).";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.user.services."saps-morning-briefing" = {
      description = "SAPS Morning Surface Telemetry Briefing";
      after = [ "graphical-session.target" "pipewire.service" "wireplumber.service" "saps-ui.service" ];
      wantedBy = [ "graphical-session.target" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${briefingTrigger}";
      };
    };
  };
}
