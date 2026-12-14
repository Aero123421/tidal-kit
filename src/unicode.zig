//! Allocation-free, single-line terminal text policy. A glyph occupies one
//! or two columns. East Asian ambiguous characters use one column.
//!
//! This is a bounded approximation, not a full UAX #29 implementation:
//! each glyph holds a base plus three tokens. Selected emoji pairs and triples fit in
//! one token. Longer sequences split at the storage limit. Orphan marks
//! and joiners become U+FFFD.
//! Complex script shaping, emoji width and font fallback depend on the terminal.
const std = @import("std");
const replacement = 0xfffd;
const joiner = 0x200d;
const non_joiner = 0x200c;
// A tagged suffix preserves a validated ZWNJ without making a raw U+200C
// a permitted scalar or continuation in an arbitrary cell.
const non_joiner_token = 0x1b0000;

const max_glyph_scalars = 1 + 3 * 3;

/// Enough source bytes for any display glyph, including packed emoji.
/// Useful when looking across a streaming or formatting boundary.
pub const max_glyph_bytes = max_glyph_scalars * 4;

pub const Glyph = struct {
    cp: u21,
    /// Number of source bytes consumed, even for malformed text.
    len: usize,
    width: u2,
    /// Continuation tokens, zero-padded. Use expand() before encoding.
    extra: [3]u21 = .{ 0, 0, 0 },
};

const packed_join: u21 = 0x110000;
const packed_pair: u21 = 0x130000;
const suffixes = [_]u21{ joiner, 0xfe0f, 0x1f3fb, 0x1f3fc, 0x1f3fd, 0x1f3fe, 0x1f3ff };

inline fn pairStart(cp: u21) bool {
    return cp == 0xfe0f or tone(cp) or pictographic(cp);
}

// A second pairing pattern is needed for a chain such as 🧑🏾‍🤝‍🧑🏻.
// Store the suffix index above a 16-bit code. The pictographic table
// leaves 4000..4FFF free for the supplementary 1F000..1FFFF block.
fn packPair(first: u21, second: u21) ?u21 {
    if (first == joiner and pictographic(second)) return packed_join + second;
    if (!pairStart(first)) return null;
    const short = if (first >= 0x1f000) first - 0x1f000 + 0x4000 else first;
    for (suffixes, 0..) |suffix, i| {
        if (suffix == second) return packed_pair + (@as(u21, @intCast(i)) << 16) + short;
    }
    return null;
}

/// Legacy one- or two-scalar decoder. A triple yields U+FFFD.
/// Use expand() to preserve every supported emoji sequence.
/// A zero in the second slot means the token contains a single scalar.
pub fn unpack(token: u21) [2]u21 {
    if (token == non_joiner_token) return .{ non_joiner, 0 };
    if (token >= packed_pair) {
        const index = (token - packed_pair) >> 16;
        const short = token & 0xffff;
        const first = if (short >= 0x4000 and short <= 0x4fff) short - 0x4000 + 0x1f000 else short;
        if (index < suffixes.len and pairStart(first)) return .{ first, suffixes[index] };
    } else if (token >= packed_join and pictographic(token - packed_join)) {
        return .{ joiner, token - packed_join };
    }
    return .{ continuation(token), 0 };
}

// Seven suffix indices occupy 0x130000..0x19ffff. Reserve the next
// 21 tokens for fixed triples in couple and kiss sequences. None can
// introduce arbitrary control characters, even in hand-built cells.
const people = [_]u21{ '👨', '👩', '🧑' };
const first_tone = 0x1f3fb;
const tone_heart: u21 = 0x1a0000;
const variation_kiss = tone_heart + 5;
const person_tone = variation_kiss + 1;
// Emoji 15.1 introduced a final ZWJ, right arrow and variation selector
// after six scalars of a walking, running or kneeling sequence.
const facing_right: u21 = 0x1a0100;

/// Decode a continuation token. Skip zero padding after the final scalar.
pub fn expand(token: u21) [3]u21 {
    if (token == facing_right) return .{ joiner, 0x27a1, 0xfe0f };
    if (token >= tone_heart and token < variation_kiss)
        return .{ first_tone + (token - tone_heart), joiner, '❤' };
    if (token == variation_kiss) return .{ 0xfe0f, joiner, '💋' };
    if (token >= person_tone and token < person_tone + 5 * people.len) {
        const offset = token - person_tone;
        return .{ joiner, people[offset / 5], first_tone + offset % 5 };
    }
    const pair = unpack(token);
    return .{ pair[0], pair[1], 0 };
}

/// Some terminals advance separately for every pictograph in a ZWJ
/// sequence. A packed token may put the joiner in either of its first two slots.
pub fn hasJoiner(token: u21) bool {
    if (token < packed_join) return token == joiner;
    const parts = expand(token);
    return parts[0] == joiner or parts[1] == joiner;
}

const Unit = struct { cp: u21, len: usize };

/// Requires nonempty input. Invalid encodings consume one byte, never a
/// following byte that could start a new codepoint.
inline fn decode(bytes: []const u8) Unit {
    if (bytes[0] < 0x80) return .{ .cp = bytes[0], .len = 1 };
    const invalid: Unit = .{ .cp = replacement, .len = 1 };
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return invalid;
    if (len > bytes.len) return invalid;
    const cp = switch (len) {
        2 => std.unicode.utf8Decode2(bytes[0..2].*) catch return invalid,
        3 => @call(.always_inline, std.unicode.utf8Decode3, .{bytes[0..3].*}) catch return invalid,
        4 => std.unicode.utf8Decode4(bytes[0..4].*) catch return invalid,
        else => unreachable,
    };
    return .{ .cp = cp, .len = len };
}

fn regional(cp: u21) bool {
    return cp >= 0x1f1e6 and cp <= 0x1f1ff;
}

fn tone(cp: u21) bool {
    return cp >= 0x1f3fb and cp <= 0x1f3ff;
}

fn kanaVoice(cp: u21) bool {
    return cp == 0xff9e or cp == 0xff9f;
}

fn keyBase(cp: u21) bool {
    return cp == '#' or cp == '*' or (cp >= '0' and cp <= '9');
}

/// Unicode Extended_Pictographic property, used by emoji ZWJ sequences.
pub fn pictographic(cp: u21) bool {
    if (cp < 0xa9 or (cp > 0xae and cp < 0x203c) or
        (cp > 0x3299 and cp < 0x1f000) or cp > 0x1fffd) return false;
    return contains(&extended_pictographic, cp);
}

fn hangulVowel(cp: u21) bool {
    return cp >= 0x1161 and cp <= 0x1175;
}

fn hangulFinal(cp: u21) bool {
    return cp >= 0x11a8 and cp <= 0x11c2;
}

// Unicode §3.12. A modern syllable can arrive as L V [T] or LV T.
// Keep the original jamo and allow a final only immediately after LV.
fn hangulContinuation(g: Glyph, i: usize, cp: u21) bool {
    if (hangulVowel(cp)) return i == 0 and g.cp >= 0x1100 and g.cp <= 0x1112;
    if (!hangulFinal(cp)) return false;
    return switch (i) {
        0 => g.cp >= 0xac00 and g.cp <= 0xd7a3 and (g.cp - 0xac00) % 28 == 0,
        1 => hangulVowel(g.extra[0]),
        else => false,
    };
}

fn mark(cp: u21) bool {
    if (cp < 0x300 or
        (cp >= 0x2100 and cp < 0x2cef) or
        (cp >= 0x3041 and cp < 0x3099) or
        (cp >= 0x309b and cp < 0xa66f) or
        (cp >= 0x1f000 and cp < 0x40000)) return false;
    return contains(&marks, cp);
}

/// Narrow Mc signs which extend a grapheme. Attach them to the base so
/// clipping, changed vowels and changed consonants redraw atomically.
pub fn spacingMark(cp: u21) bool {
    if (cp < 0x903 or (cp >= 0x2000 and cp < 0xa800) or
        (cp >= 0xac00 and cp < 0x11000) or cp > 0x1d172) return false;
    return contains(&spacing_marks, cp);
}

// Arabic letters in the Arabic, Supplement and Extended-A/B blocks.
// Exclude punctuation, digits, tatweel and presentation-form ligatures.
fn arabicLetter(cp: u21) bool {
    return switch (cp) {
        0x620...0x63f, 0x641...0x64a, 0x66e...0x66f, 0x671...0x6d3, 0x6d5, 0x6ee...0x6ef, 0x6fa...0x6fc, 0x6ff => true,
        0x750...0x77f, 0x870...0x882, 0x886, 0x889...0x88d, 0x8a0...0x8c8 => true,
        else => false,
    };
}

/// Validate one scalar in a UTF-8 edit. The preceding bytes are split
/// between the retained document prefix and the edit already validated.
/// A ZWNJ attaches to an Arabic letter, with room for up to two marks.
pub fn validEditScalar(cp: u21, retained: []const u8, inserted: []const u8) bool {
    if (cp != non_joiner) return continuation(cp) == cp;
    var room: usize = 2;
    for ([_][]const u8{ inserted, retained }) |part| {
        var i = part.len;
        while (i != 0) {
            i -= 1;
            while (i != 0 and part[i] & 0xc0 == 0x80) i -= 1;
            const prior = decode(part[i..]).cp;
            if (arabicLetter(prior)) return true;
            if (room == 0 or !mark(prior)) return false;
            room -= 1;
        }
    }
    return false;
}

