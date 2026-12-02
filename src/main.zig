const std = @import("std");
const highlight = @import("highlight.zig");

const usage =
    \\kh [options] [file...]
    \\
    \\  Print files with syntax highlighting.
    \\
    \\Options:
    \\  -l, --lang LANG     Force language for all files (otherwise inferred from extension).
    \\  -n, --line-numbers  Show line numbers.
    \\  -s, --spec          Print raw "start..end tag" decorations instead of colored text.
    \\      --list          List supported languages.
    \\  -h, --help          Show this help.
    \\
    \\Examples:
    \\  kh file.py                 # colored output
    \\  kh a.py b.rs c.ts          # multiple files, per-file language
    \\  kh -n file.py              # with line numbers
    \\  kh file.py | less -R       # pipe colors through a pager
    \\  kh -s file.py              # "start..end tag" lines per decoration
    \\  cat f.py | kh -l py        # read stdin (lang must be explicit)
    \\
;

/// ANSI colors for dark themes. Standard ANSI lacks dedicated gray codes, so
/// white and bright black are used for `low` and `bottom`.
fn ansiCode(tag: highlight.Tag) []const u8 {
    return switch (tag) {
        .top => "\x1b[31m", // Red
        .high => "\x1b[32m", // Green
        .normal => "",
        .low => "\x1b[37m", // White
        .bottom => "\x1b[90m", // Bright black
    };
}

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    const args = try init.minimal.args.toSlice(arena);

    var spec_dump = false;
    var line_numbers = false;
    var lang_override: ?[]const u8 = null;
    var files: std.ArrayList([]const u8) = .empty;
    var end_of_opts = false;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (end_of_opts) {
            try files.append(arena, a);
        } else if (std.mem.eql(u8, a, "--")) {
            end_of_opts = true;
        } else if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            try writeAllToStdout(io, usage);
            return;
        } else if (std.mem.eql(u8, a, "--list")) {
            try listLanguages(io);
            return;
        } else if (std.mem.eql(u8, a, "-s") or std.mem.eql(u8, a, "--spec")) {
            spec_dump = true;
        } else if (std.mem.eql(u8, a, "-n") or std.mem.eql(u8, a, "--line-numbers")) {
            line_numbers = true;
        } else if (std.mem.eql(u8, a, "-l") or std.mem.eql(u8, a, "--lang")) {
            i += 1;
            if (i >= args.len) return fatalUsage(io);
            lang_override = args[i];
        } else if (std.mem.startsWith(u8, a, "--lang=")) {
            lang_override = a["--lang=".len..];
        } else if (std.mem.eql(u8, a, "-")) {
            try files.append(arena, a);
        } else if (std.mem.startsWith(u8, a, "-")) {
            return fatalUsage(io);
        } else {
            try files.append(arena, a);
        }
    }

    // No positional arguments: read from stdin (requires -l because language cannot be inferred).
    if (files.items.len == 0) try files.append(arena, "-");

    var buf: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(io, &buf);
    const writer = &stdout.interface;

    var any_err = false;
    for (files.items, 0..) |file, idx| {
        if (files.items.len > 1) {
            writeFileHeader(writer, file, idx, spec_dump) catch return;
        }
        renderFile(allocator, io, writer, file, lang_override, spec_dump, line_numbers) catch |err| switch (err) {
            error.WriteFailed => return, // Broken pipe; stop cleanly
            error.CannotInferLanguage => {
                printErr(io, "kh: cannot infer language from '{s}', pass -l LANG\n", .{file});
                any_err = true;
            },
            else => {
                printErr(io, "kh: {s}: {s}\n", .{ file, @errorName(err) });
                any_err = true;
            },
        };
    }

    stdout.interface.flush() catch return;
    if (any_err) std.process.exit(1);
}

fn renderFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    writer: *std.Io.Writer,
    path: []const u8,
    lang_override: ?[]const u8,
    spec_dump: bool,
    line_numbers: bool,
) !void {
    const lang = lang_override orelse ext: {
        const dot = std.mem.findScalarLast(u8, path, '.') orelse return error.CannotInferLanguage;
        const ext = path[dot + 1 ..];
        if (highlight.Language.fromName(ext) == null) return error.CannotInferLanguage;
        break :ext ext;
    };

    const source = try loadFile(allocator, io, path);
    defer allocator.free(source);

    const decorations = try highlight.generate(allocator, lang, source);
    defer allocator.free(decorations);

    if (spec_dump) {
        for (decorations) |d| {
            try writer.print("{d}..{d} {s}\n", .{ d.start, d.end, @tagName(d.tag) });
        }
    } else {
        try printAnsi(writer, source, decorations, line_numbers);
    }
}

fn listLanguages(io: std.Io) !void {
    var buf: [1024]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    for (std.enums.values(highlight.Language)) |lang| {
        w.interface.print("{s}\n", .{@tagName(lang)}) catch return;
    }
    w.interface.flush() catch {};
}

