# Главный подключаемый NixOS-модуль визуального оформления QuietOS (White Knuckle)
{ config, lib, pkgs, ... }:

let
  cfg = config.quietos.rice;
  palette = import ./palette.nix;

  wallpaper = import ./wallpaper.nix {
    inherit pkgs palette;
    crtEffect = cfg.crtEffect;
  };

  kittyConf = import ./kitty.nix {
    inherit pkgs palette;
  };

  makoConf = import ./mako.nix {
    inherit pkgs palette;
  };

  fuzzel = import ./fuzzel.nix {
    inherit pkgs palette;
  };

  cursor = import ./cursor.nix {
    inherit pkgs palette;
  };

  sidebar = import ./sidebar-stub.nix {
    inherit pkgs palette;
  };

  waybar = import ./waybar.nix {
    inherit pkgs palette;
    powerMenuSh = fuzzel.powerMenuSh;
    sidebarToggleBin = sidebar.toggleScript;
    sidebarCommand = cfg.sidebarCommand;
  };

  niriConf = import ./niri.nix {
    inherit pkgs palette wallpaper makoConf;
    waybarConfig = waybar.waybarConfig;
    waybarCss = waybar.waybarCss;
    fuzzelIni = fuzzel.fuzzelIni;
    powerMenuSh = fuzzel.powerMenuSh;
    sidebarToggleBin = sidebar.toggleScript;
    crtEffect = cfg.crtEffect;
    cursorEnable = cfg.cursor.enable;
    cursorTheme = cursor.themeName;
    cursorSize = cfg.cursor.size;
    sidebarCommand = cfg.sidebarCommand;
    outputName = cfg.output.name;
    outputMode = cfg.output.mode;
  };

  # Скрипт горячего перезапуска визуального стека без перезагрузки
  reloadScript = pkgs.writeShellScriptBin "quietos-reload" ''
    set -euo pipefail
    pkill -x .swaybg-wrapped || pkill -x swaybg || true
    swaybg --image "${wallpaper}" --mode fill --color "${palette.bgDesktop}" >/dev/null 2>&1 &

    pkill -x .waybar-wrapped || pkill -x waybar || true
    waybar --config "${waybar.waybarConfig}" --style "${waybar.waybarCss}" >/dev/null 2>&1 &

    pkill -x .mako-wrapped || pkill -x mako || true
    mako --config "${makoConf}" >/dev/null 2>&1 &

    niri msg action load-config-file >/dev/null 2>&1 || true
    notify-send "QuietOS" "Визуальный профиль применен." || true
  '';