/// Sanitize a raw continuation inside a glyph. Only ZWJ may appear as a
/// literal format character here. Attached ZWNJ uses a separate token.
pub fn continuation(cp: u21) u21 {
    if (cp < 0x7f) return if (cp < 0x20) replacement else cp;
    if (cp > 0x10ffff or cp & 0xffff >= 0xfffe) return replacement;
    return switch (cp) {
        0x7f...0x9f, 0xad, 0x600...0x605, 0x61c, 0x6dd, 0x70f, 0x890...0x891, 0x8e2, 0x180e, 0x200b...0x200c, 0x200e...0x200f, 0x2028...0x202e, 0x2060...0x206f, 0xd800...0xdfff, 0xfdd0...0xfdef, 0xfeff, 0xfff0...0xfffb, 0x110bd, 0x110cd, 0x13430...0x1343f, 0x1bca0...0x1bca3, 0x1d173...0x1d17a, 0xe0000...0xe00ff, 0xe01f0...0xe0fff => replacement,
        else => cp,
    };
}

// With Zig 0.14.1, LLVM can make different inlining decisions for scalar
// and pairStart on identical input. Pin the decisions where we draw cells
// and decode glyphs. Keep scalar callable through a normal function pointer.
/// A standalone scalar with controls, isolated combining marks and ZWJ replaced.
pub fn scalar(cp: u21) u21 {
    if ((cp >= 0x20 and cp < 0x7f) or
        (cp >= 0x2500 and cp < 0x2900) or
        (cp >= 0x4e00 and cp <= 0x9fff)) return cp;
    if (cp == joiner or mark(cp) or spacingMark(cp)) return replacement;
    return continuation(cp);
}

/// Unicode space separators (Zs), including NBSP and ideographic space.
pub fn spaceSeparator(cp: u21) bool {
    return switch (cp) {
        ' ', 0xa0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x3000 => true,
        else => false,
    };
}

/// Emoji modifier bases with default text presentation. Some terminals
/// reserve two columns before a tone or presentation selector arrives.
pub fn textEmojiBase(cp: u21) bool {
    if (cp < 0x261d or (cp > 0x270d and cp < 0x1f3cb) or cp > 0x1f590) return false;
    return contains(&text_emoji_bases, cp);
}

/// Column width of an isolated scalar under the same policy as scalar().
pub fn cellWidth(cp: u21) u2 {
    if (cp < 0x1100 or (cp >= 0x2500 and cp < 0x25fd) or (cp >= 0x2800 and cp < 0x2900)) return 1;
    if (cp >= 0x4e00 and cp <= 0x9fff) return 2;
    if (cp >= 0x3041 and cp <= 0x3096) return 2;
    if (cp >= 0x30a0 and cp <= 0x30ff) return 2;
    // A lone regional indicator can already be a wide letter. Reserve
    // both cells while the user enters the second half of the flag.
    if (regional(cp) or textEmojiBase(cp)) return 2;
    return if (contains(&wide, cp)) 2 else 1;
}

// Frequent two-cell bases that cannot be emoji, continuations or the
// second part of a Hangul pair. Check the whole set against the data below.
fn commonWide(cp: u21) bool {
    return switch (cp) {
        0x3000...0x3029, 0x3041...0x3096, 0x309b...0x30ff, 0x3400...0x9fff, 0xac00...0xd7a3, 0xff01...0xff60 => true,
        else => false,
    };
}

/// Read the next display glyph. A nonempty slice always makes progress.
/// The decoder examines only a bounded prefix, even on a very long line.
pub fn next(bytes: []const u8) ?Glyph {
    if (bytes.len == 0) return null;
    if (bytes[0] >= 0x20 and bytes[0] < 0x7f and (bytes.len == 1 or bytes[1] < 0x80)) {
        return .{ .cp = bytes[0], .len = 1, .width = 1 };
    }
    const unit = decode(bytes);
    if (commonWide(unit.cp)) {
        const tail = bytes[unit.len..];
        if (tail.len == 0 or tail[0] < 0x80 or commonWide(decode(tail).cp))
            return .{ .cp = unit.cp, .len = unit.len, .width = 2 };
    }
    return extended(bytes, unit);
}

fn extended(bytes: []const u8, unit: Unit) Glyph {
    const base = @call(.always_inline, scalar, .{unit.cp});
    var g: Glyph = .{ .cp = base, .len = unit.len, .width = cellWidth(base) };
    if (base == replacement or bytes.len == g.len or bytes[g.len] < 0x80) return g;
    var used: usize = 0;
    if (regional(base) or (base >= 0xff66 and base <= 0xff9d)) {
        // Flag pairs and halfwidth voiced kana both occupy two columns.
        const second = decode(bytes[g.len..]);
        const paired = if (regional(base)) regional(second.cp) else kanaVoice(second.cp);
        if (paired) {
            g.extra[0] = second.cp;
            used = 1;
            g.len += second.len;
            g.width = 2;
        }
    } else if (pictographic(base)) return emojiGlyph(bytes, g);

    for (g.extra[used..], used..) |*slot, i| {
        if (g.len == bytes.len or bytes[g.len] < 128) break;
        const u = decode(bytes[g.len..]);
        if (u.cp == non_joiner) {
            if (!arabicLetter(base) or g.extra[0] == non_joiner_token or g.extra[1] == non_joiner_token) break;
            slot.* = non_joiner_token;
            g.len += u.len;
            continue;
        }
        if (spacingMark(u.cp)) {
            g.width = 2;
        } else if (!mark(u.cp) and !hangulContinuation(g, i, u.cp)) break;
        if (u.cp == 0x20e3 and keyBase(base)) g.width = 2;
        slot.* = u.cp;
        g.len += u.len;
    }
    return g;
}

// Keep short sequences in literal form and prefer the original packed
// ZWJ representation. Only re-pair scalars if it fits a longer chain.
fn emojiGlyph(bytes: []const u8, first: Glyph) Glyph {
    var g = first;
    var raw: [6]u21 = undefined;
    var n: usize = 0;
    var used: usize = 0;
    var pos = first.len;
    while (n < raw.len and pos < bytes.len and bytes[pos] >= 128) {
        const u = decode(bytes[pos..]);
        var token = u.cp;
        if (u.cp == joiner and n + 1 < raw.len and pos + u.len < bytes.len) {
            const after = decode(bytes[pos + u.len ..]);
            if (!pictographic(after.cp)) break;
            raw[n] = joiner;
            raw[n + 1] = after.cp;
            n += 2;
            pos += u.len + after.len;
            token = packed_join + after.cp;
        } else if (mark(u.cp) or tone(u.cp)) {
            raw[n] = u.cp;
            n += 1;
            pos += u.len;
        } else break;
        if (used < g.extra.len) {
            g.extra[used] = token;
            used += 1;
            if (used == 1 and u.cp == 0xfe0e and textEmojiBase(g.cp)) g.width = 1;
            if (u.cp == joiner or u.cp == 0xfe0f or tone(u.cp)) g.width = 2;
            g.len = pos;
        }
    }
    if (n >= 5 and pos < bytes.len) {
        if (couple(bytes, first, raw[0..n], pos)) |long| return long;
        const vs = "\u{fe0f}";
        if (n == 6 and raw[4] == joiner and raw[5] == 0x27a1 and std.mem.startsWith(u8, bytes[pos..], vs)) {
            if (packPair(raw[0], raw[1])) |a| {
                if (packPair(raw[2], raw[3])) |b| {
                    return .{ .cp = first.cp, .len = pos + vs.len, .width = 2, .extra = .{ a, b, facing_right } };
                }
            }
        }
    }
    if (n <= g.extra.len) {
        @memcpy(g.extra[0..n], raw[0..n]);
    } else if (pos > g.len) {
        var longer = first;
        for (&longer.extra, 0..) |*slot, i| {
            const at = 2 * i;
            if (at >= n) break;
            slot.* = if (at + 1 == n) raw[at] else packPair(raw[at], raw[at + 1]) orelse blk: {
                // A sixth mark must not evict a fifth scalar that fit as
                // a literal. Otherwise previous() sees a different glyph
                // when the suffix is removed. A ZWJ here always packs.
                if (at != 4) return g;
                pos -= std.unicode.utf8CodepointSequenceLength(raw[5]) catch unreachable;
                if (pos <= g.len) return g;
                break :blk raw[4];
            };
        }
        longer.len = pos;
        longer.width = 2;
        return longer;
    }
    return g;
}

// Extend a prefix that exhausted the six-scalar pair budget. The
// optional tones may arrive independently as a user types. Consume a
// trailing ZWJ only when followed by a complete person pictograph.
fn couple(bytes: []const u8, first: Glyph, raw: []const u21, pos: usize) ?Glyph {
    if (std.mem.indexOfScalar(u21, &people, first.cp) == null) return null;
    const toned = tone(raw[0]);
    const seq = raw[@intFromBool(toned)..];
    // A minimally qualified kiss omits VS16 after the heart. Keep its
    // ZWJ + kiss as a pair instead of inserting the missing selector.
    const minimal = toned and std.mem.eql(u21, seq, &.{ joiner, '❤', joiner, '💋' });
    if (!minimal and (seq.len != 5 or !std.mem.eql(u21, seq[0..4], &.{ joiner, '❤', 0xfe0f, joiner }))) return null;
    var last = seq[seq.len - 1];
    const kiss = last == '💋';
    var end = pos;
    if (kiss) {
        if (!std.mem.startsWith(u8, bytes[pos..], "\u{200d}")) return null;
        end += "\u{200d}".len;
        if (end == bytes.len) return null;
        const unit = decode(bytes[end..]);
        last = unit.cp;
        end += unit.len;
    }
    const who: u21 = @intCast(std.mem.indexOfScalar(u21, &people, last) orelse return null);
    var tail = packed_join + last;
    if (end < bytes.len) {
        const unit = decode(bytes[end..]);
        if (tone(unit.cp)) {
            tail = person_tone + 5 * who + (unit.cp - first_tone);
            end += unit.len;
        }
    }
    if (end == pos) return null; // Prefer the existing pair encoding.
    return .{ .cp = first.cp, .len = end, .width = 2, .extra = .{
        if (toned) tone_heart + (raw[0] - first_tone) else packed_join + '❤',
        if (minimal) packed_join + '💋' else if (kiss) variation_kiss else 0xfe0f,
        tail,
    } };
}

