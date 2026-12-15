"""Run python -m unittest test_snippets to exercise the editor without a TTY."""
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import BytesIO, StringIO, TextIOWrapper

from snippets import Composer, SNIPPETS, main
from tidal import Action, Attr, Focus, FocusEvent, Picker, TestScreen, TextArea


def preview(*args: str) -> str:
    data = BytesIO()
    with TextIOWrapper(data) as output, redirect_stdout(output):
        main(list(args))
        return data.getvalue().decode("utf-8")


class ComposerTest(unittest.TestCase):
    def test_snapshot_sizes(self) -> None:
        default = preview("--snapshot")
        self.assertEqual(default, preview("--snapshot", "76", "10"))
        self.assertEqual(default, preview())
        self.assertEqual(preview("--snapshot", "1", "1"), "E\n")
        self.assertEqual(preview("--snapshot", "8", "2"), "48x6    \nEsc     \n")
        wide = preview("--theme", "light", "--snapshot", "256", "128", "--filter", "meeting").splitlines()
        self.assertEqual((len(wide), len(wide[0])), (128, 256))
        self.assertIn("> Meeting notes", wide[2])

    def test_invalid_snapshot_sizes(self) -> None:
        for args in ("1", "1 2 3", "0 2", "2 0", "257 1", "1 129", "+1 1", "1_0 1", "1 ２", "--snapshot", "-i"):
            with self.subTest(args=args), redirect_stderr(StringIO()), self.assertRaises(SystemExit) as error:
                preview("--snapshot", *args.split())
            self.assertEqual(error.exception.code, 2)

    def test_print_requires_visible_editor(self) -> None:
        with Picker(["one"]) as picker, TextArea() as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(16, 1, editor.draw, editor.on_event) as screen:
                self.assertIn("48x6  Esc", screen.snapshot())
                screen.feed(b"\x13")
                self.assertFalse(screen.done)
                screen.resize(64, 8)
                screen.feed(b"\told")
                screen.resize(30, 5)
                screen.feed(b"NEW\x13")
                self.assertFalse(screen.done)
                self.assertFalse(editor.saved)
                self.assertEqual(draft.text, "old")
                screen.resize(64, 8)
                self.assertEqual(screen.feed(b"NEW\x13"), Action.QUIT)
                self.assertEqual(editor.output, "oldNEW")

    def test_partial_character_input_needs_review_before_print(self) -> None:
        with Picker(["one"]) as picker, TextArea("old", max_bytes=4) as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(48, 6, editor.draw, editor.on_event) as screen:
                screen.feed(b"\t" + "海Z".encode() + b"\x1bOQ\x13")
                self.assertFalse(editor.saved)
                self.assertEqual(draft.text, "oldZ")
                self.assertIn("Edit rejected. F2 keep draft", screen.snapshot())
                screen.feed(b"\t\t\r")  # Print button
                self.assertFalse(screen.done)
                screen.feed(b"\x1bOQ\x13")
                self.assertFalse(screen.done)
                self.assertNotIn("Edit rejected", screen.snapshot())
                self.assertEqual(screen.feed(b"\x13"), Action.QUIT)
                self.assertEqual(editor.output, "oldZ")

    def test_rejected_character_can_be_corrected_by_deleting(self) -> None:
        with Picker(["one"]) as picker, TextArea("old", max_bytes=4) as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event) as screen:
                screen.feed(b"\t" + "海Z".encode() + b"\x13")
                self.assertFalse(screen.done)
                screen.feed(b"\x7f\x7f\x7f")
                screen.feed(b"\x1b[200~" + "海".encode() + b"\x1b[201~\x13")
                self.assertEqual(editor.output, "o海")

    def test_rejected_draft_needs_review_then_a_separate_print(self) -> None:
        with Picker(["one"]) as picker, TextArea("old", max_bytes=3) as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(48, 6, editor.draw, editor.on_event) as screen:
                screen.feed(b"\t\x1b[200~x\x1b[201~\x1bOQ\x13")  # F2 before the warning
                screen.feed(b"\x1b[D\t\t\r")
                self.assertIn("Edit rejected. F2 keep draft", screen.snapshot())
                self.assertFalse(screen.done)
                self.assertFalse(editor.saved)
                screen.feed(b"\x1bOQ\x13")  # F2 and Ctrl+S before redraw
                self.assertFalse(screen.done)
                self.assertNotIn("Edit rejected", screen.snapshot())
                self.assertEqual(screen.feed(b"\r"), Action.QUIT)
                self.assertEqual(editor.output, "old")

    def test_snippet_overflow_recovery_and_empty_submission(self) -> None:
        with Picker(["one"]) as picker, TextArea(max_bytes=1) as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event) as screen:
                screen.feed(b"\r\x13")
                self.assertFalse(screen.done)
                self.assertIn("Edit rejected", screen.snapshot())
                self.assertEqual(screen.feed(b"a\x7f\x13"), Action.QUIT)
                self.assertEqual(editor.output, "")

    def test_interrupted_paste_blocks_print_after_foreground_draw(self) -> None:
        with Picker(["one"]) as picker, TextArea("notes") as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event, focused_input=True) as screen:
                screen.feed(b"\t\x1b[200~old")
                screen.send(FocusEvent(False))
                screen.send(FocusEvent(True))
                screen.feed(b"tail\x1b[201~\x13")
                self.assertFalse(screen.done)
                self.assertIn("Edit rejected", screen.snapshot())
                self.assertEqual(screen.feed(b"\x1b[200~new\x1b[201~\x13"), Action.QUIT)
                self.assertEqual(editor.output, "notesnew")

    def test_modal_transition_retires_buttons_and_guards_shortcuts(self) -> None:
        titles = [title for title, _ in SNIPPETS]
        with Picker(titles) as picker, TextArea("unsaved") as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(76, 10, editor.draw, editor.on_event) as screen:
                screen.feed(b"\t\t\r")
                self.assertTrue(editor.confirming)
                # Keep dismisses the dialog. Tab, Enter and Ctrl+S arrive
                # before the new layout and must neither discard nor print.
                screen.feed(b"\r\t\r\x13")
                self.assertFalse(screen.done)
                self.assertFalse(editor.saved)
                self.assertEqual(draft.text, "unsaved")
                self.assertIn("> Clear", screen.snapshot())
                screen.feed(b"\r")
                screen.feed(b"\t\r")
                self.assertEqual(draft.text, "")

    def test_blur_hides_focus_and_restores_filter_and_draft(self) -> None:
        with Picker(["one", "two"]) as picker, TextArea("notes") as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event) as screen:
                screen.feed(b"\x1b[B")
                for x in (0, 29):
                    if x:
                        screen.feed(b"\t")
                    owner, anchor = focus.current, screen.text_cursor
                    self.assertIsNotNone(anchor)
                    screen.send(FocusEvent(False))
                    screen.resize(66, 9)
                    self.assertIsNone(screen.text_cursor)
                    header = screen.cell_at(x, 0)
                    assert header is not None
                    self.assertFalse(header.attrs & Attr.REVERSE)
                    self.assertEqual(picker.selected, 1)
                    screen.send(FocusEvent(True))
                    self.assertEqual(focus.current, owner)
                    self.assertEqual(screen.text_cursor, anchor)
                    header = screen.cell_at(x, 0)
                    assert header is not None
                    self.assertTrue(header.attrs & Attr.REVERSE)

    def test_ignore_background_input_until_foreground_draw(self) -> None:
        with Picker([title for title, _ in SNIPPETS]) as picker, TextArea("notes") as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event) as screen:
                screen.feed(b"\x1b[O\t\x1b[200~old\x1b[201~")
                screen.resize(76, 10)
                screen.feed(b"\t\t\t\r\x13")
                screen.feed(b"\x1b[I\x13")
                self.assertFalse(screen.done)
                self.assertFalse(editor.saved)
                self.assertEqual((draft.text, picker.query), ("notes", ""))
                screen.feed(b"\t\x1b[200~before")
                screen.send(FocusEvent(False))
                screen.send(FocusEvent(True))
                screen.feed(b"\x1b[201~")
                self.assertEqual(draft.text, "notes")
                screen.feed(b"\x1b[200~new\x1b[201~")
                self.assertEqual(draft.text, "notesnew")
                self.assertEqual(screen.feed(b"\x13"), Action.QUIT)
                self.assertTrue(editor.saved)

    def test_focus_change_cancels_print_press_and_preserves_dialog(self) -> None:
        with Picker(["one"]) as picker, TextArea("notes") as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event) as screen:
                screen.feed(b"\x1b[<0;57;8M")
                self.assertIsNotNone(focus.pressed)
                screen.feed(b"\x1b[O")
                self.assertNotIn("* Print", screen.snapshot())
                self.assertNotIn("> Print", screen.snapshot())
                screen.feed(b"\x1b[I")
                self.assertIn("> Print", screen.snapshot())
                screen.feed(b"\x1b[<0;57;8m")
                self.assertFalse(editor.saved)
                self.assertFalse(screen.done)
                screen.feed(b"\x1b[Z\r\x1b[O")
                self.assertTrue(editor.confirming)
                self.assertNotIn("> Keep editing", screen.snapshot())
                screen.feed(b"\t\r\x13\x1b[I")
                self.assertIn("> Keep editing", screen.snapshot())
                self.assertTrue(editor.confirming)
                self.assertEqual(draft.text, "notes")
                screen.feed(b"\r")
                self.assertFalse(editor.confirming)
                self.assertEqual(draft.text, "notes")

    def test_empty_filter_offers_recovery_without_touching_the_draft(self) -> None:
        for width, height in ((48, 6), (54, 7), (55, 7), (76, 10)):
            with self.subTest(width=width), Picker([title for title, _ in SNIPPETS]) as picker, \
                    TextArea("Draft") as draft, Focus(6) as focus:
                editor = Composer(picker, draft, focus)
                with TestScreen(width, height, editor.draw, editor.on_event) as screen:
                    screen.feed(b"meetingx")
                    self.assertIn("No matches", screen.snapshot())
                    footer = screen.snapshot().splitlines()[-1]
                    self.assertNotIn("Enter insert", footer)
                    self.assertIn("Ctrl+U Reset filter" if width >= 55 else "Ctrl+U Reset ", footer)
                    self.assertIn("Esc cancel", footer)
                    self.assertIn("Clear", footer)
                    screen.feed(b"\r")
                    self.assertEqual(draft.text, "Draft")
                    screen.feed(b"\x15")
                    self.assertIn("Enter insert", screen.snapshot().splitlines()[-1])
                    self.assertEqual((picker.query, draft.text), ("", "Draft"))
                    screen.feed(b"meeting\r")
                    self.assertIn("Decisions:", draft.text)
                    self.assertIn("Draft", draft.text)

    def test_filter_insert_and_print(self) -> None:
        titles = [title for title, _ in SNIPPETS]
        with Picker(titles) as picker, TextArea() as draft, Focus(6) as focus:
            editor = Composer(picker, draft, focus)
            with TestScreen(64, 8, editor.draw, editor.on_event) as screen:
                screen.feed(b"meeting\r")  # Filter, then Enter inserts the selection
                self.assertIn("Decisions:", screen.snapshot())
                screen.resize(30, 5)
                self.assertIn("Resize to 48 x 6", screen.snapshot())
                screen.resize(64, 8)
                self.assertIn("Next meeting:", screen.snapshot())
                self.assertEqual(screen.feed(b"\x13"), Action.QUIT)  # Ctrl+S
                self.assertTrue(editor.saved)
                self.assertEqual(draft.text, "Decisions:\nOwners:\nNext meeting:\n")


if __name__ == "__main__":
    unittest.main()