fn writeFileHeader(
    writer: *std.Io.Writer,
    path: []const u8,
    index: usize,
    spec_dump: bool,
) !void {
    if (index > 0) try writer.writeAll("\n");
    if (spec_dump) {
        try writer.print("# file: {s}\n", .{path});
    } else {
        try writer.print("\x1b[90m==> {s} <==\x1b[0m\n", .{path});
    }
}

fn fatalUsage(io: std.Io) !void {
    printErr(io, "{s}", .{usage});
    std.process.exit(2);
}

fn writeAllToStdout(io: std.Io, text: []const u8) !void {
    var buf: [1024]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    w.interface.writeAll(text) catch return;
    w.interface.flush() catch {};
}

fn printErr(io: std.Io, comptime fmt: []const u8, args: anytype) void {
    var buf: [1024]u8 = undefined;
    var w = std.Io.File.stderr().writer(io, &buf);
    w.interface.print(fmt, args) catch {};
    w.interface.flush() catch {};
}

fn loadFile(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    if (std.mem.eql(u8, path, "-")) {
        var reader_buf: [4096]u8 = undefined;
        var r = std.Io.File.stdin().reader(io, &reader_buf);
        return r.interface.allocRemaining(allocator, .limited(std.math.maxInt(u32)));
    }
    return std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(std.math.maxInt(u32)));
}

const reset = "\x1b[0m";
const line_number_color = "\x1b[90m";

fn printAnsi(
    writer: *std.Io.Writer,
    source: []const u8,
    decorations: []const highlight.Decoration,
    line_numbers: bool,
) !void {
    var line: u32 = 1;
    var pending_prefix: bool = true; // Emit line 1 prefix before the first byte
    const width: u8 = if (line_numbers) decimalWidth(countLines(source)) else 0;

    var pos: u32 = 0;
    for (decorations) |d| {
        if (d.start > pos) {
            try writeSpan(writer, source[pos..d.start], &line, &pending_prefix, width, "");
        }
        const code = ansiCode(d.tag);
        try writer.writeAll(code);
        try writeSpan(writer, source[d.start..d.end], &line, &pending_prefix, width, code);
        try writer.writeAll(reset);
        pos = d.end;
    }
    if (pos < source.len) {
        try writeSpan(writer, source[pos..], &line, &pending_prefix, width, "");
    }
}

fn writeSpan(
    writer: *std.Io.Writer,
    bytes: []const u8,
    line: *u32,
    pending_prefix: *bool,
    width: u8,
    current_color: []const u8,
) !void {
    if (width == 0) {
        try writer.writeAll(bytes);
        return;
    }
    var i: usize = 0;
    while (i < bytes.len) {
        if (pending_prefix.*) {
            if (current_color.len > 0) try writer.writeAll(reset);
            try writeLinePrefix(writer, line.*, width);
            if (current_color.len > 0) try writer.writeAll(current_color);
            pending_prefix.* = false;
        }
        const nl = std.mem.findScalar(u8, bytes[i..], '\n') orelse {
            try writer.writeAll(bytes[i..]);
            return;
        };
        const end = i + nl + 1;
        try writer.writeAll(bytes[i..end]);
        line.* += 1;
        pending_prefix.* = true;
        i = end;
    }
}

fn writeLinePrefix(writer: *std.Io.Writer, line: u32, width: u8) !void {
    var buf: [16]u8 = undefined;
    const s = std.mem.print(&buf, "{d}", .{line}) catch unreachable;
    try writer.writeAll(line_number_color);
    if (s.len < width) {
        for (0..width - s.len) |_| try writer.writeByte(' ');
    }
    try writer.writeAll(s);
    try writer.writeAll(" │ ");
    try writer.writeAll(reset);
}

fn countLines(source: []const u8) u32 {
    var n: u32 = 1;
    for (source) |c| {
        if (c == '\n') n += 1;
    }
    return n;
}

fn decimalWidth(n: u32) u8 {
    var w: u8 = 1;
    var x = n;
    while (x >= 10) : (x /= 10) w += 1;
    return w;
}

test "all" {
    _ = @import("highlight.zig");
}

test "countLines and decimalWidth" {
    try std.testing.expectEqual(@as(u32, 1), countLines(""));
    try std.testing.expectEqual(@as(u32, 1), countLines("abc"));
    try std.testing.expectEqual(@as(u32, 3), countLines("a\nb\nc"));
    try std.testing.expectEqual(@as(u8, 1), decimalWidth(1));
    try std.testing.expectEqual(@as(u8, 2), decimalWidth(10));
    try std.testing.expectEqual(@as(u8, 3), decimalWidth(999));
}

test "printAnsi renders decorations and line numbers" {
    const src = "return 1;\n";
    const decorations = try highlight.generate(std.testing.allocator, "c", src);
    defer std.testing.allocator.free(decorations);

    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try printAnsi(&out.writer, src, decorations, true);

    const rendered = out.written();
    try std.testing.expect(std.mem.find(u8, rendered, "1 │ ") != null);
    try std.testing.expect(std.mem.find(u8, rendered, "\x1b[31mreturn\x1b[0m") != null);
    try std.testing.expect(std.mem.find(u8, rendered, "\x1b[32m1\x1b[0m") != null);
}