// Reverse traversal starts at a scalar which cannot be part of an
// earlier glyph. Replay next() from that anchor to preserve the pairing
// of regional indicators, the bounded mark count and ZWJ packing.
// Simple CJK and ASCII therefore do not need a scan from the line start.
fn anchorBefore(bytes: []const u8, offset: usize) usize {
    var i = offset;
    var candidate = offset;
    var run: usize = 0;
    var has_base = false;
    while (i != 0) {
        i -= 1;
        while (i != 0 and bytes[i] & 0xc0 == 0x80) i -= 1;
        if (bytes[i] < 128) break;
        const cp = decode(bytes[i..]).cp;
        const orphan = mark(cp) or spacingMark(cp) or cp == joiner or cp == non_joiner;
        if (orphan or kanaVoice(cp) or tone(cp) or hangulVowel(cp) or hangulFinal(cp)) {
            // Marks and joiners cannot start a multi-scalar glyph. A lone
            // tone, kana voice mark or trailing jamo can take marks, but
            // cannot absorb another such base. Prefer the nearest base.
            if (run == 0 or (!orphan and !has_base)) {
                candidate = i;
                has_base = !orphan;
                run = 0;
            }
            run += 1;
            // No earlier starter can reach the candidate now.
            if (run == max_glyph_scalars) return candidate;
            continue;
        }
        run = 0;
        if (regional(cp)) continue;
        if (i >= 3 and std.mem.eql(u8, bytes[i - 3 .. i], "\u{200d}") and pictographic(cp)) continue;
        break;
    }
    return i;
}

/// Start byte of the last display glyph of a single-line prefix, or 0
/// for empty input. Repeated calls can pass bytes[0..previous(bytes)].
pub fn previous(bytes: []const u8) usize {
    if (bytes.len == 0) return 0;
    if (bytes[bytes.len - 1] < 128) return bytes.len - 1;
    var i = anchorBefore(bytes, bytes.len);
    while (true) {
        const end = i + next(bytes[i..]).?.len;
        if (end == bytes.len) return i;
        i = end;
    }
}

/// Clamp a byte offset to the glyph boundary on its left or right.
/// An offset which already lies on a boundary stays there.
pub fn snap(bytes: []const u8, offset: usize, right: bool) usize {
    if (offset >= bytes.len) return bytes.len;
    if (offset == 0 or bytes[offset] < 128) return offset;
    var i = anchorBefore(bytes, offset);
    while (i < offset) {
        const end = i + next(bytes[i..]).?.len;
        if (end > offset) return if (right) end else i;
        i = end;
    }
    return i;
}

pub const Prefix = struct { bytes: usize = 0, cells: usize = 0 };

/// The part of a single line that fits, using the same whole glyphs as
/// Canvas.text. Reserve one cell for an ellipsis only on overflow. Neither
/// count includes the ellipsis. The byte count is a safe input slice end.
pub fn fitPrefix(bytes: []const u8, limit: usize, reserve_ellipsis: bool) Prefix {
    var out: Prefix = .{};
    while (out.cells < limit) {
        const glyph = next(bytes[out.bytes..]) orelse break;
        if (glyph.width > limit - out.cells) break;
        if (reserve_ellipsis and glyph.width == limit - out.cells and out.bytes + glyph.len < bytes.len) break;
        out.bytes += glyph.len;
        out.cells += glyph.width;
    }
    return out;
}

/// Width measured by the same iterator as the renderer.
pub fn width(bytes: []const u8) usize {
    var cols: usize = 0;
    var rem = bytes;
    while (next(rem)) |g| {
        cols +|= g.width;
        rem = rem[g.len..];
    }
    return cols;
}

const Interval = [2]u21;

fn contains(table: []const Interval, cp: u21) bool {
    var lo: usize = 0;
    var hi = table.len;
    while (lo < hi) {
        // lo < hi guarantees lo <= mid < hi, so this addition cannot wrap.
        // Avoid LLVM inconsistently retaining an overflow trap in Wasm.
        const mid = lo +% ((hi - lo) / 2);
        const range = table[mid];
        if (cp < range[0]) {
            hi = mid;
        } else if (cp > range[1]) {
            lo = mid + 1;
        } else return true;
    }
    return false;
}

