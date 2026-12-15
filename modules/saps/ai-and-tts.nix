# SAPS Этап 5: Гибридный ИИ-аналитик (Gemini Flash-Lite + llama-swap/llama.cpp) и голос Piper TTS (CPU)
# Поддерживает оба голоса (dmitri / irina) и обе локальные модели (qwen3.5-4b / gemma4-e4b) с живым переключением
{ config, lib, pkgs, ... }:

let
  cfg = config.saps.ai;
  llamaPkg = if cfg.enableCuda then pkgs.llama-cpp.override { cudaSupport = true; } else pkgs.llama-cpp;
  gpuLayersFlag = if cfg.enableCuda then "-ngl 99" else "-ngl 0";

  # Утилита скачивания голосов Piper (RU: dmitri + irina, EN: amy для оригинального SAPS) в /var/lib/saps/voices
  downloadVoices = pkgs.writeShellScriptBin "saps-download-voices" ''
    set -euo pipefail
    DIR="/var/lib/saps/voices"
    mkdir -p "$DIR"
    BASE="https://huggingface.co/rhasspy/piper-voices/resolve/v1.0.0"

    for ITEM in \
      "ru/ru_RU/dmitri/medium:ru_RU-dmitri-medium" \
      "ru/ru_RU/irina/medium:ru_RU-irina-medium" \
      "en/en_US/amy/medium:en_US-amy-medium"; do
      SUB="''${ITEM%%:*}"
      FILE="''${ITEM##*:}"
      echo "[SAPS] Скачиваю голос $FILE ..."
      ${pkgs.curl}/bin/curl -fL "$BASE/$SUB/$FILE.onnx" -o "$DIR/$FILE.onnx"
      ${pkgs.curl}/bin/curl -fL "$BASE/$SUB/$FILE.onnx.json" -o "$DIR/$FILE.onnx.json"
    done
    chmod 644 "$DIR"/*.onnx "$DIR"/*.onnx.json
    echo "[SAPS] Все голоса Piper (RU + EN SAPS) готовы в $DIR."
  '';

  # Движок озвучки SAPS (White Knuckle PA/интерком):
  # CPU piper-tts (ровная синтетическая просодия) -> sox (11кГц винтажный ЦАП + PA-резонанс + короткое эхо бункера) -> PipeWire
  sapsSpeak = pkgs.writeShellScriptBin "saps-speak" ''
    set -euo pipefail
    VOICE="${cfg.voice}"
    SEVERITY="info"
    VOL_DB="${toString cfg.volumeDb}"

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --voice) VOICE="$2"; shift 2 ;;
        --severity) SEVERITY="$2"; shift 2 ;;
        --volume) VOL_DB="$2"; shift 2 ;;
        *) break ;;
      esac
    done
    CHIME_DB=$((VOL_DB - 2))
    TEXT="$*"
    [ -n "$TEXT" ] || exit 0

    VOICE_DIR="/var/lib/saps/voices"
    FISH_ENV="${cfg.fishEnvFile}"
    case "$VOICE" in
      fish|saps-en) MODEL="$VOICE_DIR/en_US-amy-medium.onnx"; PITCH="-40" ;;
      dmitri)       MODEL="$VOICE_DIR/ru_RU-dmitri-medium.onnx"; PITCH="-30" ;;
      *)            MODEL="$VOICE_DIR/ru_RU-irina-medium.onnx"; PITCH="-65" ;;
    esac

    TMPDIR=$(mktemp -d /tmp/saps-tts.XXXXXX)
    chmod 755 "$TMPDIR"
    trap 'rm -rf "$TMPDIR"' EXIT

    # 1. Оригинальные вступительные сигналы SAPS из White Knuckle (notice / caution / alert)
    ${pkgs.sox}/bin/sox -n -r 22050 -c 1 "$TMPDIR/click_off.wav" synth 0.045 pinknoise highpass 700 lowpass 2600 fade t 0.005 0.045 0.03 gain -21
    ${pkgs.sox}/bin/sox -n -r 22050 -c 1 "$TMPDIR/pad.wav" trim 0.0 0.08

    case "$SEVERITY" in
      critical) ORIG_CHIME="${cfg.sfxDir}/alert.wav" ;;
      warning)  ORIG_CHIME="${cfg.sfxDir}/caution.wav" ;;
      *)        ORIG_CHIME="${cfg.sfxDir}/notice.wav" ;;
    esac
    ${pkgs.sox}/bin/sox "$ORIG_CHIME" -r 22050 -c 1 -b 16 "$TMPDIR/beep.wav" gain -n "$CHIME_DB"

    OUT_WAV="$TMPDIR/beep.wav"
    USED_FISH=0

    # 2a. Fish Audio (клон SAPS) + фирменные PA-эффекты Substructure 17 (рупор, легкий перегруз, эхо шахты, щелчок закрытия)
    if [ "$VOICE" = "fish" ] && [ -f "$FISH_ENV" ]; then
      # shellcheck disable=SC1090
      . "$FISH_ENV"
      if [ -n "''${FISH_API_KEY:-}" ] && [ -n "''${FISH_REFERENCE_ID:-}" ]; then
        JSON_BODY=$(${pkgs.python3}/bin/python3 -c 'import json, sys; print(json.dumps({"text": sys.argv[1], "reference_id": sys.argv[2], "format": "wav", "normalize": True}, ensure_ascii=False))' "$TEXT" "$FISH_REFERENCE_ID")
        HTTP_CODE=$(${pkgs.curl}/bin/curl -sS --max-time 15 -w "%{http_code}" \
          -X POST "https://api.fish.audio/v1/tts" \
          -H "Authorization: Bearer $FISH_API_KEY" \
          -H "Content-Type: application/json" \
          -H "model: ''${FISH_MODEL:-s3-pro-free}" \
          -d "$JSON_BODY" \
          -o "$TMPDIR/fish_raw.wav" || echo "000")
        if [ "$HTTP_CODE" = "200" ] && [ -s "$TMPDIR/fish_raw.wav" ]; then
          ${pkgs.sox}/bin/sox "$TMPDIR/fish_raw.wav" -r 22050 -c 1 "$TMPDIR/voice.wav" \
            gain -4 \
            highpass 340 \
            lowpass 3800 \
            equalizer 1600 1.6q +4 \
            overdrive 4 10 \
            reverb 35 55 75 60 15 -2 \
            compand 0.01,0.12 -60,-60,-30,-15,-10,-5,0,-2 0 -90 0.04 \
            gain -n "$VOL_DB"
          ${pkgs.sox}/bin/sox "$TMPDIR/beep.wav" "$TMPDIR/voice.wav" "$TMPDIR/pad.wav" "$TMPDIR/click_off.wav" "$TMPDIR/final.wav"
          OUT_WAV="$TMPDIR/final.wav"
          USED_FISH=1
        fi
      fi
    fi

    # 2b. Офлайн-резерв (или если выбран локальный голос): Piper CPU + PA/интерком sox
    if [ "$USED_FISH" = "0" ] && [ -f "$MODEL" ]; then
      printf '%s\n' "$TEXT" | ${pkgs.piper-tts}/bin/piper \
        --model "$MODEL" \
        --length-scale 1.08 \
        --noise-scale 0.35 \
        --noise-w 0.4 \
        --output_file "$TMPDIR/raw.wav" >/dev/null 2>&1

      ${pkgs.sox}/bin/sox "$TMPDIR/raw.wav" -r 11025 -c 1 "$TMPDIR/lofi.wav" \
        gain -4 \
        pitch "$PITCH" \
        highpass 380 \
        lowpass 3100 \
        equalizer 1450 1.8q +5 \
        overdrive 4 10

      ${pkgs.sox}/bin/sox "$TMPDIR/lofi.wav" -r 22050 -c 1 "$TMPDIR/voice.wav" \
        reverb 35 55 75 60 15 -2 \
        compand 0.01,0.12 -60,-60,-32,-16,-12,-6,0,-2 0 -90 0.04 \
        gain -n "$VOL_DB"

      ${pkgs.sox}/bin/sox "$TMPDIR/beep.wav" "$TMPDIR/voice.wav" "$TMPDIR/pad.wav" "$TMPDIR/click_off.wav" "$TMPDIR/final.wav"
      OUT_WAV="$TMPDIR/final.wav"
    fi

    # 3. Вывод в пользовательский PipeWire (корректно работает и из root-демона, и от пользователя)
    if [ "$(id -u)" -eq 0 ]; then
      chmod 644 "$OUT_WAV"
      ${pkgs.util-linux}/bin/runuser -u "${config.saps.user}" -- \
        env XDG_RUNTIME_DIR="/run/user/${toString config.saps.vpn.userUid}" \
        ${pkgs.pipewire}/bin/pw-play "$OUT_WAV" >/dev/null 2>&1 || true
    else
      ${pkgs.pipewire}/bin/pw-play "$OUT_WAV" >/dev/null 2>&1 || true
    fi
  '';
in
{
  options.saps.ai = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить гибридный ИИ-аналитик и CPU-озвучку Piper TTS.";
    };

    geminiKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/saps/gemini.key";
      description = "Путь к файлу с ключом Google AI Studio (Gemini API), права 0600, вне Nix Store.";
    };

    geminiModel = lib.mkOption {
      type = lib.types.str;
      default = "gemini-3.5-flash-lite";
      description = "Модель Gemini API для онлайн-анализа (например, gemini-3.5-flash-lite).";
    };

    voice = lib.mkOption {
      type = lib.types.enum [ "fish" "irina" "dmitri" "saps-en" ];
      default = "fish";
      description = "Голос SAPS по умолчанию: fish (клон Fish Audio с авто-откатом на irina), irina, dmitri или saps-en. Переключается на лету.";
    };

    fishEnvFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/saps/fish.env";
      description = "Файл с FISH_API_KEY и FISH_REFERENCE_ID (права 0600, вне Nix Store).";
    };

    volumeDb = lib.mkOption {
      type = lib.types.int;
      default = -10;
      description = "Уровень нормализации громкости голоса SAPS в dBFS (чем меньше число, тем тише; по умолчанию -10).";
    };

    sfxDir = lib.mkOption {
      type = lib.types.path;
      default = ./sfx;
      description = "Каталог со звуковыми сигналами SAPS (notice.wav, caution.wav, alert.wav) — можно указать свой.";
    };

    localModel = lib.mkOption {
      type = lib.types.enum [ "qwen3.5-4b" "gemma4-e4b" ];
      default = "qwen3.5-4b";
      description = "Локальная модель по умолчанию в llama-swap (можно переключать на лету).";
    };

    enableLocalLlm = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Включить локальный сервер llama-swap + llama.cpp (включите после загрузки GGUF-моделей в /var/lib/saps/models/).";
    };

    enableCuda = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Собрать llama.cpp с cudaSupport = true (включите после настройки драйвера NVIDIA RTX 5050).";
    };

    llamaSwapPort = lib.mkOption {
      type = lib.types.int;
      default = 8091;
      description = "Локальный порт сервера llama-swap.";
    };

    minFreeVramMib = lib.mkOption {
      type = lib.types.int;
      default = 4500;
      description = "Минимум свободной VRAM (МиБ) по nvidia-smi для запуска локальной LLM (Zero Idle VRAM).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [
      pkgs.piper-tts
      pkgs.sox
      pkgs.curl
      downloadVoices
      sapsSpeak
    ];

    # Офлайн-резерв: llama-swap с обеими моделями и автовыгрузкой из VRAM через 45 секунд простоя
    services.llama-swap = lib.mkIf cfg.enableLocalLlm {
      enable = true;
      listenAddress = "127.0.0.1";
      port = cfg.llamaSwapPort;
      settings = {
        healthCheckTimeout = 60;
        models = {
          "qwen3.5-4b" = {
            cmd = "${llamaPkg}/bin/llama-server --port \${PORT} -m /var/lib/saps/models/qwen3.5-4b-q4_k_m.gguf ${gpuLayersFlag} -c 2048 -t 4";
            ttl = 45;
          };
          "gemma4-e4b" = {
            cmd = "${llamaPkg}/bin/llama-server --port \${PORT} -m /var/lib/saps/models/gemma4-e4b-q4_0.gguf ${gpuLayersFlag} -c 2048 -t 4";
            ttl = 45;
          };
        };
      };
    };
  };
}
