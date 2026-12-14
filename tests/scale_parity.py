"""Plot irregular timestamps, preserve missing samples and reverse a log axis."""
import math
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from control_clients import ROOT, compare

sys.path.insert(0, str(ROOT / "bindings/python"))
from tidal import Scale


def python_client(library):
    x = Scale(1750000000, 1750000100, 0, 600, library=library)
    y = Scale(1, 10000, 80, 0, kind="log", library=library)
    gaps = [0, 1, 10, 100, 1000, 10000, 10001, math.nan]
    positions = y.project_many(gaps)
    time = Scale(1, 5, 8, 0, library=library)
    xs = [0, 1, 1, 1, 1, 1, 1, 1, 2, 3, 4, 5, 5, 6]
    ys = [2, 100, 1000, 10, 100, 0, 1, 10, 1, 1e5, 100, math.nan, 1, 3]
    records = {
        "irregular": [x.project(1750000001), x.project(1750000010), x.invert(60)],
        "project": positions,
        "invert": y.invert_many(positions),
        "ticks": Scale(100, 1, 0, 100, kind="log", library=library).ticks(7),
        "nearest": [time.nearest(xs, at) for at in (7, 4, 0)],
        "series": [v for pt in time.points(y, xs, ys)
                   for v in (pt.index, pt.x, pt.y, pt.move)],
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
    "nearest": (1, 9, 11),
    "series": (1, 8, 40, 1,  2, 8, 20, 0,  6, 8, 80, 1,  7, 8, 60, 0,
               8, 6, 80, 0,  10, 2, 40, 1,  12, 0, 80, 1),
}


if __name__ == "__main__":
    compare(Path(__file__).with_suffix(""), python_client, EXPECTED, cpp=True)
    print("PASS axes, irregular series, gaps, extrema and picking in eight clients")