// Generated with tools/generate_width.py from UCD 17.0.0. See NOTICE.
// wide: assigned East Asian W/F, excluding marks; marks: category Mn/Me.
// zig fmt: off
const wide = [_]Interval{
    .{0x1100,0x115f}, .{0x231a,0x231b}, .{0x2329,0x232a}, .{0x23e9,0x23ec}, .{0x23f0,0x23f0},
    .{0x23f3,0x23f3}, .{0x25fd,0x25fe}, .{0x2614,0x2615}, .{0x2630,0x2637}, .{0x2648,0x2653},
    .{0x267f,0x267f}, .{0x268a,0x268f}, .{0x2693,0x2693}, .{0x26a1,0x26a1}, .{0x26aa,0x26ab},
    .{0x26bd,0x26be}, .{0x26c4,0x26c5}, .{0x26ce,0x26ce}, .{0x26d4,0x26d4}, .{0x26ea,0x26ea},
    .{0x26f2,0x26f3}, .{0x26f5,0x26f5}, .{0x26fa,0x26fa}, .{0x26fd,0x26fd}, .{0x2705,0x2705},
    .{0x270a,0x270b}, .{0x2728,0x2728}, .{0x274c,0x274c}, .{0x274e,0x274e}, .{0x2753,0x2755},
    .{0x2757,0x2757}, .{0x2795,0x2797}, .{0x27b0,0x27b0}, .{0x27bf,0x27bf}, .{0x2b1b,0x2b1c},
    .{0x2b50,0x2b50}, .{0x2b55,0x2b55}, .{0x2e80,0x2e99}, .{0x2e9b,0x2ef3}, .{0x2f00,0x2fd5},
    .{0x2ff0,0x3029}, .{0x302e,0x303e}, .{0x3041,0x3096}, .{0x309b,0x30ff}, .{0x3105,0x312f},
    .{0x3131,0x318e}, .{0x3190,0x31e5}, .{0x31ef,0x321e}, .{0x3220,0x3247}, .{0x3250,0xa48c},
    .{0xa490,0xa4c6}, .{0xa960,0xa97c}, .{0xac00,0xd7a3}, .{0xf900,0xfa6d}, .{0xfa70,0xfad9},
    .{0xfe10,0xfe19}, .{0xfe30,0xfe52}, .{0xfe54,0xfe66}, .{0xfe68,0xfe6b}, .{0xff01,0xff60},
    .{0xffe0,0xffe6}, .{0x16fe0,0x16fe3}, .{0x16ff0,0x16ff6}, .{0x17000,0x18cd5}, .{0x18cff,0x18d1e},
    .{0x18d80,0x18df2}, .{0x1aff0,0x1aff3}, .{0x1aff5,0x1affb}, .{0x1affd,0x1affe}, .{0x1b000,0x1b122},
    .{0x1b132,0x1b132}, .{0x1b150,0x1b152}, .{0x1b155,0x1b155}, .{0x1b164,0x1b167}, .{0x1b170,0x1b2fb},
    .{0x1d300,0x1d356}, .{0x1d360,0x1d376}, .{0x1f004,0x1f004}, .{0x1f0cf,0x1f0cf}, .{0x1f18e,0x1f18e},
    .{0x1f191,0x1f19a}, .{0x1f200,0x1f202}, .{0x1f210,0x1f23b}, .{0x1f240,0x1f248}, .{0x1f250,0x1f251},
    .{0x1f260,0x1f265}, .{0x1f300,0x1f320}, .{0x1f32d,0x1f335}, .{0x1f337,0x1f37c}, .{0x1f37e,0x1f393},
    .{0x1f3a0,0x1f3ca}, .{0x1f3cf,0x1f3d3}, .{0x1f3e0,0x1f3f0}, .{0x1f3f4,0x1f3f4}, .{0x1f3f8,0x1f43e},
    .{0x1f440,0x1f440}, .{0x1f442,0x1f4fc}, .{0x1f4ff,0x1f53d}, .{0x1f54b,0x1f54e}, .{0x1f550,0x1f567},
    .{0x1f57a,0x1f57a}, .{0x1f595,0x1f596}, .{0x1f5a4,0x1f5a4}, .{0x1f5fb,0x1f64f}, .{0x1f680,0x1f6c5},
    .{0x1f6cc,0x1f6cc}, .{0x1f6d0,0x1f6d2}, .{0x1f6d5,0x1f6d8}, .{0x1f6dc,0x1f6df}, .{0x1f6eb,0x1f6ec},
    .{0x1f6f4,0x1f6fc}, .{0x1f7e0,0x1f7eb}, .{0x1f7f0,0x1f7f0}, .{0x1f90c,0x1f93a}, .{0x1f93c,0x1f945},
    .{0x1f947,0x1f9ff}, .{0x1fa70,0x1fa7c}, .{0x1fa80,0x1fa8a}, .{0x1fa8e,0x1fac6}, .{0x1fac8,0x1fac8},
    .{0x1facd,0x1fadc}, .{0x1fadf,0x1faea}, .{0x1faef,0x1faf8}, .{0x20000,0x2a6df}, .{0x2a700,0x2b81d},
    .{0x2b820,0x2cead}, .{0x2ceb0,0x2ebe0}, .{0x2ebf0,0x2ee5d}, .{0x2f800,0x2fa1d}, .{0x30000,0x3134a},
    .{0x31350,0x33479},
};
const marks = [_]Interval{
    .{0x0300,0x036f}, .{0x0483,0x0489}, .{0x0591,0x05bd}, .{0x05bf,0x05bf}, .{0x05c1,0x05c2},
    .{0x05c4,0x05c5}, .{0x05c7,0x05c7}, .{0x0610,0x061a}, .{0x064b,0x065f}, .{0x0670,0x0670},
    .{0x06d6,0x06dc}, .{0x06df,0x06e4}, .{0x06e7,0x06e8}, .{0x06ea,0x06ed}, .{0x0711,0x0711},
    .{0x0730,0x074a}, .{0x07a6,0x07b0}, .{0x07eb,0x07f3}, .{0x07fd,0x07fd}, .{0x0816,0x0819},
    .{0x081b,0x0823}, .{0x0825,0x0827}, .{0x0829,0x082d}, .{0x0859,0x085b}, .{0x0897,0x089f},
    .{0x08ca,0x08e1}, .{0x08e3,0x0902}, .{0x093a,0x093a}, .{0x093c,0x093c}, .{0x0941,0x0948},
    .{0x094d,0x094d}, .{0x0951,0x0957}, .{0x0962,0x0963}, .{0x0981,0x0981}, .{0x09bc,0x09bc},
    .{0x09c1,0x09c4}, .{0x09cd,0x09cd}, .{0x09e2,0x09e3}, .{0x09fe,0x09fe}, .{0x0a01,0x0a02},
    .{0x0a3c,0x0a3c}, .{0x0a41,0x0a42}, .{0x0a47,0x0a48}, .{0x0a4b,0x0a4d}, .{0x0a51,0x0a51},
    .{0x0a70,0x0a71}, .{0x0a75,0x0a75}, .{0x0a81,0x0a82}, .{0x0abc,0x0abc}, .{0x0ac1,0x0ac5},
    .{0x0ac7,0x0ac8}, .{0x0acd,0x0acd}, .{0x0ae2,0x0ae3}, .{0x0afa,0x0aff}, .{0x0b01,0x0b01},
    .{0x0b3c,0x0b3c}, .{0x0b3f,0x0b3f}, .{0x0b41,0x0b44}, .{0x0b4d,0x0b4d}, .{0x0b55,0x0b56},
    .{0x0b62,0x0b63}, .{0x0b82,0x0b82}, .{0x0bc0,0x0bc0}, .{0x0bcd,0x0bcd}, .{0x0c00,0x0c00},
    .{0x0c04,0x0c04}, .{0x0c3c,0x0c3c}, .{0x0c3e,0x0c40}, .{0x0c46,0x0c48}, .{0x0c4a,0x0c4d},
    .{0x0c55,0x0c56}, .{0x0c62,0x0c63}, .{0x0c81,0x0c81}, .{0x0cbc,0x0cbc}, .{0x0cbf,0x0cbf},
    .{0x0cc6,0x0cc6}, .{0x0ccc,0x0ccd}, .{0x0ce2,0x0ce3}, .{0x0d00,0x0d01}, .{0x0d3b,0x0d3c},
    .{0x0d41,0x0d44}, .{0x0d4d,0x0d4d}, .{0x0d62,0x0d63}, .{0x0d81,0x0d81}, .{0x0dca,0x0dca},
    .{0x0dd2,0x0dd4}, .{0x0dd6,0x0dd6}, .{0x0e31,0x0e31}, .{0x0e34,0x0e3a}, .{0x0e47,0x0e4e},
    .{0x0eb1,0x0eb1}, .{0x0eb4,0x0ebc}, .{0x0ec8,0x0ece}, .{0x0f18,0x0f19}, .{0x0f35,0x0f35},
    .{0x0f37,0x0f37}, .{0x0f39,0x0f39}, .{0x0f71,0x0f7e}, .{0x0f80,0x0f84}, .{0x0f86,0x0f87},
    .{0x0f8d,0x0f97}, .{0x0f99,0x0fbc}, .{0x0fc6,0x0fc6}, .{0x102d,0x1030}, .{0x1032,0x1037},
    .{0x1039,0x103a}, .{0x103d,0x103e}, .{0x1058,0x1059}, .{0x105e,0x1060}, .{0x1071,0x1074},
    .{0x1082,0x1082}, .{0x1085,0x1086}, .{0x108d,0x108d}, .{0x109d,0x109d}, .{0x135d,0x135f},
    .{0x1712,0x1714}, .{0x1732,0x1733}, .{0x1752,0x1753}, .{0x1772,0x1773}, .{0x17b4,0x17b5},
    .{0x17b7,0x17bd}, .{0x17c6,0x17c6}, .{0x17c9,0x17d3}, .{0x17dd,0x17dd}, .{0x180b,0x180d},
    .{0x180f,0x180f}, .{0x1885,0x1886}, .{0x18a9,0x18a9}, .{0x1920,0x1922}, .{0x1927,0x1928},
    .{0x1932,0x1932}, .{0x1939,0x193b}, .{0x1a17,0x1a18}, .{0x1a1b,0x1a1b}, .{0x1a56,0x1a56},
    .{0x1a58,0x1a5e}, .{0x1a60,0x1a60}, .{0x1a62,0x1a62}, .{0x1a65,0x1a6c}, .{0x1a73,0x1a7c},
    .{0x1a7f,0x1a7f}, .{0x1ab0,0x1add}, .{0x1ae0,0x1aeb}, .{0x1b00,0x1b03}, .{0x1b34,0x1b34},
    .{0x1b36,0x1b3a}, .{0x1b3c,0x1b3c}, .{0x1b42,0x1b42}, .{0x1b6b,0x1b73}, .{0x1b80,0x1b81},
    .{0x1ba2,0x1ba5}, .{0x1ba8,0x1ba9}, .{0x1bab,0x1bad}, .{0x1be6,0x1be6}, .{0x1be8,0x1be9},
    .{0x1bed,0x1bed}, .{0x1bef,0x1bf1}, .{0x1c2c,0x1c33}, .{0x1c36,0x1c37}, .{0x1cd0,0x1cd2},
    .{0x1cd4,0x1ce0}, .{0x1ce2,0x1ce8}, .{0x1ced,0x1ced}, .{0x1cf4,0x1cf4}, .{0x1cf8,0x1cf9},
    .{0x1dc0,0x1dff}, .{0x20d0,0x20f0}, .{0x2cef,0x2cf1}, .{0x2d7f,0x2d7f}, .{0x2de0,0x2dff},
    .{0x302a,0x302d}, .{0x3099,0x309a}, .{0xa66f,0xa672}, .{0xa674,0xa67d}, .{0xa69e,0xa69f},
    .{0xa6f0,0xa6f1}, .{0xa802,0xa802}, .{0xa806,0xa806}, .{0xa80b,0xa80b}, .{0xa825,0xa826},
    .{0xa82c,0xa82c}, .{0xa8c4,0xa8c5}, .{0xa8e0,0xa8f1}, .{0xa8ff,0xa8ff}, .{0xa926,0xa92d},
    .{0xa947,0xa951}, .{0xa980,0xa982}, .{0xa9b3,0xa9b3}, .{0xa9b6,0xa9b9}, .{0xa9bc,0xa9bd},
    .{0xa9e5,0xa9e5}, .{0xaa29,0xaa2e}, .{0xaa31,0xaa32}, .{0xaa35,0xaa36}, .{0xaa43,0xaa43},
    .{0xaa4c,0xaa4c}, .{0xaa7c,0xaa7c}, .{0xaab0,0xaab0}, .{0xaab2,0xaab4}, .{0xaab7,0xaab8},
    .{0xaabe,0xaabf}, .{0xaac1,0xaac1}, .{0xaaec,0xaaed}, .{0xaaf6,0xaaf6}, .{0xabe5,0xabe5},
    .{0xabe8,0xabe8}, .{0xabed,0xabed}, .{0xfb1e,0xfb1e}, .{0xfe00,0xfe0f}, .{0xfe20,0xfe2f},
    .{0x101fd,0x101fd}, .{0x102e0,0x102e0}, .{0x10376,0x1037a}, .{0x10a01,0x10a03}, .{0x10a05,0x10a06},
    .{0x10a0c,0x10a0f}, .{0x10a38,0x10a3a}, .{0x10a3f,0x10a3f}, .{0x10ae5,0x10ae6}, .{0x10d24,0x10d27},
    .{0x10d69,0x10d6d}, .{0x10eab,0x10eac}, .{0x10efa,0x10eff}, .{0x10f46,0x10f50}, .{0x10f82,0x10f85},
    .{0x11001,0x11001}, .{0x11038,0x11046}, .{0x11070,0x11070}, .{0x11073,0x11074}, .{0x1107f,0x11081},
    .{0x110b3,0x110b6}, .{0x110b9,0x110ba}, .{0x110c2,0x110c2}, .{0x11100,0x11102}, .{0x11127,0x1112b},
    .{0x1112d,0x11134}, .{0x11173,0x11173}, .{0x11180,0x11181}, .{0x111b6,0x111be}, .{0x111c9,0x111cc},
    .{0x111cf,0x111cf}, .{0x1122f,0x11231}, .{0x11234,0x11234}, .{0x11236,0x11237}, .{0x1123e,0x1123e},
    .{0x11241,0x11241}, .{0x112df,0x112df}, .{0x112e3,0x112ea}, .{0x11300,0x11301}, .{0x1133b,0x1133c},
    .{0x11340,0x11340}, .{0x11366,0x1136c}, .{0x11370,0x11374}, .{0x113bb,0x113c0}, .{0x113ce,0x113ce},
    .{0x113d0,0x113d0}, .{0x113d2,0x113d2}, .{0x113e1,0x113e2}, .{0x11438,0x1143f}, .{0x11442,0x11444},
    .{0x11446,0x11446}, .{0x1145e,0x1145e}, .{0x114b3,0x114b8}, .{0x114ba,0x114ba}, .{0x114bf,0x114c0},
    .{0x114c2,0x114c3}, .{0x115b2,0x115b5}, .{0x115bc,0x115bd}, .{0x115bf,0x115c0}, .{0x115dc,0x115dd},
    .{0x11633,0x1163a}, .{0x1163d,0x1163d}, .{0x1163f,0x11640}, .{0x116ab,0x116ab}, .{0x116ad,0x116ad},
    .{0x116b0,0x116b5}, .{0x116b7,0x116b7}, .{0x1171d,0x1171d}, .{0x1171f,0x1171f}, .{0x11722,0x11725},
    .{0x11727,0x1172b}, .{0x1182f,0x11837}, .{0x11839,0x1183a}, .{0x1193b,0x1193c}, .{0x1193e,0x1193e},
    .{0x11943,0x11943}, .{0x119d4,0x119d7}, .{0x119da,0x119db}, .{0x119e0,0x119e0}, .{0x11a01,0x11a0a},
    .{0x11a33,0x11a38}, .{0x11a3b,0x11a3e}, .{0x11a47,0x11a47}, .{0x11a51,0x11a56}, .{0x11a59,0x11a5b},
    .{0x11a8a,0x11a96}, .{0x11a98,0x11a99}, .{0x11b60,0x11b60}, .{0x11b62,0x11b64}, .{0x11b66,0x11b66},
    .{0x11c30,0x11c36}, .{0x11c38,0x11c3d}, .{0x11c3f,0x11c3f}, .{0x11c92,0x11ca7}, .{0x11caa,0x11cb0},
    .{0x11cb2,0x11cb3}, .{0x11cb5,0x11cb6}, .{0x11d31,0x11d36}, .{0x11d3a,0x11d3a}, .{0x11d3c,0x11d3d},
    .{0x11d3f,0x11d45}, .{0x11d47,0x11d47}, .{0x11d90,0x11d91}, .{0x11d95,0x11d95}, .{0x11d97,0x11d97},
    .{0x11ef3,0x11ef4}, .{0x11f00,0x11f01}, .{0x11f36,0x11f3a}, .{0x11f40,0x11f40}, .{0x11f42,0x11f42},
    .{0x11f5a,0x11f5a}, .{0x13440,0x13440}, .{0x13447,0x13455}, .{0x1611e,0x16129}, .{0x1612d,0x1612f},
    .{0x16af0,0x16af4}, .{0x16b30,0x16b36}, .{0x16f4f,0x16f4f}, .{0x16f8f,0x16f92}, .{0x16fe4,0x16fe4},
    .{0x1bc9d,0x1bc9e}, .{0x1cf00,0x1cf2d}, .{0x1cf30,0x1cf46}, .{0x1d167,0x1d169}, .{0x1d17b,0x1d182},
    .{0x1d185,0x1d18b}, .{0x1d1aa,0x1d1ad}, .{0x1d242,0x1d244}, .{0x1da00,0x1da36}, .{0x1da3b,0x1da6c},
    .{0x1da75,0x1da75}, .{0x1da84,0x1da84}, .{0x1da9b,0x1da9f}, .{0x1daa1,0x1daaf}, .{0x1e000,0x1e006},
    .{0x1e008,0x1e018}, .{0x1e01b,0x1e021}, .{0x1e023,0x1e024}, .{0x1e026,0x1e02a}, .{0x1e08f,0x1e08f},
    .{0x1e130,0x1e136}, .{0x1e2ae,0x1e2ae}, .{0x1e2ec,0x1e2ef}, .{0x1e4ec,0x1e4ef}, .{0x1e5ee,0x1e5ef},
    .{0x1e6e3,0x1e6e3}, .{0x1e6e6,0x1e6e6}, .{0x1e6ee,0x1e6ef}, .{0x1e6f5,0x1e6f5}, .{0x1e8d0,0x1e8d6},
    .{0x1e944,0x1e94a}, .{0xe0100,0xe01ef},
};
const spacing_marks = [_]Interval{
    .{0x0903,0x0903}, .{0x093b,0x093b}, .{0x093e,0x0940}, .{0x0949,0x094c}, .{0x094e,0x094f},
    .{0x0982,0x0983}, .{0x09be,0x09c0}, .{0x09c7,0x09c8}, .{0x09cb,0x09cc}, .{0x09d7,0x09d7},
    .{0x0a03,0x0a03}, .{0x0a3e,0x0a40}, .{0x0a83,0x0a83}, .{0x0abe,0x0ac0}, .{0x0ac9,0x0ac9},
    .{0x0acb,0x0acc}, .{0x0b02,0x0b03}, .{0x0b3e,0x0b3e}, .{0x0b40,0x0b40}, .{0x0b47,0x0b48},
    .{0x0b4b,0x0b4c}, .{0x0b57,0x0b57}, .{0x0bbe,0x0bbf}, .{0x0bc1,0x0bc2}, .{0x0bc6,0x0bc8},
    .{0x0bca,0x0bcc}, .{0x0bd7,0x0bd7}, .{0x0c01,0x0c03}, .{0x0c41,0x0c44}, .{0x0c82,0x0c83},
    .{0x0cbe,0x0cbe}, .{0x0cc0,0x0cc4}, .{0x0cc7,0x0cc8}, .{0x0cca,0x0ccb}, .{0x0cd5,0x0cd6},
    .{0x0cf3,0x0cf3}, .{0x0d02,0x0d03}, .{0x0d3e,0x0d40}, .{0x0d46,0x0d48}, .{0x0d4a,0x0d4c},
    .{0x0d57,0x0d57}, .{0x0d82,0x0d83}, .{0x0dcf,0x0dd1}, .{0x0dd8,0x0ddf}, .{0x0df2,0x0df3},
    .{0x0f3e,0x0f3f}, .{0x0f7f,0x0f7f}, .{0x1031,0x1031}, .{0x103b,0x103c}, .{0x1056,0x1057},
    .{0x1084,0x1084}, .{0x1715,0x1715}, .{0x1734,0x1734}, .{0x17b6,0x17b6}, .{0x17be,0x17c5},
    .{0x17c7,0x17c8}, .{0x1923,0x1926}, .{0x1929,0x192b}, .{0x1930,0x1931}, .{0x1933,0x1938},
    .{0x1a19,0x1a1a}, .{0x1a55,0x1a55}, .{0x1a57,0x1a57}, .{0x1a6d,0x1a72}, .{0x1b04,0x1b04},
    .{0x1b35,0x1b35}, .{0x1b3b,0x1b3b}, .{0x1b3d,0x1b41}, .{0x1b43,0x1b44}, .{0x1b82,0x1b82},
    .{0x1ba1,0x1ba1}, .{0x1ba6,0x1ba7}, .{0x1baa,0x1baa}, .{0x1be7,0x1be7}, .{0x1bea,0x1bec},
    .{0x1bee,0x1bee}, .{0x1bf2,0x1bf3}, .{0x1c24,0x1c2b}, .{0x1c34,0x1c35}, .{0x1ce1,0x1ce1},
    .{0x1cf7,0x1cf7}, .{0xa823,0xa824}, .{0xa827,0xa827}, .{0xa880,0xa881}, .{0xa8b4,0xa8c3},
    .{0xa952,0xa953}, .{0xa983,0xa983}, .{0xa9b4,0xa9b5}, .{0xa9ba,0xa9bb}, .{0xa9be,0xa9c0},
    .{0xaa2f,0xaa30}, .{0xaa33,0xaa34}, .{0xaa4d,0xaa4d}, .{0xaaeb,0xaaeb}, .{0xaaee,0xaaef},
    .{0xaaf5,0xaaf5}, .{0xabe3,0xabe4}, .{0xabe6,0xabe7}, .{0xabe9,0xabea}, .{0xabec,0xabec},
    .{0x11000,0x11000}, .{0x11002,0x11002}, .{0x11082,0x11082}, .{0x110b0,0x110b2}, .{0x110b7,0x110b8},
    .{0x1112c,0x1112c}, .{0x11145,0x11146}, .{0x11182,0x11182}, .{0x111b3,0x111b5}, .{0x111bf,0x111c0},
    .{0x111ce,0x111ce}, .{0x1122c,0x1122e}, .{0x11232,0x11233}, .{0x11235,0x11235}, .{0x112e0,0x112e2},
    .{0x11302,0x11303}, .{0x1133e,0x1133f}, .{0x11341,0x11344}, .{0x11347,0x11348}, .{0x1134b,0x1134d},
    .{0x11357,0x11357}, .{0x11362,0x11363}, .{0x113b8,0x113ba}, .{0x113c2,0x113c2}, .{0x113c5,0x113c5},
    .{0x113c7,0x113ca}, .{0x113cc,0x113cd}, .{0x113cf,0x113cf}, .{0x11435,0x11437}, .{0x11440,0x11441},
    .{0x11445,0x11445}, .{0x114b0,0x114b2}, .{0x114b9,0x114b9}, .{0x114bb,0x114be}, .{0x114c1,0x114c1},
    .{0x115af,0x115b1}, .{0x115b8,0x115bb}, .{0x115be,0x115be}, .{0x11630,0x11632}, .{0x1163b,0x1163c},
    .{0x1163e,0x1163e}, .{0x116ac,0x116ac}, .{0x116ae,0x116af}, .{0x116b6,0x116b6}, .{0x1171e,0x1171e},
    .{0x11726,0x11726}, .{0x1182c,0x1182e}, .{0x11838,0x11838}, .{0x11930,0x11935}, .{0x11937,0x11938},
    .{0x1193d,0x1193d}, .{0x11940,0x11940}, .{0x11942,0x11942}, .{0x119d1,0x119d3}, .{0x119dc,0x119df},
    .{0x119e4,0x119e4}, .{0x11a39,0x11a39}, .{0x11a57,0x11a58}, .{0x11a97,0x11a97}, .{0x11b61,0x11b61},
    .{0x11b65,0x11b65}, .{0x11b67,0x11b67}, .{0x11c2f,0x11c2f}, .{0x11c3e,0x11c3e}, .{0x11ca9,0x11ca9},
    .{0x11cb1,0x11cb1}, .{0x11cb4,0x11cb4}, .{0x11d8a,0x11d8e}, .{0x11d93,0x11d94}, .{0x11d96,0x11d96},
    .{0x11ef5,0x11ef6}, .{0x11f03,0x11f03}, .{0x11f34,0x11f35}, .{0x11f3e,0x11f3f}, .{0x11f41,0x11f41},
    .{0x1612a,0x1612c}, .{0x16f51,0x16f87}, .{0x1d165,0x1d166}, .{0x1d16d,0x1d172},
};
const text_emoji_bases = [_]Interval{
    .{0x261d,0x261d}, .{0x26f9,0x26f9}, .{0x270c,0x270d}, .{0x1f3cb,0x1f3cc}, .{0x1f574,0x1f575},
    .{0x1f590,0x1f590},
};
const extended_pictographic = [_]Interval{
    .{0x00a9,0x00a9}, .{0x00ae,0x00ae}, .{0x203c,0x203c}, .{0x2049,0x2049}, .{0x2122,0x2122},
    .{0x2139,0x2139}, .{0x2194,0x2199}, .{0x21a9,0x21aa}, .{0x231a,0x231b}, .{0x2328,0x2328},
    .{0x23cf,0x23cf}, .{0x23e9,0x23f3}, .{0x23f8,0x23fa}, .{0x24c2,0x24c2}, .{0x25aa,0x25ab},
    .{0x25b6,0x25b6}, .{0x25c0,0x25c0}, .{0x25fb,0x25fe}, .{0x2600,0x2604}, .{0x260e,0x260e},
    .{0x2611,0x2611}, .{0x2614,0x2615}, .{0x2618,0x2618}, .{0x261d,0x261d}, .{0x2620,0x2620},
    .{0x2622,0x2623}, .{0x2626,0x2626}, .{0x262a,0x262a}, .{0x262e,0x262f}, .{0x2638,0x263a},
    .{0x2640,0x2640}, .{0x2642,0x2642}, .{0x2648,0x2653}, .{0x265f,0x2660}, .{0x2663,0x2663},
    .{0x2665,0x2666}, .{0x2668,0x2668}, .{0x267b,0x267b}, .{0x267e,0x267f}, .{0x2692,0x2697},
    .{0x2699,0x2699}, .{0x269b,0x269c}, .{0x26a0,0x26a1}, .{0x26a7,0x26a7}, .{0x26aa,0x26ab},
    .{0x26b0,0x26b1}, .{0x26bd,0x26be}, .{0x26c4,0x26c5}, .{0x26c8,0x26c8}, .{0x26ce,0x26cf},
    .{0x26d1,0x26d1}, .{0x26d3,0x26d4}, .{0x26e9,0x26ea}, .{0x26f0,0x26f5}, .{0x26f7,0x26fa},
    .{0x26fd,0x26fd}, .{0x2702,0x2702}, .{0x2705,0x2705}, .{0x2708,0x270d}, .{0x270f,0x270f},
    .{0x2712,0x2712}, .{0x2714,0x2714}, .{0x2716,0x2716}, .{0x271d,0x271d}, .{0x2721,0x2721},
    .{0x2728,0x2728}, .{0x2733,0x2734}, .{0x2744,0x2744}, .{0x2747,0x2747}, .{0x274c,0x274c},
    .{0x274e,0x274e}, .{0x2753,0x2755}, .{0x2757,0x2757}, .{0x2763,0x2764}, .{0x2795,0x2797},
    .{0x27a1,0x27a1}, .{0x27b0,0x27b0}, .{0x27bf,0x27bf}, .{0x2934,0x2935}, .{0x2b05,0x2b07},
    .{0x2b1b,0x2b1c}, .{0x2b50,0x2b50}, .{0x2b55,0x2b55}, .{0x3030,0x3030}, .{0x303d,0x303d},
    .{0x3297,0x3297}, .{0x3299,0x3299}, .{0x1f004,0x1f004}, .{0x1f02c,0x1f02f}, .{0x1f094,0x1f09f},
    .{0x1f0af,0x1f0b0}, .{0x1f0c0,0x1f0c0}, .{0x1f0cf,0x1f0d0}, .{0x1f0f6,0x1f0ff}, .{0x1f170,0x1f171},
    .{0x1f17e,0x1f17f}, .{0x1f18e,0x1f18e}, .{0x1f191,0x1f19a}, .{0x1f1ae,0x1f1e5}, .{0x1f201,0x1f20f},
    .{0x1f21a,0x1f21a}, .{0x1f22f,0x1f22f}, .{0x1f232,0x1f23a}, .{0x1f23c,0x1f23f}, .{0x1f249,0x1f25f},
    .{0x1f266,0x1f321}, .{0x1f324,0x1f393}, .{0x1f396,0x1f397}, .{0x1f399,0x1f39b}, .{0x1f39e,0x1f3f0},
    .{0x1f3f3,0x1f3f5}, .{0x1f3f7,0x1f3fa}, .{0x1f400,0x1f4fd}, .{0x1f4ff,0x1f53d}, .{0x1f549,0x1f54e},
    .{0x1f550,0x1f567}, .{0x1f56f,0x1f570}, .{0x1f573,0x1f57a}, .{0x1f587,0x1f587}, .{0x1f58a,0x1f58d},
    .{0x1f590,0x1f590}, .{0x1f595,0x1f596}, .{0x1f5a4,0x1f5a5}, .{0x1f5a8,0x1f5a8}, .{0x1f5b1,0x1f5b2},
    .{0x1f5bc,0x1f5bc}, .{0x1f5c2,0x1f5c4}, .{0x1f5d1,0x1f5d3}, .{0x1f5dc,0x1f5de}, .{0x1f5e1,0x1f5e1},
    .{0x1f5e3,0x1f5e3}, .{0x1f5e8,0x1f5e8}, .{0x1f5ef,0x1f5ef}, .{0x1f5f3,0x1f5f3}, .{0x1f5fa,0x1f64f},
    .{0x1f680,0x1f6c5}, .{0x1f6cb,0x1f6d2}, .{0x1f6d5,0x1f6e5}, .{0x1f6e9,0x1f6e9}, .{0x1f6eb,0x1f6f0},
    .{0x1f6f3,0x1f6ff}, .{0x1f7da,0x1f7ff}, .{0x1f80c,0x1f80f}, .{0x1f848,0x1f84f}, .{0x1f85a,0x1f85f},
    .{0x1f888,0x1f88f}, .{0x1f8ae,0x1f8af}, .{0x1f8bc,0x1f8bf}, .{0x1f8c2,0x1f8cf}, .{0x1f8d9,0x1f8ff},
    .{0x1f90c,0x1f93a}, .{0x1f93c,0x1f945}, .{0x1f947,0x1f9ff}, .{0x1fa58,0x1fa5f}, .{0x1fa6e,0x1faff},
    .{0x1fc00,0x1fffd},
};
// zig fmt: on

