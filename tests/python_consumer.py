"""Run against the installed wheel on Python 3.9+ or check with mypy --strict."""
import sys
from typing import TYPE_CHECKING, Optional

from tidal import (
    Action, Brush, Cell, Event, Field, FieldResult, KeyEvent, PixelSurface, PixelTrace,
    SampleRange, TestScreen, TextMetrics, Tidal, TracePlot,
)

if sys.version_info >= (3, 11):
    from typing import assert_type
elif TYPE_CHECKING:
    from typing_extensions import assert_type
else:
    # Like typing.assert_type, evaluate the expression and return it unchanged.
    def assert_type(value: object, expected: object) -> object:
        return value


def check() -> None:
    with Field("海辺") as field:
        assert_type(field, Field)

        def draw(ui: Tidal) -> None:
            ui.clear()
            field.draw(ui)

        def update(event: Event) -> Optional[Action]:
            if isinstance(event, KeyEvent) and event.code == "enter":
                return Action.QUIT
            result = field.handle(event)
            assert_type(result, FieldResult)
            return Action.REDRAW

        with TestScreen(24, 4, draw, update) as screen:
            assert_type(screen, TestScreen)
            assert_type(screen.cell_at(0, 0), Optional[Cell])
            assert_type(screen.feed(b"!"), Action)
            assert_type(screen.snapshot(), str)
            assert "海辺!" in screen.snapshot()
            assert_type(screen.render(), bytes)
            assert screen.send(KeyEvent("enter")) is Action.QUIT

    data = [1.0, 8.0, 2.0]
    brush = Brush()
    with Tidal(16, 5) as ui:
        assert_type(ui, Tidal)
        assert_type(ui.text(0, 0, "Latency"), int)
        plot = ui.trace(data, y=1, brush=brush)
        assert_type(plot, TracePlot)
        assert_type(plot.at(0, 1), Optional[SampleRange])

    with PixelSurface(32, 16) as pixels:
        assert_type(pixels, PixelSurface)
        label = pixels.metrics("A海", size=12)
        assert_type(label, TextMetrics)
        assert_type(label.missing, int)
        assert_type(label.advance, float)
        assert label.missing == 1
        lane = pixels.trace(data, 0, 0, 32, 16, extent=(0, 8), columns=16)
        assert_type(lane, PixelTrace)
        assert_type(lane.point(1, 8), Optional[tuple[float, float]])
        assert_type(pixels.color_at(0, 0), int)
        assert_type(pixels.encode_png(), bytes)


if __name__ == "__main__":
    check()
