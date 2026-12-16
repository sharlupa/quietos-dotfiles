# SAPS Этап 2: Пассивный контроль состояния сети и VPN (amn0) без вмешательства в DNS / nftables / маршруты
# Вы сами управляете AmneziaVPN штатным приложением; SAPS только отслеживает статус сети и туннеля
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.vpn;
  vpnIface = cfg.interface;

  # NetworkManager dispatcher: мгновенно уведомляет SAPS об обрыве связи с поверхностью, восстановлении канала и переключении VPN
  nmDispatcher = pkgs.writeShellScript "90-saps-network-watch" ''
    IFACE="''${1:-unknown}"
    ACTION="''${2:-unknown}"
    SOCK="${config.saps.socketPath}"

    SHOULD_NOTIFY=0
    SEVERITY="info"
    SUBTYPE=""
    TITLE=""
    DETAILS="iface=$IFACE action=$ACTION connectivity=''${CONNECTIVITY_STATE:-unknown}"

    is_vpn_iface() {
      case "$1" in
        "${vpnIface}"|amn*|wg*|awg*|tun*|tap*|tailscale*|proton*) return 0 ;;
        *) return 1 ;;
      esac
    }

    if is_vpn_iface "$IFACE" || [ "$ACTION" = "vpn-up" ] || [ "$ACTION" = "vpn-down" ]; then
      case "$ACTION" in
        down|vpn-down)
          SHOULD_NOTIFY=1
          SEVERITY="warning"
          SUBTYPE="vpn_down"
          TITLE="РЕЗЕРВНЫЙ ШЛЮЗ ОТКЛЮЧЁН ($IFACE)"
          ;;
        up|vpn-up)
          SHOULD_NOTIFY=1
          SEVERITY="info"
          SUBTYPE="vpn_up"
          TITLE="РЕЗЕРВНЫЙ ШЛЮЗ АКТИВЕН ($IFACE)"
          ;;
      esac
    elif [ "$ACTION" = "connectivity-change" ]; then
      case "''${CONNECTIVITY_STATE:-}" in
        NONE|PORTAL|LIMITED)
          SHOULD_NOTIFY=1
          SEVERITY="critical"
          SUBTYPE="net_down"
          TITLE="ПОТЕРЯН СИГНАЛ С ПОВЕРХНОСТЬЮ"
          ;;
        FULL)
          SHOULD_NOTIFY=1
          SEVERITY="info"
          SUBTYPE="net_up"
          TITLE="КАНАЛ СВЯЗИ ВОССТАНОВЛЕН"
          ;;
      esac
    elif [ "$IFACE" != "lo" ]; then
      case "$ACTION" in
        down)
          if ! ${pkgs.iproute2}/bin/ip route show default 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q .; then
            SHOULD_NOTIFY=1
            SEVERITY="critical"
            SUBTYPE="net_down"
            TITLE="ПОТЕРЯН СИГНАЛ С ПОВЕРХНОСТЬЮ ($IFACE)"
          fi
          ;;
        up)
          if ${pkgs.iproute2}/bin/ip route show default 2>/dev/null | ${pkgs.gnugrep}/bin/grep -q .; then
            SHOULD_NOTIFY=1
            SEVERITY="info"
            SUBTYPE="net_up"
            TITLE="КАНАЛ СВЯЗИ ВОССТАНОВЛЕН ($IFACE)"
          fi
          ;;
      esac
    fi

    if [ "$SHOULD_NOTIFY" = "1" ] && [ -S "$SOCK" ]; then
      ${pkgs.python3}/bin/python3 - "$SOCK" "$SEVERITY" "$TITLE" "$DETAILS" "$IFACE" "$ACTION" "$SUBTYPE" <<'PY'
import json, socket, sys, time
sock_path, severity, title, details, iface, action, subtype = sys.argv[1:8]
payload = {
    "type": "event",
    "kind": "network_change",
    "severity": severity,
    "source": iface,
    "title": title,
    "details": details,
    "meta": {"iface": iface, "action": action, "subtype": subtype},
    "timestamp": time.time(),
}
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(2.0)
try:
    s.connect(sock_path)
    s.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
finally:
    s.close()
PY
    fi
  '';
in
{
  options.saps.vpn = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить пассивный мониторинг сети и интерфейса VPN для SAPS (без изменения DNS и маршрутов).";
    };

    mode = lib.mkOption {
      type = lib.types.enum [ "amnezia-app" "systemd-awg" ];
      default = "amnezia-app";
      description = "Совместимость опции: используется пассивный режим наблюдения за интерфейсом VPN.";
    };

    interface = lib.mkOption {
      type = lib.types.str;
      default = "amn0";
      description = "Имя VPN-интерфейса для индикатора [NET.TUN] в SAPS (по умолчанию amn0 от AmneziaVPN).";
    };

    userUid = lib.mkOption {
      type = lib.types.int;
      default = 1000;
      description = "UID пользователя для Audio/Notify взаимодействия SAPS.";
    };
  };

  config = lib.mkIf cfg.enable {
    # Только легкий NetworkManager dispatcher — НЕ трогаем DNS, systemd-resolved, nftables и маршруты!
    networking.networkmanager.dispatcherScripts = [
      {
        source = nmDispatcher;
        type = "basic";
      }
    ];
  };
}
