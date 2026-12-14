"""Terminal view for proof.py. The proof and PNG share the same source raster."""
import time

from tidal import (Action, Attr, FieldResult, FocusEvent, Gesture, GestureResult, Hint,
                   KeyEvent, Mode, MouseEvent, PaneMap, Theme)

from proof_board import (BLUE, GREEN, HEADER, INK, MUTED, PALE, PAPER, RED, WHITE, Ruler,
                         draw_board, draw_cells)

HINTS = (Hint("↑↓", "Label", "", 6), Hint("←→", "Width", "", 9),
         Hint("f", "Fit all", "Fit", 7), Hint("b", "Bold", priority=2),
         Hint("e", "Edit", priority=5), Hint("Enter", "JSON", priority=8),
         Hint("q", "Quit", "", 10))
EDIT_HINTS = (Hint("Enter", "Save", priority=2), Hint("Esc", "Cancel", priority=3))


def _shortcut(editing, index, backward):
    if editing:
        return KeyEvent(("enter", "escape")[index])
    if index == 0:
        return KeyEvent("up" if backward else "down")
    if index == 1:
        return KeyEvent("left" if backward else "right")
    if index == 5:
        return KeyEvent("enter")
    return KeyEvent("char", HINTS[index].key)


def _header(ui, sheet, editing):
    count = len(sheet.labels)
    good = sum(label.fits(sheet.width) for label in sheet.labels)
    w = ui.width
    ui.fill(0, 0, w, 1, bg=INK)
    title = " Edit label " if editing else " Label proof "
    x = ui.text(0, 0, title, fg=WHITE, bg=BLUE, attrs=Attr.BOLD)
    summary = f"{good}/{count} fit " if w >= 40 else ""
    end = w - len(summary)
    if summary:
        ui.text(end, 0, summary, fg=WHITE, bg=INK, attrs=Attr.BOLD)
    details = (f"Limit {sheet.width} px" if w >= 44 else f"{sheet.width} px", f"Size {sheet.size} px",
               "Bold" if sheet.bold else "Regular", f"Tracking {sheet.tracking:g}")
    for detail in details:
        if x + len(detail) + 4 <= end:
            x += 2 + ui.text(x + 2, 0, detail, fg=WHITE, bg=INK)


def _row(ui, y, label, index, selected, limit):
    w = ui.width
    heading = label is None
    bg = HEADER if heading else PALE if selected else PAPER
    fg = MUTED if heading else BLUE if selected else INK
    attrs = Attr.BOLD if selected else 0
    ui.fill(0, y, w, 1, bg=bg)
    status, color = "Status", fg
    if not heading:
        if label.metrics.missing:
            status, color = f"{label.metrics.missing} missing", RED
        elif label.width > limit:
            status, color = f"+{label.width - limit} px", RED
        else:
            status, color = "Fits", GREEN
    end = w - (14 if w >= 50 else 12)
    ui.text(end, y, status, fg=color, bg=bg, attrs=attrs)
    cols = [(50, "Required", f"{label.width} px" if label else ""),
            (67, "Advance", f"{label.metrics.advance:.1f} px" if label else ""),
            (81, "Atlas", str(label.metrics.fallback) if label else "")]
    for threshold, title, value in cols:
        if w >= threshold:
            ui.label(end - 14, y, 10, 1, title if heading else value, align="right",
                     fg=fg, bg=bg, attrs=attrs)
            end -= 12
    start = 6 if w >= 50 else 2
    if selected:
        ui.text(0, y, "›", fg=BLUE, bg=bg, attrs=attrs)
    if w >= 50 and not heading:
        ui.text(1, y, f"{index+1:3}", fg=MUTED, bg=bg)
    ui.label(start, y, end - start - 2, 1, "Label" if heading else label.text,
             fg=fg, bg=bg, attrs=attrs)


