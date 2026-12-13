//! Shared reduction for terminal dots and image pixels. Bin boundaries
//! round to the nearest sample. The same cut is used for hit testing.
const std = @import("std");

pub fn cut(count: usize, x: usize, width: usize) usize {
    return x * (count / width) + (x * (count % width) + width / 2) / width;
}

pub fn bucket(count: usize, i: usize, width: usize) usize {
    return @intCast((@as(u128, i + 1) * width - 1 - width / 2) / count);
}

pub fn dot(count: usize, i: usize, columns: usize) usize {
    const width = 2 * columns;
    if (count == 1) return columns - 1;
    if (count > columns) return bucket(count, i, width);
    return (i * (width - 1) + (count - 1) / 2) / (count - 1);
}

/// A missing sample breaks the line even inside one output column.
/// Keep both endpoints for joining adjacent columns in chronological order.
pub const Run = struct {
    first: f32,
    last: f32,
    low: f32,
    high: f32,
};

pub fn take(samples: []const f32, i: *usize) ?Run {
    var j = i.*;
    const start = samples[j];
    j += 1;
    if (!std.math.isFinite(start)) {
        i.* = j;
        return null;
    }
    var low = start;
    var high = start;
    while (j < samples.len and std.math.isFinite(samples[j])) : (j += 1) {
        low = @min(low, samples[j]);
        high = @max(high, samples[j]);
    }
    i.* = j;
    return .{ .first = start, .last = samples[j - 1], .low = low, .high = high };
}

/// Union any number of vertical spans in constant time each. Only the two
/// boundary words need masks. For intervening words keep the farthest end.
pub const Word = struct {
    bits: u64 = 0,
    until: usize = 0,

    pub fn add(words: []Word, top: usize, bottom: usize) void {
        const a = top / 64;
        const b = bottom / 64;
        const all: u64 = std.math.maxInt(u64);
        const start = all << @intCast(top % 64);
        const end = all >> @intCast(63 - bottom % 64);
        if (a == b) {
            words[a].bits |= start & end;
        } else {
            words[a].bits |= start;
            words[b].bits |= end;
            words[a].until = @max(words[a].until, b);
        }
    }

    pub fn read(word: Word, index: usize, until: *usize) u64 {
        const mask = if (index < until.*) std.math.maxInt(u64) else word.bits;
        until.* = @max(until.*, word.until);
        return mask;
    }
};
