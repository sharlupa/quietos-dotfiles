# Пример: QuietOS + встроенный SAPS
# ВАЖНО: API-ключи НЕ хранятся в этом файле и НЕ коммитятся в git!
# Создай их через: sudo ./scripts/setup-saps-keys.sh (в /etc/saps/ с правами 0600)
{ ... }:
{
  imports = [
    /path/to/quietos-dotfiles/modules/quietos-rice
    /path/to/quietos-dotfiles/modules/saps
  ];

  quietos.rice = {
    enable = true;
    user = "your-username";
    crtEffect = true;
    cursor = {
      enable = true;
      size = 24;
    };
    output = {
      name = null;
      mode = null;
    };
  };

  saps = {
    enable = true;
    user = "your-username";

    # Каждый подмодуль SAPS можно включать/выключать отдельно:
    memory.enable = true;
    vpn = {
      enable = true;
      interface = "amn0"; # или wg0 / tun0
      userUid = 1000;
    };
    btrfs = {
      enable = false; # включи true, если используешь Btrfs
      # rootDevice = "/dev/disk/by-uuid/YOUR-ROOT-BTRFS-UUID";
      volumes = [
        { name = "SYS"; path = "/"; }
      ];
    };
    ai = {
      enable = true;
      voice = "fish"; # fish | irina | dmitri | saps-en
      geminiKeyFile = "/etc/saps/gemini.key";
      fishEnvFile = "/etc/saps/fish.env";
      enableLocalLlm = false;
      enableCuda = false;
    };
  };
}
