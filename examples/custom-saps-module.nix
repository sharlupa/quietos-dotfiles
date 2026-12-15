# Пример: Подключение СВОЕГО собственного SAPS к QuietOS Rice
# Можно полностью заменить встроенный SAPS своей реализацией (скриптом, ботом, TUI, виджетом)
{ pkgs, ... }:
let
  mySapsToggle = pkgs.writeShellScriptBin "my-saps-toggle" ''
    #!/usr/bin/env bash
    # Замени на запуск своей боковой панели / ИИ-ассистента / скрипта
    notify-send "MY SAPS" "Пользовательский SAPS активен."
  '';
in
{
  imports = [
    /path/to/quietos-dotfiles/modules/quietos-rice
  ];

  environment.systemPackages = [ mySapsToggle ];

  quietos.rice = {
    enable = true;
    user = "your-username";
    cursor.enable = true;

    # Кнопка "▣ QuietOS" в Waybar и хоткей Super+B будут вызывать твой SAPS:
    sidebarCommand = "my-saps-toggle";
  };
}
