# QuietOS Dotfiles + SAPS для NixOS (Niri)

Модульное визуальное оформление **QuietOS** (*White Knuckle* — теплый янтарный ЭЛТ-монитор конца 80-х / начала 90-х), декларативная пиксельная тема курсора **QuietOS-Amber** и опциональная (полностью настраиваемая и заменяемая) система мониторинга, ИИ-анализа и голосового оповещения **SAPS (Substructure Automated Processing System)**.

## Что внутри

### 1. Визуальное оформление (`modules/quietos-rice/`)
- **`cursor.nix`** — декларативно генерируемая пиксельная XCursor-тема **`QuietOS-Amber`** (`24 / 32 / 48 px`, `0px` размытия, янтарный фосфор `#F2B449` + блик `#FFD27A` + темный контур `#120A05`, анимированные `wait` и `progress`, красный CRT `not-allowed`, кулак `grabbing` и все 84 X11/Wayland-алиаса). Автоматически подключается в Niri, `XCURSOR_THEME`, `~/.icons/default` и GTK 3/4.
- **`palette.nix`** — единая цветовая палитра (`#1A0F08`, `#120A05`, `#26160C`, `#331E11`, `#F2B449`, `#8C6239`, `#D93B2B`), `border-radius: 0px`, `Terminus (TTF)` + `IBM Plex Mono`.
- **`wallpaper.nix`** — декларативные обои (`ZONE SECURED`, виньетка, сетка, опциональные сканлайны).
- **`niri.nix`** — конфиг Niri (`0px` углы, без `blur`/`shadow`, линейные анимации `110ms`, опциональный CRT-шейдер, настраиваемый `cursor` и `output`).
- **`waybar.nix`** — верхняя панель (`[⏻ Exit]`, воркспейсы, `CPU / RAM / TMP`, звук, раскладка, часы, `▣ QuietOS`).
- **`kitty.nix`**, **`mako.nix`**, **`fuzzel.nix`**, **`sidebar-stub.nix`** — терминал, уведомления, лаунчер, меню питания и пустая заготовка боковой панели.

### 2. Опциональный SAPS (`modules/saps/`)
Подключается **по желанию** (`saps.enable = true`). Каждый подмодуль можно включать/выключать отдельно:
- `memory-and-watchdog.nix` (`saps.memory.enable`) — `zramSwap`, `earlyoom`, лимиты сборок Nix, расширенный `ai-alert@.service` с кодом выхода и логами юнита.
- `vpn-routing.nix` (`saps.vpn.enable`) — пассивный мониторинг сети и VPN-интерфейса (`amn0` / `wg0` / любой другой) через NetworkManager dispatcher («связь с поверхностью»: обрыв/восстановление канала, переключение маршрутизации через резервный шлюз).
- `btrfs-monitor.nix` (`saps.btrfs.enable`) — автообнаружение всех смонтированных ФС Btrfs без дублирования субтомов (`btrfs filesystem usage -b`), безглючный `btdu` и топ-директории по занятому месту.
- `devices.nix` (`saps.devices.enable`) — `udev`-правила для USB-накопителей («Обнаружен неизвестный носитель...») и USB-аудиокарт + отслеживание переключения аудиоканала по умолчанию в PipeWire.
- `morning-briefing.nix` (`saps.briefing.enable`) — утренний брифинг «телеметрия поверхности» при первом входе за сутки (погода через `wttr.in` / Open-Meteo, статус обновлений/поколения NixOS и дисков Btrfs).
- `orchestrator.nix` — асинхронный Python-демон мониторинга `/proc`, PSI, температур (`hwmon` CPU/NVMe/GPU), сбоев `systemd`/`earlyoom`/ядра и ошибок авторизации (`sudo`/`su`/`sshd`/`polkit`) через `journalctl`, напоминаний, тихого/игрового режима, персистентного состояния в `/var/lib/saps/`, скрытой деградации характера и «Умного эфира» (`saps.atmosphere.*`: ожидание завершения видео/звонка/полноэкранных игр + 10–15с тишины перед фантомными событиями), интерактивного ИИ-ассистента с tool-calling и фонового делегирования сложных задач в Antigravity.
- `antigravity-bridge.nix` (`saps.antigravity.enable`) — интеграция с **Antigravity CLI (`agy -p`)** на **Hydrogen / Neon (строго Medium effort: `gemini-4-hydrogen-medium` / `gemini-4-neon-medium`)** и встроенный stdio **MCP-сервер `saps-mcp`** (автоматически регистрируется в `~/.gemini/config/mcp_config.json`, требует однократного входа через `agy` в терминале).
- `ai-and-tts.nix` (`saps.ai.enable`) — онлайн **Gemini API** с цепочкой резервных моделей, офлайн-резерв **`llama-swap` + `llama.cpp`**, озвучка **Fish Audio** + офлайн-откат на CPU **Piper TTS** (`irina`, `dmitri`, `saps-en`), 5 сигналов SFX, SHA256-кэш чистого базового WAV и **динамическая деградация звука через SoX на лету** (уровень 0: щелчки реле; уровень 1: «телефонная трубка» + гул ЭЛТ; уровень 2: питч-дрейф + микро-заикание + статический треск).
- `saps-ui.nix` — 4-вкладочная командная консоль **Quickshell** (`[1:OPS]`, `[2:AI]`, `[3:SYS]`, `[4:TOOLS]`, `Alt+1..4`) в палитре QuietOS с чатом ИИ (включая `[H]`/`[N]` делегирование Antigravity и встроенное `[Y/N]`), датчиками, топами процессов, таймерами, управлением голосом/тихим режимом и `Human-in-the-Loop`.

