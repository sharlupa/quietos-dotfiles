# Декларативная генерация минималистичных ЭЛТ-обоев QuietOS (1920x1080)
{ pkgs, palette, crtEffect ? true }:

let
  fontConfig = pkgs.makeFontsConf {
    fontDirectories = [
      pkgs.terminus_font_ttf
      pkgs.ibm-plex
    ];
  };

  scanlinePattern = if crtEffect then ''
    <pattern id="scanlines" width="4" height="4" patternUnits="userSpaceOnUse">
      <rect width="4" height="2" fill="none" />
      <rect y="2" width="4" height="2" fill="${palette.bgVignette}" fill-opacity="0.22" />
    </pattern>
  '' else "";

  scanlineOverlay = if crtEffect then ''
    <rect width="1920" height="1080" fill="url(#scanlines)" />
  '' else "";

  svgSource = pkgs.writeText "quietos-wallpaper.svg" ''
    <svg xmlns="http://www.w3.org/2000/svg" width="1920" height="1080" viewBox="0 0 1920 1080">
      <defs>
        <!-- Мягкое теплое радиальное свечение по центру и глубокая виньетка по краям -->
        <radialGradient id="crtGlow" cx="50%" cy="48%" r="62%" fx="50%" fy="48%">
          <stop offset="0%"   stop-color="${palette.bgWindow}"   stop-opacity="0.52" />
          <stop offset="45%"  stop-color="${palette.bgDesktop}"  stop-opacity="0.92" />
          <stop offset="82%"  stop-color="${palette.bgDesktop}"  stop-opacity="1.0" />
          <stop offset="100%" stop-color="${palette.bgVignette}" stop-opacity="1.0" />
        </radialGradient>

        <!-- Приглушенный пиксельно-технический паттерн (точки и сетка) -->
        <pattern id="dotGrid" width="32" height="32" patternUnits="userSpaceOnUse">
          <rect x="0" y="0" width="2" height="2" fill="${palette.muted}" fill-opacity="0.16" />
        </pattern>

        <pattern id="majorGrid" width="160" height="160" patternUnits="userSpaceOnUse">
          <path d="M 160 0 L 0 0 0 160" fill="none" stroke="${palette.muted}" stroke-width="1" stroke-opacity="0.08" />
          <path d="M -4 0 H 4 M 0 -4 V 4" fill="none" stroke="${palette.amber}" stroke-width="1" stroke-opacity="0.16" />
        </pattern>

        ${scanlinePattern}
      </defs>

      <!-- Базовый фон -->
      <rect width="1920" height="1080" fill="${palette.bgDesktop}" />
      <rect width="1920" height="1080" fill="url(#crtGlow)" />

      <!-- Техническая сетка и точечный паттерн -->
      <rect width="1920" height="1080" fill="url(#dotGrid)" />
      <rect width="1920" height="1080" fill="url(#majorGrid)" />

      <!-- Тонкая внутренняя рамка терминала -->
      <rect x="44" y="64" width="1832" height="968" fill="none" stroke="${palette.muted}" stroke-width="1" stroke-opacity="0.22" />

      <!-- Угловые реперные метки (ASCII / ЭЛТ-калибровка) -->
      <g stroke="${palette.amber}" stroke-width="2" stroke-opacity="0.34" fill="none">
        <path d="M 44 88 V 64 H 68" />
        <path d="M 1852 64 H 1876 V 88" />
        <path d="M 44 1008 V 1032 H 68" />
        <path d="M 1852 1032 H 1876 V 1008" />
      </g>

      <!-- Центральный приглушенный ASCII-прицел / репер -->
      <g stroke="${palette.muted}" stroke-width="1" stroke-opacity="0.18" fill="none">
        <line x1="920" y1="540" x2="948" y2="540" />
        <line x1="972" y1="540" x2="1000" y2="540" />
        <line x1="960" y1="500" x2="960" y2="528" />
        <line x1="960" y1="552" x2="960" y2="580" />
        <rect x="954" y="534" width="12" height="12" stroke="${palette.amber}" stroke-opacity="0.22" />
      </g>

      <!-- Неброская техническая маркировка по краям -->
      <text x="64" y="92"
            font-family="Terminus (TTF), IBM Plex Mono, monospace"
            font-size="14"
            letter-spacing="2"
            fill="${palette.muted}"
            fill-opacity="0.42">QUIETOS // TERM-01</text>

      <text x="1856" y="92"
            text-anchor="end"
            font-family="Terminus (TTF), IBM Plex Mono, monospace"
            font-size="14"
            letter-spacing="2"
            fill="${palette.muted}"
            fill-opacity="0.42">SECTOR 04 :: NOMINAL</text>

      <!-- Неброская надпись ZONE SECURED в самом низу по центру -->
      <g>
        <line x1="810" y1="1014" x2="868" y2="1014" stroke="${palette.muted}" stroke-width="1" stroke-opacity="0.45" />
        <line x1="1052" y1="1014" x2="1110" y2="1014" stroke="${palette.muted}" stroke-width="1" stroke-opacity="0.45" />
        <text x="960" y="1020"
              text-anchor="middle"
              font-family="Terminus (TTF), IBM Plex Mono, monospace"
              font-size="16"
              letter-spacing="4"
              fill="${palette.amber}"
              fill-opacity="0.58">ZONE SECURED</text>
      </g>

      <!-- Опциональные едва заметные сканлайны -->
      ${scanlineOverlay}
    </svg>
  '';
in
pkgs.runCommand "quietos-wallpaper.png" {
  nativeBuildInputs = [ pkgs.librsvg ];
} ''
  export FONTCONFIG_FILE=${fontConfig}
  rsvg-convert -w 1920 -h 1080 ${svgSource} -o $out
''