test "single line: ASCII, kana, kanji, combining, box drawing and braille" {
    const expect = std.testing.expect;
    try expect(next("") == null);
    try expect(width("") == 0);
    try expect(width("TIDAL / 星の海") == 14);
    try expect(width("漢字カナｶﾅ") == 10);
    try expect(width("┌⠳─╱█┐") == 6);
    try expect(width("e\u{301}") == 1);
    try expect(width("か\u{3099}") == 2);
    try expect(next("a\u{301}b").?.extra[0] == 0x301);
    try expect(next("\u{301}").?.cp == replacement);
    try expect(next("✦").?.width == 1);
    try expect(width("𠮷野家") == 6);
}

test "emoji, skin tones, paired flags, keycaps, joiners and variation" {
    for ([_][]const u8{ "🇯🇵", "🌊", "👍🏽", "👨‍💻", "👩🏽‍💻", "❤️", "1️⃣", "🏳️‍🌈", "👨‍👩‍👧‍👦", "👩‍❤️‍👨", "🧑🏾‍🤝‍🧑", "🧑🏾‍🤝‍🧑🏻", "👩🏻‍❤️‍👨", "👨‍❤️‍👨🏽" }) |str| {
        const glyph = next(str).?;
        try std.testing.expectEqual(str.len, glyph.len);
        try std.testing.expectEqual(@as(u2, 2), glyph.width);
    }
    try std.testing.expectEqual(@as(usize, 4), width("🇯🇵🇨🇦"));
    try std.testing.expectEqual(@as(usize, 1), width("❤"));
    try std.testing.expectEqual(@as(usize, 1), width("A\u{fe0f}"));
    try std.testing.expectEqual(@as(usize, 3), width("A\u{200d}B"));
    try std.testing.expectEqual(@as(u21, joiner), next("👩🏽‍💻").?.extra[1]);
    try std.testing.expectEqual(@as(usize, 7), next("a\u{300}\u{301}\u{302}\u{303}").?.len);
}

