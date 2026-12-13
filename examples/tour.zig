//! Record an actual Projects session for the starter guide. Run zig build tour.
//! CSS reveals each captured grid once. Without motion the first grid stays.
const std = @import("std");
const ui = @import("tidal");
const projects = @import("projects.zig");

const header =
    \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 896 468" width="896" height="468" role="img" aria-labelledby="title desc">
    \\<title id="title">Tidal Kit · Project review</title>
    \\<desc id="desc">Type invoice to filter six projects. Press Enter to review Invoice export, then Enter to mark it complete. Press Escape to clear the filter.</desc>
    \\<style>
    \\@media (prefers-reduced-motion:no-preference) {
    \\  .filter {animation:filter 4.9s step-end 1}
    \\  .review {animation:review 4.9s step-end 1}
    \\  .complete {animation:complete 4.9s step-end 1}
    \\  @keyframes filter {0%,100%{opacity:0} 24%{opacity:1}}
    \\  @keyframes review {0%,100%{opacity:0} 46%{opacity:1}}
    \\  @keyframes complete {0%,100%{opacity:0} 72%{opacity:1}}
    \\}
    \\</style>
    \\<rect x="1" y="1" width="894" height="466" rx="16" fill="#0b0e18" stroke="#30405b" stroke-width="2"/>
    \\<path d="M2 52V17Q2 2 17 2H879Q894 2 894 17V52" fill="#141d30"/>
    \\<path d="M2 52H894" stroke="#30405b"/>
    \\<g transform="translate(34 18)" fill="none" stroke-linecap="round" stroke-width="3">
    \\<path d="M0 4Q7 -2 14 4T28 4" stroke="#73ebcf"/>
    \\<path d="M0 12Q7 6 14 12T28 12" stroke="#78b6ff"/>
    \\</g>
    \\<text x="78" y="32" font-family="system-ui,sans-serif" font-size="17" font-weight="600" fill="#eff6ff">Tidal Kit</text>
    \\<path d="M171 15V38" stroke="#445876"/>
    \\<text x="193" y="32" font-family="ui-monospace,monospace" font-size="15" fill="#bfd0ed">zig build projects</text>
    \\
;

const Shot = struct {
    class: []const u8,
    keys: []const u8,
    hint: []const u8,
    cap: []const u8,
    expected: []const u8,
};

const shots = [_]Shot{
    .{ .class = "start", .keys = "", .hint = "Type", .cap = "invoice", .expected = "6 of 6 projects" },
    .{ .class = "filter", .keys = "invoice", .hint = "Review", .cap = "Enter", .expected = "In progress  50%" },
    .{ .class = "review", .keys = "\r", .hint = "Complete", .cap = "Enter", .expected = "Update project" },
    .{ .class = "complete", .keys = "\r", .hint = "Clear filter", .cap = "Esc", .expected = "Complete  100%" },
};

pub fn main() !void {
    var storage: projects.Storage = undefined;
    var model = try projects.init(&storage);
    var screen = try ui.testing.init(std.heap.page_allocator, &model, 84, 20, .{});
    defer screen.deinit();
    var out = std.io.bufferedWriter(std.io.getStdOut().writer());
    const writer = out.writer();
    try writer.writeAll(header);
    for (shots, 0..) |shot, i| {
        screen.feed(shot.keys);
        _ = screen.step(0) orelse return error.MissingFrame;
        try screen.expectContains(shot.expected);
        try writer.print(
            \\<g class="{s}" opacity="{d}">
            \\<rect x="580" y="5" width="310" height="42" fill="#141d30"/>
            \\<text x="760" y="32" font-family="system-ui,sans-serif" font-size="15" text-anchor="end" fill="#b6c8e5">{s}</text>
            \\<rect x="774" y="12" width="86" height="29" rx="7" stroke="#426566" fill="#173437"/>
            \\<text x="817" y="32" font-family="ui-monospace,monospace" font-weight="bold" font-size="15" text-anchor="middle" fill="#94ffe5">{s}</text>
            \\<g transform="translate(28 52)">
            \\
        , .{ shot.class, @intFromBool(i == 0), shot.hint, shot.cap });
        try screen.writeSvg(writer);
        try writer.writeAll("</g></g>\n");
    }
    try writer.writeAll("</svg>\n");
    try out.flush();
}
