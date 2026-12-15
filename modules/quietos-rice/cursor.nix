# Декларативная генерация XCursor-темы QuietOS-Amber (White Knuckle)
# Точный силуэт и инвертированная палитра курсора из QuietOS:
# янтарный фосфорный контур (#F2B449) + темно-умбровое заполнение (#1A0F08), целочисленный пиксель-арт без размытия
{ pkgs, palette }:

let
  themeName = "QuietOS-Amber";

  pythonEnv = pkgs.python3.withPackages (ps: [ ps.pillow ]);

  generatorScript = pkgs.writeText "gen-quietos-cursors.py" ''
    import os
    import shutil
    import subprocess
    import sys
    from PIL import Image

    out_dir = sys.argv[1]
    xcursorgen = sys.argv[2]
    theme_name = "${themeName}"

    def hex_rgba(h, a=255):
        h = h.lstrip("#")
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16), a)

    # Палитра QuietOS: светящийся янтарный контур + темный ЭЛТ-фон внутри
    COLORS = {
        ".": (0, 0, 0, 0),                             # Прозрачный
        "A": hex_rgba("${palette.amber}", 255),        # Янтарный контур (#F2B449)
        "H": hex_rgba("${palette.amberBright}", 255),  # Яркий акцент (#FFD27A)
        "D": hex_rgba("${palette.bgDesktop}", 255),    # Темное заполнение ЭЛТ (#1A0F08)
        "M": hex_rgba("${palette.muted}", 255),        # Приглушенный янтарь (#8C6239)
        "R": hex_rgba("${palette.critical}", 255),     # Критический ретро-красный (#D93B2B)
    }

    # Все базовые спрайты — 16x16. Масштабируются строго целочисленно (1x=16, 2x=32, 3x=48) через NEAREST.
    CURSORS = {
        # Точный силуэт OS_Cursors из White Knuckle (QuietOS):
        # янтарный контур + темно-умбровое тело стрелки
        "default": {
            "hotspot": (0, 0),
            "frames": [(0, [
                "AA..............",
                "ADA.............",
                "ADDA............",
                "ADDDA...........",
                "ADDDDA..........",
                "ADDDDDA.........",
                "ADDDDDDA........",
                "ADDDDDDDA.......",
                "ADDDDDDDDA......",
                "ADDDDDAAA.......",
                "ADDADDDA........",
                "ADA.ADDA........",
                ".A..ADDDA.......",
                ".....ADDA.......",
                "......AA........",
                "................",
            ])],
            "aliases": [
                "left_ptr", "arrow", "top_left_arrow", "right_ptr",
                "draft_large", "draft_small", "dnd-none",
            ],
        },

        # Точный стиль OS_Cursor_Crosshair из White Knuckle (QuietOS)
        "crosshair": {
            "hotspot": (7, 7),
            "frames": [(0, [
                ".......AD.......",
                ".......AD.......",
                ".......AD.......",
                ".......AD.......",
                ".......AD.......",
                "................",
                ".AAAAA....AAAAA.",
                ".DDDDD....DDDDD.",
                "................",
                ".......AD.......",
                ".......AD.......",
                ".......AD.......",
                ".......AD.......",
                ".......AD.......",
                "................",
                "................",
            ])],
            "aliases": ["cross", "tcross", "cell", "plus"],
        },

        # Пиксельная указывающая рука (янтарный контур + темное тело)
        "pointer": {
            "hotspot": (5, 0),
            "frames": [(0, [
                "....AAA.........",
                "....ADA.........",
                "....ADA.........",
                "....ADA.........",
                "....ADAAAA......",
                "....ADADADA.....",
                ".AAAADADADAA....",
                "ADA.ADADADADA...",
                "ADAAADDDDDDDA...",
                ".ADDDDDDDDDDA...",
                "..ADDDDDDDDDA...",
                "...ADDDDDDDDA...",
                "...ADDDDDDDDA...",
                "....ADDDDDDA....",
                "....ADDDDDDA....",
                "....AAAAAAAA....",
            ])],
            "aliases": ["hand", "hand1", "hand2", "pointing_hand"],
        },

        # Пиксельный I-beam (янтарный контур + темный сердечник)
        "text": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "....AAAAAAA.....",
                "....ADDDDDA.....",
                "....AAADAAA.....",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "....AAADAAA.....",
                "....ADDDDDA.....",
                "....AAAAAAA.....",
            ])],
            "aliases": ["xterm", "ibeam", "vertical-text"],
        },

        # Анимированные ретро-песочные часы QuietOS (4 кадра)
        "wait": {
            "hotspot": (7, 7),
            "frames": [
                (200, [
                    "..AAAAAAAAAAAA..",
                    "..ADDDDDDDDDDA..",
                    "..AADDDDDDDDAA..",
                    "...AAAHHHHAAA...",
                    "...A.AHHHHA.A...",
                    "....A.AHHA.A....",
                    ".....A.AA.A.....",
                    "......AHA.......",
                    "......ADA.......",
                    ".....A.DD.A.....",
                    "....A.DDDD.A....",
                    "...A.DDDDDD.A...",
                    "...AADDDDDDAA...",
                    "..AADDDDDDDDAA..",
                    "..ADDDDDDDDDDA..",
                    "..AAAAAAAAAAAA..",
                ]),
                (200, [
                    "..AAAAAAAAAAAA..",
                    "..ADDDDDDDDDDA..",
                    "..AADDDDDDDDAA..",
                    "...AADDDDDDAA...",
                    "...A.AHHHHA.A...",
                    "....A.AHHA.A....",
                    ".....A.HA.A.....",
                    "......AHA.......",
                    "......AHA.......",
                    ".....A.DH.A.....",
                    "....A.DDHH.A....",
                    "...A.DDHHHH.A...",
                    "...AADHHHHAAA...",
                    "..AADDDDDDDDAA..",
                    "..ADDDDDDDDDDA..",
                    "..AAAAAAAAAAAA..",
                ]),
                (200, [
                    "..AAAAAAAAAAAA..",
                    "..ADDDDDDDDDDA..",
                    "..AADDDDDDDDAA..",
                    "...AADDDDDDAA...",
                    "...A.DDDDDD.A...",
                    "....A.DHHD.A....",
                    ".....A.AA.A.....",
                    "......ADA.......",
                    "......AHA.......",
                    ".....A.HH.A.....",
                    "....A.HHHH.A....",
                    "...A.HHHHHH.A...",
                    "...AAAHHHHAAA...",
                    "..AADDDDDDDDAA..",
                    "..ADDDDDDDDDDA..",
                    "..AAAAAAAAAAAA..",
                ]),
                (200, [
                    "..AAAAAAAAAAAA..",
                    "..ADDDDDDDDDDA..",
                    "..AADDDDDDDDAA..",
                    "...AADDDDDDAA...",
                    "...A.DDHHDD.A...",
                    "....A.DHHD.A....",
                    ".....A.HA.A.....",
                    "......AHA.......",
                    "......AHA.......",
                    ".....A.HH.A.....",
                    "....A.DHHD.A....",
                    "...A.DDHHDD.A...",
                    "...AADHHHHAAA...",
                    "..AADDDDDDDDAA..",
                    "..ADDDDDDDDDDA..",
                    "..AAAAAAAAAAAA..",
                ]),
            ],
            "aliases": ["watch", "clock"],
        },

        # Стрелка QuietOS + анимированный ЭЛТ-индикатор загрузки
        "progress": {
            "hotspot": (0, 0),
            "frames": [
                (180, [
                    "AA..............",
                    "ADA.............",
                    "ADDA............",
                    "ADDDA...........",
                    "ADDDDA..........",
                    "ADDDDDA.........",
                    "ADDDDDDA........",
                    "ADDDDDDDA.......",
                    "ADDDDAAA........",
                    "ADDADDDAAAAAAAA.",
                    "ADA.ADDAAHHDDA..",
                    ".A..ADDDAAHHDDA.",
                    ".....ADDAAADDDA.",
                    "......AA..ADDDA.",
                    "..........AAAAA.",
                    "................",
                ]),
                (180, [
                    "AA..............",
                    "ADA.............",
                    "ADDA............",
                    "ADDDA...........",
                    "ADDDDA..........",
                    "ADDDDDA.........",
                    "ADDDDDDA........",
                    "ADDDDDDDA.......",
                    "ADDDDAAA........",
                    "ADDADDDAAAAAAAA.",
                    "ADA.ADDAADDHHA..",
                    ".A..ADDDAADDHHA.",
                    ".....ADDAAADDDA.",
                    "......AA..ADDDA.",
                    "..........AAAAA.",
                    "................",
                ]),
                (180, [
                    "AA..............",
                    "ADA.............",
                    "ADDA............",
                    "ADDDA...........",
                    "ADDDDA..........",
                    "ADDDDDA.........",
                    "ADDDDDDA........",
                    "ADDDDDDDA.......",
                    "ADDDDAAA........",
                    "ADDADDDAAAAAAAA.",
                    "ADA.ADDAADDDDA..",
                    ".A..ADDDAADDDDA.",
                    ".....ADDAAADHHA.",
                    "......AA..ADHHA.",
                    "..........AAAAA.",
                    "................",
                ]),
                (180, [
                    "AA..............",
                    "ADA.............",
                    "ADDA............",
                    "ADDDA...........",
                    "ADDDDA..........",
                    "ADDDDDA.........",
                    "ADDDDDDA........",
                    "ADDDDDDDA.......",
                    "ADDDDAAA........",
                    "ADDADDDAAAAAAAA.",
                    "ADA.ADDAADDDDA..",
                    ".A..ADDDAADDDDA.",
                    ".....ADDAAAHHDA.",
                    "......AA..AHHDA.",
                    "..........AAAAA.",
                    "................",
                ]),
            ],
            "aliases": ["left_ptr_watch", "half-busy"],
        },

        # 4-стороннее перемещение
        "move": {
            "hotspot": (7, 7),
            "frames": [(0, [
                ".......A........",
                "......ADA.......",
                ".....ADDDA......",
                "....ADDDDDA.....",
                "......ADA.......",
                "......ADA.......",
                "..A...ADA...A...",
                ".ADAAAADAAAADA..",
                "ADDDDDDDDDDDDDA.",
                ".ADAAAADAAAADA..",
                "..A...ADA...A...",
                "......ADA.......",
                "......ADA.......",
                "....ADDDDDA.....",
                ".....ADDDA......",
                "......ADA.......",
            ])],
            "aliases": ["fleur", "all-scroll", "size_all"],
        },

        # Открытая ладонь (grab)
        "grab": {
            "hotspot": (7, 7),
            "frames": [(0, [
                ".....AA.AA......",
                "...AADAADAA.....",
                "..ADADADADA.....",
                "..ADADADADAA....",
                "..ADADADADADA...",
                ".AADADADADADA...",
                "ADADADADADADA...",
                "ADAADDDDDDDDA...",
                ".ADDDDDDDDDDA...",
                "..ADDDDDDDDDA...",
                "..ADDDDDDDDDA...",
                "...ADDDDDDDDA...",
                "...ADDDDDDDDA...",
                "....ADDDDDDA....",
                "....ADDDDDDA....",
                "....AAAAAAAA....",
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
                "...AAAAAAAAAA...",
                "..ADAADAADAA.A..",
                ".ADDAADAADDADA..",
                ".ADDAADAADDADA..",
                ".ADDDDDDDDDDDA..",
                ".ADDDDDDDDDDDA..",
                "..ADDDDDDDDDA...",
                "..ADDDDDDDDDA...",
                "...ADDDDDDDA....",
                "...ADDDDDDDA....",
                "....ADDDDDA.....",
                "....AAAAAAA.....",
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
                "....A......A....",
                "...ADA....ADA...",
                "..ADDAAAAAADDA..",
                ".ADDDDDDDDDDDDA.",
                "ADDDDDDDDDDDDDDA",
                ".ADDDDDDDDDDDDA.",
                "..ADDAAAAAADDA..",
                "...ADA....ADA...",
                "....A......A....",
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
                ".......A........",
                "......ADA.......",
                ".....ADDDA......",
                "....ADDDDDA.....",
                "...AAADADAAA....",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "......ADA.......",
                "...AAADADAAA....",
                "....ADDDDDA.....",
                ".....ADDDA......",
                "......ADA.......",
                ".......A........",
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
                ".AAAAAAA........",
                ".ADDDDDA........",
                ".ADDDDA.........",
                ".ADDDDA.........",
                ".ADDAADA........",
                ".ADDA.ADA.......",
                ".AAA...ADA......",
                "........ADA.AAA.",
                ".........ADADDA.",
                "..........AADDA.",
                "..........ADDDA.",
                "..........ADDDA.",
                ".........ADDDDA.",
                ".........AAAAAA.",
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
                "........AAAAAAA.",
                "........ADDDDDA.",
                ".........ADDDDA.",
                ".........ADDDDA.",
                "........ADAADDA.",
                ".......ADA.ADDA.",
                "......ADA...AAA.",
                ".AAA.ADA........",
                ".ADDAADA........",
                ".ADDAA..........",
                ".ADDDA..........",
                ".ADDDA..........",
                ".ADDDDA.........",
                ".AAAAAA.........",
                "................",
            ])],
            "aliases": [
                "ne-resize", "sw-resize", "top_right_corner",
                "bottom_left_corner", "fd_double_arrow", "size_bdiag",
            ],
        },

        # Запрещено (красный CRT контур + темный фон)
        "not-allowed": {
            "hotspot": (7, 7),
            "frames": [(0, [
                "....RRRRRRRR....",
                "..RRDDDDDDDDRR..",
                ".RDDDRRRRRRDDDR.",
                ".RDDR..RR..RDDR.",
                "RDDR.RRDDR..RDDR",
                "RDDR..RDDR..RDDR",
                "RDDR...RDDR.RDDR",
                "RDDR....RDDRRDDR",
                "RDDR.....RDDRDDR",
                "RDDR..R...RDDDTR".replace("T", "R"),
                "RDDR..RR...RDDDR",
                "RDDR........RDDR",
                ".RDDR......RDDR.",
                ".RDDDRRRRRRDDDR.",
                "..RRDDDDDDDDRR..",
                "....RRRRRRRR....",
            ])],
            "aliases": ["crossed_circle", "no-drop", "forbidden", "circle"],
        },

        # Справка (стрелка QuietOS + ?)
        "help": {
            "hotspot": (0, 0),
            "frames": [(0, [
                "AA..............",
                "ADA.............",
                "ADDA............",
                "ADDDA...........",
                "ADDDDA..........",
                "ADDDDDA.........",
                "ADDDDDDA........",
                "ADDDDDDDA.......",
                "ADDDDAAA........",
                "ADDADDDAA.AAAAA.",
                "ADA.ADDA..ADDDA.",
                ".A..ADDDA.AAADA.",
                ".....ADDA..ADA..",
                "......AA...ADA..",
                "...........AA...",
                "...........ADA..",
            ])],
            "aliases": ["question_arrow", "whats_this", "left_ptr_help"],
        },

        # Копирование (стрелка QuietOS + +)
        "copy": {
            "hotspot": (0, 0),
            "frames": [(0, [
                "AA..............",
                "ADA.............",
                "ADDA............",
                "ADDDA...........",
                "ADDDDA..........",
                "ADDDDDA.........",
                "ADDDDDDA........",
                "ADDDDDDDA.......",
                "ADDDDAAA........",
                "ADDADDDAA..AAA..",
                "ADA.ADDA...ADA..",
                ".A..ADDDA.AADAA.",
                ".....ADDA.ADDDA.",
                "......AA..AADAA.",
                "...........ADA..",
                "...........AAA..",
            ])],
            "aliases": ["dnd-copy"],
        },

        # Ссылка / ярлык (стрелка QuietOS + ↗)
        "alias": {
            "hotspot": (0, 0),
            "frames": [(0, [
                "AA..............",
                "ADA.............",
                "ADDA............",
                "ADDDA...........",
                "ADDDDA..........",
                "ADDDDDA.........",
                "ADDDDDDA........",
                "ADDDDDDDA.......",
                "ADDDDAAA........",
                "ADDADDDAA.AAAAA.",
                "ADA.ADDA...ADDA.",
                ".A..ADDDA.ADADA.",
                ".....ADDA.ADA.A.",
                "......AA..AA....",
                "................",
                "................",
            ])],
            "aliases": ["link", "dnd-link"],
        },

        # Контекстное меню
        "context-menu": {
            "hotspot": (0, 0),
            "frames": [(0, [
                "AA..............",
                "ADA.............",
                "ADDA............",
                "ADDDA...........",
                "ADDDDA..........",
                "ADDDDDA.........",
                "ADDDDDDA........",
                "ADDDDDDDA.......",
                "ADDDDAAA........",
                "ADDADDDAAAAAAAA.",
                "ADA.ADDAADDDDDA.",
                ".A..ADDDAADDDDA.",
                ".....ADDAAHAAHA.",
                "......AA.ADDDDA.",
                ".........ADDDDA.",
                ".........AAAAAA.",
            ])],
            "aliases": [],
        },
    }

    theme_dir = os.path.join(out_dir, "share", "icons", theme_name)
    cursors_dir = os.path.join(theme_dir, "cursors")
    work_dir = os.path.join(out_dir, "_work")
    os.makedirs(cursors_dir, exist_ok=True)
    os.makedirs(work_dir, exist_ok=True)

    # Размеры XCursor (включая компактные 16/20/22/24 и крупные 32/48) через NEAREST без размытия
    SIZES = [16, 20, 22, 24, 32, 48]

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
            f"Comment=QuietOS (White Knuckle) authentic CRT pixel cursor theme\n"
            f"Inherits=hicolor\n"
        )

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
