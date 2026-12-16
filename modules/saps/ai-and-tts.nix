# SAPS Этап 5: Гибридный ИИ-аналитик (Gemini API с цепочкой резервов + llama-swap/llama.cpp) и голос Fish Audio / Piper TTS
# Поддерживает все голоса (fish / irina / dmitri / saps-en), кэширование аудио, 5 SFX-сигналов и мгновенное прерывание речи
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

  # Процессор аутентичной деградации SAPS в стиле White Knuckle (The Chimney / The Abyss / The Core):
  # Гранулярный buffer-freeze ("mal-[BZZZZ]-functioning"), затухающий stutter-loop со сдвигом питча ("nine-nine-nine..."),
  # истинный sample-and-hold + bit-crush, кольцевая модуляция и короткие выпадения буфера строго по активной речи.
  sapsAudioDegrade = pkgs.writeScript "saps-audio-degrade.py" ''
    #!${pkgs.python3}/bin/python3
    import array
    import math
    import random
    import sys
    import wave

    def clamp16(v):
        if v > 32767:
            return 32767
        if v < -32767:
            return -32767
        return int(v)

    def resample_speed(seg, speed_ratio):
        if not seg or abs(speed_ratio - 1.0) < 0.005:
            return list(seg)
        n = len(seg)
        out_len = max(1, int(n / speed_ratio))
        out = [0] * out_len
        for i in range(out_len):
            pos = i * speed_ratio
            idx = int(pos)
            if idx >= n - 1:
                out[i] = seg[-1]
            else:
                frac = pos - idx
                out[i] = int(seg[idx] * (1.0 - frac) + seg[idx + 1] * frac)
        return out

    def bitcrush_hold(seg, bits=6, hold=3):
        if not seg:
            return []
        bits = max(2, min(16, int(bits)))
        hold = max(1, int(hold))
        step = 32768.0 / (1 << (bits - 1))
        out = [0] * len(seg)
        held = 0
        for i, s in enumerate(seg):
            if i % hold == 0:
                held = clamp16(round(s / step) * step)
            out[i] = held
        return out

    def apply_ring_mod(seg, sr, freq_hz=110.0, mix=0.25):
        if not seg or mix <= 0.0:
            return list(seg)
        out = [0] * len(seg)
        w = 2.0 * math.pi * float(freq_hz) / float(sr)
        dry = 1.0 - mix
        for i, s in enumerate(seg):
            mod = math.sin(w * i)
            out[i] = clamp16(s * dry + (s * mod * 1.45) * mix)
        return out

    def crossfade_concat(chunks, xf=48):
        if not chunks:
            return []
        res = list(chunks[0])
        for nxt in chunks[1:]:
            if not nxt:
                continue
            ov = min(xf, len(res), len(nxt))
            if ov > 4:
                tail_start = len(res) - ov
                for i in range(ov):
                    t = (i + 1) / float(ov + 1)
                    res[tail_start + i] = clamp16(res[tail_start + i] * (1.0 - t) + nxt[i] * t)
                res.extend(nxt[ov:])
            else:
                res.extend(nxt)
        return res

    def find_voiced_regions(samples, sr, start_sec):
        start_idx = max(0, min(len(samples), int(start_sec * sr)))
        win = max(1, int(sr * 0.02))
        if len(samples) - start_idx < win * 4:
            return []
        rms_list = []
        for pos in range(start_idx, len(samples) - win, win):
            sq = 0.0
            for x in samples[pos:pos + win]:
                sq += x * x
            rms_list.append((pos, math.sqrt(sq / win)))
        if not rms_list:
            return []
        peak_rms = max(r for _, r in rms_list)
        if peak_rms < 500.0:
            return []
        thresh = max(700.0, peak_rms * 0.22)
        regions = []
        cur_start = None
        cur_end = None
        for pos, r in rms_list:
            if r >= thresh:
                if cur_start is None:
                    cur_start = pos
                cur_end = pos + win
            else:
                if cur_start is not None:
                    if cur_end - cur_start >= int(sr * 0.14):
                        regions.append((cur_start, cur_end))
                    cur_start = None
                    cur_end = None
        if cur_start is not None and (cur_end - cur_start) >= int(sr * 0.14):
            regions.append((cur_start, cur_end))
        return regions

    def find_loudest_offset(samples, a, b, grain_len):
        if b - a <= grain_len:
            return a
        best_pos = a + (b - a) // 3
        best_energy = -1.0
        step = max(1, grain_len // 3)
        for p in range(a, b - grain_len, step):
            e = sum(abs(x) for x in samples[p:p + grain_len])
            if e > best_energy:
                best_energy = e
                best_pos = p
        return best_pos

    def make_buffer_freeze(samples, sr, reg_start, reg_end, grain_ms, repeats, pitch_ratio, bits, hold, ring_hz):
        grain_len = max(128, int(sr * grain_ms / 1000.0))
        g_pos = find_loudest_offset(samples, reg_start, reg_end, grain_len)
        grain = samples[g_pos:g_pos + grain_len]
        # Повторяем микро-буфер (эффект зависания DSP "mal-[BZZZZ]-functioning")
        raw_loop = grain * repeats
        if pitch_ratio != 1.0:
            raw_loop = resample_speed(raw_loop, pitch_ratio)
        crushed = bitcrush_hold(raw_loop, bits=bits, hold=hold)
        if ring_hz > 0:
            crushed = apply_ring_mod(crushed, sr, freq_hz=ring_hz, mix=0.25)
        # Плавный 8ms срез на краях самой заморозки, чтобы не клиппить ЦАП
        edge = min(140, len(crushed) // 6)
        for i in range(edge):
            g = (i + 1) / float(edge + 1)
            crushed[i] = clamp16(crushed[i] * g)
            crushed[-1 - i] = clamp16(crushed[-1 - i] * g)
        return g_pos, g_pos + grain_len, crushed

    def make_stutter_loop(samples, sr, reg_start, reg_end, syl_ms, repeats, start_pitch, end_pitch, start_bits, end_bits, start_hold, end_hold, ring_hz):
        syl_len = max(int(sr * 0.08), min(int(sr * syl_ms / 1000.0), (reg_end - reg_start) // 2))
        if syl_len < int(sr * 0.06):
            syl_len = min(len(samples) - reg_start, int(sr * 0.11))
        s_pos = find_loudest_offset(samples, reg_start, reg_end, syl_len)
        base_syl = samples[s_pos:s_pos + syl_len]
        # Мягкий 4ms краевой срез каждого слога, чтобы повторы звучали как слоговой цикл ("nine-nine-nine...")
        xf = min(88, len(base_syl) // 8)
        for i in range(xf):
            f = (i + 1) / float(xf + 1)
            base_syl[i] = clamp16(base_syl[i] * f)
            base_syl[-1 - i] = clamp16(base_syl[-1 - i] * f)

        loop_chunks = [base_syl]
        for r in range(repeats):
            t = r / float(max(1, repeats - 1))
            pitch = start_pitch + (end_pitch - start_pitch) * t
            bits = int(round(start_bits + (end_bits - start_bits) * t))
            hold = int(round(start_hold + (end_hold - start_hold) * t))
            seg = resample_speed(base_syl, pitch)
            seg = bitcrush_hold(seg, bits=bits, hold=hold)
            if ring_hz > 0:
                seg = apply_ring_mod(seg, sr, freq_hz=ring_hz, mix=0.12 + 0.22 * t)
            # Лёгкое затухание на последних повторах перед резким возвратом в чистую речь
            gain = 1.0 - 0.12 * t
            if gain < 0.99:
                seg = [clamp16(x * gain) for x in seg]
            loop_chunks.append(seg)
        return s_pos, s_pos + syl_len, crossfade_concat(loop_chunks, xf=36)

    def apply_segment_transform(samples, start, end, fn):
        if start < 0 or end <= start or end > len(samples):
            return samples
        mod = fn(samples[start:end])
        return crossfade_concat([samples[:start], mod, samples[end:]], xf=44)

    def inject_dropouts_and_bursts(samples, sr, voice_start_idx, num_dropouts, num_bursts):
        n = len(samples)
        if n - voice_start_idx < int(sr * 0.6):
            return samples
        out = list(samples)
        usable_start = voice_start_idx + int(sr * 0.12)
        usable_end = n - int(sr * 0.12)
        if usable_end <= usable_start:
            return out

        for _ in range(num_dropouts):
            d_len = random.randint(int(sr * 0.022), int(sr * 0.042))
            p = random.randint(usable_start, max(usable_start, usable_end - d_len))
            # Находим не пустое место
            if sum(abs(x) for x in out[p:p + d_len]) > d_len * 350:
                fade = min(32, d_len // 4)
                for i in range(fade):
                    g = 1.0 - (i + 1) / float(fade + 1)
                    out[p + i] = clamp16(out[p + i] * g)
                    out[p + d_len - 1 - i] = clamp16(out[p + d_len - 1 - i] * g)
                for i in range(p + fade, p + d_len - fade):
                    out[i] = 0

        for _ in range(num_bursts):
            b_len = random.randint(int(sr * 0.025), int(sr * 0.060))
            p = random.randint(usable_start, max(usable_start, usable_end - b_len))
            held = 0
            hold_n = random.randint(4, 9)
            for i in range(b_len):
                if i % hold_n == 0:
                    held = random.randint(-9500, 9500)
                out[p + i] = clamp16(out[p + i] * 0.45 + held * 0.65)
        return out

    def main():
        if len(sys.argv) < 5:
            sys.exit(2)
        in_wav, out_wav = sys.argv[1], sys.argv[2]
        tier = int(sys.argv[3])
        voice_start_sec = float(sys.argv[4])

        with wave.open(in_wav, "rb") as wf:
            sr = wf.getframerate()
            ch = wf.getnchannels()
            sw = wf.getsampwidth()
            raw = wf.readframes(wf.getnframes())

        if sw != 2 or ch != 1 or tier <= 0:
            with wave.open(out_wav, "wb") as wo:
                wo.setnchannels(ch)
                wo.setsampwidth(sw)
                wo.setframerate(sr)
                wo.writeframes(raw)
            return

        samples = list(array.array("h", raw))
        random.seed(len(samples) ^ (tier * 1337))
        regions = find_voiced_regions(samples, sr, voice_start_sec)
        voice_start_idx = max(0, int(voice_start_sec * sr))

        if not regions:
            out_samples = inject_dropouts_and_bursts(samples, sr, voice_start_idx, 1 if tier == 1 else 2, 1 if tier == 1 else 3)
        elif tier == 1:
            # Уровень 1 (The Chimney): 1 чёткий цифровой артефакт (короткий stutter или buffer-freeze) + лёгкое bit-crush проседание
            r0 = regions[len(regions) // 2] if len(regions) > 1 else regions[0]
            if (len(samples) % 2) == 0:
                s_a, s_b, loop_seg = make_stutter_loop(
                    samples, sr, r0[0], r0[1],
                    syl_ms=115, repeats=3, start_pitch=0.98, end_pitch=0.89,
                    start_bits=7, end_bits=5, start_hold=2, end_hold=3, ring_hz=70.0,
                )
                samples = crossfade_concat([samples[:s_a], loop_seg, samples[s_b:]], xf=36)
            else:
                g_a, g_b, frz_seg = make_buffer_freeze(
                    samples, sr, r0[0], r0[1],
                    grain_ms=26, repeats=8, pitch_ratio=0.88, bits=6, hold=3, ring_hz=80.0,
                )
                samples = crossfade_concat([samples[:g_a], frz_seg, samples[g_b:]], xf=36)

            # Короткий 260ms участок sample-hold просадки в другом месте речи
            regions2 = find_voiced_regions(samples, sr, voice_start_sec)
            if regions2:
                rl = regions2[0]
                if rl[1] - rl[0] > int(sr * 0.25):
                    p0 = rl[0]
                    p1 = min(rl[1], p0 + int(sr * 0.28))
                    samples = apply_segment_transform(samples, p0, p1, lambda seg: bitcrush_hold(seg, bits=7, hold=2))

            out_samples = inject_dropouts_and_bursts(samples, sr, voice_start_idx, num_dropouts=1, num_bursts=2)
        else:
            # Уровень 2 (The Abyss / The Core): как в оригинальном сбое SAPS
            # 1) Выбираем 2-3 опорных участка речи (применяем с конца к началу, чтобы не сбить индексы)
            r_last = regions[-1]
            r_first = regions[0]

            # Финальный затухающий stutter-loop со сдвигом питча вниз ("nine-nine-nine...")
            s_a, s_b, loop_seg = make_stutter_loop(
                samples, sr, r_last[0], r_last[1],
                syl_ms=132, repeats=5, start_pitch=0.98, end_pitch=0.72,
                start_bits=6, end_bits=4, start_hold=2, end_hold=5, ring_hz=115.0,
            )
            samples = crossfade_concat([samples[:s_a], loop_seg, samples[s_b:]], xf=40)

            # Если регионов >= 2, в середину вставляем зловещее провисание скорости/питча
            if len(regions) >= 3:
                rm = regions[len(regions) // 2]
                drag_len = min(rm[1] - rm[0], int(sr * 0.40))
                if drag_len >= int(sr * 0.16):
                    samples = apply_segment_transform(
                        samples, rm[0], rm[0] + drag_len,
                        lambda seg: bitcrush_hold(resample_speed(seg, 0.81), bits=6, hold=3),
                    )

            # Начальный гранулярный buffer-freeze ("mal-[BZZZZZZ]-functioning")
            # Пересчитываем, если r_first совпадал с r_last
            if r_first == r_last:
                regions_now = find_voiced_regions(samples, sr, voice_start_sec)
                if regions_now:
                    r_first = regions_now[0]
            g_a, g_b, frz_seg = make_buffer_freeze(
                samples, sr, r_first[0], min(r_first[1], r_first[0] + int(sr * 0.45)),
                grain_ms=28, repeats=14, pitch_ratio=0.79, bits=5, hold=5, ring_hz=95.0,
            )
            samples = crossfade_concat([samples[:g_a], frz_seg, samples[g_b:]], xf=36)

            out_samples = inject_dropouts_and_bursts(samples, sr, voice_start_idx, num_dropouts=2, num_bursts=4)

        arr = array.array("h", [clamp16(x) for x in out_samples])
        with wave.open(out_wav, "wb") as wo:
            wo.setnchannels(1)
            wo.setsampwidth(2)
            wo.setframerate(sr)
            wo.writeframes(arr.tobytes())

    if __name__ == "__main__":
        main()
  '';

  # Движок озвучки SAPS (White Knuckle PA/интерком):
  # Поддержка 5 сигналов (notice/caution/alert/emergency/reminder), кэш SHA256 (чистый базовый WAV),
  # аутентичная деградация звука White Knuckle (0: реле, 1: сбой The Chimney, 2: сбой The Abyss/Core), Fish Audio -> Piper CPU -> chime-only
  sapsSpeak = pkgs.writeShellScriptBin "saps-speak" ''
    set -euo pipefail
    export LC_NUMERIC=C
    VOICE="${cfg.voice}"
    SEVERITY="info"
    VOL_DB="${toString cfg.volumeDb}"
    CHIME_ONLY=0
    NO_CHIME=0
    DEG_LEVEL=""

    while [ "$#" -gt 0 ]; do
      case "$1" in
        --voice) VOICE="$2"; shift 2 ;;
        --severity) SEVERITY="$2"; shift 2 ;;
        --volume) VOL_DB="$2"; shift 2 ;;
        --degradation) DEG_LEVEL="$2"; shift 2 ;;
        --chime-only) CHIME_ONLY=1; shift 1 ;;
        --no-chime) NO_CHIME=1; shift 1 ;;
        --) shift; break ;;
        *) break ;;
      esac
    done
    CHIME_DB=$((VOL_DB - 2))
    TEXT="$*"
    if [ "$CHIME_ONLY" = "0" ] && [ -z "$TEXT" ]; then
      exit 0
    fi

    if [ -z "$DEG_LEVEL" ]; then
      DEG_LEVEL=$(${pkgs.python3}/bin/python3 -c '
import json
try:
    with open("/var/lib/saps/degradation.json", "r", encoding="utf-8") as f:
        t = int(json.load(f).get("tier", 0))
    print(max(0, min(2, t)))
except Exception:
    print(0)
' 2>/dev/null || echo "0")
    fi
    case "$DEG_LEVEL" in
      0|1|2) ;;
      *) DEG_LEVEL=0 ;;
    esac

    VOICE_DIR="/var/lib/saps/voices"
    FISH_ENV="${cfg.fishEnvFile}"
    CACHE_DIR="${cfg.ttsCacheDir}"
    CACHE_MAX=${toString cfg.ttsCacheMaxFiles}
    PID_FILE="/run/saps/speak.pid"

    case "$VOICE" in
      fish|saps-en) MODEL="$VOICE_DIR/en_US-amy-medium.onnx"; PITCH="-40" ;;
      dmitri)       MODEL="$VOICE_DIR/ru_RU-dmitri-medium.onnx"; PITCH="-30" ;;
      *)            MODEL="$VOICE_DIR/ru_RU-irina-medium.onnx"; PITCH="-65" ;;
    esac

    # Подбор оригинального сигнала SAPS до проверки кэша, чтобы знать точную позицию начала речи
    pick_sfx() {
      local primary="${cfg.sfxDir}/$1"
      local fallback="${cfg.sfxDir}/$2"
      if [ -f "$primary" ]; then
        printf '%s' "$primary"
      else
        printf '%s' "$fallback"
      fi
    }

    case "$SEVERITY" in
      emergency) ORIG_CHIME=$(pick_sfx "emergency.wav" "alert.wav") ;;
      critical)  ORIG_CHIME=$(pick_sfx "alert.wav" "notice.wav") ;;
      warning)   ORIG_CHIME=$(pick_sfx "caution.wav" "notice.wav") ;;
      reminder)  ORIG_CHIME=$(pick_sfx "reminder.wav" "notice.wav") ;;
      *)         ORIG_CHIME=$(pick_sfx "notice.wav" "caution.wav") ;;
    esac

    if [ "$NO_CHIME" = "1" ] || [ "$CHIME_ONLY" = "1" ]; then
      VOICE_START_SEC="0.0"
    else
      VOICE_START_SEC=$(${pkgs.sox}/bin/soxi -D "$ORIG_CHIME" 2>/dev/null || echo "0.0")
    fi

    TMPDIR=$(mktemp -d /tmp/saps-tts.XXXXXX)
    chmod 755 "$TMPDIR"
    cleanup() {
      if [ -f "$PID_FILE" ] && [ -w "$PID_FILE" ]; then
        CUR_PID=$(cat "$PID_FILE" 2>/dev/null || true)
        if [ "$CUR_PID" = "$$" ] || [ "$CUR_PID" = "''${PW_PID:-}" ]; then
          rm -f "$PID_FILE" || true
        fi
      fi
      rm -rf "$TMPDIR"
    }
    trap cleanup EXIT

    play_wav() {
      local wav="$1"
      [ -s "$wav" ] || return 0
      chmod 644 "$wav" 2>/dev/null || true
      if [ "$(id -u)" -eq 0 ]; then
        ${pkgs.util-linux}/bin/runuser -u "${config.saps.user}" -- \
          env XDG_RUNTIME_DIR="/run/user/${toString config.saps.vpn.userUid}" \
          ${pkgs.pipewire}/bin/pw-play --media-role=Notification --properties "application.name=saps-speak" "$wav" >/dev/null 2>&1 &
      else
        ${pkgs.pipewire}/bin/pw-play --media-role=Notification --properties "application.name=saps-speak" "$wav" >/dev/null 2>&1 &
      fi
      PW_PID=$!
      if [ -d /run/saps ] && [ -w /run/saps ]; then
        printf '%s\n' "$PW_PID" > "$PID_FILE" 2>/dev/null || true
        chmod 644 "$PID_FILE" 2>/dev/null || true
      fi
      wait "$PW_PID" 2>/dev/null || true
    }

    apply_degradation() {
      local base_wav="$1"
      local tier="$2"
      local voice_start_sec="$3"
      local out_wav="$TMPDIR/play.wav"

      ${pkgs.sox}/bin/sox "$base_wav" -r 22050 -c 1 -b 16 -e signed-integer "$TMPDIR/pcm_in.wav"

      # Короткие механические щелчки старого реле в начале и конце передачи
      ${pkgs.sox}/bin/sox -n -r 22050 -c 1 -b 16 "$TMPDIR/relay_on.wav" \
        synth 0.018 pinknoise bandpass 1800 900 fade t 0.001 0.018 0.012 gain -16
      ${pkgs.sox}/bin/sox -n -r 22050 -c 1 -b 16 "$TMPDIR/relay_off.wav" \
        synth 0.025 pinknoise bandpass 1300 700 fade t 0.001 0.025 0.018 gain -17
      ${pkgs.sox}/bin/sox -n -r 22050 -c 1 -b 16 "$TMPDIR/pad.wav" trim 0.0 0.07

      if [ "$tier" = "0" ]; then
        ${pkgs.sox}/bin/sox "$TMPDIR/relay_on.wav" "$TMPDIR/pcm_in.wav" "$TMPDIR/pad.wav" "$TMPDIR/relay_off.wav" "$out_wav"
        printf '%s' "$out_wav"
        return 0
      fi

      if [ "$CHIME_ONLY" = "0" ]; then
        ${sapsAudioDegrade} "$TMPDIR/pcm_in.wav" "$TMPDIR/deg_dsp.wav" "$tier" "$voice_start_sec"
      else
        cp -f "$TMPDIR/pcm_in.wav" "$TMPDIR/deg_dsp.wav"
      fi

      if [ "$tier" = "1" ]; then
        # Уровень 1: PA-интерком + бетонная реверберация после цифровых артефактов + лёгкий фон ЭЛТ
        ${pkgs.sox}/bin/sox "$TMPDIR/deg_dsp.wav" -r 22050 -c 1 -b 16 "$TMPDIR/deg_pa.wav" \
          gain -3 highpass 360 lowpass 3500 equalizer 1550 1.5q +3 overdrive 4 10 \
          reverb 32 52 72 60 12 -3
        local dur
        dur=$(${pkgs.sox}/bin/soxi -D "$TMPDIR/deg_pa.wav")
        ${pkgs.sox}/bin/sox -n -r 22050 -c 1 -b 16 "$TMPDIR/hum.wav" synth "$dur" sine 100 gain -34
        ${pkgs.sox}/bin/sox -m "$TMPDIR/deg_pa.wav" "$TMPDIR/hum.wav" "$TMPDIR/deg_mix.wav" gain -n "$VOL_DB"
        ${pkgs.sox}/bin/sox "$TMPDIR/relay_on.wav" "$TMPDIR/deg_mix.wav" "$TMPDIR/pad.wav" "$TMPDIR/relay_off.wav" "$out_wav"
        printf '%s' "$out_wav"
        return 0
      fi

      # Уровень 2: жёсткий PA Substructure 17 + гулкая шахта (reverb после glitch-лупов) + сетевой фон
      ${pkgs.sox}/bin/sox "$TMPDIR/deg_dsp.wav" -r 22050 -c 1 -b 16 "$TMPDIR/deg_pa.wav" \
        gain -3 highpass 340 lowpass 3200 equalizer 1450 1.4q +4 overdrive 7 14 \
        reverb 42 60 82 65 18 -2
      local dur2
      dur2=$(${pkgs.sox}/bin/soxi -D "$TMPDIR/deg_pa.wav")
      ${pkgs.sox}/bin/sox -n -r 22050 -c 1 -b 16 "$TMPDIR/hum2.wav" synth "$dur2" sine 100 gain -29
      ${pkgs.sox}/bin/sox -m "$TMPDIR/deg_pa.wav" "$TMPDIR/hum2.wav" "$TMPDIR/deg_mix.wav" gain -n "$VOL_DB"
      ${pkgs.sox}/bin/sox "$TMPDIR/relay_on.wav" "$TMPDIR/deg_mix.wav" "$TMPDIR/pad.wav" "$TMPDIR/relay_off.wav" "$out_wav"
      printf '%s' "$out_wav"
    }

    # Проверка кэша чистого базового WAV перед синтезом
    CACHE_KEY=$(printf 'v2|%s|%s|%s|%s|%s|%s' "$VOICE" "$SEVERITY" "$VOL_DB" "$NO_CHIME" "$CHIME_ONLY" "$TEXT" | ${pkgs.coreutils}/bin/sha256sum | ${pkgs.gawk}/bin/awk '{print $1}')
    CACHE_FILE="$CACHE_DIR/''${CACHE_KEY}.wav"
    BASE_WAV=""

    if [ -s "$CACHE_FILE" ]; then
      touch "$CACHE_FILE" 2>/dev/null || true
      BASE_WAV="$CACHE_FILE"
    else
      ${pkgs.sox}/bin/sox "$ORIG_CHIME" -r 22050 -c 1 -b 16 "$TMPDIR/beep.wav" gain -n "$CHIME_DB"

      BASE_WAV="$TMPDIR/beep.wav"
      USED_FISH=0
      USED_PIPER=0

      if [ "$CHIME_ONLY" = "0" ]; then
        # 2a. Fish Audio (клон SAPS) + фирменные PA-эффекты Substructure 17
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
              USED_FISH=1
            fi
          fi
        fi

        # 2b. Офлайн-резерв (или локальный голос): для fish/saps-en — строго английский Piper (en_US-amy-medium)
        if [ "$USED_FISH" = "0" ]; then
          if [ "$VOICE" != "fish" ] && [ "$VOICE" != "saps-en" ] && [ ! -f "$MODEL" ]; then
            for ALT in \
              "$VOICE_DIR/ru_RU-irina-medium.onnx" \
              "$VOICE_DIR/ru_RU-dmitri-medium.onnx" \
              "$VOICE_DIR/en_US-amy-medium.onnx"; do
              if [ -f "$ALT" ]; then
                MODEL="$ALT"
                break
              fi
            done
          fi

          if [ -f "$MODEL" ]; then
            printf '%s\n' "$TEXT" | ${pkgs.piper-tts}/bin/piper \
              --model "$MODEL" \
              --length-scale 1.08 \
              --noise-scale 0.35 \
              --noise-w 0.4 \
              --output_file "$TMPDIR/raw.wav" >/dev/null 2>&1 || true

            if [ -s "$TMPDIR/raw.wav" ]; then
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
              USED_PIPER=1
            fi
          fi
        fi

        if [ "$USED_FISH" = "1" ] || [ "$USED_PIPER" = "1" ]; then
          if [ "$NO_CHIME" = "1" ]; then
            BASE_WAV="$TMPDIR/voice.wav"
          else
            ${pkgs.sox}/bin/sox "$TMPDIR/beep.wav" "$TMPDIR/voice.wav" "$TMPDIR/base_clean.wav"
            BASE_WAV="$TMPDIR/base_clean.wav"
          fi
        fi
      fi

      # Кэшируем чистый базовый WAV только при точном совпадении движка (не отравляем кэш fish офлайн-откатом)
      SHOULD_CACHE=0
      if [ "$CHIME_ONLY" = "1" ]; then
        SHOULD_CACHE=1
      elif [ "$VOICE" = "fish" ] && [ "$USED_FISH" = "1" ]; then
        SHOULD_CACHE=1
      elif [ "$VOICE" != "fish" ] && [ "$USED_PIPER" = "1" ]; then
        SHOULD_CACHE=1
      fi

      if [ "$SHOULD_CACHE" = "1" ] && [ -s "$BASE_WAV" ] && [ -d "$CACHE_DIR" ] && [ -w "$CACHE_DIR" ]; then
        cp -f "$BASE_WAV" "$CACHE_FILE.tmp" 2>/dev/null && mv -f "$CACHE_FILE.tmp" "$CACHE_FILE" 2>/dev/null || true
        chmod 644 "$CACHE_FILE" 2>/dev/null || true
        # Ограничиваем размер кэша по количеству файлов (удаляем самые старые по mtime)
        CACHE_COUNT=$(${pkgs.findutils}/bin/find "$CACHE_DIR" -maxdepth 1 -type f -name '*.wav' 2>/dev/null | wc -l || echo 0)
        if [ "$CACHE_COUNT" -gt "$CACHE_MAX" ]; then
          DROP=$((CACHE_COUNT - CACHE_MAX))
          ls -1tr "$CACHE_DIR"/*.wav 2>/dev/null | head -n "$DROP" | xargs -r rm -f || true
        fi
      fi
    fi

    # 3. Живая деградация аудио перед воспроизведением (с безопасным откатом на чистый BASE_WAV)
    OUT_WAV="$BASE_WAV"
    if DEG_WAV=$(apply_degradation "$BASE_WAV" "$DEG_LEVEL" "$VOICE_START_SEC" 2>/dev/null) && [ -s "$DEG_WAV" ]; then
      OUT_WAV="$DEG_WAV"
    fi

    # 4. Вывод в пользовательский PipeWire (корректно работает и из root-демона, и от пользователя)
    play_wav "$OUT_WAV"
  '';
in
{
  options.saps.ai = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = config.saps.enable;
      description = "Включить гибридный ИИ-аналитик и CPU-озвучку Fish Audio / Piper TTS.";
    };

    geminiKeyFile = lib.mkOption {
      type = lib.types.str;
      default = "/etc/saps/gemini.key";
      description = "Путь к файлу с ключом Google AI Studio (Gemini API), права 0600, вне Nix Store.";
    };

    geminiModel = lib.mkOption {
      type = lib.types.str;
      default = "gemini-3.5-flash-lite";
      description = "Основная модель Gemini API для онлайн-анализа и ассистента.";
    };

    geminiFallbackModels = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "gemini-2.5-flash-lite" "gemini-2.5-flash" ];
      description = "Цепочка резервных моделей Gemini API при таймауте, 429 или ошибке основной модели.";
    };

    geminiTimeoutSec = lib.mkOption {
      type = lib.types.int;
      default = 18;
      description = "Таймаут HTTP-запроса к Gemini API (секунды).";
    };

    voice = lib.mkOption {
      type = lib.types.enum [ "fish" "irina" "dmitri" "saps-en" ];
      default = "fish";
      description = "Голос SAPS по умолчанию: fish (клон Fish Audio с авто-откатом на Piper), irina, dmitri или saps-en.";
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

    ttsCacheDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/cache/saps/tts";
      description = "Каталог кэша синтезированных фраз SAPS (.wav).";
    };

    ttsCacheMaxFiles = lib.mkOption {
      type = lib.types.int;
      default = 60;
      description = "Максимальное число кэшированных аудиофайлов SAPS в ttsCacheDir.";
    };

    sfxDir = lib.mkOption {
      type = lib.types.path;
      default = ./sfx;
      description = "Каталог со звуковыми сигналами SAPS (notice.wav, caution.wav, alert.wav, emergency.wav, reminder.wav).";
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
      description = "Собрать llama.cpp с cudaSupport = true (включите после настройки драйвера NVIDIA).";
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

    systemd.tmpfiles.rules = [
      "d /var/cache/saps 0755 root root -"
      "d ${cfg.ttsCacheDir} 0755 root root -"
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
