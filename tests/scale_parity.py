"""Plot irregular timestamps, preserve missing samples and reverse a log axis."""
import math
from pathlib import Path
import sys

from control_clients import ROOT, compare

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Scale


def python_client(library):
    x = Scale(1750000000, 1750000100, 0, 600, library=library)
    y = Scale(1, 10000, 80, 0, kind="log", library=library)
    gaps = [0, 1, 10, 100, 1000, 10000, 10001, math.nan]
    positions = y.project_many(gaps)
    records = {
        "irregular": [x.project(1750000001), x.project(1750000010), x.invert(60)],
        "project": positions,
        "invert": y.invert_many(positions),
        "ticks": Scale(100, 1, 0, 100, kind="log", library=library).ticks(7),
    }
    for key, values in records.items():
        nums = tuple(-1 if math.isnan(v) else round(v) for v in values)
        if nums != EXPECTED[key]:
            raise AssertionError(f"Python {key} {nums} != {EXPECTED[key]}")
        yield ",".join(map(str, nums)).encode()


# Use device coordinates as the common comparison unit. The core separately
# tests floating-point accuracy and monotonicity on extreme intervals.
EXPECTED = {
    "irregular": (6, 60, 1750000010),
    "project": (-1, 80, 60, 40, 20, 0, -1, -1),
    "invert": (-1, 1, 10, 100, 1000, 10000, -1, -1),
    "ticks": (100, 50, 20, 10, 5, 2, 1),
}


if __name__ == "__main__":
    compare(Path(__file__).with_suffix(""), python_client, EXPECTED, cpp=True)
    print("PASS scale projection, gaps, inversion and ticks in eight clients")
