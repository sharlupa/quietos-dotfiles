# Чистая заготовка выдвижной боковой панели (eww, Wayland layer-shell)
# Без логики, фоновых демонов, VPN/AI/TTS/Btrfs — только пустой слой в палитре QuietOS
{ pkgs, palette }:

let
  ewwYuck = pkgs.writeText "quietos-sidebar-eww.yuck" ''
    ;; QuietOS Sidebar Stub — пустая заготовка для будущих модулей
    (defwindow quietos-sidebar
      :monitor 0
      :geometry (geometry :x "0px"
                          :y "36px"
                          :width "340px"
                          :height "1044px"
                          :anchor "top right")
      :stacking "overlay"
      :exclusive false
      :focusable false
      :namespace "quietos-sidebar"
      (box :class "sidebar-root"
           :orientation "v"
           :space-evenly false
        (box :class "sidebar-header"
             :orientation "h"
             :space-evenly false
          (label :class "sidebar-title"
                 :halign "start"
                 :hexpand true
                 :text "QUIETOS // AUX PANEL")
          (label :class "sidebar-tag"
                 :halign "end"
                 :text "[STUB]"))
        (box :class "sidebar-divider")
        (box :class "sidebar-body"
             :orientation "v"
             :vexpand true
             :valign "center"
             :halign "center"
          (label :class "sidebar-placeholder"
                 :text "MODULE SLOT READY"))))
  '';

  ewwScss = pkgs.writeText "quietos-sidebar-eww.scss" ''
    * {
      all: unset;
      font-family: ${palette.fontStackCss};
      border-radius: ${toString palette.borderRadius}px;
    }

    .sidebar-root {
      background-color: ${palette.bgBar};
      border-left: ${toString palette.borderActivePx}px solid ${palette.amber};
      border-bottom: ${toString palette.borderActivePx}px solid ${palette.amber};
      padding: 12px;
      color: ${palette.amber};
    }

    .sidebar-header {
      padding-bottom: 8px;
    }

    .sidebar-title {
      color: ${palette.amber};
      font-size: 13px;
      font-weight: bold;
    }

    .sidebar-tag {
      color: ${palette.muted};
      font-size: 12px;
    }

    .sidebar-divider {
      min-height: 1px;
      background-color: ${palette.amber};
      margin-bottom: 12px;
    }

    .sidebar-body {
      background-color: ${palette.bgWindow};
      border: ${toString palette.borderInactivePx}px solid ${palette.muted};
      padding: 16px;
    }

    .sidebar-placeholder {
      color: ${palette.muted};
      font-size: 12px;
    }
  '';

  toggleScript = pkgs.writeShellScriptBin "quietos-sidebar-toggle" ''
    set -euo pipefail
    CFG="''${XDG_CONFIG_HOME:-$HOME/.config}/eww"
    if eww --config "$CFG" active-windows 2>/dev/null | grep -q "quietos-sidebar"; then
      eww --config "$CFG" close quietos-sidebar
    else
      eww --config "$CFG" open quietos-sidebar
    fi
  '';
in
{
  inherit ewwYuck ewwScss toggleScript;
}
