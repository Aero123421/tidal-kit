//! Optional line breaks for mixed Latin and East Asian prose. This is a
//! local pair policy, not dictionary segmentation or a UAX #14 implementation.
//! The caller decides whether a unit is a display glyph or an editable cluster.
const uni = @import("unicode.zig");

pub const Kind = enum {
    other,
    ideograph,
    open,
    close,
    latin_open,
    latin_close,
    space,
    glue,

    fn east(k: Kind) bool {
        return k == .ideograph or k == .open or k == .close;
    }
};

/// ASCII spaces and editor tabs have a separate consumption policy in each
/// caller. Never turn punctuation inside a Latin identifier into a new break.
pub fn between(a: Kind, b: Kind) bool {
    if (!a.east() and !b.east()) return false;
    if (a == .open or a == .latin_open or a == .space or a == .glue) return false;
    return b != .close and b != .latin_close and b != .space and b != .glue;
}

pub fn first(bytes: []const u8) Kind {
    const c: u21 = if (bytes[0] < 0x80) bytes[0] else uni.next(bytes).?.cp;
    if (c < 0x80) return switch (c) {
        ' ', '\t' => .space,
        '(', '[', '{', '$' => .latin_open,
        ')', ']', '}', ',', '.', ';', ':', '!', '?', '%' => .latin_close,
        else => .other,
    };
    switch (c) {
        // Pairs, including halfwidth forms.
        '「', '『', '【', '〔', '〈', '《', '〖', '〘', '〚', '〝', '｢', '（', '［', '｛', '￥' => return .open,
        '」', '』', '】', '〕', '〉', '》', '〗', '〙', '〛', '〞', '〟', '｣', '）', '］', '｝' => return .close,
        '‘', '“', '«', '‹', '¥', '£', '€' => return .latin_open,
        '’', '”', '»', '›', '…', '‥', '‼', '⁇', '⁈', '⁉', '‰', '°', '℃' => return .latin_close,
        // Japanese stops, repetition signs, prolonged sound marks and small kana.
        '、',
        '。',
        '，',
        '．',
        '：',
        '；',
        '？',
        '！',
        '％',
        '・',
        '･',
        '｡',
        '､',
        'ー',
        'ｰ',
        '〜',
        '～',
        '々',
        '〻',
        'ヽ',
        'ヾ',
        'ゝ',
        'ゞ',
        '゛',
        '゜',
        'ぁ',
        'ぃ',
        'ぅ',
        'ぇ',
        'ぉ',
        'っ',
        'ゃ',
        'ゅ',
        'ょ',
        'ゎ',
        'ゕ',
        'ゖ',
        'ァ',
        'ィ',
        'ゥ',
        'ェ',
        'ォ',
        'ッ',
        'ャ',
        'ュ',
        'ョ',
        'ヮ',
        'ヵ',
        'ヶ',
        'ｧ'...'ｯ',
        0x31f0...0x31ff,
        0x1b132,
        0x1b150...0x1b152,
        0x1b155,
        0x1b164...0x1b167,
        => return .close,
        0x00a0, 0x202f, 0x2060, 0xfeff => return .glue,
        else => {},
    }
    return switch (c) {
        0x1100...0x11ff,
        0x2e80...0x30ff,
        0x3100...0x31ef,
        0x3200...0x9fff,
        0xa960...0xa97f,
        0xac00...0xd7ff,
        0xf900...0xfaff,
        0xff01...0xffef,
        0x1aff0...0x1b16f,
        0x20000...0x323af,
        => .ideograph,
        else => .other,
    };
}