test "malformed UTF-8 and controls are visible, bounded and inert" {
    for ([_]u21{ 0, 1, 7, 9, 10, 13, 27, 31, 127, 0x9b, 0x9d, 0x61c, 0x200e, 0x202a, 0x202e, 0x2069, 0xd800, 0xdfff, 0xfeff, 0xfdd0, 0x10ffff, 0x110000, 0x1fffff }) |cp| {
        try std.testing.expectEqual(@as(u21, replacement), scalar(cp));
        try std.testing.expectEqual(@as(u21, replacement), continuation(cp));
    }
    const sanitize: *const fn (u21) u21 = &scalar;
    try std.testing.expectEqual(@as(u21, replacement), sanitize(joiner));
    try std.testing.expectEqual(@as(u21, joiner), continuation(joiner));
    for ([_][]const u8{ "\x80", "\xc0\xaf", "\xe2", "\xf0\x9f", "\xed\xa0\x80", "\xf4\x90\x80\x80", "\xff", "\xc2A" }) |str| {
        const invalid = next(str).?;
        try std.testing.expectEqual(@as(u21, replacement), invalid.cp);
        try std.testing.expectEqual(@as(usize, 1), invalid.len);
    }
    try std.testing.expectEqual(@as(usize, 3), width("A\u{9b}B"));
    try std.testing.expectEqual(@as(u21, replacement), next("\u{202e}").?.cp);
    try std.testing.expectEqual(@as(usize, 1), next("a\u{202e}").?.len);
    try std.testing.expectEqual(@as(usize, 4), width("\x1b[2J"));
}

