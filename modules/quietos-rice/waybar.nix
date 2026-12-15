# Верхняя панель Waybar в стиле QuietOS (янтарный ЭЛТ-терминал)
{ pkgs, palette, powerMenuSh, sidebarToggleBin, sidebarCommand ? "quietos-sidebar-toggle" }:

let
  waybarConfig = pkgs.writeText "quietos-waybar.jsonc" (builtins.toJSON {
    layer = "top";
    position = "top";
    height = 34;
    spacing = 0;

    modules-left = [
      "custom/power"
      "niri/workspaces"
    ];

    modules-center = [
      "cpu"
      "memory"
      "temperature"
    ];

    modules-right = [
      "wireplumber"
      "custom/layout"
      "clock"
      "custom/quietos"
    ];

    "custom/power" = {
      format = "[⏻ Exit]";
      tooltip = false;
      on-click = "${powerMenuSh}";
    };

    "niri/workspaces" = {
      format = "[{value}]";
      all-outputs = false;
      display-condition = "keep-named";
    };

    cpu = {
      interval = 2;
      format = "CPU {usage:02d}%";
      states = {
        warning = 70;
        critical = 90;
      };
    };

    memory = {
      interval = 3;
      format = "RAM {percentage:02d}%";
      tooltip-format = "{used:0.1f}G / {total:0.1f}G";
      states = {
        warning = 75;
        critical = 90;
      };
    };

    temperature = {
      interval = 3;
      hwmon-path = "/sys/class/hwmon/hwmon2/temp1_input";
      critical-threshold = 75;
      format = "TMP {temperatureC}°C";
      format-critical = "ALERT {temperatureC}°C";
      tooltip = false;
    };

    wireplumber = {
      format = "VOL {volume:02d}%";
      format-muted = "VOL MUTE";
      reverse-scrolling = true;
      tooltip = false;
      on-click = "pavucontrol";
    };

    "custom/layout" = {
      exec = "python3 $HOME/.config/niri/keyboard-layout.py";
      return-type = "json";
      interval = 1;
      on-click = "niri msg action switch-layout next";
      exec-on-event = true;
    };

    clock = {
      interval = 1;
      format = "{:%H:%M:%S}";
      tooltip-format = "{:%Y-%m-%d}";
    };

    "custom/quietos" = {
      format = "▣ QuietOS";
      tooltip-format = "QuietOS // Нажми для боковой панели SAPS";
      on-click = sidebarCommand;
    };
  });

  waybarCss = pkgs.writeText "quietos-waybar.css" ''
    * {
      border: none;
      border-radius: ${toString palette.borderRadius}px;
      font-family: ${palette.fontStackCss};
      font-size: 14px;
      min-height: 0;
    }

    window#waybar {
      background-color: ${palette.bgBar};
      color: ${palette.amber};
      border-bottom: ${toString palette.borderActivePx}px solid ${palette.amber};
    }

    tooltip {
      background-color: ${palette.bgWindow};
      color: ${palette.amber};
      border: ${toString palette.borderActivePx}px solid ${palette.amber};
      border-radius: ${toString palette.borderRadius}px;
    }

    tooltip label {
      color: ${palette.amber};
    }

    /* Общие отступы модулей */
    #custom-power,
    #workspaces,
    #cpu,
    #memory,
    #temperature,
    #wireplumber,
    #custom-layout,
    #clock,
    #custom-quietos {
      padding: 0 10px;
      margin: 0;
      background-color: transparent;
      color: ${palette.amber};
    }

    /* Слева: кнопка выхода и воркспейсы */
    #custom-power {
      color: ${palette.amber};
      font-weight: bold;
      border-right: 1px solid ${palette.muted};
      padding: 0 12px;
    }

    #custom-power:hover {
      background-color: ${palette.bgWindow};
      color: ${palette.amberBright};
    }

    #workspaces {
      padding: 0 6px;
    }

    #workspaces button {
      padding: 0 5px;
      margin: 0 2px;
      color: ${palette.muted};
      background-color: transparent;
      border-radius: ${toString palette.borderRadius}px;
    }

    #workspaces button.focused {
      color: ${palette.bgBar};
      background-color: ${palette.amber};
      font-weight: bold;
    }

    #workspaces button.urgent {
      color: ${palette.bgBar};
      background-color: ${palette.critical};
      font-weight: bold;
    }

    #workspaces button:hover {
      color: ${palette.amberBright};
      background-color: ${palette.bgWindow};
    }

    /* По центру: системные счетчики QuietOS */
    #cpu,
    #memory,
    #temperature {
      color: ${palette.amber};
      border-left: 1px solid ${palette.muted};
    }

    #temperature {
      border-right: 1px solid ${palette.muted};
    }

    #cpu.warning,
    #memory.warning {
      color: ${palette.amberBright};
    }

    #cpu.critical,
    #memory.critical,
    #temperature.critical {
      color: ${palette.critical};
      font-weight: bold;
    }

    /* Справа: утилиты, время и QuietOS */
    #wireplumber,
    #custom-layout {
      color: ${palette.muted};
      border-left: 1px solid ${palette.muted};
    }

    #wireplumber.muted {
      color: ${palette.critical};
    }

    #custom-layout.ru {
      color: ${palette.amber};
    }

    #clock {
      color: ${palette.amber};
      font-weight: bold;
      border-left: 1px solid ${palette.muted};
    }

    #custom-quietos {
      color: ${palette.amber};
      background-color: ${palette.bgWindow};
      border-left: ${toString palette.borderActivePx}px solid ${palette.amber};
      font-weight: bold;
      padding: 0 12px;
    }

    #custom-quietos:hover {
      background-color: ${palette.bgWindowAlt};
      color: ${palette.amberBright};
    }
  '';
in
{
  inherit waybarConfig waybarCss;
}
