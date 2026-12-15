#!/usr/bin/env bash
set -euo pipefail

# Интерактивный установщик QuietOS Dotfiles (NixOS + Niri)
# Позволяет выбрать:
#   1) Только оформление QuietOS + курсор QuietOS-Amber (без SAPS)
#   2) QuietOS + встроенный SAPS (с настройкой ключей в /etc/saps вне репозитория)
#   3) QuietOS + свой собственный SAPS (указание команды/модуля пользователя)

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_FILE="$REPO_DIR/quietos-local.nix"
DEFAULT_USER="${SUDO_USER:-$USER}"

echo "╔══════════════════════════════════════════════════════════╗"
echo "║        QuietOS (White Knuckle) Dotfiles Installer        ║"
echo "╚══════════════════════════════════════════════════════════╝"
echo
read -r -p "Имя пользователя NixOS [$DEFAULT_USER]: " TARGET_USER
TARGET_USER="${TARGET_USER:-$DEFAULT_USER}"

read -r -p "Включить CRT-эффекты (сканлайны и шейдеры окон)? [Y/n]: " CRT_ANS
case "${CRT_ANS:-Y}" in
  [nN]*) CRT_BOOL="false" ;;
  *)     CRT_BOOL="true" ;;
esac

read -r -p "Размер курсора QuietOS-Amber (16 / 20 / 22 / 24 / 32 / 48) [22]: " CURSOR_SIZE
CURSOR_SIZE="${CURSOR_SIZE:-22}"

read -r -p "Основной монитор Niri (например HDMI-A-1, DP-1 или пусто для авто) []: " OUT_NAME
if [ -n "$OUT_NAME" ]; then
  read -r -p "Режим монитора (например 1920x1080@100.000 или пусто для авто) []: " OUT_MODE
else
  OUT_MODE=""
fi

echo
echo "Выбери режим установки SAPS:"
echo "  1) Без SAPS (только визуальное оформление QuietOS + курсор)"
echo "  2) Установить встроенный SAPS (мониторинг, VPN-статус, ИИ Gemini/локальная LLM, голос)"
echo "  3) Подключить СВОЙ SAPS (указать собственную команду/модуль)"
read -r -p "Выбор [1/2/3]: " SAPS_MODE
SAPS_MODE="${SAPS_MODE:-1}"

SIDEBAR_CMD="quietos-sidebar-toggle"
IMPORTS_LIST="    ${REPO_DIR}/modules/quietos-rice"
SAPS_BLOCK=""

if [ "$SAPS_MODE" = "2" ]; then
  IMPORTS_LIST="${IMPORTS_LIST}
    ${REPO_DIR}/modules/saps"
  read -r -p "Имя VPN-интерфейса для [NET.TUN] (например amn0, wg0, tun0) [amn0]: " VPN_IFACE
  VPN_IFACE="${VPN_IFACE:-amn0}"
  read -r -p "Голос SAPS по умолчанию (fish / irina / dmitri / saps-en) [fish]: " SAPS_VOICE
  SAPS_VOICE="${SAPS_VOICE:-fish}"
  read -r -p "Включить мониторинг Btrfs? [Y/n]: " BTRFS_ANS
  case "${BTRFS_ANS:-Y}" in
    [nN]*) BTRFS_BOOL="false" ;;
    *)     BTRFS_BOOL="true" ;;
  esac

  SAPS_BLOCK="
  saps = {
    enable = true;
    user = \"${TARGET_USER}\";
    vpn.interface = \"${VPN_IFACE}\";
    ai.voice = \"${SAPS_VOICE}\";
    btrfs.enable = ${BTRFS_BOOL};
  };"
elif [ "$SAPS_MODE" = "3" ]; then
  read -r -p "Команда запуска/переключения твоего SAPS (для Super+B и кнопки QuietOS) [my-saps-toggle]: " CUSTOM_CMD
  SIDEBAR_CMD="${CUSTOM_CMD:-my-saps-toggle}"
  read -r -p "Путь к твоему NixOS-модулю SAPS (опционально, Enter чтобы пропустить): " CUSTOM_MOD
  if [ -n "$CUSTOM_MOD" ]; then
    IMPORTS_LIST="${IMPORTS_LIST}
    ${CUSTOM_MOD}"
  fi
fi

OUT_NAME_NIX="null"
[ -n "$OUT_NAME" ] && OUT_NAME_NIX="\"${OUT_NAME}\""
OUT_MODE_NIX="null"
[ -n "$OUT_MODE" ] && OUT_MODE_NIX="\"${OUT_MODE}\""

cat > "$OUT_FILE" <<EOF
# Локальный конфиг QuietOS (сгенерирован install.sh, добавлен в .gitignore)
# Подключи этот файл в /etc/nixos/configuration.nix в секции imports = [ ... ];
{ ... }:
{
  imports = [
${IMPORTS_LIST}
  ];

  quietos.rice = {
    enable = true;
    user = "${TARGET_USER}";
    crtEffect = ${CRT_BOOL};
    cursor = {
      enable = true;
      size = ${CURSOR_SIZE};
    };
    sidebarCommand = "${SIDEBAR_CMD}";
    output = {
      name = ${OUT_NAME_NIX};
      mode = ${OUT_MODE_NIX};
    };
  };
${SAPS_BLOCK}
}
EOF

echo
echo "[OK] Сгенерирован файл: $OUT_FILE"
echo "     (Он уже в .gitignore — твои локальные настройки не попадут в git.)"
echo

if [ "$SAPS_MODE" = "2" ]; then
  read -r -p "Настроить секретные ключи SAPS в /etc/saps прямо сейчас? [Y/n]: " KEYS_ANS
  case "${KEYS_ANS:-Y}" in
    [nN]*)
      echo "Позже запусти: sudo ${REPO_DIR}/scripts/setup-saps-keys.sh"
      ;;
    *)
      sudo "${REPO_DIR}/scripts/setup-saps-keys.sh"
      ;;
  esac
fi

echo
echo "=== Следующий шаг ==="
echo "1. Добавь в /etc/nixos/configuration.nix в список imports:"
echo "     ${OUT_FILE}"
echo "2. Примени конфигурацию:"
echo "     sudo nixos-rebuild switch"
if [ "$SAPS_MODE" = "2" ]; then
  echo "3. Скачай офлайн-голоса Piper (опционально):"
  echo "     sudo saps-download-voices"
fi
