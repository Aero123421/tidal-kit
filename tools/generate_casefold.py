"""Rebuild the table in src/casefold.zig from a local Unicode 17.0.0 CaseFolding.txt."""

import argparse
import hashlib
from pathlib import Path

SOURCE = "https://www.unicode.org/Public/17.0.0/ucd/CaseFolding.txt"
SHA256 = "ff8d8fefbf123574205085d6714c36149eb946d717a0c585c27f0f4ef58c4183"
OUTPUT = Path(__file__).resolve().parents[1] / "src" / "casefold.zig"


def generate(data):
    if hashlib.sha256(data).hexdigest() != SHA256:
        raise SystemExit(f"Expected the unmodified file from {SOURCE}")
    mappings = {}
    for line in data.decode("utf-8").splitlines():
        fields = [x.strip() for x in line.partition("#")[0].split(";")]
        if len(fields) >= 3 and fields[1] in ("C", "S"):
            mappings[int(fields[0], 16)] = int(fields[2], 16)

    # Combine consecutive or alternating cases with a shared offset.
    ranges = []
    for cp, folded in sorted(mappings.items()):
        if ranges:
            start, end, stride, delta = ranges[-1]
            gap = cp - end
            if gap in (1, 2) and (start == end or gap == stride) and folded - cp == delta:
                ranges[-1] = (start, cp, gap, delta)
                continue
        ranges.append((cp, cp, 1, folded - cp))

    expanded = {cp: cp + delta for start, end, stride, delta in ranges
                for cp in range(start, end + 1, stride)}
    if expanded != mappings or len(mappings) != 1512:
        raise SystemExit("Case folding range verification failed")
    # foldScalar lowercases ASCII directly. Query.init only switches to
    # mixed mode for K/S, so also check every fold crossing that boundary.
    ascii_pairs = {a: b for a, b in mappings.items() if a < 128 or b < 128}
    expected = {cp: cp + 32 for cp in range(ord("A"), ord("Z") + 1)}
    expected.update({0x017F: ord("s"), 0x212A: ord("k")})
    if ascii_pairs != expected:
        raise SystemExit("Review the ASCII shortcut in Query.init")
    entries = [".{0x%04x,0x%04x,%d,%d}," % r for r in ranges]
    return "".join("    " + " ".join(entries[i:i+4]) + "\n" for i in range(0, len(entries), 4))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help=SOURCE)
    parser.add_argument("--check", action="store_true", help="fail if regeneration would change the table")
    args = parser.parse_args()
    current = OUTPUT.read_text(encoding="utf-8")
    prefix, rest = current.split("const ranges = [_]Range{\n")
    _, suffix = rest.split("};\n// zig fmt: on", 1)
    expected = prefix + "const ranges = [_]Range{\n" + generate(args.source.read_bytes()) + "};\n// zig fmt: on" + suffix
    if args.check:
        if expected != current:
            raise SystemExit("Stale case fold table")
    else:
        OUTPUT.write_text(expected, encoding="utf-8")


if __name__ == "__main__":
    main()
