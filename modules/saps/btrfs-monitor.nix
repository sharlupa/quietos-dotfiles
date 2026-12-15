# SAPS Этап 3: Мониторинг Btrfs (btrfs filesystem usage -b + btdu headless)
# Не использует df/du; отслеживает Device unallocated, метаданные и резкий рост папок на обоих NVMe
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.btrfs;

  btrfsCheckScript = pkgs.writeScript "saps-btrfs-check.py" ''
    #!${pkgs.python3}/bin/python3
    import json
    import os
    import re
    import socket
    import subprocess
    import time

    VOLUMES = ${builtins.toJSON cfg.volumes}
    STATE_DIR = "/var/lib/saps"
    STATUS_FILE = os.path.join(STATE_DIR, "btrfs-status.json")
    SOCK_PATH = "${config.saps.socketPath}"
    WARN_UNALLOC_GB = ${toString cfg.warnUnallocatedGb}
    WARN_FREE_GB = ${toString cfg.warnFreeGb}
    WARN_META_PCT = ${toString cfg.warnMetadataPercent}

    os.makedirs(STATE_DIR, exist_ok=True)

    def parse_btrfs_usage(path):
        out = subprocess.check_output(
            ["${pkgs.btrfs-progs}/bin/btrfs", "filesystem", "usage", "-b", path],
            text=True,
            stderr=subprocess.STDOUT,
        )
        info = {
            "path": path,
            "device_size": 0,
            "device_allocated": 0,
            "device_unallocated": 0,
            "free_estimated": 0,
            "meta_size": 0,
            "meta_used": 0,
            "meta_pct": 0.0,
        }
        for line in out.splitlines():
            m = re.search(r"Device size:\s+(\d+)", line)
            if m:
                info["device_size"] = int(m.group(1))
            m = re.search(r"Device allocated:\s+(\d+)", line)
            if m:
                info["device_allocated"] = int(m.group(1))
            m = re.search(r"Device unallocated:\s+(\d+)", line)
            if m:
                info["device_unallocated"] = int(m.group(1))
            m = re.search(r"Free \(estimated\):\s+(\d+)", line)
            if m:
                info["free_estimated"] = int(m.group(1))
            m = re.search(r"^Metadata,\w+:\s+Size:(\d+),\s+Used:(\d+)", line.strip())
            if m:
                info["meta_size"] = int(m.group(1))
                info["meta_used"] = int(m.group(2))
                if info["meta_size"] > 0:
                    info["meta_pct"] = round(info["meta_used"] * 100.0 / info["meta_size"], 1)
        info["free_gb"] = round(info["free_estimated"] / (1024 ** 3), 1)
        info["unallocated_gb"] = round(info["device_unallocated"] / (1024 ** 3), 1)
        info["size_gb"] = round(info["device_size"] / (1024 ** 3), 1)
        return info

    def send_event(payload):
        if not os.path.exists(SOCK_PATH):
            return
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.settimeout(3.0)
            s.connect(SOCK_PATH)
            s.sendall((json.dumps(payload, ensure_ascii=False) + "\n").encode("utf-8"))
            s.close()
        except Exception:
            pass

    results = []
    for vol in VOLUMES:
        mount_path = vol["path"]
        name = vol["name"]
        if not os.path.ismount(mount_path) and mount_path != "/":
            continue
        try:
            u = parse_btrfs_usage(mount_path)
            u["name"] = name
            results.append(u)

            alerts = []
            if u["unallocated_gb"] < WARN_UNALLOC_GB:
                alerts.append(f"unallocated={u['unallocated_gb']}GiB (<{WARN_UNALLOC_GB}GiB)")
            if u["free_gb"] < WARN_FREE_GB:
                alerts.append(f"free={u['free_gb']}GiB (<{WARN_FREE_GB}GiB)")
            # Метаданные Btrfs опасны только когда заканчивается unallocated-место под новые чанки
            if u["meta_pct"] >= WARN_META_PCT and u["unallocated_gb"] < WARN_UNALLOC_GB:
                alerts.append(f"metadata={u['meta_pct']}% (>={WARN_META_PCT}%)")

            if alerts:
                send_event({
                    "type": "event",
                    "kind": "btrfs_warning",
                    "severity": "critical" if u["unallocated_gb"] < 5 or u["free_gb"] < 10 else "warning",
                    "source": f"btrfs:{name}",
                    "title": f"BTRFS [{name}]: {', '.join(alerts)}",
                    "details": json.dumps(u, ensure_ascii=False),
                    "timestamp": time.time(),
                    "proposed_action": {
                        "label": f"Запустить btdu-анализ {name}",
                        "kind": "run_btdu",
                        "target": mount_path,
                    },
                })
        except Exception as exc:
            results.append({"name": name, "path": mount_path, "error": str(exc)})

    tmp = STATUS_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"timestamp": time.time(), "volumes": results}, f, ensure_ascii=False, indent=2)
    os.replace(tmp, STATUS_FILE)
    os.chmod(STATUS_FILE, 0o644)
  '';

  btduScanScript = pkgs.writeShellScript "saps-btdu-scan" ''
    set -euo pipefail
    STATE_DIR="/var/lib/saps/btdu"
    mkdir -p "$STATE_DIR"

    run_scan() {
      local name="$1"
      local path="$2"
      [ -d "$path" ] || return 0
      local cur="$STATE_DIR/''${name}-current.bin"
      local prev="$STATE_DIR/''${name}-prev.bin"
      if [ -f "$cur" ]; then
        mv -f "$cur" "$prev"
      fi
      if [ -f "$prev" ]; then
        ${pkgs.btdu}/bin/btdu --headless --max-time=30s --export="$cur" --compare="$prev" "$path" \
          > "$STATE_DIR/''${name}-report.txt" 2>&1 || true
      else
        ${pkgs.btdu}/bin/btdu --headless --max-time=30s --export="$cur" "$path" \
          > "$STATE_DIR/''${name}-report.txt" 2>&1 || true
      fi
    }

    ${lib.optionalString (cfg.rootDevice != null && cfg.rootDevice != "") ''
    run_scan "root" "/mnt/btrfs-root"
    ''}
    ${lib.concatMapStringsSep "\n    " (v: ''run_scan "${lib.toLower v.name}" "${v.path}"'') cfg.volumes}
  '';
