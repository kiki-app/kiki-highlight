const std = @import("std");
const highlight = @import("highlight.zig");

const usage =
    \\bench [--iters N] <file> [<file>...]
    \\
    \\Options:
    \\  --iters N   Number of timed iterations per file (default 200).
    \\
;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    const args = try init.minimal.args.toSlice(arena);

    var iters: u32 = 200;
    var files: std.ArrayList([]const u8) = .empty;

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--iters")) {
            i += 1;
            if (i >= args.len) return usageError(io);
            iters = try std.fmt.parseInt(u32, args[i], 10);
            if (iters == 0) return usageError(io);
        } else if (std.mem.eql(u8, a, "-h") or std.mem.eql(u8, a, "--help")) {
            try print(io, usage);
            return;
        } else {
            try files.append(arena, a);
        }
    }
    if (files.items.len == 0) return usageError(io);

    var total_bytes: u64 = 0;
    var total_decorations: u64 = 0;
    var total_ns: u64 = 0;

    for (files.items) |path| {
        const source = try std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(std.math.maxInt(u32)));
        defer allocator.free(source);

        const dot = std.mem.findScalarLast(u8, path, '.') orelse {
            printErr(io, "bench: cannot detect language from '{s}', skipping\n", .{path});
            continue;
        };
        const lang = path[dot + 1 ..];
        if (highlight.Language.fromName(lang) == null) {
            printErr(io, "bench: cannot detect language from '{s}', skipping\n", .{path});
            continue;
        }

        for (0..10) |_| {
            const s = try highlight.generate(allocator, lang, source);
            allocator.free(s);
        }

        const t0 = std.Io.Clock.Timestamp.now(io, .awake);
        var decoration_count: u64 = 0;
        for (0..iters) |_| {
            const s = try highlight.generate(allocator, lang, source);
            decoration_count += s.len;
            allocator.free(s);
        }
        const ns: u64 = @intCast(t0.untilNow(io).raw.nanoseconds);

        const bytes = @as(u64, source.len) * iters;
        try report(io, path, lang, source.len, iters, bytes, decoration_count, ns);

        total_bytes += bytes;
        total_decorations += decoration_count;
        total_ns += ns;
    }

    if (files.items.len > 1) {
        try print(io, "\n");
        try report(io, "TOTAL", "-", 0, 0, total_bytes, total_decorations, total_ns);
    }
}

fn report(
    io: std.Io,
    path: []const u8,
    lang: []const u8,
    file_bytes: usize,
    iters: u32,
    bytes: u64,
    decorations: u64,
    ns: u64,
) !void {
    const sec = @as(f64, @floatFromInt(@max(ns, 1))) / 1e9;
    const mb_s = (@as(f64, @floatFromInt(bytes)) / 1_048_576.0) / sec;
    const decoration_s = @as(f64, @floatFromInt(decorations)) / sec;

    var buf: [1024]u8 = undefined;
    var w = std.Io.File.stdout().writer(io, &buf);
    if (iters != 0) {
        try w.interface.print(
            "{s: <30} lang={s: <10} size={d: >8} B  iters={d: <4}  {d: >6.1} MB/s  {d: >10.0} deco/s\n",
            .{ path, lang, file_bytes, iters, mb_s, decoration_s },
        );
    } else {
        try w.interface.print(
            "{s: <30} lang={s: <10}                                {d: >6.1} MB/s  {d: >10.0} deco/s\n",
            .{ path, lang, mb_s, decoration_s },
        );
    }
    w.interface.flush() catch {};
}

fn print(io: std.Io, text: []const u8) !void {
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

fn usageError(io: std.Io) !void {
    printErr(io, "{s}", .{usage});
    std.process.exit(2);
}
