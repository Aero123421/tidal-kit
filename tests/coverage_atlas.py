"""Exercise the atlas generator without requiring Pillow or installing fonts."""
from contextlib import redirect_stderr, redirect_stdout
import importlib.util
import io
from itertools import product
from pathlib import Path
import struct
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import MagicMock, patch

SCRIPT = Path(__file__).resolve().parents[1] / "src/fonts/coverage.py"
spec = importlib.util.spec_from_file_location("tidal_coverage", SCRIPT)
coverage = importlib.util.module_from_spec(spec)
sys.dont_write_bytecode = True
spec.loader.exec_module(coverage)


class Mask(bytes):
    def __new__(cls, w, h, data):
        mask = super().__new__(cls, data)
        mask.size = w, h
        return mask


INK = Mask(3, 2, b"\xff\x80\x00\x00\x40\xff")


class Face:
    def getmask2(self, char, *, mode, anchor):
        assert (mode, anchor) == ("L", "ls")
        if char == "\u00a0":
            return Mask(5, 0, b""), (0, 0)
        return INK, (-1, -12)

    def getlength(self, char):
        return 8.25


class Atlas(unittest.TestCase):
    def setUp(self):
        temp = TemporaryDirectory(prefix="tidal atlas ")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.out = self.root / "labels.tka"
        self.font = self.root / "fixture.ttc"

    def generate(self, *args):
        with redirect_stdout(io.StringIO()):
            coverage.main(["--font", str(self.font), "--out", str(self.out), *args])

    def reject(self, msg, *args):
        stderr = io.StringIO()
        with redirect_stderr(stderr), self.assertRaises(SystemExit) as raised:
            self.generate(*args)
        self.assertEqual(raised.exception.code, 2)
        self.assertIn(msg, stderr.getvalue())

    @patch.object(coverage, "load_font", return_value=Face())
    def test_single_mask(self, load):
        self.generate("--index", "2", "--size", "16", "--chars", "A海海")
        load.assert_called_once_with(self.font, 16, 2)
        self.assertEqual(self.out.read_bytes(), bytes.fromhex(
            "544b4131 0000 0100 776d0000 1c000000 0300 0200 ffff 0200 1002 1000 ff80000040ff"))
        self.assertEqual(list(self.root.iterdir()), [self.out])

    @patch.object(coverage, "load_font", return_value=Face())
    def test_sizes_scalars_and_empty_masks(self, load):
        text = self.root / "labels.txt"
        text.write_text("海\nA\u00a0\U0010ffff海\x9f", encoding="utf-8")
        self.generate("--file", str(text), "--size", "256", "--size", "1", "--size", "256")
        self.assertEqual(load.call_count, 2)
        data = self.out.read_bytes()
        self.assertEqual(data[:8], b"TKA1\0\0\x06\0")
        offset = 128
        for i, (size, cp) in enumerate(product((1, 256), (160, 0x6D77, 0x10FFFF))):
            record = struct.unpack_from("<IIHHhhHH", data, 8 + i * 20)
            if cp == 160:
                self.assertEqual(record, (cp, offset, 5, 0, 0, round(size * .864), 528, size))
            else:
                self.assertEqual(record, (cp, offset, 3, 2, -1, round(size * .864 - 12), 528, size))
                offset += 6
        self.assertEqual(data[128:], INK * 4)

    @patch.object(coverage, "load_font", return_value=Face())
    def test_zig_sidecar_and_default_size(self, load):
        self.out = self.out.with_suffix(".zig")
        self.reject(".tka", "--size", "16", "--size", "24", "--chars", "海")
        self.generate("--chars", "海")
        load.assert_called_once_with(self.font, 20, 0)
        self.assertEqual(self.out.with_suffix(".bin").read_bytes(), INK)
        source = self.out.read_text(encoding="utf-8")
        for item in ('@embedFile("labels.bin")', '.size = 20', '.scalar = 0x6d77',
                     'pixels[0..6]', '.left = -1', '.top = 5', '.advance = 8.25'):
            self.assertIn(item, source)

    def test_no_overwrite_and_rollback(self):
        zig, binary = self.out.with_suffix(".zig"), self.out.with_suffix(".bin")
        for path in (self.out, binary, zig):
            path.write_bytes(b"mine")
            self.out = path if path.suffix == ".tka" else zig
            self.reject("already exists", "--chars", "海")
            self.assertEqual(list(self.root.iterdir()), [path])
            self.assertEqual(path.read_bytes(), b"mine")
            path.unlink()
        # Another writer has created the source since the preflight check.
        zig.write_bytes(b"other")
        with self.assertRaises(FileExistsError):
            coverage.write_new({binary: INK, zig: b"ours"})
        self.assertEqual(zig.read_bytes(), b"other")
        self.assertFalse(binary.exists())

    def test_bad_inputs_fail_before_rendering(self):
        with patch.object(coverage, "load_font") as load:
            self.reject("1 to 256", "--size", "0", "--chars", "海")
            self.reject("1 to 256", "--size", "257", "--chars", "海")
            self.reject("face index", "--index", "-1", "--chars", "海")
            self.reject("U+00A0", "--chars", "ASCII\x9f")
            self.reject("scalar", "--chars", "\ud800")
            many = "".join(map(chr, range(160, 160 + 4097)))
            self.reject("8,192", "--size", "8", "--size", "9", "--chars", many)
            text = self.root / "bad.txt"
            text.write_bytes(b"\xff")
            self.reject("utf-8", "--file", str(text))
            with text.open("wb") as stream:
                stream.truncate(4 * 1024 * 1024 + 1)
            self.reject("4 MiB", "--file", str(text))
            load.assert_not_called()
        self.assertFalse(self.out.exists())

    @patch.object(coverage, "load_font")
    def test_mask_and_total_size_limits(self, load):
        face = load.return_value
        face.getmask2.return_value = INK, (-513, 0)
        face.getlength.return_value = 8.25
        self.reject("mask limit", "--chars", "海")
        face.getmask2.return_value = INK, (0, 0)
        for advance in (-1, 513, float("nan")):
            face.getlength.return_value = advance
            self.reject("mask limit", "--chars", "海")
        # Exactly 16 MiB of masks would exceed the limit once the directory is included.
        face.getlength.return_value = 512
        face.getmask2.return_value = Mask(512, 512, bytes(512 * 512)), (0, 0)
        self.reject("16 MiB", "--chars", "".join(map(chr, range(160, 224))))
        self.assertFalse(self.out.exists())

    def test_missing_pillow(self):
        with patch.dict(sys.modules, {"PIL": None}):
            self.reject("Install Pillow", "--chars", "海")
        self.assertFalse(self.out.exists())

    @patch.object(coverage, "load_font", return_value=Face())
    def test_strict_checks_one_cmap_before_rendering(self, load):
        ttlib = MagicMock()
        font = ttlib.TTFont.return_value.__enter__.return_value
        with patch.dict(sys.modules, {"fontTools.ttLib": ttlib}):
            font.getBestCmap.return_value = {ord("海"): "ocean", ord("月"): ".notdef"}
            self.reject("U+6708, U+1F30A", "--strict", "--chars", "海月🌊月")
            font.getBestCmap.return_value = None
            self.reject("No usable Unicode cmap", "--strict", "--chars", "海")
            ttlib.TTFont.side_effect = ValueError("invalid collection index")
            self.reject("Cannot read Unicode cmap", "--strict", "--index", "99", "--chars", "海")
            load.assert_not_called()
            self.assertFalse(self.out.exists())
            ttlib.reset_mock(side_effect=True)
            font.getBestCmap.return_value = {ord("海"): "ocean", 160: "space"}
            self.generate("--strict", "--index", "2", "--size", "16", "--size", "24",
                          "--chars", "A海\u00a0")
            ttlib.TTFont.assert_called_once_with(self.font, fontNumber=2, lazy=True)
            font.getBestCmap.assert_called_once_with()
            self.assertEqual(load.call_count, 2)

    @patch.object(coverage, "load_font", return_value=Face())
    def test_fonttools_only_required_for_strict(self, load):
        self.out = self.out.with_suffix(".zig")
        with patch.dict(sys.modules, {"fontTools.ttLib": None}):
            self.reject("Install fontTools", "--strict", "--chars", "海")
            load.assert_not_called()
            self.assertEqual(list(self.root.iterdir()), [])
            self.generate("--chars", "海")
            self.assertEqual(self.out.with_suffix(".bin").read_bytes(), INK)

    def test_strict_noto_collection_if_available(self):
        try:
            from fontTools.ttLib import TTFont
            from PIL import ImageFont
            font = ImageFont.truetype("NotoSansCJK-Regular.ttc", 16, index=1)
        except (ImportError, OSError):
            self.skipTest("Optional integration needs fontTools, Pillow and Noto Sans CJK")
        if not hasattr(font, "getlength") or not hasattr(TTFont, "getBestCmap"):
            self.skipTest("Optional integration needs Pillow 8+ and Unicode cmap support")
        self.font = Path(font.path)
        self.reject("U+10FFFF", "--strict", "--index", "1", "--chars", "海\U0010ffff")
        args = ("--index", "1", "--size", "16", "--size", "24", "--chars", "海月")
        self.generate("--strict", *args)
        data = self.out.read_bytes()
        self.out = self.root / "plain.tka"
        self.generate(*args)
        self.assertEqual(self.out.read_bytes(), data)

    def test_pillow_if_available(self):
        try:
            from PIL import ImageFont
            font = ImageFont.truetype("DejaVuSans.ttf", 16)
        except (ImportError, OSError):
            self.skipTest("Optional integration needs Pillow with FreeType and DejaVu Sans")
        if not hasattr(font, "getlength"):
            self.skipTest("Optional integration needs Pillow 8 or later")
        self.font = self.root / "DejaVuSans.ttf"
        self.reject("Cannot load font", "--chars", "Ж")
        self.font = Path(font.path)
        self.generate("--chars", "Ж", "--size", "16", "--size", "24")
        data = self.out.read_bytes()
        offset = 48
        for i, size in enumerate((16, 24)):
            self.out = self.root / f"labels{size}.zig"
            self.generate("--chars", "Ж", "--size", str(size))
            mask = self.out.with_suffix(".bin").read_bytes()
            self.assertTrue(any(mask))
            scalar, start, w, h, _, _, advance, px = struct.unpack_from("<IIHHhhHH", data, 8 + 20 * i)
            self.assertEqual((scalar, start, w * h, px), (ord("Ж"), offset, len(mask), size))
            self.assertEqual(data[offset:offset + len(mask)], mask)
            self.assertEqual(advance, round(font.font_variant(size=size).getlength("Ж") * 64))
            offset += len(mask)
        self.assertEqual(len(data), offset)


if __name__ == "__main__":
    unittest.main()
