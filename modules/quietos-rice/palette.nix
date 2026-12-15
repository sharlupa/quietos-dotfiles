# QuietOS (White Knuckle) — Единая цветовая палитра и типографика
# Эстетика теплого янтарного ЭЛТ-монитора конца 80-х / начала 90-х
rec {
  # Базовые поверхности (теплая темная умбра, никакого холодного черного)
  bgDesktop   = "#1A0F08"; # Фон рабочего стола / глубокая тень
  bgVignette  = "#0F0804"; # Края экрана / ЭЛТ-виньетка
  bgBar       = "#120A05"; # Фон верхней панели
  bgTerminal  = "#26160C"; # Фон терминала
  bgWindow    = "#331E11"; # Фон окон, уведомлений, лаунчера
  bgWindowAlt = "#3D2414"; # Активные элементы / выделение / второй план

  # Акценты и текст
  amber       = "#F2B449"; # Основной акцент: рамки, текст, иконки, линии
  amberBright = "#FFD27A"; # Яркий янтарь (подсветка / ANSI bright)
  muted       = "#8C6239"; # Вторичный текст, подписи, неактивные рамки
  critical    = "#D93B2B"; # Тревожный / критический ретро-красный
  criticalHi  = "#F25C49"; # Яркий ретро-красный (ANSI bright red)

  # Дополнительные теплые ЭЛТ-оттенки для ANSI-палитры терминала
  ochre       = "#C77D2B";
  ochreBright = "#E09A43";
  rust        = "#A64B2A";
  oliveAmber  = "#B59A42";
  oliveBright = "#D4B85B";
  sand        = "#E6C79C";
  sandBright  = "#FFF0D4";

  # Геометрия и анимации
  borderRadius      = 0;
  borderActivePx    = 2;
  borderInactivePx  = 1;
  animDurationMs    = 110;

  # Типографика
  fontPrimary  = "Terminus (TTF)";
  fontFallback = "IBM Plex Mono";
  fontStackCss = ''"${fontPrimary}", "${fontFallback}", monospace'';

  # Утилита: убрать '#' из hex-цвета (для fuzzel, swaylock и т.п.)
  noHash = hex: builtins.substring 1 (builtins.stringLength hex - 1) hex;
}
