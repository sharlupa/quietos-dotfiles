# Конфигурация Wayland-композитора Niri в стиле QuietOS
# Сохраняет все текущие бинды, раскладку и монитор пользователя, меняя только визуальную часть
{ pkgs, palette, wallpaper, waybarConfig, waybarCss, makoConf, fuzzelIni, powerMenuSh, sidebarToggleBin, crtEffect ? true, cursorEnable ? true, cursorTheme ? "QuietOS-Amber", cursorSize ? 24, sidebarCommand ? "quietos-sidebar-toggle", outputName ? "HDMI-A-1", outputMode ? "1920x1080@100.000" }:

let
  crtOpenShader = if crtEffect then ''
        custom-shader r#"
vec4 open_color(vec3 coords_geo, vec3 size_geo) {
    float p = niri_clamped_progress;
    vec3 coords_tex = niri_geo_to_tex * coords_geo;
    vec4 color = texture2D(niri_tex, coords_tex.st);
    // Деликатные горизонтальные ЭЛТ-сканлайны при появлении окна
    float scan = 1.0 - 0.14 * (1.0 - p) * step(0.5, fract(coords_geo.y * size_geo.y * 0.5));
    color.rgb *= scan;
    color.a *= p;
    return color;
}
"#
  '' else "";

  crtCloseShader = if crtEffect then ''
        custom-shader r#"
vec4 close_color(vec3 coords_geo, vec3 size_geo) {
    float p = 1.0 - niri_clamped_progress;
    vec3 coords_tex = niri_geo_to_tex * coords_geo;
    vec4 color = texture2D(niri_tex, coords_tex.st);
    float scan = 1.0 - 0.18 * niri_clamped_progress * step(0.5, fract(coords_geo.y * size_geo.y * 0.5));
    color.rgb *= scan;
    color.a *= p;
    return color;
}
"#
  '' else "";

  dur = toString palette.animDurationMs;

  cursorBlock = if cursorEnable then ''
cursor {
    xcursor-theme "${cursorTheme}"
    xcursor-size ${toString cursorSize}
}
'' else "";

  outputBlock = if outputName != null && outputName != "" then ''
output "${outputName}" {
${if outputMode != null && outputMode != "" then ''    mode "${outputMode}"'' else ""}
    backdrop-color "${palette.bgDesktop}"
}
'' else "";
in
pkgs.writeText "quietos-niri-config.kdl" ''
// QuietOS (White Knuckle) — Niri configuration
// Сгенерировано декларативно через NixOS-модуль quietos-rice

input {
    keyboard {
        xkb {
            layout "us,ru"
            options "grp:alt_shift_toggle"
        }
        numlock
    }

    touchpad {
        tap
        natural-scroll
        dwt
        click-method "clickfinger"
    }
}

${cursorBlock}
${outputBlock}

workspace "1"
workspace "2"
workspace "3"
workspace "4"
workspace "5"

layout {
    gaps 8
    center-focused-column "never"
    background-color "transparent"

    focus-ring { off; }

    border {
        on
        width ${toString palette.borderActivePx}
        active-color "${palette.amber}"
        inactive-color "${palette.muted}"
        urgent-color "${palette.critical}"
    }

    shadow { off; }

    tab-indicator {
        position "top"
        gaps-between-tabs 4
        corner-radius ${toString palette.borderRadius}
        active-color "${palette.amber}"
        inactive-color "${palette.muted}"
        urgent-color "${palette.critical}"
    }

    struts {
        left 8
        right 8
    }
}

// Автозапуск визуального стека QuietOS
spawn-at-startup "swaybg" "--image" "${wallpaper}" "--mode" "fill" "--color" "${palette.bgDesktop}"
spawn-sh-at-startup r#"exec waybar --config "${waybarConfig}" --style "${waybarCss}""#
spawn-sh-at-startup r#"exec mako --config "${makoConf}""#

layer-rule {
    match namespace="^wallpaper$"
    place-within-backdrop true
}

