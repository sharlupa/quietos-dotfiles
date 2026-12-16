# SAPS Этап 8: Контроль периферии и горячего подключения устройств (udev: USB-носители и аудиоустройства)
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.devices;

  sapsUdevNotify = pkgs.writeShellScript "saps-udev-notify" ''
    KIND="''${1:-usb}"
    ACTION="''${2:-add}"
    DEVNAME="''${3:-unknown}"
    LABEL="''${4:-unknown}"
    SOCK="${config.saps.socketPath}"

    if [ ! -S "$SOCK" ]; then
      exit 0
    fi

    ${pkgs.python3}/bin/python3 - "$SOCK" "$KIND" "$ACTION" "$DEVNAME" "$LABEL" >/dev/null 2>&1 <<'PY' || true
import json, os, socket, sys, time

sock_path, kind, action, devname, label = sys.argv[1:6]
clean_label = (label or "").replace("_", " ").strip() or os.path.basename(devname) or "device"

if kind == "audio":
    ev_kind = "device_audio"
    source = "audio"
    title = (
        f"АУДИОКАНАЛ ПЕРЕНАПРАВЛЕН ({clean_label})"
        if action == "add"
        else f"АУДИОУСТРОЙСТВО ОТКЛЮЧЕНО ({clean_label})"
    )
else:
    ev_kind = "device_usb"
    source = devname or "usb"
    title = (
        f"ОБНАРУЖЕН НЕИЗВЕСТНЫЙ НОСИТЕЛЬ: {clean_label}"
        if action == "add"
        else f"НОСИТЕЛЬ ОТКЛЮЧЁН: {clean_label}"
    )

payload = {
    "type": "event",
    "kind": ev_kind,
    "severity": "info",
    "source": source,
    "title": title,
    "details": f"dev={devname} action={action} label={clean_label}",
    "meta": {"action": action, "devname": devname, "label": clean_label},
    "timestamp": time.time(),
}

s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(1.0)
try:
    s.connect(sock_path)
    s.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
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
  options.saps.devices = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить реакцию SAPS на подключение USB-накопителей и аудиоустройств (udev + PipeWire).";
    };

    watchUsbStorage = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Отслеживать подключение/отключение съёмных USB-дисков через udev.";
    };

    watchAudioDevices = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Отслеживать подключение USB-аудиоустройств через udev.";
    };
  };

  config = lib.mkIf cfg.enable {
    services.udev.extraRules = lib.concatStringsSep "\n" (
      lib.optionals cfg.watchUsbStorage [
        ''ACTION=="add", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", ENV{DEVTYPE}=="disk", RUN+="${sapsUdevNotify} usb add '$env{DEVNAME}' '$env{ID_MODEL}'"''
        ''ACTION=="remove", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", ENV{DEVTYPE}=="disk", RUN+="${sapsUdevNotify} usb remove '$env{DEVNAME}' '$env{ID_MODEL}'"''
      ]
      ++ lib.optionals cfg.watchAudioDevices [
        ''ACTION=="add", SUBSYSTEM=="sound", KERNEL=="controlC*", ENV{ID_BUS}=="usb", RUN+="${sapsUdevNotify} audio add '$env{DEVNAME}' '$env{ID_MODEL}'"''
        ''ACTION=="remove", SUBSYSTEM=="sound", KERNEL=="controlC*", ENV{ID_BUS}=="usb", RUN+="${sapsUdevNotify} audio remove '$env{DEVNAME}' '$env{ID_MODEL}'"''
      ]
    );
  };
}
