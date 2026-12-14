"""Run python -m unittest test_snippets to exercise the editor without a TTY."""
import unittest

from snippets import Composer, SNIPPETS
from tidal import Action, Focus, Picker, TestScreen, TextArea


class ComposerTest(unittest.TestCase):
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
