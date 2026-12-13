"""Filter reusable snippets and compose a local draft. No file or network access."""
import argparse
import sys

from tidal import (Action, App, Attr, Choice, Edit, KeyEvent, MouseEvent, PasteEvent,
                   Picker, TestScreen, TextArea)

SNIPPETS = (
    ("Project update", "Completed:\nNext steps:\nBlockers:\n"),
    ("Meeting notes", "Decisions:\nOwners:\nNext meeting:\n"),
    ("Release checklist", "[ ] Run tests\n[ ] Verify packages\n[ ] Publish notes\n"),
    ("日本語 / Follow-up", "本日はありがとうございました。\n次のステップ："),
    ("한국어 / Greeting", "안녕하세요!\n"),
)


class Composer:
    def __init__(self, picker, draft):
        self.picker, self.draft = picker, draft
        self.editing = False
        self.saved = False
        self.divider = 0
        self.message = ""

    def draw(self, ui):
        ui.clear()
        if ui.width < 48 or ui.height < 6:
            self.divider = 0
            ui.text(0, 0, "Resize to 48 x 6 or Esc to cancel")
            return
        self.divider = min(ui.width // 2, 28)
        left = self.divider
        ui.text(0, 0, "SNIPPETS", attrs=Attr.BOLD if self.editing else Attr.REVERSE)
        state = self.draft.state
        ui.text(left + 1, 0, f"DRAFT   {state.row + 1}:{state.column + 1}",
                attrs=Attr.REVERSE if self.editing else Attr.BOLD)
        ui.fill(left, 0, 1, ui.height - 1, "│", fg=0x46576B)
        self.picker.draw(ui, 0, 1, left, ui.height - 2, focused=not self.editing)
        self.draft.draw(ui, left + 1, 1, height=ui.height - 2, focused=self.editing)
        help_text = "Tab switch   Ctrl+S print   Esc cancel"
        if not self.editing:
            help_text = "Enter insert   " + help_text
        ui.text(0, ui.height - 1, self.message or help_text, fg=0x6BEBD2)

    def on_event(self, event):
        if event == KeyEvent("escape"):
            return Action.QUIT
        if event == KeyEvent("char", "s", ctrl=True):
            self.saved = True
            return Action.QUIT
        if not self.divider:
            return
        if event == KeyEvent("tab"):
            self.message = ""
            self.editing = not self.editing
            return Action.REDRAW
        clicked = isinstance(event, MouseEvent) and event.kind == "press" and event.button == "left"
        if clicked:
            self.editing = event.x > self.divider
        message = ""
        if self.editing:
            result = self.draft.handle(event)
            if result is Edit.REJECTED:
                message = "Edit rejected. Check size and control characters."
        else:
            result = self.picker.handle(event)
            if result is Choice.CHOSEN:
                try:
                    self.draft.insert(SNIPPETS[self.picker.selected][1])
                    self.editing = True
                except ValueError:
                    message = "Draft full. Remove text before inserting."
        if clicked or result not in (Edit.IGNORED, Choice.IGNORED):
            self.message = message
            return Action.REDRAW


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--snapshot", action="store_true", help="print a plain 76 x 10 preview")
    parser.add_argument("--filter", default="", help="initial snippet filter")
    args = parser.parse_args()
    with Picker(title for title, _ in SNIPPETS) as picker, TextArea() as draft:
        composer = Composer(picker, draft)
        if args.filter and picker.handle(PasteEvent(args.filter.encode())) is Choice.REJECTED:
            parser.error("Use a single filter line up to 1024 UTF-8 bytes")
        if args.snapshot or not (sys.stdin.isatty() and sys.stdout.isatty()):
            with TestScreen(76, 10, composer.draw, composer.on_event) as scene:
                print(scene.snapshot())
            return
        with App(mouse=True) as app:
            app.run(composer.draw, composer.on_event)
        if composer.saved:
            print(draft.text)


if __name__ == "__main__":
    main()
