# Конфигурация уведомлений Mako в стиле диалоговых окон QuietOS
{ pkgs, palette }:

pkgs.writeText "quietos-mako.conf" ''
  # Типографика и геометрия (0px скругление)
  font=${palette.fontPrimary} 11
  width=360
  padding=12
  margin=10
  outer-margin=10
  border-size=${toString palette.borderActivePx}
  border-radius=${toString palette.borderRadius}
  anchor=top-right
  default-timeout=6500
  icons=0
  markup=1

  # Палитра QuietOS
  background-color=${palette.bgWindow}
  text-color=${palette.amber}
  border-color=${palette.amber}
  progress-color=over ${palette.bgWindowAlt}

  # Четкая горизонтальная линия-разделитель под заголовком
  format=<b>%s</b>\n<span color="${palette.amber}">────────────────────────────────────</span>\n<span color="${palette.sand}">%b</span>

  [urgency=low]
  border-color=${palette.muted}
  text-color=${palette.muted}
  format=<b>%s</b>\n<span color="${palette.muted}">────────────────────────────────────</span>\n%b

  [urgency=high]
  border-color=${palette.critical}
  text-color=${palette.amber}
  default-timeout=0
  format=<span color="${palette.critical}"><b>[!] %s</b></span>\n<span color="${palette.critical}">────────────────────────────────────</span>\n<span color="${palette.sandBright}">%b</span>
''
