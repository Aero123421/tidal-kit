"""Press Enter or click to increment the counter. Esc quits."""
import argparse
from typing import Optional

from tidal import _example_cli, _example_tty, _example_write
from tidal import Action, App, Event, FocusEvent, KeyEvent, MouseEvent, TestScreen, Tidal


class Counter:
    def __init__(self) -> None:
        self.count = 0
        self.window_focused = True

    def on_event(self, event: Event) -> Optional[Action]:
        if isinstance(event, FocusEvent):
            self.window_focused = event.focused
            return None
        if not self.window_focused:
            return None
        if event == KeyEvent("escape"):
            return Action.QUIT
        click = isinstance(event, MouseEvent) and event.button == "left" and event.kind == "press"
        if event == KeyEvent("enter") or click:
            self.count += 1
            return Action.REDRAW
        return None

    def draw(self, ui: Tidal) -> None:
        ui.clear()
        number = str(self.count)
        label = f"カウント   {number}"
        if ui.measure(label) > ui.width:
            label = number if len(number) <= ui.width else "…"
        ui.text(0, 0, label, fg=0x69E1E5)
        if ui.height > 1:
            for hint in ("Enter / click  +1       Esc  quit", "Enter +1 Esc", "Enter Esc", "Esc"):
                if ui.measure(hint) <= ui.width:
                    ui.text(0, 1, hint)
                    break


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snapshot", action="store_true", help="print a plain preview and exit")
    args = parser.parse_args()
    counter = Counter()
    if args.snapshot or not _example_tty():
        with TestScreen(33, 2, counter.draw, counter.on_event) as screen:
            _example_write((screen.snapshot() + "\n").encode("utf-8"))
        return
    with App(mouse=True, handle_signals="cli") as app:
        app.run(counter.draw, counter.on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)


if __name__ == "__main__":
    _example_cli(main)
