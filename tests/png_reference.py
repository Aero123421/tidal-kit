"""Independent reader for the RGB24 PNG subset emitted by Tidal Kit."""
import struct
import zlib

PNG = b"\x89PNG\r\n\x1a\n"


def decode_rgb(data: bytes, width: int, height: int) -> bytes:
    """Check every chunk and the complete zlib stream, then return packed RGB."""
    if not data.startswith(PNG):
        raise AssertionError("Missing PNG signature")
    offset, chunks = len(PNG), []
    while offset < len(data):
        if len(data) - offset < 12:
            raise AssertionError("Truncated PNG chunk")
        size, name = struct.unpack_from(">I4s", data, offset)
        end = offset + 8 + size
        if end + 4 > len(data) or struct.unpack_from(">I", data, end)[0] != zlib.crc32(data[offset + 4:end]):
            raise AssertionError(f"Invalid length or CRC in {name!r}")
        chunks.append((name, data[offset + 8:end]))
        offset = end + 4

    header = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    if len(chunks) < 3 or chunks[0] != (b"IHDR", header) or chunks[-1] != (b"IEND", b""):
        raise AssertionError(f"Expected a complete {width}×{height} RGB8 PNG")
    if any(name != b"IDAT" for name, _ in chunks[1:-1]):
        raise AssertionError("Unexpected chunk between IHDR and IEND")

    stride = 1 + width * 3
    decoder = zlib.decompressobj()
    try:
        rows = decoder.decompress(b"".join(body for _, body in chunks[1:-1]), stride * height + 1)
    except zlib.error as error:
        raise AssertionError("Invalid PNG zlib stream") from error
    if not decoder.eof or decoder.unused_data or len(rows) != stride * height:
        raise AssertionError("Invalid PNG stream length or trailing data")
    rgb = bytearray()
    above = bytes(stride - 1)
    for i in range(0, len(rows), stride):
        line = rows[i + 1:i + stride]
        if rows[i] == 2:  # Up
            line = bytes((value + prev) & 255 for value, prev in zip(line, above))
        elif rows[i]:
            raise AssertionError(f"Unexpected RGB filter {rows[i]}")
        rgb.extend(line)
        above = line
    return bytes(rgb)
