"""Filter reusable snippets and compose a local draft. No file or network access."""
import argparse
from typing import Optional, Union

from tidal import _example_cli, _example_tty, _example_write
from tidal import (Action, App, Attr, Choice, Edit, Event, Focus, FocusEvent, KeyEvent,
                   PasteEvent, PickConfirmation, Picker, Region, SubmissionState, TestScreen,
                   TextArea, Theme, Tidal)

SNIPPETS = (
    ("Project update", "Completed:\nNext steps:\nBlockers:\n"),
    ("Meeting notes", "Decisions:\nOwners:\nNext meeting:\n"),
    ("Release checklist", "[ ] Run tests\n[ ] Verify packages\n[ ] Publish notes\n"),
    ("日本語 / Follow-up", "本日はありがとうございました。\n次のステップ："),
    ("한국어 / Greeting", "안녕하세요!\n"),
)


FILTER, DRAFT, CLEAR, PRINT, KEEP, DISCARD = range(1, 7)
THEMES = {"dusk": Theme.DUSK, "dark": Theme.HIGH_CONTRAST_DARK, "light": Theme.HIGH_CONTRAST_LIGHT}


class Composer:
    def __init__(self, picker: Picker, draft: TextArea, focus: Focus, *, theme: Optional[Theme] = None) -> None:
        self.picker, self.draft, self.focus = picker, draft, focus
        self.theme = theme or Theme()
        self.hint_color = theme.accent if theme else 0x6BEBD2
        self.divider_color = theme.edge if theme else 0x46576B
        self.output: Optional[str] = None
        self.confirming = self.pending = False
        # v2.0.0 receives whole paste events but lacks the submission API.
        self.legacy_state: Optional[SubmissionState] = None
        try:
            _ = draft.submission_state
        except NotImplementedError:
            self.legacy_state = SubmissionState.READY
        # An IME commit can arrive as several keys. A later character may
        # fit even when an earlier one did not, before we can show a warning.
        self.rejected_character = False
        self.review_available = False
        self.window_focused = True
        self.reset_regions = False
        self.suspended: Optional[int] = None

    @property
    def saved(self) -> bool:
        return self.output is not None

    @property
    def submission_state(self) -> SubmissionState:
        state = self.legacy_state or self.draft.submission_state
        if self.rejected_character and state is SubmissionState.READY:
            return SubmissionState.REJECTED
        return state

    def edit(self, event: Event) -> Edit:
        result = self.draft.handle(event)
        if isinstance(event, KeyEvent):
            if result is Edit.REJECTED and event.code == "char":
                self.rejected_character = True
            elif result is Edit.EDITED and event.code in ("backspace", "delete"):
                self.rejected_character = False
        if result in (Edit.REJECTED, Edit.EDITED):
            self.review_available = False
        if self.legacy_state is not None:
            if result is Edit.REJECTED:
                self.legacy_state = SubmissionState.REJECTED
            elif result is Edit.EDITED:
                self.legacy_state = SubmissionState.READY
        return result

    def submit(self) -> Action:
        # The global Ctrl+S shortcut can bypass an empty resize layout.
        if self.focus.current is None or self.rejected_character:
            return Action.REDRAW
        if self.legacy_state is None:
            self.output = self.draft.submission()
        elif self.legacy_state is SubmissionState.READY:
            self.output = self.draft.text
        return Action.QUIT if self.saved else Action.REDRAW

    def filter_action(self, space: int) -> str:
        # Inspect the painted picker. A previous match can remain selected
        # after rejected input without being safe to insert.
        try:
            state = self.picker.confirmation
        except NotImplementedError:  # v2.0.0
            state = PickConfirmation.NO_MATCHES if self.picker.selected is None else PickConfirmation.CURRENT
        if state is PickConfirmation.CURRENT:
            return "Enter insert"
        if state in (PickConfirmation.NO_MATCHES, PickConfirmation.REJECTED):
            return "Ctrl+U Reset filter" if space >= len("Ctrl+U Reset filter") else "Ctrl+U Reset"
        if state is PickConfirmation.PENDING_PASTE:
            return "Pasting"
        return ""

    def draw(self, ui: Tidal) -> None:
        theme = self.theme
        ui.clear(theme.bg)

        def text(x: int, y: int, value: str, *, fg: int = theme.fg, attrs: int = 0,
                 max_width: Optional[int] = None) -> None:
            ui.text(x, y, value, fg=fg, bg=theme.bg, attrs=attrs, max_width=max_width)

        self.pending = False
        self.review_available = False
        if self.reset_regions:
            # On libraries predating invalidate(), retire the paste owner
            # before restoring the same control IDs.
            self.suspended = self.focus.current or self.suspended
            self.focus.sync(ui, [], modal=self.confirming)
            self.reset_regions = False
        w, h = ui.width, ui.height
        if w < 48 or h < 6:
            self.suspended = self.focus.current or self.suspended
            self.focus.sync(ui, [], modal=self.confirming)
            size = "Resize to 48 x 6" if w >= 16 else "48x6"
            escape = "Esc return" if self.confirming else "Esc cancel"
            if h == 1 and w < len(size) + len(escape) + 2:
                size = "48x6"
                if w < len(size) + len(escape) + 2:
                    escape = "Esc"
            if w < len(size):
                text(0, 0, "Esc")
            elif w >= len(size) + len(escape) + 2:
                text(0, 0, f"{size}  {escape}")
            else:
                text(0, 0, size)
                if h > 1:
                    text(0, 1, escape if w >= len(escape) else "Esc")
            return

        left = min(w // 2, 28)
        search = Region(FILTER, 0, 1, left, h - 2)
        body = Region(DRAFT, left + 1, 1, w - left - 1, h - 2, capture=True)
        clear = Region(CLEAR, w - 18, h - 1, 8, 1, capture=True)
        output = Region(PRINT, w - 9, h - 1, 8, 1, capture=True)
        regions = [search, body, clear, output]
        if self.confirming:
            x, y = (w - 38) // 2, (h - 5) // 2
            keep = Region(KEEP, x + 2, y + 3, 16, 1, capture=True, modal=True)
            discard = Region(DISCARD, x + 20, y + 3, 16, 1, capture=True, modal=True)
            regions.extend((keep, discard))
        owner = self.focus.sync(ui, regions, modal=self.confirming)
        if self.suspended is not None:
            self.focus.set(self.suspended)
            self.suspended = None
            owner = self.focus.current
        # Keep keyboard ownership across blur, but paint no active control.
        active = owner if self.window_focused else None
        pressed = self.focus.pressed if self.window_focused else None

        def button(region: Region, label: str) -> None:
            focused = active == region.id
            marker = "* " if pressed == region.id else "> " if focused else ""
            ui.button(*region.area, marker + label, focused=focused, theme=theme)

        if self.confirming:
            ui.panel(x, y, 38, 5, fg=theme.accent, bg=theme.bg)
            text(x + 2, y + 1, "Clear the entire draft?", attrs=Attr.BOLD)
            button(keep, "Keep editing")
            button(discard, "Discard")
            text(0, h - 1, "Tab select   Enter confirm   Esc return", fg=self.hint_color)
            return

        text(0, 0, "SNIPPETS", attrs=Attr.REVERSE if active == FILTER else Attr.BOLD)
        state = self.draft.state
        text(left + 1, 0, f"DRAFT   {state.row + 1}:{state.column + 1}",
             attrs=Attr.REVERSE if active == DRAFT else Attr.BOLD)
        ui.fill(left, 0, 1, h - 1, "│", fg=self.divider_color, bg=theme.bg)
        self.picker.draw(ui, *search.area, focused=active == FILTER, theme=theme)
        self.draft.draw(ui, *body.area, focused=active == DRAFT, theme=theme)
        assert owner is not None  # The visible layout always includes enabled controls.
        available = w - 19  # Leave the two draft buttons and a blank cell.
        short = "  Tab  Esc cancel"
        full = "   Tab switch   Esc cancel"
        if owner == FILTER:
            action = self.filter_action(available - len(short))
        else:
            action = {DRAFT: "Ctrl+S print", CLEAR: "Enter clear", PRINT: "Enter print"}[owner]
        navigation = full if len(action) + len(full) <= available else short
        hint = (action + navigation).lstrip()
        status = self.submission_state
        if status is SubmissionState.REJECTED:
            self.review_available = True
            hint = "Edit rejected. F2 keep draft"
        elif status is SubmissionState.PENDING_PASTE:
            hint = "Waiting for paste"
        text(0, h - 1, hint, fg=self.hint_color, max_width=available)
        button(clear, "Clear")
        button(output, "Print")

    def dialog(self, opened: bool) -> Action:
        if not opened and self.suspended in (KEEP, DISCARD):
            # Esc can dismiss the dialog while all regions are hidden.
            self.suspended = CLEAR
        self.confirming = opened
        return self.retire()

    def retire(self) -> Action:
        # Retire the old buttons now. Esc and Ctrl+S bypass the router,
        # so also guard the handler until the next draw.
        self.pending = True
        try:
            self.focus.invalidate()
        except NotImplementedError:
            self.reset_regions = True
        return Action.REDRAW

    def on_event(self, event: Event) -> Optional[Action]:
        if isinstance(event, FocusEvent):
            if self.window_focused == event.focused:
                return None
            self.window_focused = event.focused
            if not event.focused:
                self.focus.route(event)  # Cancel held buttons on older libraries too.
                if self.focus.current == FILTER:
                    self.picker.handle(event)
                else:
                    self.edit(event)
            # A resize can repaint an inactive window. Wait for a fresh
            # foreground frame before accepting shortcuts or routed input.
            return self.retire()
        if not self.window_focused or self.pending:
            return None
        if event == KeyEvent("escape"):
            return self.dialog(False) if self.confirming else Action.QUIT
        if not self.confirming and event == KeyEvent("char", "s", ctrl=True):
            return self.submit()
        if self.review_available and event == KeyEvent("f2"):
            if self.legacy_state is SubmissionState.REJECTED:
                self.legacy_state = SubmissionState.READY
            elif self.legacy_state is None and self.draft.submission_state is SubmissionState.REJECTED:
                if not self.draft.acknowledge_rejection():
                    return None
            elif not self.rejected_character:
                return None
            self.rejected_character = False
            # Show the reviewed draft again before accepting a print command.
            return self.retire()

        old, held = self.focus.current, self.focus.pressed
        route = self.focus.route(event)
        confirmed = self.focus.confirmed
        if old == DRAFT and route.focused != old:
            self.draft.handle(FocusEvent(False))  # End a drag, even before repaint.
        target = route.target
        result: Optional[Union[Choice, Edit]]
        if target == FILTER:
            result = self.picker.handle(event)
            if result == Choice.CHOSEN:
                selected = self.picker.selected
                assert selected is not None  # Choice.CHOSEN identifies an original row.
                # A snippet is one user edit, including when it exceeds capacity.
                result = self.edit(PasteEvent(SNIPPETS[selected][1].encode()))
                self.focus.set(DRAFT)
        elif target == DRAFT:
            result = self.edit(event)
        else:
            if confirmed == PRINT:
                return self.submit()
            if confirmed in (CLEAR, KEEP, DISCARD):
                if confirmed == DISCARD:
                    self.draft.text = ""
                    self.rejected_character = False
                    if self.legacy_state is not None:
                        self.legacy_state = SubmissionState.READY
                return self.dialog(confirmed == CLEAR)
            result = None
        if (old != route.focused or held != self.focus.pressed
                or result not in (None, Choice.IGNORED, Edit.IGNORED)):
            return Action.REDRAW
        return None


def emit(text: str) -> None:
    # Keep the same UTF-8 as the terminal frame, even with a legacy stdout encoding.
    _example_write(text.encode("utf-8") + b"\n")


def dimension(value: str) -> int:
    if not value.isascii() or not value.isdecimal():
        raise ValueError("Expected a decimal dimension")
    return int(value)


def main(argv: Optional[list[str]] = None) -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--snapshot", action="append", nargs="*", type=dimension, metavar=("COLS", "ROWS"),
                        help="print a plain preview, optionally sized COLS ROWS (default 76 x 10)")
    output.add_argument("-i", "--interactive", action="store_true",
                        help="edit on the attached terminal even when stdin or stdout is redirected")
    parser.add_argument("--filter", default="", help="initial snippet filter")
    parser.add_argument("--theme", choices=THEMES, help="use Dusk or a high-contrast dark or light palette")
    args = parser.parse_args(argv)
    if args.snapshot and (len(args.snapshot) != 1 or len(args.snapshot[0]) not in (0, 2)):
        parser.error("Use --snapshot or --snapshot COLS ROWS once")
    width, height = (args.snapshot and args.snapshot[0]) or (76, 10)
    if not (1 <= width <= 256 and 1 <= height <= 128):
        parser.error("Preview size must be 1..256 columns and 1..128 rows")
    labels = [title for title, _ in SNIPPETS]
    with Picker(labels) as picker, TextArea() as draft, Focus(6) as focus:
        composer = Composer(picker, draft, focus, theme=THEMES.get(args.theme))
        if args.filter and picker.handle(PasteEvent(args.filter.encode())) is Choice.REJECTED:
            parser.error("Use a single filter line up to 1024 UTF-8 bytes")
        redirected = not _example_tty()
        if args.snapshot or (redirected and not args.interactive):
            with TestScreen(width, height, composer.draw, composer.on_event) as scene:
                emit(scene.snapshot())
            return
        with App(mouse=True, controlling_tty=redirected, handle_signals="cli",
                 focused_input=composer.legacy_state is None) as app:
            app.run(composer.draw, composer.on_event)
        if app.termination_signal is not None:
            raise SystemExit(128 + app.termination_signal)
        if composer.output is not None:
            emit(composer.output)


if __name__ == "__main__":
    _example_cli(main)
