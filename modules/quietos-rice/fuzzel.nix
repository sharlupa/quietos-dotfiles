# Лаунчер Fuzzel и меню выхода в стиле QuietOS (0px, 2px solid #F2B449)
{ pkgs, palette }:

let
  fuzzelIni = pkgs.writeText "quietos-fuzzel.ini" ''
    [main]
    font=${palette.fontPrimary}:size=14
    use-bold=yes
    icons-enabled=no
    terminal=kitty
    prompt=> 
    placeholder=CMD // ПОИСК
    layer=overlay
    width=46
    lines=10
    line-height=28
    horizontal-pad=18
    vertical-pad=16
    inner-pad=10

    [colors]
    background=${palette.noHash palette.bgWindow}ff
    text=${palette.noHash palette.amber}ff
    prompt=${palette.noHash palette.amber}ff
    placeholder=${palette.noHash palette.muted}ff
    input=${palette.noHash palette.amberBright}ff
    match=${palette.noHash palette.amberBright}ff
    selection=${palette.noHash palette.bgWindowAlt}ff
    selection-text=${palette.noHash palette.amberBright}ff
    selection-match=${palette.noHash palette.sandBright}ff
    counter=${palette.noHash palette.muted}ff
    border=${palette.noHash palette.amber}ff

    [border]
    width=${toString palette.borderActivePx}
    radius=${toString palette.borderRadius}
    selection-radius=${toString palette.borderRadius}
  '';

  powerMenuSh = pkgs.writeShellScript "quietos-power-menu.sh" ''
    choice=$(printf '%s\n' '[1] Выйти из сессии' '[2] Перезагрузить' '[3] Выключить' |
      fuzzel --config "${fuzzelIni}" \
        --dmenu --only-match --no-sort --width 34 --lines 3 \
        --mesg 'QUIETOS // ПИТАНИЕ И СЕАНС' --prompt '> ' --placeholder 'ВЫБОР') || exit 0

    case "$choice" in
      '[1] Выйти из сессии') exec niri msg action quit ;;
      '[2] Перезагрузить')   command=reboot ;;
      '[3] Выключить')       command=poweroff ;;
      *) exit 0 ;;
    esac

    confirm=$(printf '%s\n' '[0] Отмена' "$choice" |
      fuzzel --config "${fuzzelIni}" \
        --dmenu --only-match --no-sort --width 34 --lines 2 \
        --mesg 'ПОДТВЕРДИТЬ ДЕЙСТВИЕ' --prompt '> ' --placeholder 'ПОДТВЕРЖДЕНИЕ') || exit 0

    if [ "$confirm" = "$choice" ]; then
      exec systemctl "$command"
    fi
  '';
in
{
  inherit fuzzelIni powerMenuSh;
}