---

## Быстрая установка

### Вариант 1: Интерактивный установщик
```bash
git clone https://github.com/sharlupa/quietos-dotfiles.git
cd quietos-dotfiles
./install.sh
```
Установщик предложит выбрать один из 3 режимов:
1. **Только QuietOS Rice** (оформление + курсор `QuietOS-Amber`, без SAPS).
2. **QuietOS Rice + встроенный SAPS** (с интерактивной настройкой ключей в `/etc/saps` вне репозитория).
3. **QuietOS Rice + твой собственный SAPS** (указание твоей команды и/или NixOS-модуля).

### Вариант 2: Через Nix Flakes
```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    quietos.url = "github:sharlupa/quietos-dotfiles";
  };

  outputs = { self, nixpkgs, quietos, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
        # Только оформление и курсор:
        quietos.nixosModules.quietos-rice
        # Опционально — встроенный SAPS:
        # quietos.nixosModules.saps
      ];
    };
  };
}
```
Можно также поставить **только курсор** как пакет: `quietos.packages.x86_64-linux.quietos-cursor`.

### Вариант 3: Классический `configuration.nix`
Готовые примеры лежат в папке `examples/`:
- `examples/configuration-rice-only.nix` — только QuietOS + курсор.
- `examples/configuration-with-saps.nix` — QuietOS + встроенный SAPS.
- `examples/custom-saps-module.nix` — QuietOS + **твой собственный SAPS**.

---

## Подключение СВОЕГО SAPS (по желанию)

Если ты хочешь написать или установить **свой** SAPS (другой ИИ-ассистент, свой скрипт, бота, виджет или форк):
1. **Полная замена SAPS**: импортируй только `modules/quietos-rice` и укажи свою команду:
   ```nix
   quietos.rice = {
     enable = true;
     user = "your-user";
     sidebarCommand = "my-saps-toggle"; # вызовется по Super+B и клику на ▣ QuietOS
   };
   ```
   См. готовый шаблон в `examples/custom-saps-module.nix`.
2. **Частичная замена**: включи `modules/saps`, отключи ненужные подмодули (например `saps.ai.enable = false;` или `saps.btrfs.enable = false;`) и добавь свой модуль или свои звуковые сигналы (`saps.ai.sfxDir = ./my-sfx;`).

---

## Секреты и ключи SAPS (БЕЗОПАСНОСТЬ)

> **Никакие API-ключи, токены и конфиги VPN НЕ хранятся в этом репозитории и НЕ попадают в Nix Store.**

Все секреты лежат локально в `/etc/saps/` с правами `0600` (`root:root`):
- `/etc/saps/gemini.key` — API-ключ Google AI Studio (шаблон: `secrets.example/gemini.key.example`).
- `/etc/saps/fish.env` — `FISH_API_KEY`, `FISH_REFERENCE_ID`, `FISH_MODEL` (шаблон: `secrets.example/fish.env.example`).
- `/etc/saps/awg0.conf` — опциональный конфиг AmneziaWG (шаблон: `secrets.example/awg0.conf.example`).

Создать их безопасно одной командой:
```bash
sudo ./scripts/setup-saps-keys.sh
```
Для офлайн-голосов Piper TTS (работают полностью без ключей и без интернета):
```bash
sudo saps-download-voices
```

---

## Хоткеи и команды
- `Super+B` (или клик по `▣ QuietOS` справа сверху) — открыть/закрыть консоль SAPS (внутри панели: `Alt+1..4` для вкладок `OPS`/`AI`/`SYS`/`TOOLS`, `Y`/`N` для подтверждения, `Esc` для закрытия).
- `Super+Q` — терминал Kitty, `Super+D` — Fuzzel, `Super+X` — меню питания.
- `saps-ctl`:
  - `status [--json]` — полная сводка телеметрии и статуса SAPS;
  - `ask [-s] [--no-ctx] <вопрос>` / `brief [-s]` — вопрос ИИ-ассистенту (с инструментами проверки и `/h`, `/n`, `/agy` для фонового Antigravity);
  - `inspect-proc <pid|name>` / `inspect-svc <unit> [N]` / `ports [filter]` — глубокая инспекция процессов, сервисов и портов;
  - `run [--root] <команда>` — предложить shell-команду на подтверждение `[Y/N]` (вывод попадает в чат и события);
  - `delegate [--model hydrogen|neon] [--dir PATH] <задача>` / `jobs` / `cancel-job <id>` — фоновый запуск и контроль задач Antigravity (`Medium` effort);
  - `remind <15m|1h30m|21:30> <текст>` / `reminders` / `cancel-reminder <id>` — напоминания с озвучкой `reminder.wav`;
  - `diagnose <unit>` / `failed` / `btdu` / `nix-gc` — диагностика сбойных юнитов и обслуживание системы;
  - `say [--severity S] [--degradation 0..2] <текст>` / `hush` / `mute [on|off]` / `quiet [on|off]` / `auto-quiet [on|off]` / `auto-open [on|off]`;
  - `morning-briefing [--force] [--no-speak]` / `degradation [status|set <0..100>|reset]` / `smart-air` / `test-phantom [--now]` / `test-audio <0|1|2> [текст]`;
  - `set-voice fish|irina|dmitri|saps-en` / `set-model qwen3.5-4b|gemma4-e4b` / `set-volume <-30..-2>`;
  - `whitelist [list|add|rm <name>]` / `approve|deny|whitelist-action <id>` / `test-ai` / `test-alert` / `clear` / `clear-chat`.
- `quietos-reload` — горячий перезапуск визуального стека (Waybar, Mako, swaybg, Niri).
