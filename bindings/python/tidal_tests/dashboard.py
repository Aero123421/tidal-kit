"""Exercise the live AsyncUI callbacks without a terminal, disk reads or timers."""
from contextlib import ExitStack
import unittest

from async_dashboard import build
from tidal import Action, TestScreen


class TestAsyncDashboard(unittest.TestCase):
    def test_updates_during_resize(self) -> None:
        readings = iter(("12 GiB free", "9 GiB free"))
        with ExitStack() as resources:
            ui = build(resources)
            receive = ui.on_update
            assert receive is not None
            with TestScreen(32, 2, ui.draw, ui.on_event, on_tick=ui.on_tick,
                            on_wake=lambda: receive(next(readings))) as screen:
                self.assertIn("Waiting for a reading", screen.snapshot())
                self.assertEqual(screen.wake(), Action.REDRAW)
                self.assertIn("12 GiB free", screen.snapshot())
                screen.resize(5, 1)
                screen.wake()
                screen.assert_snapshot("9 GiB")
                screen.resize(32, 2)
                self.assertIn("9 GiB free", screen.snapshot())
                self.assertEqual(screen.feed(b"q"), Action.QUIT)
