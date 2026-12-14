"""Physical ruler and ink geometry for proof.py."""
from dataclasses import dataclass

from tidal import Attr

INK, PAPER, MUTED = 0x152741, 0xFAF8F1, 0x475975
BLUE, PALE, GRID = 0x134AC7, 0xDBE8FF, 0xB2BCCA
RED, ROSE, GREEN = 0xB6341C, 0xFFD9C9, 0x006853
HEADER, WHITE = 0xE7E8E6, 0xFFFFFF


@dataclass(frozen=True)
class Ruler:
    """Source pixels to preview pixels (or columns for the text view)."""
    left: int
    zoom: float
    span: int

    @classmethod
    def fit(cls, width, height, label, limit, cells):
        # Bound work for a long, overflowing label. Its full size stays in the table.
        span = max(limit, min(label.width, 3072, max(limit * 3 // 2, label.height * 8)))
        if cells:
            return cls(2, (width - 4) / span, span)
        zoom = min(width * .89 / span, height * .43 / label.height)
        return cls(round((width - span * zoom) / 2), zoom, span)

    def at(self, value):
        return self.left + round(value * self.zoom)

    def value(self, x):
        return round((x - self.left) / self.zoom)


def _center(p, center, y, text, size, color, bold=False):
    width = p.measure(text, size=size, bold=bold)
    x = min(max(2, center - width / 2), p.width - width - 2)
    p.text(x, y, text, color, size=size, bold=bold)


def _ticks(p, ruler, y, size):
    # A 1–2–5 scale leaves room for labels at every major tick.
    major = next(n * k for n in (1, 10, 100, 1000, 10000) for k in (1, 2, 5)
                 if n * k * ruler.zoom >= size * 4)
    minor = max(1, major // (4 if str(major).startswith("2") else 5))
    p.rect(ruler.left, y, ruler.at(ruler.span) - ruler.left, 1, GRID)
    for v in range(0, ruler.span + 1, minor):
        x = ruler.at(v)
        if v % major == 0:
            p.rect(x, y - 9, 1, 10, MUTED)
            _center(p, x, y - size - 15, str(v), size, MUTED)
        else:
            p.rect(x, y - 4, 1, 5, GRID)


def _dimension(p, a, b, y, size, caption, color):
    p.rect(a, y, max(1, b - a), 1, color)
    for x in (a, b):
        p.rect(x, y - 5, 1, 11, color)
    w = p.measure(caption, size=size, bold=True) + 16
    center = (a + b) / 2
    if w + 16 < b - a:
        p.rect(center - w / 2, y - size / 2, w, size, PAPER)
        _center(p, center, y - size * .55, caption, size, color, True)
    else:
        _center(p, center, y + 5, caption, size, color, True)


def draw_board(p, sheet, label, ruler):
    """Magnify only after measuring, positioning and clipping the real glyphs."""
    w, h = p.width, p.height
    p.clear(PAPER)
    size = max(10, min(19, h // 15, w // 42))
    top = round(h * .19)
    bottom = round(h * .84)
    left, right = ruler.left, ruler.at(ruler.span)
    limit = min(w - 2, ruler.at(sheet.width))
    zh = max(1, round(label.height * ruler.zoom))
    y = (h - zh) // 2
    baseline = y + round((label.y + label.metrics.baseline) * zh / label.height)
    if h >= 160:
        _ticks(p, ruler, top, size - 2)

    over = label.width > sheet.width
    if over and right > limit:
        p.rect(limit, top + 1, max(1, right - limit), bottom - top - 7, ROSE)
    pixels = sheet.paint(label, ruler.span, (ROSE, RED))
    p.composite(pixels, left, y, max(1, right - left), zh)
    p.rect(left, y, max(1, right - left), 1, GRID, alpha=125)
    p.rect(left, baseline, max(1, right - left), 1, BLUE, alpha=85)
    p.rect(left, top, 1, bottom - top, MUTED, alpha=160)
    p.rect(limit - 1, top - 1, 2, bottom - top, BLUE)
    p.rect(limit - 6, top - 4, 12, 8, BLUE, radius=2)
    if h >= 100:
        _dimension(p, left, limit, bottom, size, f"{sheet.width} px", BLUE)
        if over:
            extra = label.width - sheet.width
            tail = "..." if label.width > ruler.span else f"+{extra}"
            if right - limit >= p.measure(tail, size=size) + 9:
                _dimension(p, limit, right, bottom, size, tail, RED)
            elif label.width > ruler.span:
                _center(p, right, bottom + 4, tail, size, RED, True)


def _cell_ticks(ui, ruler, y):
    step = next(n * k for n in (1, 10, 100, 1000, 10000) for k in (1, 2, 5)
                if n * k * ruler.zoom >= 9)
    ui.fill(ruler.left, y + 1, ruler.at(ruler.span) - ruler.left, 1, "─", fg=MUTED, bg=PAPER)
    for v in range(0, ruler.span + 1, step):
        x = ruler.at(v)
        text = str(v)
        ui.text(min(x - len(text) // 2, ui.width - len(text)), y, text, fg=MUTED, bg=PAPER)
        ui.text(x, y + 1, "┬", fg=MUTED, bg=PAPER)


def draw_cells(ui, area, sheet, item, ruler):
    """Keep text legible when the host has no pixel protocol or no color."""
    _, y, width, height = area
    mid = y + height // 2
    limit = min(width - 2, ruler.at(sheet.width))
    end = ruler.at(min(ruler.span, item.width))
    ticked = height >= 8
    title_y = mid - (4 if ticked else 1)
    if height >= 3:
        ui.label(2, title_y, width - 4, 1, item.text, align="center", fg=INK,
                 bg=PAPER, attrs=Attr.BOLD)
    if ticked:
        _cell_ticks(ui, ruler, mid - 2)
    ui.fill(2, mid, width - 4, 1, "─", fg=MUTED, bg=PAPER)
    ui.fill(2, mid, min(end, limit) - 2, 1, "━", fg=BLUE, bg=PAPER)
    if end > limit:
        ui.fill(limit, mid, end - limit, 1, "╍", fg=RED, bg=ROSE)
    ui.text(limit, mid, "┃", fg=INK, bg=PAPER)
    if item.width > ruler.span:
        ui.text(width - 2, mid, ">", fg=RED, bg=PAPER)
    if height >= 3:
        caption = f"{item.width} / {sheet.width} px"
        ui.label(2, mid + 1, width - 4, 1, caption, align="center", fg=MUTED, bg=PAPER)
    if ticked:
        badge = f"Baseline {item.y + item.metrics.baseline:.1f} px   Height {item.height} px"
        m = item.metrics
        ink = f"Ink {m.right-m.left:.1f} × {m.bottom-m.top:.1f} px"
        if len(ink) + len(badge) + 9 <= width:
            badge = f"{ink}   {badge}"
        elif len(badge) > width - 4:
            badge = ink
        ui.label(2, mid + 3, width - 4, 1, badge, align="center", fg=MUTED, bg=PAPER)
