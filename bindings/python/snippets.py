"""Filter reusable snippets and compose a local draft. No file or network access."""
import argparse
import sys

from tidal import (Action, App, Attr, Choice, Edit, Focus, FocusEvent, KeyEvent,
                   MouseEvent, PasteEvent, Picker, Region, TestScreen, TextArea)

SNIPPETS = (
    ("Project update", "Completed:\nNext steps:\nBlockers:\n"),
    ("Meeting notes", "Decisions:\nOwners:\nNext meeting:\n"),
    ("Release checklist", "[ ] Run tests\n[ ] Verify packages\n[ ] Publish notes\n"),
    ("日本語 / Follow-up", "本日はありがとうございました。\n次のステップ："),
    ("한국어 / Greeting", "안녕하세요!\n"),
)


FILTER, DRAFT, CLEAR, PRINT, KEEP, DISCARD = range(1, 7)


class Composer:
    def __init__(self, picker, draft, focus):
        self.picker, self.draft, self.focus = picker, draft, focus
        self.saved = self.confirming = self.pending = False
        self.suspended = None
        self.message = ""

    def draw(self, ui):
        ui.clear()
        self.pending = False
        w, h = ui.width, ui.height
        if w < 48 or h < 6:
            self.suspended = self.focus.current or self.suspended
            self.focus.sync(ui, [], modal=self.confirming)
            ui.text(0, 0, "Resize to 48 x 6 or Esc to cancel")
            return

        left = min(w // 2, 28)
        search = Region(FILTER, 0, 1, left, h - 2)
        body = Region(DRAFT, left + 1, 1, w - left - 1, h - 2, capture=True)
        clear = Region(CLEAR, w - 18, h - 1, 8, 1)
        output = Region(PRINT, w - 9, h - 1, 8, 1)
        regions = [search, body, clear, output]
        if self.confirming:
            x, y = (w - 38) // 2, (h - 5) // 2
            keep = Region(KEEP, x + 2, y + 3, 16, 1, modal=True)
            discard = Region(DISCARD, x + 20, y + 3, 16, 1, modal=True)
            regions.extend((keep, discard))
        active = self.focus.sync(ui, regions, modal=self.confirming)
        if self.suspended is not None:
            self.focus.set(self.suspended)
            self.suspended = None
            active = self.focus.current

        def button(region, label):
            focused = active == region.id
            ui.button(*region.area, ("> " if focused else "") + label, focused=focused)

        ui.text(0, 0, "SNIPPETS", attrs=Attr.REVERSE if active == FILTER else Attr.BOLD)
        state = self.draft.state
        ui.text(left + 1, 0, f"DRAFT   {state.row + 1}:{state.column + 1}",
                attrs=Attr.REVERSE if active == DRAFT else Attr.BOLD)
        ui.fill(left, 0, 1, h - 1, "│", fg=0x46576B)
        self.picker.draw(ui, *search.area, focused=active == FILTER)
        self.draft.draw(ui, *body.area, focused=active == DRAFT)
        hint = "Enter insert" if active == FILTER else "Ctrl+S print"
        hint += "   Tab switch   Esc cancel"
        if self.confirming:
            hint = "Tab select   Enter confirm   Esc return"
        ui.text(0, h - 1, self.message or hint, fg=0x6BEBD2, max_width=w - 19)
        button(clear, "Clear")
        button(output, "Print")
        if self.confirming:
            ui.panel(x, y, 38, 5)
            ui.text(x + 2, y + 1, "Clear the entire draft?", attrs=Attr.BOLD)
            button(keep, "Keep editing")
            button(discard, "Discard")

    def dialog(self, opened):
        self.confirming = opened
        # Never route a second event to a layout that is about to disappear.
        self.pending = True
        self.message = ""
        return Action.REDRAW

    def on_event(self, event):
        if self.pending:
            return
        if event == KeyEvent("escape"):
            return self.dialog(False) if self.confirming else Action.QUIT
        if not self.confirming and event == KeyEvent("char", "s", ctrl=True):
            self.saved = True
            return Action.QUIT

        old = self.focus.current
        route = self.focus.route(event)
        if old == DRAFT and route.focused != old:
            self.draft.handle(FocusEvent(False))  # End a drag, even before repaint.
        target = route.target
        if target == FILTER:
            result = self.picker.handle(event)
            if result == Choice.CHOSEN:
                try:
                    self.draft.insert(SNIPPETS[self.picker.selected][1])
                    self.focus.set(DRAFT)
                except ValueError:
                    self.message = "Draft full"
                    return Action.REDRAW
        elif target == DRAFT:
            result = self.draft.handle(event)
            if result == Edit.REJECTED:
                self.message = "Edit rejected. Check size and control characters."
                return Action.REDRAW
        else:
            activate = event in (KeyEvent("enter"), KeyEvent("char", " ")) or (
                isinstance(event, MouseEvent) and event.kind == "press" and event.button == "left")
            if activate and target == PRINT:
                self.saved = True
                return Action.QUIT
            if activate and target in (CLEAR, KEEP, DISCARD):
                if target == DISCARD:
                    self.draft.text = ""
                return self.dialog(target == CLEAR)
            result = None
        if old != route.focused or result not in (None, Choice.IGNORED, Edit.IGNORED):
            self.message = ""
            return Action.REDRAW


def emit(text):
    if sys.stdout.isatty():
        print(text)
    else:
        # A Windows pipe may use a code page that cannot represent the draft.
        sys.stdout.buffer.write(text.encode("utf-8") + b"\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--snapshot", action="store_true", help="print a plain 76 x 10 preview")
    output.add_argument("-i", "--interactive", action="store_true",
                        help="edit on the attached terminal even when stdin or stdout is redirected")
    parser.add_argument("--filter", default="", help="initial snippet filter")
    args = parser.parse_args()
    labels = [title for title, _ in SNIPPETS]
    with Picker(labels) as picker, TextArea() as draft, Focus(6) as focus:
        composer = Composer(picker, draft, focus)
        if args.filter and picker.handle(PasteEvent(args.filter.encode())) is Choice.REJECTED:
            parser.error("Use a single filter line up to 1024 UTF-8 bytes")
        redirected = not (sys.stdin.isatty() and sys.stdout.isatty())
        if args.snapshot or (redirected and not args.interactive):
            with TestScreen(76, 10, composer.draw, composer.on_event) as scene:
                emit(scene.snapshot())
            return
        with App(mouse=True, controlling_tty=redirected) as app:
            app.run(composer.draw, composer.on_event)
        if composer.saved:
            emit(draft.text)


if __name__ == "__main__":
    try:
        main()
    except OSError as error:
        raise SystemExit(f"snippets: {error}") from None
    except KeyboardInterrupt:
        raise SystemExit(130)