test "all two-byte inputs advance and keep valid glyph invariants" {
    for (0..65536) |i| {
        const bytes = [_]u8{ @truncate(i >> 8), @truncate(i) };
        const g = next(&bytes).?;
        try std.testing.expect(g.len >= 1 and g.len <= 2);
        try std.testing.expect(g.width == 1 or g.width == 2);
        try std.testing.expect(std.unicode.utf8ValidCodepoint(g.cp));
        try std.testing.expect(g.cp >= 0x20 and (g.cp < 0x7f or g.cp > 0x9f));
    }
}

test "Unicode 17 width, mark and pictograph shortcuts agree with the complete tables" {
    for (0..0x110000) |i| {
        const cp: u21 = @intCast(i);
        if (commonWide(cp)) {
            try std.testing.expect(scalar(cp) == cp and cellWidth(cp) == 2 and !pictographic(cp));
            try std.testing.expect(!hangulVowel(cp) and !hangulFinal(cp) and !kanaVoice(cp));
        }
        if (mark(cp) != contains(&marks, cp) or spacingMark(cp) != contains(&spacing_marks, cp) or
            pictographic(cp) != contains(&extended_pictographic, cp) or
            textEmojiBase(cp) != contains(&text_emoji_bases, cp) or
            (cellWidth(cp) == 2) != (regional(cp) or textEmojiBase(cp) or contains(&wide, cp)))
        {
            std.debug.print("fast path mismatch at U+{X}\n", .{cp});
            return error.TableMismatch;
        }
    }
}

test "intervals sorted and disjoint" {
    for ([_][]const Interval{ &wide, &marks, &extended_pictographic }) |table| {
        var last: u21 = 0;
        for (table) |range| {
            try std.testing.expect(last < range[0] and range[0] <= range[1]);
            last = range[1];
        }
    }
}

test "halfwidth voiced kana are two cells and one editing unit" {
    const expect = std.testing.expect;
    try expect(width("ｶﾞﾊﾟｳﾞｫ") == 7);
    for ([_][]const u8{ "ｶﾞ", "ﾊﾟ", "ｳﾞ", "ﾜﾞ" }) |pair| {
        const g = next(pair).?;
        try expect(g.len == pair.len and g.width == 2);
        try expect(previous(pair) == 0);
        try expect(snap(pair, 3, false) == 0);
        try expect(snap(pair, 3, true) == pair.len);
    }
    try expect(next("Aﾞ").?.len == 1 and width("ﾞ") == 1);
}

test "reverse movement and snapping match forward iteration at every byte" {
    const parts = [_][]const u8{
        "ب\u{651}\u{200c}", "ی\u{200c}\u{200c}",                  "ی",       "\u{200c}",                   "می\u{200c}خواهم",
        "a",                 "e\u{301}",                            "🇯",     "🇵",                       "🇨",
        "\u{200d}",          "💻",                                "🧑",     "🏿",                       "❤️",
        "\u{fe0f}",          "#️⃣",                             "か",      "ｶ",                        "ﾞ",
        "葛\u{e0100}",      "👩‍👩‍👧‍👧",           "\u{3099}", "\t",                         "\x80",
        "\u{301}" ** 5,      "\xff",                                "\xc2",     "👨🏽‍🤝‍👨🏻", "ᄒ",
        "ᅡ",               "ᆫ",                                 "하",      "한",                        "क",
        "ि",               "ب",                                  "ْ",       "↕",                        "⇔",
        "👩🏻‍⚕️", "👩🏻‍❤️‍💋‍👨🏾", "\u{301}",  "\u{300}",                    "\u{e0100}",
    };
    var prng = std.Random.DefaultPrng.init(4241592);
    const rand = prng.random();
    var buf: [160]u8 = undefined;
    for (0..40) |_| {
        var n: usize = 0;
        while (true) {
            const part = parts[rand.uintLessThan(usize, parts.len)];
            if (part.len > buf.len - n) break;
            @memcpy(buf[n..][0..part.len], part);
            n += part.len;
        }
        try expectBoundaries(buf[0..n]);
    }
}

fn expectBoundaries(str: []const u8) !void {
    var i: usize = 0;
    while (next(str[i..])) |g| {
        const end = i + g.len;
        try std.testing.expectEqual(i, previous(str[0..end]));
        try std.testing.expectEqual(g, next(str[i..end]).?);
        for (i..end) |at| {
            try std.testing.expectEqual(i, snap(str, at, false));
            try std.testing.expectEqual(if (at == i) i else end, snap(str, at, true));
        }
        i = end;
    }
}

test "reverse search skips exhausted continuations without losing a packed prefix" {
    const accents = "\u{301}" ** 96;
    for ([_][]const u8{
        "A" ++ accents,
        "👩🏻‍❤️‍💋‍👨🏾" ++ accents,
        "👩🏻‍❤‍💋‍👨🏾" ++ ("\u{fe0f}🏻" ** 48),
        "🚶🏻‍♀️‍➡️" ++ ("\u{200d}\u{e0100}ि" ** 32),
        "🇯🇵🇨" ++ ("ﾞ\u{301}ᅡᆫ" ** 24),
        "ب\u{651}\u{200c}" ++ ("\u{200c}" ** 96),
        "A" ++ accents ++ "🏻\u{301}\u{301}",
        "\xff" ++ accents ++ "\x80",
    }) |run| {
        try std.testing.expect(anchorBefore(run, run.len) >= run.len - max_glyph_bytes);
        try expectBoundaries(run);
    }
    try expectBoundaries(("🇦" ** 17) ++ accents ++ ("🇧" ** 18));
    try expectBoundaries(("👩‍" ** 18) ++ "👩" ++ accents ++ "👩‍💻");
}

fn expectUnit(bytes: []const u8, cols: u2) !void {
    const g = next(bytes).?;
    try std.testing.expectEqual(bytes.len, g.len);
    try std.testing.expectEqual(cols, g.width);
    try std.testing.expectEqual(@as(usize, 0), previous(bytes));
    var buf: [max_glyph_bytes]u8 = undefined;
    var n: usize = try std.unicode.utf8Encode(g.cp, &buf);
    for (g.extra) |token| {
        if (token == 0) break;
        for (expand(token)) |cp| {
            if (cp == 0) break;
            n += try std.unicode.utf8Encode(cp, buf[n..]);
        }
    }
    try std.testing.expectEqualStrings(bytes, buf[0..n]);
}