hotkey-overlay {
    skip-at-startup
}

prefer-no-csd

screenshot-path "~/Изображения/Снимки экрана/Снимок от %Y-%m-%d %H-%M-%S.png"

// Быстрые линейные ЭЛТ-анимации (110 мс, без пружинистых эффектов)
animations {
    workspace-switch {
        duration-ms ${dur}
        curve "linear"
    }
    horizontal-view-movement {
        duration-ms ${dur}
        curve "linear"
    }
    window-movement {
        duration-ms ${dur}
        curve "linear"
    }
    window-open {
        duration-ms ${dur}
        curve "linear"
${crtOpenShader}
    }
    window-close {
        duration-ms ${dur}
        curve "linear"
${crtCloseShader}
    }
    window-resize {
        duration-ms ${dur}
        curve "linear"
    }
    overview-open-close {
        duration-ms ${dur}
        curve "linear"
    }
    config-notification-open-close {
        duration-ms ${dur}
        curve "linear"
    }
}

overview {
    zoom 0.5
    backdrop-color "${palette.bgVignette}"
}

gestures {
    dnd-edge-view-scroll {
        trigger-width 64
        delay-ms 250
        max-speed 12000
    }
}

// Нулевое скругление углов абсолютно для всех окон, без blur
window-rule {
    draw-border-with-background false
    geometry-corner-radius ${toString palette.borderRadius}
    clip-to-geometry true
}

window-rule {
    match app-id=r#"^org\.wezfurlong\.wezterm$"#
    default-column-width {}
}

window-rule {
    match app-id=r#"firefox$"# title="^Picture-in-Picture$"
    open-floating true
}

