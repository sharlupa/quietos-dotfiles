# SAPS Этап 3: Мониторинг Btrfs (btrfs filesystem usage -b + автообнаружение томов + btdu headless)
# Не использует df/du; отслеживает Device unallocated, метаданные и топ-потребителей места на всех томах Btrfs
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

    CONFIG_VOLUMES = ${builtins.toJSON cfg.volumes}
    AUTO_DISCOVER = ${if cfg.autoDiscover then "True" else "False"}
    STATE_DIR = "/var/lib/saps"
    STATUS_FILE = os.path.join(STATE_DIR, "btrfs-status.json")
    BTDU_SUMMARY_FILE = os.path.join(STATE_DIR, "btdu-summary.json")
    SOCK_PATH = "${config.saps.socketPath}"
    WARN_UNALLOC_GB = ${toString cfg.warnUnallocatedGb}
    WARN_FREE_GB = ${toString cfg.warnFreeGb}
    WARN_META_PCT = ${toString cfg.warnMetadataPercent}

    os.makedirs(STATE_DIR, exist_ok=True)

    def read_btrfs_mounts():
        mounts = []
        try:
            with open("/proc/self/mountinfo", "r", encoding="utf-8") as f:
                for line in f:
                    if " - btrfs " not in line:
                        continue
                    left, right = line.split(" - ", 1)
                    lparts = left.split()
                    rparts = right.split()
                    if len(lparts) < 6 or len(rparts) < 2:
                        continue
                    maj_min = lparts[2]
                    mount_point = lparts[4].replace("\\040", " ")
                    opts = lparts[5].split(",")
                    source = rparts[1]
                    mounts.append({
                        "maj_min": maj_min,
                        "path": mount_point,
                        "opts": opts,
                        "source": source,
                    })
        except Exception:
            pass
        return mounts

    def resolve_volumes():
        mounts = read_btrfs_mounts()
        path_to_source = {m["path"]: (m["source"], m["maj_min"]) for m in mounts}
        vols = []
        seen_sources = set()
        seen_names = set()

        for v in CONFIG_VOLUMES:
            p = v["path"]
            n = v["name"]
            vols.append({"name": n, "path": p})
            seen_names.add(n.upper())
            if p in path_to_source:
                src, mm = path_to_source[p]
                seen_sources.add(src)
                seen_sources.add(mm)

        if AUTO_DISCOVER:
            skip_prefixes = (
                "/nix", "/etc", "/usr", "/opt", "/var", "/tmp",
                "/run", "/dev", "/proc", "/sys", "/.host-etc", "/mnt/btrfs-root",
            )
            for m in mounts:
                mp = m["path"]
                src = m["source"]
                mm = m["maj_min"]
                if src in seen_sources or mm in seen_sources:
                    continue
                if mp != "/" and any(mp == pref or mp.startswith(pref + "/") for pref in skip_prefixes):
                    continue
                if mp != "/" and "ro" in m["opts"]:
                    continue
                if not os.path.isdir(mp):
                    continue
                base = os.path.basename(mp.rstrip("/")) or "ROOT"
                cand = re.sub(r"[^A-Za-z0-9_-]", "", base).upper() or "VOL"
                name = cand
                idx = 2
                while name in seen_names:
                    name = f"{cand}{idx}"
                    idx += 1
                seen_names.add(name)
                seen_sources.add(src)
                seen_sources.add(mm)
                vols.append({"name": name, "path": mp, "auto": True})

        return vols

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

    def load_btdu_summary():
        if not os.path.isfile(BTDU_SUMMARY_FILE):
            return {}
        try:
            with open(BTDU_SUMMARY_FILE, "r", encoding="utf-8") as f:
                return json.load(f)
        except Exception:
            return {}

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

    btdu_summary = load_btdu_summary()
    volumes = resolve_volumes()
    results = []
    for vol in volumes:
        mount_path = vol["path"]
        name = vol["name"]
        if not os.path.ismount(mount_path) and mount_path != "/":
            continue
        try:
            u = parse_btrfs_usage(mount_path)
            u["name"] = name
            u["auto"] = bool(vol.get("auto", False))
            u["warn_unallocated_gb"] = WARN_UNALLOC_GB
            u["warn_free_gb"] = WARN_FREE_GB
            u["warn_meta_pct"] = WARN_META_PCT
            top_info = btdu_summary.get(name.lower()) or btdu_summary.get(mount_path) or {}
            u["top_dirs"] = top_info.get("top_dirs", [])[:8]
            u["btdu_updated"] = top_info.get("timestamp")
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
                sev = "emergency" if (u["unallocated_gb"] < 1.5 or u["free_gb"] < 5) else "warning"
                send_event({
                    "type": "event",
                    "kind": "btrfs_warning",
                    "severity": sev,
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

  btduSummaryPy = pkgs.writeScript "saps-btdu-summary.py" ''
    #!${pkgs.python3}/bin/python3
    import json
    import os
    import re
    import sys
    import time

    SUMMARY_FILE = "/var/lib/saps/btdu-summary.json"
    BTRFS_META_TAGS = {
        "<SINGLE>", "<DUP>", "<RAID0>", "<RAID1>", "<RAID1C3>", "<RAID1C4>",
        "<RAID10>", "<RAID5>", "<RAID6>", "<DATA>", "<METADATA>", "<SYSTEM>",
    }

    def parse_du_file(du_path, mount_path):
        prefix = mount_path.rstrip("/")
        top_level = {}
        fallback = {}
        if not os.path.isfile(du_path):
            return []
        with open(du_path, "r", encoding="utf-8", errors="ignore") as f:
            for line in f:
                m = re.match(r"^(\d+)\s+(.+)$", line.strip())
                if not m:
                    continue
                kib = int(m.group(1))
                raw_path = m.group(2).strip()
                if prefix and raw_path.startswith(prefix):
                    rel = raw_path[len(prefix):]
                elif not prefix:
                    rel = raw_path
                else:
                    continue
                rel = rel.lstrip("/")
                if not rel:
                    continue
                parts = rel.split("/")
                while parts and parts[0] in BTRFS_META_TAGS:
                    parts.pop(0)
                if not parts:
                    continue
                clean = "/".join(parts)
                if len(parts) == 1:
                    top_level[clean] = max(top_level.get(clean, 0), kib)
                elif len(parts) == 2 and parts[0] not in ("<UNUSED>", "<SLACK>", "<UNREACHABLE>"):
                    fallback[clean] = max(fallback.get(clean, 0), kib)
        chosen = top_level if len(top_level) >= 2 else (top_level or fallback)
        items = sorted(chosen.items(), key=lambda kv: kv[1], reverse=True)[:10]
        return [
            {
                "name": k,
                "gb": round(v / (1024 * 1024), 2),
                "mb": round(v / 1024, 1),
            }
            for k, v in items
            if v > 0
        ]

    # Аргументы: пары name:mount_path:du_file
    summary = {}
    if os.path.isfile(SUMMARY_FILE):
        try:
            with open(SUMMARY_FILE, "r", encoding="utf-8") as f:
                summary = json.load(f)
        except Exception:
            summary = {}

    now = time.time()
    for spec in sys.argv[1:]:
        parts = spec.split(":", 2)
        if len(parts) != 3:
            continue
        name, mount_path, du_file = parts
        top_dirs = parse_du_file(du_file, mount_path)
        entry = {"timestamp": now, "path": mount_path, "top_dirs": top_dirs}
        summary[name.lower()] = entry
        summary[mount_path] = entry

    tmp = SUMMARY_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(summary, f, ensure_ascii=False, indent=2)
    os.replace(tmp, SUMMARY_FILE)
    os.chmod(SUMMARY_FILE, 0o644)
  '';

  btduScanScript = pkgs.writeShellScript "saps-btdu-scan" ''
    set -euo pipefail
    STATE_DIR="/var/lib/saps/btdu"
    STATUS_FILE="/var/lib/saps/btrfs-status.json"
    mkdir -p "$STATE_DIR"

    # Удаляем битые нулевые экспортированные файлы перед запуском
    ${pkgs.findutils}/bin/find "$STATE_DIR" -maxdepth 1 -type f \( -name '*.bin' -o -name '*.tmp' \) -empty -delete 2>/dev/null || true

    SUMMARY_ARGS=()

    run_scan() {
      local name="$1"
      local path="$2"
      [ -d "$path" ] || return 0
      local cur="$STATE_DIR/''${name}-current.bin"
      local prev="$STATE_DIR/''${name}-prev.bin"
      local tmp="$STATE_DIR/''${name}-current.bin.tmp"
      local rep="$STATE_DIR/''${name}-report.txt"
      local du_out="$STATE_DIR/''${name}-du.txt"

      rm -f "$tmp"
      if [ -s "$cur" ]; then
        mv -f "$cur" "$prev"
      else
        rm -f "$cur"
      fi

      local ok=0
      if [ -s "$prev" ]; then
        if ${pkgs.btdu}/bin/btdu --headless --max-time=25s --export="$tmp" --compare="$prev" "$path" > "$rep" 2>&1 && [ -s "$tmp" ]; then
          ok=1
        fi
      fi
      if [ "$ok" = "0" ]; then
        rm -f "$tmp"
        ${pkgs.btdu}/bin/btdu --headless --max-time=25s --export="$tmp" "$path" > "$rep" 2>&1 || true
      fi

      if [ -s "$tmp" ]; then
        mv -f "$tmp" "$cur"
        ${pkgs.btdu}/bin/btdu --headless -f "$cur" --du > "$du_out" 2>/dev/null || true
        SUMMARY_ARGS+=("''${name}:''${path}:''${du_out}")
      else
        rm -f "$tmp"
      fi
    }

    ${lib.optionalString (cfg.rootDevice != null && cfg.rootDevice != "") ''
    run_scan "root" "/mnt/btrfs-root"
    ''}

    # Берем актуальный список томов (включая автообнаруженные) из btrfs-status.json, либо fallback на конфиг
    VOL_LINES=$(${pkgs.python3}/bin/python3 - "$STATUS_FILE" '${builtins.toJSON cfg.volumes}' <<'PY'
import json, os, sys
status_file, cfg_json = sys.argv[1], sys.argv[2]
vols = json.loads(cfg_json)
if os.path.isfile(status_file):
    try:
        data = json.load(open(status_file, "r", encoding="utf-8")).get("volumes", [])
        valid = [v for v in data if "path" in v and "name" in v and not v.get("error")]
        if valid:
            vols = valid
    except Exception:
        pass
for v in vols:
    print(f"{v['name'].lower()}\t{v['path']}")
PY
)
    while IFS=$'\t' read -r VNAME VPATH; do
      [ -n "$VNAME" ] && [ -n "$VPATH" ] || continue
      run_scan "$VNAME" "$VPATH"
    done <<< "$VOL_LINES"

    if [ "''${#SUMMARY_ARGS[@]}" -gt 0 ]; then
      ${btduSummaryPy} "''${SUMMARY_ARGS[@]}" || true
    fi
  '';
in
{
  options.saps.btrfs = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить мониторинг Btrfs (btrfs filesystem usage -b + btdu headless).";
    };

    autoDiscover = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Автоматически обнаруживать дополнительные смонтированные ФС Btrfs (например /home/user/storage) без дублирования субтомов.";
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

    # Периодический btdu --headless (раз в 6 часов, с --compare против предыдущего снимка и разбором топ-директорий)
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
