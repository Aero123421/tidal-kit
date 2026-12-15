"""Run python3 bindings/python/test_tidal.py from the repository root."""
import sys
import unittest
from pathlib import Path

if __name__ == "__main__" and sys.flags.isolated:
    # The offline wheel check uses -I. Import the installed binding before
    # adding the source directory so a broken install cannot fall back to it.
    import tidal
    sys.path.append(str(Path(__file__).resolve().parent))

# Expose each case exactly once to both unittest discovery and direct selectors.
from tidal_tests.app import TestApp, TestMotion
from tidal_tests.charts import TestScale, TestTrace, TestPixelTrace, TestPaneMap, TestGesture
from tidal_tests.dashboard import TestAsyncDashboard
from tidal_tests.documents import TestDocument, TestReview, TestSearch, TestDataGrid
from tidal_tests.editing import TestGraphemes, TestField, TestTextAreaSubmission, TestTextAreaWrap
from tidal_tests.focus import TestFocus
from tidal_tests.layout import (
    TestArrange, TestFlow, TestDesignSystem, TestSplit, TestTiles, TestPopup, TestFormRow,
    TestHints, TestHintBar, TestHintGuide, TestSlider,
)
from tidal_tests.pickers import TestPick, TestPickTerminal, TestMultiPicker
from tidal_tests.pixels import (
    TestPixels, TestGradient, TestVectorPath, TestImageViewport, TestCellImages,
)
from tidal_tests.rendering import (
    TestTidal, TestCanvas, TestLayer, TestCells, TestStyle, TestTheme,
)
from tidal_tests.widgets import TestWidgets


if __name__ == "__main__":
    unittest.main()
