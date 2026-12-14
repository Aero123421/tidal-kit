"""Press Enter or click to increment the counter. Esc quits."""
import argparse
import sys
from typing import Optional

from tidal import Action, App, Event, KeyEvent, MouseEvent, TestScreen, Tidal


class Counter:
    def __init__(self) -> None:
        self.count = 0

    def on_event(self, event: Event) -> Optional[Action]:
        if event == KeyEvent("escape"):
            return Action.QUIT
        click = isinstance(event, MouseEvent) and event.button == "left" and event.kind == "press"
        if event == KeyEvent("enter") or click:
            self.count += 1
            return Action.REDRAW
        return None

    def draw(self, ui: Tidal) -> None:
        ui.clear()
        label = f"カウント   {self.count}"
        if ui.measure(label) > ui.width:
            label = str(self.count)
        ui.text(0, 0, label, fg=0x69E1E5)
        if ui.height > 1:
            hint = "Enter / click  +1       Esc  quit"
            if ui.width < len(hint):
                hint = "Enter +1 Esc" if ui.width >= 12 else "Esc"
            ui.text(0, 1, hint)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snapshot", action="store_true", help="print a plain preview and exit")
    args = parser.parse_args()
    counter = Counter()
    if args.snapshot or not (sys.stdin.isatty() and sys.stdout.isatty()):
        with TestScreen(33, 2, counter.draw, counter.on_event) as screen:
            sys.stdout.buffer.write((screen.snapshot() + "\n").encode("utf-8"))
        return
    with App(mouse=True, handle_signals="cli") as app:
        app.run(counter.draw, counter.on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        raise SystemExit(130)
