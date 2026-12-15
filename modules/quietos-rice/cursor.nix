# Декларативная генерация XCursor-темы в стиле QuietOS (White Knuckle)
# Пиксельный янтарный ЭЛТ-курсор (0px сглаживания, четкая темная обводка, анимированный wait/progress)
{ pkgs, palette }:

let
  themeName = "QuietOS-Amber";

  pythonEnv = pkgs.python3.withPackages (ps: [ ps.pillow ]);

  generatorScript = pkgs.writeText "gen-quietos-cursors.py" ''
    import os
    import subprocess
    import sys
    from PIL import Image

    out_dir = sys.argv[1]
    xcursorgen = sys.argv[2]
    theme_name = "${themeName}"

    def hex_rgba(h, a=255):
        h = h.lstrip("#")
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), a)

    # Палитра QuietOS из palette.nix
    COLORS = {
        ".": (0, 0, 0, 0),                        # Прозрачный
        "O": hex_rgba("${palette.bgBar}", 255),   # Темная умбра (четкий контур)
        "A": hex_rgba("${palette.amber}", 255),   # Основной янтарь (#F2B449)
        "H": hex_rgba("${palette.amberBright}", 255), # Яркий фосфорный блик (#FFD27A)
        "M": hex_rgba("${palette.muted}", 255),   # Приглушенный янтарь / тень (#8C6239)
        "R": hex_rgba("${palette.critical}", 255),# Критический ретро-красный (#D93B2B)
        "W": hex_rgba("${palette.bgWindow}", 255),# Темно-янтарный фон внутри элементов
    }

    # Базовые пиксельные спрайты (16x16 или 24x24). Масштабируются через NEAREST без размытия.
    CURSORS = {
        # Классическая острая ретро-стрелка ЭЛТ-терминала QuietOS
        "default": {
            "hotspot": (1, 1),
            "frames": [(0, [
                "OO..............",
                "OHO.............",
                "OHAO............",
                "OHAAO...........",
                "OHAAAO..........",
                "OHAAAAO.........",
                "OHAAAAAO........",
                "OHAAAAAAO.......",
                "OHAAAAAAAO......",
                "OHAAAOOOOOO.....",
                "OHAMAO..........",
                "OHO.OAO.........",
                "OO..OAO.........",
                ".....OAO........",
                ".....OAO........",
                "......OO........",
            ])],
            "aliases": [
                "left_ptr", "arrow", "top_left_arrow", "right_ptr",
                "draft_large", "draft_small", "dnd-none",
            ],
        },

        # Пиксельная указывающая рука (ретро-терминал)
        "pointer": {
            "hotspot": (5, 1),
            "frames": [(0, [
                "....OOO.........",
                "....OHO.........",
                "....OHAO........",
                "....OHAO........",
                "....OHAOOO......",
                "....OHAOHAO.....",
                ".OOOOHAOHAOO....",
                "OHO.OHAOHAHAO...",
                "OHA.OHAAAAAHO...",
                ".OHAOHAAAAAAO...",
                "..OHAAAAAAAAO...",
                "...OAAAAAAAAO...",
                "...OAAAAAAAMO...",
                "....OAAAAAAMO...",
                "....OAMMMMMMO...",
                "....OOOOOOOOO...",
            ])],
            "aliases": ["hand", "hand1", "hand2", "pointing_hand"],
        },

        # Пиксельный I-beam для ввода текста
        "text": {
            "hotspot": (7, 8),
            "frames": [(0, [
                "....OOOOOOO.....",
                "....OHAAAAO.....",
                "....OOOMO.O.....",
                "......OHO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "....OOOMO.O.....",
                "....OHAAAAO.....",
                "....OOOOOOO.....",
            ])],
            "aliases": ["xterm", "ibeam", "vertical-text"],
        },

        # Индустриальный прицел QuietOS (crosshair)
        "crosshair": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "......OOO.......",
                "......OHO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OMO.......",
                "OOOOOO.O.OOOOOO.",
                "OHAAA..O..AAAAO.",
                "OOOOOO.O.OOOOOO.",
                "......OMO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OHO.......",
                "......OOO.......",
            ])],
            "aliases": ["cross", "tcross", "cell", "plus"],
        },

        # Анимированные ретро-песочные часы ЭЛТ (4 кадра)
        "wait": {
            "hotspot": (7, 7),
            "frames": [
                (200, [
                    "..OOOOOOOOOOOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOMMMMMMMMOO..",
                    "...OOHAAAAHOO...",
                    "...O.OAAAAO.O...",
                    "....O.OAAO.O....",
                    ".....O.OO.O.....",
                    "......OHO.......",
                    "......OAO.......",
                    ".....O.WW.O.....",
                    "....O.WWWW.O....",
                    "...O.WWWWWW.O...",
                    "...OOWWWWWHOO...",
                    "..OOMMMMMMMMOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOOOOOOOOOOO..",
                ]),
                (200, [
                    "..OOOOOOOOOOOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOMMMMMMMMOO..",
                    "...OOWWWWWHOO...",
                    "...O.OAAAAO.O...",
                    "....O.OAAO.O....",
                    ".....O.AO.O.....",
                    "......OHO.......",
                    "......OAO.......",
                    ".....O.WA.O.....",
                    "....O.WWAA.O....",
                    "...O.WWAAAA.O...",
                    "...OOWAAAAHOO...",
                    "..OOMMMMMMMMOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOOOOOOOOOOO..",
                ]),
                (200, [
                    "..OOOOOOOOOOOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOMMMMMMMMOO..",
                    "...OOWWWWWHOO...",
                    "...O.WWWWWW.O...",
                    "....O.WAAW.O....",
                    ".....O.OO.O.....",
                    "......OAO.......",
                    "......OHO.......",
                    ".....O.AA.O.....",
                    "....O.AAAA.O....",
                    "...O.AAAAAA.O...",
                    "...OOHAAAAHOO...",
                    "..OOMMMMMMMMOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOOOOOOOOOOO..",
                ]),
                (200, [
                    "..OOOOOOOOOOOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOMMMMMMMMOO..",
                    "...OOWWWWWHOO...",
                    "...O.WWAAWW.O...",
                    "....O.WAAW.O....",
                    ".....O.AA.O.....",
                    "......OHO.......",
                    "......OHO.......",
                    ".....O.AA.O.....",
                    "....O.WAAW.O....",
                    "...O.WWAAWW.O...",
                    "...OOWAAAAHOO...",
                    "..OOMMMMMMMMOO..",
                    "..OHAAAAAAAAHO..",
                    "..OOOOOOOOOOOO..",
                ]),
            ],
            "aliases": ["watch", "clock"],
        },

        # Стрелка + анимированный янтарный ЭЛТ-блок обработки
        "progress": {
            "hotspot": (1, 1),
            "frames": [
                (180, [
                    "OO..............",
                    "OHO.............",
                    "OHAO............",
                    "OHAAO...........",
                    "OHAAAO..........",
                    "OHAAAAO.........",
                    "OHAAAAAO........",
                    "OHAAAAAAO.......",
                    "OHAAAOOOOO......",
                    "OHAMAO..OOOOOO..",
                    "OHO.OAO.OHAWWO..",
                    "OO..OAO.OAAWWO..",
                    ".....OAOOOWWWO..",
                    "........OOWWWO..",
                    "........OOOOOO..",
                    "................",
                ]),
                (180, [
                    "OO..............",
                    "OHO.............",
                    "OHAO............",
                    "OHAAO...........",
                    "OHAAAO..........",
                    "OHAAAAO.........",
                    "OHAAAAAO........",
                    "OHAAAAAAO.......",
                    "OHAAAOOOOO......",
                    "OHAMAO..OOOOOO..",
                    "OHO.OAO.OWWAHO..",
                    "OO..OAO.OWWAAO..",
                    ".....OAOOOWWWO..",
                    "........OOWWWO..",
                    "........OOOOOO..",
                    "................",
                ]),
                (180, [
                    "OO..............",
                    "OHO.............",
                    "OHAO............",
                    "OHAAO...........",
                    "OHAAAO..........",
                    "OHAAAAO.........",
                    "OHAAAAAO........",
                    "OHAAAAAAO.......",
                    "OHAAAOOOOO......",
                    "OHAMAO..OOOOOO..",
                    "OHO.OAO.OWWWWO..",
                    "OO..OAO.OWWWWO..",
                    ".....OAOOOWAAO..",
                    "........OOWAHO..",
                    "........OOOOOO..",
                    "................",
                ]),
                (180, [
                    "OO..............",
                    "OHO.............",
                    "OHAO............",
                    "OHAAO...........",
                    "OHAAAO..........",
                    "OHAAAAO.........",
                    "OHAAAAAO........",
                    "OHAAAAAAO.......",
                    "OHAAAOOOOO......",
                    "OHAMAO..OOOOOO..",
                    "OHO.OAO.OWWWWO..",
                    "OO..OAO.OWWWWO..",
                    ".....OAOOOAAWO..",
                    "........OOAHWO..",
                    "........OOOOOO..",
                    "................",
                ]),
            ],
            "aliases": ["left_ptr_watch", "half-busy"],
        },

        # 4-стороннее перемещение
        "move": {
            "hotspot": (7, 7),
            "frames": [(0, [
                ".......O........",
                "......OHO.......",
                ".....OHAAO......",
                "....OHAAAAO.....",
                "......OAO.......",
                "......OAO.......",
                "..O...OAO...O...",
                ".OHOOOOAOOOOHO..",
                "OHAAAAAAAAAAHAO.",
                ".OHOOOOAOOOOHO..",
                "..O...OAO...O...",
                "......OAO.......",
                "......OAO.......",
                "....OHAAAAO.....",
                ".....OHAAO......",
                "......OHO.......",
            ])],
            "aliases": ["fleur", "all-scroll", "size_all"],
        },

        # Открытая ладонь (grab)
        "grab": {
            "hotspot": (7, 7),
            "frames": [(0, [
                ".....OO.OO......",
                "...OOHOOHAO.....",
                "..OHOHAOHAO.....",
                "..OHAHAOHAOO....",
                "..OHAHAOHAHAO...",
                ".OOHAHAOHAHAO...",
                "OHOHAHAOHAHAO...",
                "OHAOHAAAAAAAO...",
                ".OHAAAAAAAAAO...",
                "..OAAAAAAAAAO...",
                "..OAAAAAAAAAO...",
                "...OAAAAAAAMO...",
                "...OAAAAAAAMO...",
                "....OAAAAAAMO...",
                "....OMMMMMMMO...",
                "....OOOOOOOOO...",
            ])],
            "aliases": ["openhand"],
        },

        # Сжатый кулак (grabbing — отсылка к White Knuckle)
        "grabbing": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "................",
                "................",
                "................",
                "...OOOOOOOOOO...",
                "..OHAOHAOHAHOO..",
                ".OHAAOHAOHAAHAO.",
                ".OHAAOHAOHAAHAO.",
                ".OHAAAAAAAAAAAO.",
                ".OAAAAAAAAAAAAO.",
                "..OAAAAAAAAAAAO.",
                "..OAAAAAAAAAAMO.",
                "...OAAAAAAAAMO..",
                "...OAAAAAAAAMO..",
                "....OMMMMMMMO...",
                "....OOOOOOOOO...",
                "................",
            ])],
            "aliases": ["closedhand", "dnd-move"],
        },

        # Горизонтальный ресайз
        "ew-resize": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "................",
                "................",
                "................",
                "................",
                "....O......O....",
                "...OHO....OHO...",
                "..OHAOOOOOOHAO..",
                ".OHAAAAAAAAAAHO.",
                "OHAAAAAAAAAAAAHO",
                ".OHAAAAAAAAAAHO.",
                "..OHAOOOOOOHAO..",
                "...OHO....OHO...",
                "....O......O....",
                "................",
                "................",
                "................",
            ])],
            "aliases": [
                "sb_h_double_arrow", "col-resize", "h_double_arrow",
                "e-resize", "w-resize", "left_side", "right_side", "size_hor",
            ],
        },

        # Вертикальный ресайз
        "ns-resize": {
            "hotspot": (7, 7),
            "frames": [(0, [
                ".......O........",
                "......OHO.......",
                ".....OHAAO......",
                "....OHAAAAO.....",
                "...OOHOAOHOO....",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "......OAO.......",
                "...OOHOAOHOO....",
                "....OHAAAAO.....",
                ".....OHAAO......",
                "......OHO.......",
                ".......O........",
                "................",
            ])],
            "aliases": [
                "sb_v_double_arrow", "row-resize", "v_double_arrow",
                "n-resize", "s-resize", "top_side", "bottom_side", "size_ver",
            ],
        },

        # Диагональный ресайз (\)
        "nwse-resize": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "................",
                ".OOOOOOO........",
                ".OHAAAAO........",
                ".OHAAAO.........",
                ".OHAAAO.........",
                ".OHAOOAO........",
                ".OHAO.OAO.......",
                ".OOO...OAO......",
                "........OAO.OOO.",
                ".........OAOAHO.",
                "..........OOAHO.",
                "..........OAAHO.",
                "..........OAAHO.",
                ".........OAAAHO.",
                ".........OOOOOO.",
                "................",
            ])],
            "aliases": [
                "nw-resize", "se-resize", "top_left_corner",
                "bottom_right_corner", "bd_double_arrow", "size_fdiag",
            ],
        },

        # Диагональный ресайз (/)
        "nesw-resize": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "................",
                "........OOOOOOO.",
                "........OAAAAHO.",
                ".........OAAAHO.",
                ".........OAAAHO.",
                "........OAOAHOO.",
                ".......OAO.OAHO.",
                "......OAO...OOO.",
                ".OOO.OAO........",
                ".OHAOAO.........",
                ".OHAOO..........",
                ".OHAAO..........",
                ".OHAAO..........",
                ".OHAAAO.........",
                ".OOOOOO.........",
                "................",
            ])],
            "aliases": [
                "ne-resize", "sw-resize", "top_right_corner",
                "bottom_left_corner", "fd_double_arrow", "size_bdiag",
            ],
        },

        # Запрещено (ретро-красный CRT сигнал)
        "not-allowed": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "....OOOOOOOO....",
                "..OORRRRRRRROO..",
                ".ORRROOOOOORRRO.",
                ".ORRO..OO..ORRO.",
                "ORRO.OORRO..ORRO",
                "ORRO..ORRO..ORRO",
                "ORRO...ORRO.ORRO",
                "ORRO....ORROORRO",
                "ORRO.....ORRORRO",
                "ORRO..O...ORRRRO",
                "ORRO..OO...ORRRO",
                "ORRO........ORRO",
                ".ORRO......ORRO.",
                ".ORRROOOOOORRRO.",
                "..OORRRRRRRROO..",
                "....OOOOOOOO....",
            ])],
            "aliases": ["crossed_circle", "no-drop", "forbidden", "circle"],
        },

        # Справка (стрелка + ?)
        "help": {
            "hotspot": (1, 1),
            "frames": [(0, [
                "OO..............",
                "OHO.............",
                "OHAO............",
                "OHAAO...........",
                "OHAAAO..........",
                "OHAAAAO.........",
                "OHAAAAAO........",
                "OHAAAAAAO.......",
                "OHAAAOOOOO......",
                "OHAMAO..OOOOO...",
                "OHO.OAO.OHAAHO..",
                "OO..OAO.OO.OHO..",
                ".....OAO..OHO...",
                "..........OHO...",
                "..........OO....",
                "..........OHO...",
            ])],
            "aliases": ["question_arrow", "whats_this", "left_ptr_help"],
        },

        # Копирование (стрелка + +)
        "copy": {
            "hotspot": (1, 1),
            "frames": [(0, [
                "OO..............",
                "OHO.............",
                "OHAO............",
                "OHAAO...........",
                "OHAAAO..........",
                "OHAAAAO.........",
                "OHAAAAAO........",
                "OHAAAAAAO.......",
                "OHAAAOOOOO......",
                "OHAMAO....OOO...",
                "OHO.OAO...OHO...",
                "OO..OAO.OOOHOOO.",
                ".....OAOOOHAAHO.",
                "........OOOHOOO.",
                "..........OHO...",
                "..........OOO...",
            ])],
            "aliases": ["dnd-copy"],
        },

        # Ссылка / ярлык (стрелка + ↗)
        "alias": {
            "hotspot": (1, 1),
            "frames": [(0, [
                "OO..............",
                "OHO.............",
                "OHAO............",
                "OHAAO...........",
                "OHAAAO..........",
                "OHAAAAO.........",
                "OHAAAAAO........",
                "OHAAAAAAO.......",
                "OHAAAOOOOO......",
                "OHAMAO...OOOOO..",
                "OHO.OAO...OAAO..",
                "OO..OAO..OAOAO..",
                ".....OAO.OHO.O..",
                ".........OO.....",
                "................",
                "................",
            ])],
            "aliases": ["link", "dnd-link"],
        },

        # Контекстное меню
        "context-menu": {
            "hotspot": (1, 1),
            "frames": [(0, [
                "OO..............",
                "OHO.............",
                "OHAO............",
                "OHAAO...........",
                "OHAAAO..........",
                "OHAAAAO.........",
                "OHAAAAAO........",
                "OHAAAAAAO.......",
                "OHAAAOOOOO......",
                "OHAMAO..OOOOOOO.",
                "OHO.OAO.OHAAAHO.",
                "OO..OAO.OWWWWWO.",
                ".....OAOOOHAAHO.",
                "........OWWWWWO.",
                "........OHAAAHO.",
                "........OOOOOOO.",
            ])],
            "aliases": [],
        },
    }

    theme_dir = os.path.join(out_dir, "share", "icons", theme_name)
    cursors_dir = os.path.join(theme_dir, "cursors")
    work_dir = os.path.join(out_dir, "_work")
    os.makedirs(cursors_dir, exist_ok=True)
    os.makedirs(work_dir, exist_ok=True)

    # Генерируем 3 размера (24, 32, 48) для четкого отображения при любом масштабе
    SIZES = [24, 32, 48]

    def grid_to_image(grid):
        h = len(grid)
        w = len(grid[0])
        img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
        px = img.load()
        for y, row in enumerate(grid):
            for x, ch in enumerate(row):
                px[x, y] = COLORS.get(ch, (0, 0, 0, 0))
        return img

    for name, spec in CURSORS.items():
        hx, hy = spec["hotspot"]
        frames = spec["frames"]
        cfg_lines = []

        for size in SIZES:
            scale = size / 16.0
            shx = max(0, min(size - 1, int(round(hx * scale))))
            shy = max(0, min(size - 1, int(round(hy * scale))))
            for idx, (delay, grid) in enumerate(frames):
                img = grid_to_image(grid).resize((size, size), Image.NEAREST)
                png_path = os.path.join(work_dir, f"{name}_{size}_{idx}.png")
                img.save(png_path, "PNG")
                if delay > 0:
                    cfg_lines.append(f"{size} {shx} {shy} {png_path} {delay}")
                else:
                    cfg_lines.append(f"{size} {shx} {shy} {png_path}")

        cfg_path = os.path.join(work_dir, f"{name}.cursor")
        with open(cfg_path, "w") as f:
            f.write("\n".join(cfg_lines) + "\n")

        out_cursor = os.path.join(cursors_dir, name)
        subprocess.run([xcursorgen, cfg_path, out_cursor], check=True)

        for alias in spec.get("aliases", []):
            alias_path = os.path.join(cursors_dir, alias)
            if not os.path.lexists(alias_path):
                os.symlink(name, alias_path)

    with open(os.path.join(theme_dir, "index.theme"), "w") as f:
        f.write(
            f"[Icon Theme]\n"
            f"Name={theme_name}\n"
            f"Comment=QuietOS (White Knuckle) retro amber CRT pixel cursor theme\n"
            f"Inherits=hicolor\n"
        )

    # Удаляем временные PNG/конфиги
    import shutil
    shutil.rmtree(work_dir, ignore_errors=True)
  '';

  package = pkgs.runCommand "quietos-amber-cursor" {
    nativeBuildInputs = [ pythonEnv pkgs.xcursorgen ];
  } ''
    mkdir -p "$out"
    python3 "${generatorScript}" "$out" "${pkgs.xcursorgen}/bin/xcursorgen"
  '';
in
{
  inherit package themeName;
}
