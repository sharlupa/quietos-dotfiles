# Главный декларативный NixOS-модуль SAPS (Substructure Automated Processing System)
# Объединяет независимые модули, каждый из которых можно включать/проверять по отдельности
{ config, lib, pkgs, ... }:

{
  imports = [
    ./memory-and-watchdog.nix
    ./vpn-routing.nix
    ./btrfs-monitor.nix
    ./devices.nix
    ./morning-briefing.nix
    ./orchestrator.nix
    ./ai-and-tts.nix
    ./saps-ui.nix
    ./antigravity-bridge.nix
  ];

  options.saps = {
    enable = lib.mkEnableOption "SAPS (Substructure Automated Processing System) — мониторинг, VPN-роутинг, ИИ и голос";

    user = lib.mkOption {
      type = lib.types.str;
      default = "user";
      description = "Основной пользователь системы для аудиовывода PipeWire и пользовательского UI.";
    };

    socketPath = lib.mkOption {
      type = lib.types.str;
      default = "/run/saps/saps.sock";
      description = "Путь к локальному Unix-сокету оркестратора SAPS.";
    };
  };
}
