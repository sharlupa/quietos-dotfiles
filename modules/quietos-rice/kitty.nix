# Конфигурация терминала Kitty в стиле QuietOS (янтарный ЭЛТ)
{ pkgs, palette }:

pkgs.writeText "quietos-kitty.conf" ''
  # === Шрифты ===
  font_family      ${palette.fontPrimary}
  bold_font        auto
  italic_font      auto
  bold_italic_font auto
  font_size        12.0

  # === Поверхность и геометрия ===
  background_opacity         1.0
  window_padding_width       8
  confirm_os_window_close    0
  enable_audio_bell          no

  # === Блочный ЭЛТ-курсор ===
  cursor_shape               block
  cursor_blink_interval      0
  shell_integration          no-cursor
  cursor                     ${palette.amber}
  cursor_text_color          ${palette.bgDesktop}

  # === Основные цвета ===
  background                 ${palette.bgTerminal}
  foreground                 ${palette.amber}
  selection_background       ${palette.amber}
  selection_foreground       ${palette.bgDesktop}
  url_color                  ${palette.amberBright}

  # === Рамки сплитов и вкладок ===
  active_border_color        ${palette.amber}
  inactive_border_color      ${palette.muted}
  tab_bar_style              separator
  tab_separator              " | "
  tab_bar_background         ${palette.bgBar}
  active_tab_foreground      ${palette.bgDesktop}
  active_tab_background      ${palette.amber}
  active_tab_font_style      bold
  inactive_tab_foreground    ${palette.muted}
  inactive_tab_background    ${palette.bgBar}
  inactive_tab_font_style    normal

  # === ANSI-палитра (теплые янтарно-коричневые и красно-охристые тона) ===
  # Black / Dark Umber
  color0  ${palette.bgDesktop}
  color8  ${palette.muted}

  # Red / Retro Critical
  color1  ${palette.critical}
  color9  ${palette.criticalHi}

  # Green -> Warm Olive Amber
  color2  ${palette.oliveAmber}
  color10 ${palette.oliveBright}

  # Yellow -> QuietOS Amber
  color3  ${palette.amber}
  color11 ${palette.amberBright}

  # Blue -> Deep Ochre / Bronze
  color4  ${palette.ochre}
  color12 ${palette.ochreBright}

  # Magenta -> Rust / Burnt Sienna
  color5  ${palette.rust}
  color13 ${palette.criticalHi}

  # Cyan -> Muted Amber / Sand
  color6  ${palette.muted}
  color14 ${palette.sand}

  # White -> Warm Phosphor Sand
  color7  ${palette.sand}
  color15 ${palette.sandBright}
''