in
{
  options.quietos.rice = {
    enable = lib.mkEnableOption "Визуальное оформление QuietOS (янтарный ЭЛТ-терминал)";

    user = lib.mkOption {
      type = lib.types.str;
      default = "user";
      description = "Имя пользователя, для которого подключаются конфиги оформления.";
    };

    crtEffect = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Включить легкие ЭЛТ-сканлайны на обоях и CRT-шейдер анимации окон Niri.";
    };

    cursor = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Включить пиксельный янтарный XCursor в стиле QuietOS (QuietOS-Amber).";
      };

      size = lib.mkOption {
        type = lib.types.int;
        default = 22;
        description = "Размер курсора QuietOS-Amber (поддерживаются 16, 20, 22, 24, 32, 48; по умолчанию 22).";
      };
    };

    sidebarCommand = lib.mkOption {
      type = lib.types.str;
      default = "quietos-sidebar-toggle";
      description = "Команда для кнопки '▣ QuietOS' и хоткея Super+B (можно указать свой собственный SAPS/ассистент).";
    };

    output = {
      name = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "HDMI-A-1";
        description = "Имя основного монитора Niri (null — не фиксировать output в config.kdl).";
      };

      mode = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = "1920x1080@100.000";
        description = "Режим основного монитора Niri (null — автовыбор Niri).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    # Ретро-терминальные шрифты с поддержкой кириллицы
    fonts.packages = with pkgs; [
      terminus_font_ttf
      ibm-plex
    ];

    fonts.fontconfig.defaultFonts = {
      monospace = [ palette.fontPrimary palette.fontFallback ];
    };

    # Минималистичные утилиты: eww (заготовка боковой панели), курсор QuietOS-Amber + скрипты управления
    environment.systemPackages = [
      pkgs.eww
      pkgs.libnotify
      sidebar.toggleScript
      reloadScript
    ] ++ lib.optionals cfg.cursor.enable [
      cursor.package
    ];

    environment.pathsToLink = lib.mkIf cfg.cursor.enable [ "/share/icons" ];

    environment.sessionVariables = lib.mkIf cfg.cursor.enable {
      XCURSOR_THEME = cursor.themeName;
      XCURSOR_SIZE = toString cfg.cursor.size;
    };

    # Аккуратное подключение конфигов в домашнюю директорию с сохранением резервных копий
    system.activationScripts.quietos-rice = {
      deps = [ "users" ];
      text = ''
        USER_HOME="/home/${cfg.user}"
        if [ -d "$USER_HOME" ]; then
          install -d -o ${cfg.user} -g users \
            "$USER_HOME/.config/niri" \
            "$USER_HOME/.config/kitty" \
            "$USER_HOME/.config/eww"

          link_quietos() {
            local src="$1"
            local dst="$2"
            if [ -e "$dst" ] && [ ! -L "$dst" ]; then
              if [ ! -e "''${dst}.pre-quietos.bak" ]; then
                mv "$dst" "''${dst}.pre-quietos.bak"
              else
                rm -f "$dst"
              fi
            fi
            ln -sfn "$src" "$dst"
            chown -h ${cfg.user}:users "$dst"
          }

          link_quietos "${niriConf}"         "$USER_HOME/.config/niri/config.kdl"
          link_quietos "${waybar.waybarConfig}" "$USER_HOME/.config/niri/waybar.jsonc"
          link_quietos "${waybar.waybarCss}" "$USER_HOME/.config/niri/waybar.css"
          link_quietos "${makoConf}"         "$USER_HOME/.config/niri/mako.conf"
          link_quietos "${fuzzel.fuzzelIni}" "$USER_HOME/.config/niri/fuzzel.ini"
          link_quietos "${fuzzel.powerMenuSh}" "$USER_HOME/.config/niri/power-menu.sh"
          link_quietos "${kittyConf}"        "$USER_HOME/.config/kitty/kitty.conf"
          link_quietos "${sidebar.ewwYuck}"  "$USER_HOME/.config/eww/eww.yuck"
          link_quietos "${sidebar.ewwScss}"  "$USER_HOME/.config/eww/eww.scss"

          ${lib.optionalString cfg.cursor.enable ''
            install -d -o ${cfg.user} -g users \
              "$USER_HOME/.local/share/icons" \
              "$USER_HOME/.icons/default" \
              "$USER_HOME/.config/gtk-3.0" \
              "$USER_HOME/.config/gtk-4.0"

            ln -sfn "${cursor.package}/share/icons/${cursor.themeName}" "$USER_HOME/.local/share/icons/${cursor.themeName}"
            chown -h ${cfg.user}:users "$USER_HOME/.local/share/icons/${cursor.themeName}"

            cat > "$USER_HOME/.icons/default/index.theme" <<'EOF'
[Icon Theme]
Inherits=${cursor.themeName}
EOF
            chown ${cfg.user}:users "$USER_HOME/.icons/default/index.theme"

            for gtk_dir in "$USER_HOME/.config/gtk-3.0" "$USER_HOME/.config/gtk-4.0"; do
              gtk_ini="$gtk_dir/settings.ini"
              ${pkgs.python3}/bin/python3 - "$gtk_ini" "${cursor.themeName}" "${toString cfg.cursor.size}" <<'PY'
import configparser, os, sys
path, theme, size = sys.argv[1:4]
cp = configparser.RawConfigParser()
cp.optionxform = str
if os.path.exists(path):
    cp.read(path, encoding="utf-8")
if not cp.has_section("Settings"):
    cp.add_section("Settings")
cp.set("Settings", "gtk-cursor-theme-name", theme)
cp.set("Settings", "gtk-cursor-theme-size", size)
with open(path, "w", encoding="utf-8") as f:
    cp.write(f, space_around_delimiters=False)
PY
              chown ${cfg.user}:users "$gtk_ini"
            done
          ''}
        fi
      '';
    };
  };
}
