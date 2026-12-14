"""Compare interaction, layout and rendering across SDKs. Use --prefix zig-out [--static]."""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "tests"), str(ROOT / "bindings/python")]
from control_clients import compare
from tidal import (
    Attr, Hint, HintBarOptions, KeyEvent, MouseEvent, MousePixel, PaneMap, Slider,
    Style, Theme, Tidal, measure_form_row, measure_hint_bar,
)

FRAMES = ("page", "pixel press", "same-cell drag", "rollback", "bottom", "release above")
RECORDS = ["pane"] + [f"{step} {field}" for step in FRAMES for field in ("state", "snapshot", "ANSI")]
RECORDS += ["inline prompt", "inline idle", "back to absolute"]
RECORDS += ["nested snapshot", "nested ANSI", "restyled ANSI", "clipped half idle"]
RECORDS += ["derived colors", "high-contrast colors"]
RECORDS += ["shortcut row", "held shortcut ANSI"]
RECORDS += ["layer crops", "replayed ANSI"]
RECORDS += ["responsive form", "validation ANSI"]
RECORDS += ["toolbar hits", "fallback hits", "hint bars", "hint bar ANSI"]


def python_client(library):
    with Tidal(12, 7, library=library) as ui:
        pane = PaneMap((3, 1, 8, 4), 128, 32, library=library)
        press = MouseEvent("left", "press", 5, 2, pixel=MousePixel(44, 34, 8, 16))
        hit = pane.pointer(press)
        assert hit == (41, 9.25) and pane.project(*hit) == (5.5625, 2.15625)
        assert pane.unproject(11, 2, mode="inside") is None
        x, y = pane.unproject(11, 0, mode="clamp")
        assert 127 <= x < 128 and y == 0
        yield ",".join(f"{v:g}" for v in (*hit, *pane.project(*hit), int(x), int(y))).encode()

        # The first key works before layout. The clipped tracks then hit-test
        # the same bounds as the visible rails, with rows increasing upwards.
        h = Slider(100, 25, 15, library=library)
        v = Slider(100, 25, library=library)
        steps = (
            (h, KeyEvent("right", shift=True), (2, 40, 0)),
            (h, press, (1, 28, 1)),
            (h, MouseEvent("left", "move", 5, 2, pixel=MousePixel(47, 34, 8, 16)), (1, 32, 1)),
            (h, KeyEvent("escape"), (3, 40, 0)),
            (v, MouseEvent("left", "press", 1, 6), (1, 0, 1)),
            (v, MouseEvent("left", "release", 1, 0), (2, 100, 0)),
        )
        for slider, event, expected in steps:
            effect = slider.handle(event)
            h.draw(ui, 3, 2, 11, 1, focused=slider is h)
            v.draw(ui, 1, 1, 1, 8, axis="rows", focused=slider is v)
            state = (effect.value, slider.value, int(slider.dragging))
            assert state == expected, (event, state)
            yield ",".join(map(str, state)).encode()
            snapshot = ui.snapshot()
            if slider.value == 100:
                rows = snapshot.splitlines()
                assert rows[1].strip() == "●" and rows[2] == " ┃ ━━━●─────" and rows[6].strip() == "┃"
            yield snapshot.encode()
            ansi = ui.render()
            assert ansi.startswith(b"\x1b[")
            yield ansi
        prompt = ui.render_inline()
        assert prompt.startswith(b"\r\x1b[0m\x1b[J") and prompt.endswith(b"\r\x1b[6A")
        assert b"\x1b[1;1H" not in prompt and prompt.count(b"\n") == 6
        yield prompt
        idle = ui.render_inline()
        assert not idle
        yield idle
        absolute = ui.render()
        assert absolute.startswith(b"\x1b[1;1H")
        yield absolute

        ui.clear(0x101820)
        colors = dict(fg=0x90ABC0, bg=0x101820, attrs=Attr.DIM)
        ui.text(8, 2, "NEXT", **colors)
        child = ui.view(1, 1, 7, 4).view(1, 1, 20, 8)
        assert child.bounds == (2, 2, 6, 3)
        assert child.text(0, 0, "A海e\u0301B🌊", **colors) == 5
        child.text(2, 1, "👩‍💻x", **colors)
        snapshot = ui.snapshot()
        assert snapshot.splitlines()[2] == "  A海e\u0301B NEXT"
        yield snapshot.encode()
        yield ui.render()
        child.restyle(2, 0, 8, 2, bg=0x407080, opacity=128, add=Attr.UNDERLINE, remove=Attr.DIM)
        assert ui.snapshot() == snapshot
        assert child.cell_at(1, 0).bg == 0x101820 and ui.cell_at(8, 2).attrs == Attr.DIM
        assert child.cell_at(2, 1).attrs == Attr.UNDERLINE and child.cell_at(2, 1).bg == 0x284450
        yield ui.render()
        child.restyle(1, 0, 1, 1, fg=0xFF0000)
        idle = ui.render()
        assert not idle
        yield idle
        for high in (False, True):
            t = Theme.from_colors(0xFAF3E8, 0x414B60, 0xEE7400, high_contrast=high, library=library)
            assert t.bg == 0xFAF3E8 and t.accent != 0xEE7400
            yield ",".join(map(str, (t.bg, t.fg, t.muted, t.edge, t.accent, t.selected))).encode()
        items = [Hint("Ctrl+E", "export"), Hint("F2", "保存", "", 3), Hint("?", "help", "", 2)]
        bar = ui.hints(1, 5, 10, items, gap=1, align="right", pressed=1)
        assert bar.shown == 2 and bar.hit(0) is None and bar.hit(1) == 1 and bar.hit(9) == 2
        assert bar.spans[2].compact and not bar.spans[1].compact and bar.hit(8) is None
        assert ui.snapshot().splitlines()[5] == "  F2 保存 ? "
        yield ui.snapshot().encode()
        yield ui.render()
        with ui.capture_layer(2, 2, 6, 2) as layer:
            ui.clear(0x101820)
            ui.text(0, 1, "..海.....", **colors)
            ui.text(0, 4, "............", **colors)
            ui.draw_layer(layer, 3, 1, 6, 2)
            ui.draw_layer(layer, 1, 4, 4, 2, source_x=2, skip_spaces=True)
        rows = ui.snapshot().splitlines()
        assert rows[1] == ".. A海e\u0301B    " and rows[4] == "..e\u0301B........"
        assert rows[5] == " 👩‍💻x        "
        yield ui.snapshot().encode()
        yield ui.render()
        ui.clear(0x101820)
        validation = dict(message="重複", status="invalid", min_input=6)
        for x, y, width in ((2, 1, 10), (1, 4, 11)):
            form = ui.form_row(x, y, width, 2, "名", **validation)
            assert form == measure_form_row("名", width, 2, library=library, **validation)
            assert form.stacked == (width == 10) and not form.message_clipped
            ui.text(x + form.input[0], y + form.input[1], "Ada", **colors)
        rows = ui.snapshot().splitlines()
        assert rows[1:3] == ["  ! 名  重複", "  Ada       "]
        assert rows[4:6] == [" 名 ! Ada   ", "      重複  "]
        yield ui.snapshot().encode()
        yield ui.render()

        ui.clear(0x101820)
        strip = ui.view(1, 1, 10, 5)
        harbor = Theme.preset("harbor", library=library)
        actions = [Hint("e\u0301", "編集"), Hint("海", "Go", ""), Hint("?", "Help")]
        opts = HintBarOptions(
            variant="toolbar", align="center", wrap=True, padding=0, separator="·",
            theme=harbor, primary=0, trailing=1, hovered=0, selected=1, pressed=2, disabled=[2],
            surface=Style(harbor.muted, harbor.bg, Attr.REVERSE),
            label=Style(0xABCDEF, 0x123456, Attr.ITALIC),
            divider=harbor.style("keycap", focused=True, library=library),
        )
        for top, height in ((0, 4), (4, 1)):
            layout = strip.hint_bar(0, top, 20, height, actions, opts)
            assert layout == measure_hint_bar(actions, 10, height, opts, library=library)
            assert layout.background == harbor.muted
            if top == 0:
                assert layout.variant == "toolbar" and layout.shown == 3
                assert layout.slots[2].bounds == (6, 2, 4, 2) and layout.hit(9, 3) is None
            else:
                assert layout.variant == "keycaps" and layout.shown == 2 and layout.slots[1].compact
            hits = [layout.hit(x, y) for y in range(height) for x in range(10)]
            targets = "".join("." if i is None else str(i) for i in hits)
            assert targets == ("0000....11" * 2 + "." * 20 if top == 0 else "000000..11")
            yield targets.encode()
        label = ui.cell_at(1, 2)
        assert (label.fg, label.bg, label.attrs) == (harbor.fg, harbor.selected, Attr.ITALIC | Attr.BOLD)
        # Keep Q in place across Play/Pause without making the spare cell clickable.
        for y, caption in ((0, "Play"), (6, "Pause")):
            items = [Hint("P", caption), Hint("Q")]
            bar = ui.hint_bar(0, y, 12, 1, items, HintBarOptions(reserve=(7,)))
            assert bar.hit(6, 0) == (None if y == 0 else 0) and bar.hit(9, 0) == 1
        yield ui.snapshot().encode()
        yield ui.render()


if __name__ == "__main__":
    compare(ROOT / "tests/interaction_parity", python_client, RECORDS, cpp=True)
    print("PASS Zig, C, C++, Rust, Go, Python, JS and compiled TS: pane, slider, inline, clipping, restyle, palettes, hints, layers, forms, hint bars")
