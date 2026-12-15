# Пример: ТОЛЬКО оформление QuietOS + пиксельный курсор QuietOS-Amber (без SAPS)
{ ... }:
{
  imports = [
    /path/to/quietos-dotfiles/modules/quietos-rice
  ];

  quietos.rice = {
    enable = true;
    user = "your-username";
    crtEffect = true;
    cursor = {
      enable = true;
      size = 24; # 24, 32 или 48
    };
    output = {
      name = null; # null = автоопределение мониторов Niri
      mode = null;
    };
  };
}