class ProofView:
    def __init__(self, sheet, board, field, valid, max_width):
        self.sheet, self.board, self.field = sheet, board, field
        self.valid, self.max_width = valid, max_width
        self.theme = Theme.from_colors(WHITE, INK, BLUE)
        self.selected = self.start = 0
        self.count = 1
        self.accepted = self.editing = False
        self.window_focused = True
        self.table = self.hints = self.pane = self.ruler = None
        self.button, self.pressed = Gesture(), None
        self.footer = None
        self.drag = self.cache = self.screen = None

    def _preview(self, ui, area, item):
        m = ui.measure_image(*area)
        cells = m is None or m.kind == "cells" or ui.mode == Mode.MONO
        if not cells and (m.raster_width < 192 or m.raster_height < 84):
            cells = True
        w, h = area[2:] if cells else (m.raster_width, m.raster_height)
        screen = (ui.width, ui.height, w, h, cells, area)
        if self.screen != screen:
            self.drag = None
            self.screen = screen
        self.pane = PaneMap(area, w, h)
        self.ruler = self.drag or Ruler.fit(w, h, item, self.sheet.width, cells)
        if cells:
            draw_cells(ui, area, self.sheet, item, self.ruler)
            return
        key = (w, h, self.ruler, item, self.sheet.width, self.sheet.bold)
        if key != self.cache:
            self.board.resize(w, h)
            draw_board(self.board, self.sheet, item, self.ruler)
            self.cache = key
        self.board.draw_to(ui, *area, fit="stretch")

    def _footer(self, ui, x, y, w, items):
        if self.footer != (x, y, w, items):
            self._cancel_press()
            self.footer = x, y, w, items
        self.hints = ui.hints(x, y, w, items, gap=3 if w >= 76 else 2,
                              pressed=self.pressed if self.window_focused else None,
                              align="center", key_fg=WHITE, key_bg=INK,
                              label_fg=0xCDDAF4, label_bg=INK)

    def _cancel_press(self):
        self.button.cancel()
        self.pressed = None

    def draw(self, ui):
        ui.clear(PAPER)
        w, h = ui.width, ui.height
        self.table = self.hints = self.pane = None
        if w < 28 or h < 7:
            self.drag = self.screen = None
            self._cancel_press()
            ui.text(0, 0, "Esc  Resize to 28 x 7", fg=INK, bg=PAPER)
            return
        _header(ui, self.sheet, self.editing)
        sheet = self.sheet
        item = sheet.labels[self.selected]
        if self.editing:
            text = self.field.submission()
            ok = text is not None and self.valid(text)
            if ok:
                item = sheet.measure(text)
            self.field.draw(ui, 0, h - 2, w, focused=self.window_focused,
                            theme=self.theme, placeholder="Enter a label")
            note = "Paste rejected" if text is None else "Label required"
            if ok and not item.fits(sheet.width):
                note = f"{item.metrics.missing} missing" if item.metrics.missing else f"+{item.width-sheet.width} px"
            elif ok:
                note = f"{item.width} px"
            ui.fill(0, h - 1, w, 1, bg=INK)
            ui.text(1, h - 1, note, fg=WHITE, bg=INK)
            if w >= 43:
                self._footer(ui, w - 26, h - 1, 25, EDIT_HINTS)
            else:
                self._cancel_press()
                ui.text(w - 10, h - 1, "Esc back", fg=WHITE, bg=INK)
            self._preview(ui, (0, 1, w, h - 3), item)
            return

        self.count = min(len(sheet.labels), max(1, (h - 3) // 3))
        self.start = min(max(self.start, self.selected + 1 - self.count), self.selected,
                         len(sheet.labels) - self.count)
        self.table = h - 1 - self.count
        self._preview(ui, (0, 1, w, self.table - 2), item)
        _row(ui, self.table - 1, None, 0, False, sheet.width)
        for n in range(self.count):
            i = self.start + n
            _row(ui, self.table + n, sheet.labels[i], i, self.selected == i, sheet.width)
        ui.fill(0, h - 1, w, 1, bg=INK)
        self._footer(ui, 1, h - 1, w - 2, HINTS)

    def _width(self, value):
        self.sheet.width = min(self.max_width, max(8, value))

    def _key(self, event):
        self.drag = None
        key, char = event.code, event.text
        if char == "q" or key == "escape":
            return Action.QUIT
        if key == "enter":
            self.accepted = True
            return Action.QUIT
        if key in ("up", "down", "home", "end", "page_up", "page_down", "tab"):
            n = len(self.sheet.labels)
            step = {"up": -1, "down": 1, "home": -n, "end": n, "page_up": -self.count,
                    "page_down": self.count, "tab": -1 if event.shift else 1}[key]
            self.selected = min(n - 1, max(0, self.selected + step))
        elif key in ("right", "left"):
            self._width(self.sheet.width + (10 if event.shift else 1) * (1 if key == "right" else -1))
        elif char == "f":
            self._width(max(label.width for label in self.sheet.labels))
        elif char == "b":
            self.sheet.set_weight()
        elif char == "e":
            self.editing = True
            text = self.sheet.labels[self.selected].text
            self.field.text = text
            self.field.select_bytes(0, len(text.encode("utf-8")))
        else:
            return None
        return Action.REDRAW

    def _mouse(self, event):
        if self.pane is None or self.table is None:
            return None
        if event.button in ("wheel_up", "wheel_down"):
            if event.kind == "press":
                return self._key(KeyEvent("up" if event.button == "wheel_up" else "down"))
            return None
        if self.drag is not None:
            if event.kind == "release" and event.button in ("none", "left"):
                self.drag = None
                return Action.REDRAW
            if event.button != "left" or event.kind != "move":
                return None
        else:
            if event.kind != "press" or event.button != "left":
                return None
            if self.table <= event.y < self.table + self.count:
                self.selected = self.start + event.y - self.table
                return Action.REDRAW
            if self.pane.pointer(event) is None:
                return None
            self.drag = self.ruler
        x, _ = self.pane.pointer(event, mode="free")
        self._width(self.drag.value(x))
        return Action.REDRAW

    def _click(self, event):
        x, y, _, items = self.footer
        if event.button == "left" and event.kind == "press" and event.y == y:
            self._cancel_press()
            self.pressed = self.hints.hit(event.x - x)
            if self.pressed is not None:
                span = self.hints.spans[self.pressed]
                self.button.sync(x + span.x, y, span.width, 1)
        if self.pressed is None:
            return None
        index = self.pressed
        result = self.button.handle(event, time.monotonic_ns() // 1_000_000)
        if not self.button.held:
            self.pressed = None
        if result == GestureResult.CLICKED:
            return self.event(_shortcut(items is EDIT_HINTS, index, event.shift))
        return Action.REDRAW

    def event(self, event):
        if isinstance(event, MouseEvent):
            # A second event can arrive before the first draw of the new mode.
            if self.pane is None or self.editing != (self.table is None):
                return None
            if self.hints and self.drag is None:
                result = self._click(event)
                if result is not None:
                    return result
        else:
            self._cancel_press()
        if isinstance(event, FocusEvent):
            self.window_focused = event.focused
            if not event.focused:
                self.drag = None
                if self.editing:
                    self.field.handle(event)
            return Action.REDRAW
        if self.editing:
            result = self.field.handle(event)
            if result == FieldResult.SUBMITTED:
                text = self.field.submission()
                if text is not None and self.valid(text):
                    self.sheet.labels[self.selected] = self.sheet.measure(text)
                    self.editing = False
            elif result == FieldResult.CANCELLED:
                self.editing = False
            elif result == FieldResult.IGNORED:
                return None
            return Action.REDRAW
        if isinstance(event, KeyEvent):
            return self._key(event)
        if isinstance(event, MouseEvent):
            return self._mouse(event)
        return None
