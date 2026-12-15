#!/usr/bin/env bash
set -euo pipefail

# Интерактивная настройка секретных ключей SAPS ВНЕ git-репозитория и ВНЕ Nix Store
# Все файлы создаются в /etc/saps с правами 0600 (root:root)

SAPS_DIR="/etc/saps"

if [ "$(id -u)" -ne 0 ]; then
  echo "[SAPS] Для записи секретов в $SAPS_DIR требуются права root."
  echo "Запусти: sudo $0"
  exit 1
fi

install -d -m 0700 -o root -g root "$SAPS_DIR"

echo "=== Настройка ключей SAPS ($SAPS_DIR) ==="
echo "Ключи хранятся локально в $SAPS_DIR с правами 0600 и никогда не попадают в git."
echo "Нажми Enter, чтобы пропустить конкретный ключ."
echo

read -r -s -p "Google AI Studio (Gemini) API Key: " GEMINI_KEY
echo
if [ -n "$GEMINI_KEY" ]; then
  umask 077
  printf '%s\n' "$GEMINI_KEY" > "$SAPS_DIR/gemini.key"
  chmod 0600 "$SAPS_DIR/gemini.key"
  chown root:root "$SAPS_DIR/gemini.key"
  echo "[OK] Записан $SAPS_DIR/gemini.key (0600)"
else
  echo "[SKIP] gemini.key пропущен"
fi

echo
read -r -s -p "Fish Audio API Key (для кастомного голоса SAPS, опционально): " FISH_API_KEY
echo
if [ -n "$FISH_API_KEY" ]; then
  read -r -p "Fish Audio Reference ID (ID голосовой модели): " FISH_REF_ID
  read -r -p "Fish Audio Model [s3-pro-free]: " FISH_MODEL
  FISH_MODEL="${FISH_MODEL:-s3-pro-free}"
  umask 077
  cat > "$SAPS_DIR/fish.env" <<EOF
FISH_API_KEY="${FISH_API_KEY}"
FISH_REFERENCE_ID="${FISH_REF_ID}"
FISH_MODEL="${FISH_MODEL}"
EOF
  chmod 0600 "$SAPS_DIR/fish.env"
  chown root:root "$SAPS_DIR/fish.env"
  echo "[OK] Записан $SAPS_DIR/fish.env (0600)"
else
  echo "[SKIP] fish.env пропущен (SAPS будет использовать офлайн Piper TTS)"
fi

echo
echo "[DONE] Настройка ключей завершена. Проверь права:"
ls -la "$SAPS_DIR"