test "all modern Hangul syllables preserve bytes and take one wide editing step" {
    for (0xac00..0xd7a4) |index| {
        const syllable: u21 = @intCast(index);
        const offset = syllable - 0xac00;
        var buf: [9]u8 = undefined;
        _ = try std.unicode.utf8Encode(syllable, &buf);
        try expectUnit(buf[0..3], 2);
        const final = offset % 28;
        if (final != 0) {
            _ = try std.unicode.utf8Encode(syllable - final, buf[3..]);
            _ = try std.unicode.utf8Encode(0x11a7 + final, buf[6..]);
            try expectUnit(buf[3..], 2);
        }
        _ = try std.unicode.utf8Encode(0x1100 + offset / (21 * 28), &buf);
        _ = try std.unicode.utf8Encode(0x1161 + offset / 28 % 21, buf[3..]);
        try expectUnit(if (final == 0) buf[0..6] else &buf, 2);
    }
    try expectUnit("한\u{301}", 2);
    for ([_][]const u8{ "한ᆫ", "ᄒᆫ", "하ᅡ", "ㅎᅡ", "Aᅡ" }) |s| {
        try std.testing.expect(next(s).?.len < s.len);
    }
}

test "combining marks preserve the original spelling across scripts" {
    for ([_][]const u8{ "И\u{306}", "a\u{302}\u{301}", "ب\u{651}\u{64e}", "ש\u{5b8}\u{5c1}", "क\u{941}", "ก\u{e49}" }) |s| {
        try expectUnit(s, 1);
    }
    try std.testing.expectEqual(@as(usize, 2), width("कि"));
    try std.testing.expectEqual(@as(u21, replacement), scalar(0x200c));
}

test "spacing vowels share a wide glyph and flags reserve both columns while typing" {
    for ([_][]const u8{ "कि", "की", "গি", "கொ", "🇯", "🇯🇵", "✌", "✌️", "✌🏻" }) |s| {
        try expectUnit(s, 2);
        try std.testing.expectEqual(@as(usize, 0), fitPrefix(s, 1, false).bytes);
    }
    try expectUnit("✌︎", 1);
    // U+102B is Mc but has its own grapheme boundary. U+093F is attached.
    try std.testing.expectEqual(@as(usize, 3), next("ကါ").?.len);
    try std.testing.expectEqual(@as(u21, replacement), scalar(0x93f));
}

test "joiners cannot absorb flags, math symbols or isolated skin tones" {
    const prefix = "🌊\u{200d}";
    for ([_][]const u8{ prefix ++ "🇧🇷", prefix ++ "⇔", prefix ++ "🏽" }) |s| {
        try std.testing.expectEqual("🌊".len, next(s).?.len);
        try std.testing.expectEqual(@as(u21, replacement), next(s["🌊".len..]).?.cp);
        try std.testing.expectEqual(prefix.len, previous(s));
    }
    try expectUnit("⇔\u{fe0f}", 1);
    try expectUnit("🇧🇷\u{301}", 2);
    try expectUnit("👩‍👩‍👧‍👦", 2);
    try expectUnit("🧑🏾‍🤝‍🧑🏻", 2);
}

test "long emoji preserve each completed prefix, cursor boundaries and trailing text" {
    for ([_][]const u8{ "👨‍❤️‍💋‍👨", "👩🏻‍❤‍💋‍👨🏾", "🧑🏿‍❤️‍🧑🏻", "👩🏻‍❤️‍💋‍👨🏾", "👩‍❤️‍💋‍👩🏼", "👨🏿‍❤️‍💋‍👨", "🚶🏻‍♀️‍➡️", "🏃🏿‍♂️‍➡️", "🧎🏾‍♀️‍➡️" }) |s| {
        try expectUnit(s, 2);
        for (1..s.len) |i| {
            try std.testing.expectEqual(0, snap(s, i, false));
            try std.testing.expectEqual(s.len, snap(s, i, true));
            const prefix = s[0..i];
            if (!std.unicode.utf8ValidateSlice(prefix)) continue;
            if (std.mem.endsWith(u8, prefix, "\u{200d}")) {
                try std.testing.expectEqual(i - 3, previous(prefix));
                try std.testing.expectEqual(0xfffd, next(prefix[i - 3 ..]).?.cp);
            } else try expectUnit(prefix, 2);
        }
    }
    const msg = "👩🏻‍❤️‍💋‍👨🏾";
    try std.testing.expectEqual(35, msg.len);
    try std.testing.expectEqual(msg.len, next(msg ++ "A").?.len);
    try std.testing.expectEqual(msg.len, previous(msg ++ "A"));
    try std.testing.expectEqual(msg.len, next(msg ++ "\u{200d}").?.len);
    try std.testing.expectEqual(0xfffd, next("\u{e0067}").?.cp);
}

test "minimally qualified kisses preserve the absent selector and stop before incomplete joins" {
    const t = std.testing;
    const prefix = "🧑🏻‍❤‍💋";
    const kiss = prefix ++ "\u{200d}🧑🏼";
    try expectUnit(kiss, 2);
    const glyph = next(kiss).?;
    try t.expectEqual([2]u21{ joiner, '💋' }, unpack(glyph.extra[1]));
    try t.expectEqual(0, fitPrefix(kiss, 1, false).bytes);
    try t.expectEqual(kiss.len, fitPrefix(kiss ++ "!", 2, false).bytes);
    for ([_][]const u8{ "", "X", "\xff", "\xf0\x9f", "🇯🇵", "💻" }) |suffix| {
        var buf: [max_glyph_bytes]u8 = undefined;
        const s = try std.fmt.bufPrint(&buf, prefix ++ "\u{200d}{s}", .{suffix});
        try t.expectEqual(next(prefix).?, next(s).?);
        try t.expectEqual(replacement, next(s[prefix.len..]).?.cp);
    }
}

test "triples are a closed set and legacy pair decoding fails visibly" {
    for (tone_heart..person_tone + people.len * 5) |value| {
        const token: u21 = @intCast(value);
        const parts = expand(token);
        try std.testing.expectEqual([2]u21{ replacement, 0 }, unpack(token));
        try std.testing.expect(hasJoiner(token));
        for (parts) |cp| {
            try std.testing.expect(cp != 0 and cp != replacement and continuation(cp) == cp);
        }
    }
    for ([_]u21{ tone_heart - 1, person_tone + people.len * 5, 0x1fffff }) |token| {
        try std.testing.expectEqual([3]u21{ replacement, 0, 0 }, expand(token));
    }
}

test "an extra combining mark cannot shrink an earlier packed glyph on backspace" {
    const prefix = "👩🏻‍⚕️\u{301}";
    try expectUnit(prefix, 2);
    for ([_][]const u8{ prefix ++ "\u{300}", prefix ++ "\u{3099}", prefix ++ "\u{e0100}" }) |s| {
        try std.testing.expectEqual(next(prefix).?, next(s).?);
        try std.testing.expectEqual(prefix.len, previous(s));
        try std.testing.expectEqual(prefix.len, snap(s, prefix.len, false));
        try std.testing.expectEqual(3, width(s));
        try std.testing.expectEqual(replacement, next(s[prefix.len..]).?.cp);
    }
}

test "ZWNJ is a bounded continuation of an Arabic letter only" {
    const t = std.testing;
    const z = "\u{200c}";
    try expectUnit("ی" ++ z, 1);
    try expectUnit("ب\u{651}\u{64e}" ++ z, 1);
    try expectUnit("پ" ++ z ++ "\u{64e}", 1);
    const word = "می" ++ z ++ "خواهم";
    try t.expectEqual(7, width(word));
    try t.expectEqual("می".len + z.len, fitPrefix(word, 2, false).bytes);
    try t.expectEqual("م".len, snap(word, "می".len, false));
    try t.expectEqual("می".len + z.len, snap(word, "می".len, true));
    try t.expectEqual(replacement, continuation(non_joiner));
    try t.expectEqual(replacement, expand(non_joiner)[0]);
    for ([_][]const u8{ "", " ", "1", "x", "👩", "ی" ++ z, "ب" ++ "\u{64e}" ** 3 }) |prefix| {
        var buf: [40]u8 = undefined;
        const line = try std.fmt.bufPrint(&buf, "{s}{s}", .{ prefix, z });
        try t.expectEqual(prefix.len, previous(line));
        try t.expectEqual(replacement, next(line[prefix.len..]).?.cp);
        try t.expect(!validEditScalar(non_joiner, "", prefix));
    }
}

test "common wide pairs and their combining tails agree with full decoding" {
    var bytes: [32]u8 = undefined;
    var generator = std.Random.DefaultPrng.init(20260218);
    const random = generator.random();
    const tails = [_][]const u8{ "", "猫", "。", "が", "\u{3099}", "\u{309a}", "\u{fe00}", "\u{e0100}", "\u{11a8}", "🙂", "🇹🇭", "字\u{301}", "\xe3\x82", "\xff" };
    for (0..16000) |i| {
        const cp: u21 = switch (i % 4) {
            0 => random.intRangeAtMost(u21, 0x3000, 0x30ff),
            1 => random.intRangeAtMost(u21, 0x3400, 0x9fff),
            2 => random.intRangeAtMost(u21, 0xac00, 0xd7a3),
            else => random.intRangeAtMost(u21, 0xff01, 0xff61),
        };
        const n: usize = try std.unicode.utf8Encode(cp, &bytes);
        const tail = tails[random.uintLessThan(usize, tails.len)];
        @memcpy(bytes[n..][0..tail.len], tail);
        const text = bytes[0 .. n + tail.len];
        try std.testing.expectEqualDeep(extended(text, decode(text)), next(text).?);
    }
}