binds {
    Mod+Shift+Slash { show-hotkey-overlay; }

    Super+Q repeat=false hotkey-overlay-title="Терминал Kitty" { spawn "kitty"; }
    Super+D repeat=false hotkey-overlay-title="Меню приложений" { spawn-sh r#"exec fuzzel --config "${fuzzelIni}""#; }
    Super+X repeat=false hotkey-overlay-title="Меню питания" { spawn-sh r#"exec "${powerMenuSh}""#; }
    Super+B repeat=false hotkey-overlay-title="Боковая панель QuietOS / SAPS" { spawn "${sidebarCommand}"; }

    Super+Shift+C repeat=false hotkey-overlay-title="Steam" { spawn "steam"; }
    Super+Shift+F repeat=false hotkey-overlay-title="firefox" { spawn "firefox"; }
    Super+Shift+Q repeat=false hotkey-overlay-title="Discord" { spawn "discord"; }
    Super+Shift+T repeat=false hotkey-overlay-title="AyuGram" { spawn "AyuGram"; }
    Super+Shift+N repeat=false hotkey-overlay-title="Dolphin" { spawn-sh r#"exec dolphin "$HOME""#; }
    Super+Shift+A repeat=false hotkey-overlay-title="Amnezia VPN" { spawn "AmneziaVPN"; }
    Super+Alt+L hotkey-overlay-title="Заблокировать экран" { spawn-sh r#"exec swaylock --image "${wallpaper}" --scaling fill --color ${palette.noHash palette.bgDesktop} --ring-color ${palette.noHash palette.amber} --ring-ver-color ${palette.noHash palette.amberBright} --ring-wrong-color ${palette.noHash palette.critical} --inside-color ${palette.noHash palette.bgWindow}e6 --inside-ver-color ${palette.noHash palette.bgWindow}e6 --inside-wrong-color ${palette.noHash palette.bgWindow}e6 --key-hl-color ${palette.noHash palette.amberBright} --bs-hl-color ${palette.noHash palette.critical} --text-color ${palette.noHash palette.amber} --line-color ${palette.noHash palette.bgBar}"#; }

    Super+Alt+S allow-when-locked=true hotkey-overlay-title=null { spawn-sh "pkill orca || exec orca"; }

    XF86AudioRaiseVolume allow-when-locked=true { spawn-sh "wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.1+ -l 1.0"; }
    XF86AudioLowerVolume allow-when-locked=true { spawn-sh "wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.1-"; }
    XF86AudioMute        allow-when-locked=true { spawn-sh "wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle"; }
    XF86AudioMicMute     allow-when-locked=true { spawn-sh "wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle"; }

    XF86AudioPlay        allow-when-locked=true { spawn-sh "playerctl play-pause"; }
    XF86AudioStop        allow-when-locked=true { spawn-sh "playerctl stop"; }
    XF86AudioPrev        allow-when-locked=true { spawn-sh "playerctl previous"; }
    XF86AudioNext        allow-when-locked=true { spawn-sh "playerctl next"; }

    XF86MonBrightnessUp allow-when-locked=true { spawn "brightnessctl" "--class=backlight" "set" "+10%"; }
    XF86MonBrightnessDown allow-when-locked=true { spawn "brightnessctl" "--class=backlight" "set" "10%-"; }

    Mod+O repeat=false { toggle-overview; }

    Mod+Left  { focus-column-left; }
    Mod+Down  { focus-window-down; }
    Mod+Up    { focus-window-up; }
    Mod+Right { focus-column-right; }
    Mod+H     { focus-column-left; }
    Mod+J     { focus-window-down; }
    Mod+K     { focus-window-up; }
    Mod+L     { focus-column-right; }

    Mod+Ctrl+Left  { move-column-left; }
    Mod+Ctrl+Down  { move-window-down; }
    Mod+Ctrl+Up    { move-window-up; }
    Mod+Ctrl+Right { move-column-right; }
    Mod+Ctrl+H     { move-column-left; }
    Mod+Ctrl+J     { move-window-down; }
    Mod+Ctrl+K     { move-window-up; }
    Mod+Ctrl+L     { move-column-right; }

    Mod+Home { focus-column-first; }
    Mod+End  { focus-column-last; }
    Mod+Ctrl+Home { move-column-to-first; }
    Mod+Ctrl+End  { move-column-to-last; }

    Super+Shift+Left  repeat=false { consume-or-expel-window-left; }
    Super+Shift+Right repeat=false { consume-or-expel-window-right; }
    Super+Shift+Up    repeat=false { move-window-to-workspace-up; }
    Super+Shift+Down  repeat=false { move-window-to-workspace-down; }

    Mod+Shift+H     { focus-monitor-left; }
    Mod+Shift+J     { focus-monitor-down; }
    Mod+Shift+K     { focus-monitor-up; }
    Mod+Shift+L     { focus-monitor-right; }

    Mod+Shift+Ctrl+Left  { move-column-to-monitor-left; }
    Mod+Shift+Ctrl+Down  { move-column-to-monitor-down; }
    Mod+Shift+Ctrl+Up    { move-column-to-monitor-up; }
    Mod+Shift+Ctrl+Right { move-column-to-monitor-right; }
    Mod+Shift+Ctrl+H     { move-column-to-monitor-left; }
    Mod+Shift+Ctrl+J     { move-column-to-monitor-down; }
    Mod+Shift+Ctrl+K     { move-column-to-monitor-up; }
    Mod+Shift+Ctrl+L     { move-column-to-monitor-right; }

    Mod+Page_Down      { focus-workspace-down; }
    Mod+Page_Up        { focus-workspace-up; }
    Mod+U              { focus-workspace-down; }
    Mod+I              { focus-workspace-up; }
    Mod+Ctrl+Page_Down { move-column-to-workspace-down; }
    Mod+Ctrl+Page_Up   { move-column-to-workspace-up; }
    Mod+Ctrl+U         { move-column-to-workspace-down; }
    Mod+Ctrl+I         { move-column-to-workspace-up; }

    Mod+Shift+Page_Down { move-workspace-down; }
    Mod+Shift+Page_Up   { move-workspace-up; }
    Mod+Shift+U         { move-workspace-down; }
    Mod+Shift+I         { move-workspace-up; }

    Mod+WheelScrollDown      cooldown-ms=150 { focus-workspace-down; }
    Mod+WheelScrollUp        cooldown-ms=150 { focus-workspace-up; }
    Mod+Ctrl+WheelScrollDown cooldown-ms=150 { move-column-to-workspace-down; }
    Mod+Ctrl+WheelScrollUp   cooldown-ms=150 { move-column-to-workspace-up; }

    Mod+WheelScrollRight      { focus-column-right; }
    Mod+WheelScrollLeft       { focus-column-left; }
    Mod+Ctrl+WheelScrollRight { move-column-right; }
    Mod+Ctrl+WheelScrollLeft  { move-column-left; }

    Mod+Shift+WheelScrollDown      { focus-column-right; }
    Mod+Shift+WheelScrollUp        { focus-column-left; }
    Mod+Ctrl+Shift+WheelScrollDown { move-column-right; }
    Mod+Ctrl+Shift+WheelScrollUp   { move-column-left; }

    Super+1 { focus-workspace "1"; }
    Super+2 { focus-workspace "2"; }
    Super+3 { focus-workspace "3"; }
    Super+4 { focus-workspace "4"; }
    Super+5 { focus-workspace "5"; }
    Super+Shift+1 repeat=false { move-window-to-workspace "1"; }
    Super+Shift+2 repeat=false { move-window-to-workspace "2"; }
    Super+Shift+3 repeat=false { move-window-to-workspace "3"; }
    Super+Shift+4 repeat=false { move-window-to-workspace "4"; }
    Super+Shift+5 repeat=false { move-window-to-workspace "5"; }
    Super+Ctrl+1 { move-column-to-workspace "1"; }
    Super+Ctrl+2 { move-column-to-workspace "2"; }
    Super+Ctrl+3 { move-column-to-workspace "3"; }
    Super+Ctrl+4 { move-column-to-workspace "4"; }
    Super+Ctrl+5 { move-column-to-workspace "5"; }

    Mod+Tab { focus-window-down-or-column-right; }
    Mod+Shift+Tab { focus-window-up-or-column-left; }

    Mod+Comma  { consume-window-into-column; }
    Mod+Period { expel-window-from-column; }

    Mod+R { switch-preset-column-width; }
    Mod+Shift+R { switch-preset-column-width-back; }

    Mod+Ctrl+Shift+R { switch-preset-window-height; }
    Mod+Ctrl+R { reset-window-height; }

    Super+E repeat=false hotkey-overlay-title="Развернуть с рамкой и отступами" { maximize-column; }
    Super+W hotkey-overlay-title="Уменьшить ширину окна" { set-column-width "-10%"; }
    Super+F repeat=false hotkey-overlay-title="Полноэкранный режим" { fullscreen-window; }

    Mod+M { maximize-window-to-edges; }
    Mod+Ctrl+F { expand-column-to-available-width; }

    Super+C repeat=false hotkey-overlay-title="Закрыть окно" { close-window; }
    Mod+Ctrl+C { center-visible-columns; }

    Mod+Equal { set-column-width "+10%"; }
    Mod+Shift+Minus { set-window-height "-10%"; }
    Mod+Shift+Equal { set-window-height "+10%"; }

    Mod+V       { toggle-window-floating; }
    Mod+Shift+V { switch-focus-between-floating-and-tiling; }

    Mod+Ctrl+W { toggle-column-tabbed-display; }

    Mod+Space hotkey-overlay-title="Переключить раскладку RU/EN" { switch-layout "next"; }

    Print { screenshot; }
    Ctrl+Print { screenshot-screen; }
    Alt+Print { screenshot-window; }

    Mod+Escape allow-inhibiting=false { toggle-keyboard-shortcuts-inhibit; }
    Ctrl+Alt+Delete { quit; }
    Mod+Shift+P { power-off-monitors; }
}
''