in
{
  options.saps.btrfs = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить мониторинг Btrfs (btrfs filesystem usage -b + btdu headless).";
    };

    rootDevice = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Опциональное устройство системного Btrfs для монтирования subvolid=5 в /mnt/btrfs-root (например, /dev/disk/by-uuid/...).";
    };

    volumes = lib.mkOption {
      type = lib.types.listOf (lib.types.attrsOf lib.types.str);
      default = [
        { name = "SYS"; path = "/"; }
      ];
      description = "Список отслеживаемых томов Btrfs.";
    };

    warnUnallocatedGb = lib.mkOption {
      type = lib.types.int;
      default = 3;
      description = "Порог предупреждения Device unallocated (GiB).";
    };

    warnFreeGb = lib.mkOption {
      type = lib.types.int;
      default = 15;
      description = "Порог предупреждения Free estimated (GiB).";
    };

    warnMetadataPercent = lib.mkOption {
      type = lib.types.int;
      default = 85;
      description = "Порог предупреждения заполненности метаданных (%).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.btrfs-progs
      pkgs.btdu
    ];

    # Опциональная точка монтирования корневого субтома (subvolid=5) для btdu-анализа
    fileSystems = lib.mkIf (cfg.rootDevice != null && cfg.rootDevice != "") {
      "/mnt/btrfs-root" = {
        device = cfg.rootDevice;
        fsType = "btrfs";
        options = [ "subvolid=5" "ro" "noatime" "nofail" ];
      };
    };

    # Быстрый периодический парсинг btrfs filesystem usage -b (каждые 5 минут)
    systemd.services."saps-btrfs-monitor" = {
      description = "SAPS Btrfs Usage & Unallocated Monitor";
      unitConfig.OnFailure = [ "ai-alert@%n.service" ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${btrfsCheckScript}";
      };
    };

    systemd.timers."saps-btrfs-monitor" = {
      description = "Periodic SAPS Btrfs usage check";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "30s";
        OnUnitActiveSec = "5m";
        Unit = "saps-btrfs-monitor.service";
      };
    };

    # Периодический btdu --headless --max-time=30s (раз в 6 часов, с --compare против предыдущего снимка)
    systemd.services."saps-btdu-scan" = {
      description = "SAPS Headless btdu Directory Growth Analyzer";
      serviceConfig = {
        Type = "oneshot";
        Nice = 15;
        IOSchedulingClass = "idle";
        ExecStart = "${btduScanScript}";
      };
    };

    systemd.timers."saps-btdu-scan" = {
      description = "Periodic SAPS btdu headless scan";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnBootSec = "10m";
        OnUnitActiveSec = "6h";
        Unit = "saps-btdu-scan.service";
      };
    };
  };
}
