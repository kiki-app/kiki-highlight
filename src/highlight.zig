//! Minimal, fast syntax highlighter.
//!
//! Assigns each token one of five importance levels (`Tag`) using a single-pass
//! comptime-specialized lexer. Built-in language specs live at the bottom of this file.

const std = @import("std");

// Language registry. Specs are defined at the bottom of this file.

/// Built-in languages supported by `generate`.
pub const Language = enum {
    zig,
    c,
    cpp,
    rust,
    javascript,
    typescript,
    python,
    go,
    java,
    ruby,
    bash,
    lua,
    sql,
    csharp,
    swift,
    dart,
    markdown,
    kiki,

    fn spec(comptime self: Language) LangSpec {
        return switch (self) {
            .zig => zig,
            .c => c,
            .cpp => cpp,
            .rust => rust,
            .javascript => javascript,
            .typescript => typescript,
            .python => python,
            .go => go,
            .java => java,
            .ruby => ruby,
            .bash => bash,
            .lua => lua,
            .sql => sql,
            .csharp => csharp,
            .swift => swift,
            .dart => dart,
            .markdown => markdown,
            .kiki => kiki,
        };
    }

    /// Look up a language by name or file extension (ASCII case-insensitive).
    pub fn fromName(name: []const u8) ?Language {
        const map = std.StaticStringMap(Language).initComptime(.{
            .{ "zig", .zig },
            .{ "c", .c },
            .{ "h", .c },
            .{ "cpp", .cpp },
            .{ "c++", .cpp },
            .{ "cxx", .cpp },
            .{ "cc", .cpp },
            .{ "hpp", .cpp },
            .{ "hxx", .cpp },
            .{ "hh", .cpp },
            .{ "rust", .rust },
            .{ "rs", .rust },
            .{ "javascript", .javascript },
            .{ "js", .javascript },
            .{ "mjs", .javascript },
            .{ "cjs", .javascript },
            .{ "jsx", .javascript },
            .{ "typescript", .typescript },
            .{ "ts", .typescript },
            .{ "tsx", .typescript },
            .{ "python", .python },
            .{ "py", .python },
            .{ "pyi", .python },
            .{ "go", .go },
            .{ "java", .java },
            .{ "ruby", .ruby },
            .{ "rb", .ruby },
            .{ "bash", .bash },
            .{ "sh", .bash },
            .{ "lua", .lua },
            .{ "sql", .sql },
            .{ "csharp", .csharp },
            .{ "cs", .csharp },
            .{ "c#", .csharp },
            .{ "swift", .swift },
            .{ "dart", .dart },
            .{ "markdown", .markdown },
            .{ "md", .markdown },
            .{ "kiki", .kiki },
            .{ "ki", .kiki },
        });
        var buf: [16]u8 = undefined;
        if (name.len > buf.len) return null;
        for (name, 0..) |ch, i| buf[i] = std.ascii.toLower(ch);
        return map.get(buf[0..name.len]);
    }
};

// Public API

/// Importance level for a highlighted span. Numeric values match `KH_*` in `include/kh.h`.
pub const Tag = enum(u8) {
    top = 0, // Top-level declarations, important control flow.
    high = 1, // Strings, numbers, selected literals/keywords.
    normal = 2, // Default undecorated text (never emitted).
    low = 3, // Scaffolding keywords, punctuation, operators.
    bottom = 4, // Comments.
};

/// A highlighted byte range `[start, end)` in the source buffer.
pub const Decoration = struct { start: u32, end: u32, tag: Tag };

/// Highlight `source` using the language named by `lang_name` (name or extension).
/// Caller owns the returned slice. Spans with `.normal` are omitted.
pub fn generate(allocator: std.mem.Allocator, lang_name: []const u8, source: []const u8) ![]Decoration {
    const lang = Language.fromName(lang_name) orelse return error.UnknownLanguage;
    if (source.len > std.math.maxInt(u32)) return error.SourceTooLarge;
    return switch (lang) {
        inline else => |l| scan(comptime l.spec(), allocator, source),
    };
}

// C API

const KhEmit = *const fn (user_data: ?*anyopaque, start: u32, end: u32, tag: c_int) callconv(.c) void;

comptime {
    if (@import("builtin").link_libc) @export(&kh_scan, .{ .name = "kh_scan" });
}

/// C entry point matching `include/kh.h`.
/// Returns 0 on success, 1 on unknown language, 2 on allocation or input error.
fn kh_scan(
    lang: ?[*:0]const u8,
    src: ?[*]const u8,
    src_len: usize,
    emit: ?KhEmit,
    user_data: ?*anyopaque,
) callconv(.c) c_int {
    const lang_ptr = lang orelse return 1;
    const emit_fn = emit orelse return 0;
    const src_slice: []const u8 = if (src_len == 0) "" else (src orelse return 2)[0..src_len];
    const allocator = std.heap.c_allocator;
    const decorations = generate(allocator, std.mem.span(lang_ptr), src_slice) catch |err| switch (err) {
        error.UnknownLanguage => return 1,
        else => return 2,
    };
    defer allocator.free(decorations);
    for (decorations) |d| {
        emit_fn(user_data, d.start, d.end, @backingInt(d.tag));
    }
    return 0;
}

// Spec author API

/// Block comment delimiters and nesting behavior.
pub const BlockComment = struct {
    open: []const u8,
    close: []const u8,
    nested: bool = false,
};

/// Byte cursor over source text passed to custom scanner hooks.
pub const Cursor = struct {
    src: []const u8,
    pos: u32,

    pub fn isAtEnd(self: Cursor) bool {
        return self.pos >= self.src.len;
    }

    pub fn peek(self: Cursor) ?u8 {
        return if (self.isAtEnd()) null else self.src[self.pos];
    }

    pub fn peekAt(self: Cursor, offset: u32) ?u8 {
        const idx: usize = @as(usize, self.pos) + offset;
        return if (idx >= self.src.len) null else self.src[idx];
    }

    pub fn remaining(self: Cursor) []const u8 {
        return self.src[self.pos..];
    }

    pub fn advance(self: *Cursor, n: u32) void {
        const end: u32 = @intCast(self.src.len);
        self.pos = if (n > end - self.pos) end else self.pos + n;
    }
};

/// Pattern matched against a neighboring token in an `IdentifierRule`.
pub const TokenMatch = union(enum) {
    keyword: []const u8,
    punctuation: u8,
};

/// Contextual rule for tagging unclassified identifiers.
pub const IdentifierRule = struct {
    at_line_start: bool = false,
    at_top_level: bool = false,
    before: []const TokenMatch = &.{},
    after: []const TokenMatch = &.{},
    tag: Tag,
};

/// Compile-time description of how to highlight a language.
pub const LangSpec = struct {
    line_comment: ?[]const u8 = null,
    block_comment: ?BlockComment = null,
    string_delimiters: []const u8 = "\"",

    top_keywords: []const []const u8 = &.{},
    high_keywords: []const []const u8 = &.{},
    low_keywords: []const []const u8 = &.{},

    keywords_case_insensitive: bool = false,
    punctuation: []const u8 = "{}()[];,",

    identifier_rules: []const IdentifierRule = &.{},

    /// Optional hook run at the start of a token. Return a tag if matched (must advance `cursor`).
    scan_next: ?*const fn (cursor: *Cursor) ?Tag = null,

    /// Leading bytes that trigger `scan_next`. Empty means try on every token.
    scan_next_triggers: []const u8 = "",

    /// Optional string literal scanner. Must advance past the closing delimiter.
    scan_string: ?*const fn (cursor: *Cursor, delim: u8) Tag = null,

    /// Optional number literal scanner. Must advance past the literal.
    scan_number: ?*const fn (cursor: *Cursor) Tag = null,

    /// Optional identifier scanner. Must advance past the identifier.
    scan_identifier: ?*const fn (cursor: *Cursor) void = null,
};

// Internals

fn isIdentStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '_' or ch >= 0x80;
}

fn isIdentContinue(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '_' or ch >= 0x80;
}

const Range = struct { start: u32, end: u32 };

const Token = struct {
    range: Range,
    kind: Kind,
    tag: ?Tag,
    first_on_line: bool,
    top_level: bool,

    const Kind = enum { identifier, keyword, punctuation, string, number, comment };

    fn text(self: Token, src: []const u8) []const u8 {
        return src[self.range.start..self.range.end];
    }
};

// Driver

fn scan(comptime lang: LangSpec, allocator: std.mem.Allocator, source: []const u8) ![]Decoration {
    var out: std.ArrayList(Decoration) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, @max(source.len / 6, 16));

    var lexer = Lexer(lang){ .cursor = .{ .src = source, .pos = 0 } };
    var iter = ClassifiedIter(lang){ .lexer = &lexer };

    while (iter.next(source)) |tok| {
        if (tok.tag) |tag| {
            if (tag == .normal) continue;
            try out.append(allocator, .{ .start = tok.range.start, .end = tok.range.end, .tag = tag });
        }
    }

    return out.toOwnedSlice(allocator);
}

// Lexer

fn Lexer(comptime spec: LangSpec) type {
    comptime {
        if (spec.block_comment) |bc| {
            if (bc.open.len == 0) @compileError("kh: block_comment.open must not be empty");
            if (bc.close.len == 0) @compileError("kh: block_comment.close must not be empty");
        }
    }
    const keyword_map = comptime buildKeywordMap(spec);
    const max_keyword_len: comptime_int = comptime blk: {
        if (!spec.keywords_case_insensitive) break :blk 1;
        var m: comptime_int = 1;
        for (spec.top_keywords) |kw| if (kw.len > m) {
            m = kw.len;
        };
        for (spec.high_keywords) |kw| if (kw.len > m) {
            m = kw.len;
        };
        for (spec.low_keywords) |kw| if (kw.len > m) {
            m = kw.len;
        };
        break :blk m;
    };

    return struct {
        cursor: Cursor,
        at_new_line: bool = true,
        indent_seen: bool = false,
        line_is_top: bool = true,

        const Self = @This();

        fn next(self: *Self) ?Token {
            while (self.cursor.peek()) |char| {
                if (char == '\n') {
                    self.at_new_line = true;
                    self.indent_seen = false;
                    self.cursor.advance(1);
                    continue;
                }
                if (char == ' ' or char == '\t' or char == '\r') {
                    if (self.at_new_line) self.indent_seen = true;
                    self.cursor.advance(1);
                    continue;
                }

                const start = self.cursor.pos;
                const first_on_line = self.at_new_line;
                if (self.at_new_line) {
                    self.line_is_top = !self.indent_seen;
                    self.at_new_line = false;
                }
                const top_level = self.line_is_top;

                if (spec.scan_next) |hook| {
                    const should_try = if (comptime spec.scan_next_triggers.len == 0) true else check: {
                        inline for (spec.scan_next_triggers) |t| if (char == t) break :check true;
                        break :check false;
                    };
                    if (should_try) {
                        if (hook(&self.cursor)) |tag| {
                            std.debug.assert(self.cursor.pos > start);
                            return .{
                                .range = .{ .start = start, .end = self.cursor.pos },
                                .kind = .identifier,
                                .tag = tag,
                                .first_on_line = first_on_line,
                                .top_level = top_level,
                            };
                        }
                        self.cursor.pos = start;
                    }
                }

                if (spec.block_comment) |bc| {
                    if (std.mem.startsWith(u8, self.cursor.remaining(), bc.open)) {
                        self.cursor.advance(@intCast(bc.open.len));
                        var depth: u32 = 1;
                        while (depth > 0 and !self.cursor.isAtEnd()) {
                            if (bc.nested and std.mem.startsWith(u8, self.cursor.remaining(), bc.open)) {
                                self.cursor.advance(@intCast(bc.open.len));
                                depth += 1;
                            } else if (std.mem.startsWith(u8, self.cursor.remaining(), bc.close)) {
                                self.cursor.advance(@intCast(bc.close.len));
                                depth -= 1;
                            } else {
                                self.cursor.advance(1);
                            }
                        }
                        return .{
                            .range = .{ .start = start, .end = self.cursor.pos },
                            .kind = .comment,
                            .tag = .bottom,
                            .first_on_line = first_on_line,
                            .top_level = top_level,
                        };
                    }
                }

                if (spec.line_comment) |lc| {
                    if (std.mem.startsWith(u8, self.cursor.remaining(), lc)) {
                        self.cursor.advance(@intCast(lc.len));
                        while (self.cursor.peek()) |ch| {
                            if (ch == '\n') break;
                            self.cursor.advance(1);
                        }
                        return .{
                            .range = .{ .start = start, .end = self.cursor.pos },
                            .kind = .comment,
                            .tag = .bottom,
                            .first_on_line = first_on_line,
                            .top_level = top_level,
                        };
                    }
                }

                if (std.mem.findScalar(u8, spec.string_delimiters, char) != null) {
                    const tag = if (spec.scan_string) |hook| blk: {
                        const t = hook(&self.cursor, char);
                        std.debug.assert(self.cursor.pos > start);
                        break :blk t;
                    } else blk: {
                        self.cursor.advance(1);
                        while (self.cursor.peek()) |ch| {
                            if (ch == char) break;
                            if (ch == '\\' and self.cursor.peekAt(1) != null) self.cursor.advance(1);
                            self.cursor.advance(1);
                        }
                        if (!self.cursor.isAtEnd()) self.cursor.advance(1);
                        break :blk Tag.high;
                    };
                    return .{
                        .range = .{ .start = start, .end = self.cursor.pos },
                        .kind = .string,
                        .tag = tag,
                        .first_on_line = first_on_line,
                        .top_level = top_level,
                    };
                }

                if (isIdentStart(char)) {
                    if (spec.scan_identifier) |hook| {
                        hook(&self.cursor);
                        std.debug.assert(self.cursor.pos > start);
                    } else {
                        while (self.cursor.peek()) |ch| {
                            if (!isIdentContinue(ch)) break;
                            self.cursor.advance(1);
                        }
                    }
                    const word = self.cursor.src[start..self.cursor.pos];
                    var lc_buf: [max_keyword_len]u8 = undefined;
                    const key: []const u8 = if (comptime spec.keywords_case_insensitive) blk: {
                        if (word.len > lc_buf.len) break :blk word;
                        for (word, 0..) |ch, i| lc_buf[i] = std.ascii.toLower(ch);
                        break :blk lc_buf[0..word.len];
                    } else word;
                    if (keyword_map.get(key)) |t| {
                        return .{
                            .range = .{ .start = start, .end = self.cursor.pos },
                            .kind = .keyword,
                            .tag = t,
                            .first_on_line = first_on_line,
                            .top_level = top_level,
                        };
                    }
                    return .{
                        .range = .{ .start = start, .end = self.cursor.pos },
                        .kind = .identifier,
                        .tag = null,
                        .first_on_line = first_on_line,
                        .top_level = top_level,
                    };
                }

                if (std.ascii.isDigit(char)) {
                    const tag = if (spec.scan_number) |hook| blk: {
                        const t = hook(&self.cursor);
                        std.debug.assert(self.cursor.pos > start);
                        break :blk t;
                    } else blk: {
                        while (self.cursor.peek()) |ch| {
                            if (std.ascii.isAlphanumeric(ch) or ch == '_') {
                                self.cursor.advance(1);
                            } else if (ch == '.') {
                                const after = self.cursor.peekAt(1) orelse break;
                                if (!std.ascii.isDigit(after)) break;
                                self.cursor.advance(1);
                            } else break;
                        }
                        break :blk Tag.high;
                    };
                    return .{
                        .range = .{ .start = start, .end = self.cursor.pos },
                        .kind = .number,
                        .tag = tag,
                        .first_on_line = first_on_line,
                        .top_level = top_level,
                    };
                }

                if (std.mem.findScalar(u8, spec.punctuation, char) != null) {
                    self.cursor.advance(1);
                    return .{
                        .range = .{ .start = start, .end = self.cursor.pos },
                        .kind = .punctuation,
                        .tag = .low,
                        .first_on_line = first_on_line,
                        .top_level = top_level,
                    };
                }

                self.cursor.advance(1);
            }
            return null;
        }
    };
}

// Classifier

fn ClassifiedIter(comptime spec: LangSpec) type {
    const max_before: comptime_int = blk: {
        var m: comptime_int = 0;
        for (spec.identifier_rules) |r| if (r.before.len > m) {
            m = r.before.len;
        };
        break :blk m;
    };
    const max_after: comptime_int = blk: {
        var m: comptime_int = 0;
        for (spec.identifier_rules) |r| if (r.after.len > m) {
            m = r.after.len;
        };
        break :blk m;
    };

    const LexerT = Lexer(spec);

    return struct {
        lexer: *LexerT,
        history: [max_before]?Token = @splat(null),
        lookahead: [1 + max_after]?Token = @splat(null),
        primed: bool = false,

        const Self = @This();

        fn prime(self: *Self) void {
            for (0..1 + max_after) |i| {
                self.lookahead[i] = self.lexer.next();
            }
            self.primed = true;
        }

        fn next(self: *Self, src: []const u8) ?Token {
            if (!self.primed) self.prime();
            const current = self.lookahead[0] orelse return null;

            var result = current;
            if (result.kind == .identifier and result.tag == null) {
                result.tag = classifyIdentifier(spec, result, &self.history, &self.lookahead, src);
            }

            inline for (0..max_after) |i| {
                self.lookahead[i] = self.lookahead[i + 1];
            }
            self.lookahead[max_after] = self.lexer.next();

            if (max_before > 0) {
                inline for (0..max_before - 1) |i| {
                    self.history[i] = self.history[i + 1];
                }
                self.history[max_before - 1] = current;
            }

            return result;
        }
    };
}

fn classifyIdentifier(comptime spec: LangSpec, current: Token, history: []const ?Token, lookahead: []const ?Token, src: []const u8) ?Tag {
    inline for (spec.identifier_rules) |rule| {
        var ok = true;
        if (rule.at_line_start and !current.first_on_line) ok = false;
        if (rule.at_top_level and !current.top_level) ok = false;

        if (ok) {
            inline for (rule.before, 0..) |tm, k| {
                const idx = history.len - rule.before.len + k;
                if (!matchToken(spec.keywords_case_insensitive, tm, history[idx], src)) {
                    ok = false;
                    break;
                }
            }
        }

        if (ok) {
            inline for (rule.after, 0..) |tm, k| {
                if (!matchToken(spec.keywords_case_insensitive, tm, lookahead[1 + k], src)) {
                    ok = false;
                    break;
                }
            }
        }

        if (ok) return rule.tag;
    }

    return null;
}

fn matchToken(comptime case_insensitive: bool, tm: TokenMatch, maybe_tok: ?Token, src: []const u8) bool {
    const tok = maybe_tok orelse return false;
    return switch (tm) {
        .keyword => |k| tok.kind == .keyword and if (case_insensitive)
            std.ascii.eqlIgnoreCase(tok.text(src), k)
        else
            std.mem.eql(u8, tok.text(src), k),
        .punctuation => |p| tok.kind == .punctuation and tok.text(src)[0] == p,
    };
}

fn buildKeywordMap(comptime spec: LangSpec) std.StaticStringMap(Tag) {
    comptime {
        @setEvalBranchQuota(10_000);
        const Pair = struct { []const u8, Tag };
        var pairs: []const Pair = &.{};
        for (spec.top_keywords) |kw| pairs = pairs ++ &[_]Pair{.{ kw, .top }};
        for (spec.high_keywords) |kw| pairs = pairs ++ &[_]Pair{.{ kw, .high }};
        for (spec.low_keywords) |kw| pairs = pairs ++ &[_]Pair{.{ kw, .low }};
        return std.StaticStringMap(Tag).initComptime(pairs);
    }
}

test "unknown language returns error" {
    try std.testing.expectError(error.UnknownLanguage, generate(std.testing.allocator, "nope", ""));
}

test "fromName is case-insensitive" {
    try std.testing.expectEqual(Language.python, Language.fromName("PY").?);
    try std.testing.expectEqual(Language.python, Language.fromName("Python").?);
    try std.testing.expectEqual(Language.sql, Language.fromName("SQL").?);
    try std.testing.expectEqual(@as(?Language, null), Language.fromName("not-a-language-name"));
}

test "tag numeric values match C header" {
    try std.testing.expectEqual(@as(u8, 0), @backingInt(Tag.top));
    try std.testing.expectEqual(@as(u8, 1), @backingInt(Tag.high));
    try std.testing.expectEqual(@as(u8, 2), @backingInt(Tag.normal));
    try std.testing.expectEqual(@as(u8, 3), @backingInt(Tag.low));
    try std.testing.expectEqual(@as(u8, 4), @backingInt(Tag.bottom));
}

test "kh_scan C API" {
    if (!@import("builtin").link_libc) return;

    const Ctx = struct {
        count: usize = 0,
        saw_normal: bool = false,
        fn emit(user_data: ?*anyopaque, _: u32, _: u32, tag: c_int) callconv(.c) void {
            const self: *@This() = @ptrCast(@alignCast(user_data.?));
            self.count += 1;
            if (tag == @backingInt(Tag.normal)) self.saw_normal = true;
        }
    };

    var ctx: Ctx = .{};
    const src = "console.log(123)";
    try std.testing.expectEqual(@as(c_int, 0), kh_scan("js", src.ptr, src.len, Ctx.emit, &ctx));
    try std.testing.expect(ctx.count > 0);
    try std.testing.expect(!ctx.saw_normal);

    try std.testing.expectEqual(@as(c_int, 1), kh_scan("unknown_lang", src.ptr, src.len, Ctx.emit, &ctx));
    try std.testing.expectEqual(@as(c_int, 1), kh_scan(null, src.ptr, src.len, Ctx.emit, &ctx));
    try std.testing.expectEqual(@as(c_int, 0), kh_scan("js", null, 0, Ctx.emit, &ctx));
    try std.testing.expectEqual(@as(c_int, 2), kh_scan("js", null, 5, Ctx.emit, &ctx));
}

test "range operator does not merge into number" {
    try expectTagged("zig", "for (0..10) |_| {}", "0", .high);
    try expectTagged("zig", "for (0..10) |_| {}", "10", .high);
    try expectTagged("zig", "const x = 3.14;", "3.14", .high);
}

// Shared spec helpers

/// Scans single-quoted/double-quoted strings and their triple-quoted multi-line variants.
/// Single-line strings stop at `\n` to prevent runaway scans on unterminated literals.
fn scanTripleString(s: *Cursor, delim: u8) Tag {
    if (s.peekAt(1) == delim and s.peekAt(2) == delim) {
        s.advance(3);
        while (!s.isAtEnd()) {
            if (s.peek() == delim and s.peekAt(1) == delim and s.peekAt(2) == delim) {
                s.advance(3);
                break;
            }
            if (s.peek() == '\\' and s.peekAt(1) != null) s.advance(1);
            s.advance(1);
        }
        return .high;
    }
    s.advance(1);
    while (s.peek()) |ch| {
        if (ch == delim) {
            s.advance(1);
            break;
        }
        if (ch == '\n') break;
        if (ch == '\\' and s.peekAt(1) != null) s.advance(1);
        s.advance(1);
    }
    return .high;
}

// Test helpers

fn expectTagged(lang: []const u8, src: []const u8, needle: []const u8, want: Tag) !void {
    const decorations = try generate(std.testing.allocator, lang, src);
    defer std.testing.allocator.free(decorations);
    for (decorations) |d| {
        if (std.mem.eql(u8, src[d.start..d.end], needle) and d.tag == want) return;
    }
    std.debug.print("expected {s} tagged {s} in {s}\n", .{ needle, @tagName(want), lang });
    try std.testing.expect(false);
}

fn expectAbsent(lang: []const u8, src: []const u8, needle: []const u8) !void {
    const decorations = try generate(std.testing.allocator, lang, src);
    defer std.testing.allocator.free(decorations);
    for (decorations) |d| {
        if (std.mem.eql(u8, src[d.start..d.end], needle)) {
            std.debug.print("did not expect {s} decorated (tag={s}) in {s}\n", .{ needle, @tagName(d.tag), lang });
            try std.testing.expect(false);
        }
    }
}

// Zig

pub const zig: LangSpec = .{
    .line_comment = "//",
    .string_delimiters = "\"'",
    .top_keywords = &.{"return"},
    .high_keywords = &.{ "null", "true", "false", "undefined", "unreachable" },
    .low_keywords = &.{
        "fn",      "pub",      "const", "var",      "test",
        "if",      "else",     "while", "for",      "switch",
        "defer",   "errdefer", "try",   "catch",    "orelse",
        "and",     "or",       "break", "continue", "comptime",
        "inline",  "struct",   "enum",  "union",    "error",
        "anytype",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .scan_next = scanZig,
    .scan_next_triggers = "@\\",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "fn" }}, .tag = .top },
        .{ .at_top_level = true, .before = &.{.{ .keyword = "const" }}, .after = &.{.{ .punctuation = '=' }}, .tag = .top },
        .{ .at_top_level = true, .before = &.{.{ .keyword = "const" }}, .after = &.{.{ .punctuation = ':' }}, .tag = .top },
        .{ .at_top_level = true, .before = &.{.{ .keyword = "var" }}, .after = &.{.{ .punctuation = '=' }}, .tag = .top },
        .{ .at_top_level = true, .before = &.{.{ .keyword = "var" }}, .after = &.{.{ .punctuation = ':' }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

fn scanZig(s: *Cursor) ?Tag {
    return scanZigBuiltin(s) orelse scanZigMultilineString(s);
}

fn scanZigBuiltin(s: *Cursor) ?Tag {
    const first = s.peek() orelse return null;
    if (first != '@') return null;

    const next = s.peekAt(1) orelse return null;
    if (!(std.ascii.isAlphabetic(next) or next == '_')) return null;

    const start = s.pos;
    s.advance(2);
    while (s.peek()) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '_') s.advance(1) else break;
    }

    const name = s.src[start..s.pos];
    if (isLowSignalBuiltin(name)) return .normal;
    return .top;
}

fn isLowSignalBuiltin(name: []const u8) bool {
    const set = std.StaticStringMap(void).initComptime(.{.{"@as"}});
    return set.has(name);
}

fn scanZigMultilineString(s: *Cursor) ?Tag {
    if (s.peek() != @as(?u8, '\\')) return null;
    if (s.peekAt(1) != @as(?u8, '\\')) return null;

    s.advance(2);
    while (s.peek()) |ch| {
        if (ch == '\n') break;
        s.advance(1);
    }
    return .high;
}

test "zig: scan snippet emits decorations" {
    const src =
        \\// hi
        \\pub fn main() void { return; }
        \\
    ;
    const decorations = try generate(std.testing.allocator, "zig", src);
    defer std.testing.allocator.free(decorations);
    try std.testing.expect(decorations.len > 0);
}

test "zig: multi-line string lines tagged high" {
    const src = "const m =\n    \\\\hello\n    \\\\world\n;";
    const decorations = try generate(std.testing.allocator, "zig", src);
    defer std.testing.allocator.free(decorations);

    var count: u32 = 0;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "\\\\") and d.tag == .high) count += 1;
    }
    try std.testing.expectEqual(@as(u32, 2), count);
}

test "zig: @import is tagged top, @as is suppressed" {
    try expectTagged("zig", "const x = @import(\"std\");", "@import", .top);
    try expectAbsent("zig", "const x = @as(u32, 5);", "@as");
    try expectAbsent("zig", "const x = @as(u32, 5);", "as");
}

test "zig: fn declaration and call-site tag name top" {
    try expectTagged("zig", "fn myFunc() void {}", "myFunc", .top);
    try expectTagged("zig", "fn main() void { foo(); }", "foo", .top);
}

test "zig: top-level const name top, inline type qualifier does not tag u8" {
    try expectTagged("zig", "pub const Foo = struct {};", "Foo", .top);
    try expectAbsent("zig", "fn f(name: []const u8) bool {}", "u8");
}

test "zig: local var stays unhighlighted" {
    try expectAbsent("zig", "fn f() void {\n    var local_x = 5;\n}", "local_x");
}

// C

pub const c: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "goto" },
    .high_keywords = &.{ "NULL", "true", "false" },
    .low_keywords = &.{
        "if",       "else",     "while",    "for",      "do",
        "switch",   "case",     "default",  "break",    "continue",
        "typedef",  "struct",   "union",    "enum",     "const",
        "static",   "extern",   "register", "volatile", "inline",
        "restrict", "auto",     "sizeof",   "void",     "char",
        "short",    "int",      "long",     "float",    "double",
        "signed",   "unsigned", "_Bool",    "_Complex",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .scan_next = scanCPreprocessor,
    .scan_next_triggers = "#",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "struct" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "union" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

/// Scans C-family preprocessor directives.
fn scanCPreprocessor(s: *Cursor) ?Tag {
    if (s.peek() != @as(?u8, '#')) return null;
    s.advance(1);
    while (s.peek()) |ch| {
        if (ch == ' ' or ch == '\t') s.advance(1) else break;
    }
    const name_start = s.pos;
    while (s.peek()) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '_') s.advance(1) else break;
    }
    if (s.pos == name_start) return null;
    return .top;
}

test "c: preprocessor directive tagged top" {
    try expectTagged("c", "#include <stdio.h>\n", "#include", .top);
    try expectTagged("c", "#define FOO 1\n", "#define", .top);
}

test "c: function declaration and call both tag ident top" {
    try expectTagged("c", "int main(void) { puts(\"hi\"); return 0; }", "main", .top);
    try expectTagged("c", "int main(void) { puts(\"hi\"); return 0; }", "puts", .top);
}

test "c: struct tag name top" {
    try expectTagged("c", "struct Point { int x; int y; };", "Point", .top);
}

test "c: block comment spans multiple lines" {
    const src = "int x = 1; /* a\nb */ int y = 2;";
    const decorations = try generate(std.testing.allocator, "c", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "/*") and std.mem.endsWith(u8, text, "*/") and d.tag == .bottom) saw = true;
    }
    try std.testing.expect(saw);
}

// Rust

pub const rust: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/", .nested = true },
    .string_delimiters = "\"",
    .top_keywords = &.{"return"},
    .high_keywords = &.{
        "true", "false", "None", "Some", "Ok", "Err",
    },
    .low_keywords = &.{
        "self",     "Self",
        "fn",       "let",
        "mut",      "const",
        "static",   "pub",
        "crate",    "super",
        "use",      "mod",
        "struct",   "enum",
        "trait",    "impl",
        "type",     "for",
        "if",       "else",
        "while",    "loop",
        "match",    "break",
        "continue", "as",
        "in",       "where",
        "ref",      "move",
        "async",    "await",
        "dyn",      "unsafe",
        "extern",   "box",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@#'$",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "fn" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "struct" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "trait" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "impl" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "type" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "mod" }}, .tag = .top },
        // Macros: println!(..), vec![..], thread_local!{..}.
        .{ .after = &.{ .{ .punctuation = '!' }, .{ .punctuation = '(' } }, .tag = .top },
        .{ .after = &.{ .{ .punctuation = '!' }, .{ .punctuation = '[' } }, .tag = .top },
        .{ .after = &.{ .{ .punctuation = '!' }, .{ .punctuation = '{' } }, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "rust: fn declaration tags name top" {
    try expectTagged("rust", "fn hello() {}", "hello", .top);
}

test "rust: struct, trait, impl names top" {
    try expectTagged("rust", "struct Point { x: i32 }", "Point", .top);
    try expectTagged("rust", "trait Display {}", "Display", .top);
    try expectTagged("rust", "impl Display for Point {}", "Display", .top);
}

test "rust: macro invocation tags ident top" {
    try expectTagged("rust", "fn main() { println!(\"hi\"); }", "println", .top);
    try expectTagged("rust", "let v = vec![1, 2, 3];", "vec", .top);
}

test "rust: != does not trigger the macro rule" {
    try expectAbsent("rust", "fn f() { if x != y {} }", "x");
    try expectAbsent("rust", "fn f() { if x != y {} }", "y");
}

test "rust: nested block comment eats full span" {
    const src = "fn f() { /* outer /* inner */ still */ let x = 1; }";
    const decorations = try generate(std.testing.allocator, "rust", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.eql(u8, text, "/* outer /* inner */ still */") and d.tag == .bottom) saw = true;
    }
    try std.testing.expect(saw);
}

// JavaScript

pub const javascript: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    // Template literal substitutions are not parsed.
    .string_delimiters = "\"'`",
    .top_keywords = &.{ "return", "throw" },
    .high_keywords = &.{
        "null",     "true", "false", "undefined", "NaN",
        "Infinity", "this", "super",
    },
    .low_keywords = &.{
        "function", "const",      "let",   "var",     "class",
        "extends",  "if",         "else",  "while",   "for",
        "do",       "switch",     "case",  "default", "break",
        "continue", "try",        "catch", "finally", "new",
        "typeof",   "instanceof", "in",    "of",      "delete",
        "void",     "yield",      "async", "await",   "import",
        "export",   "from",       "as",    "static",  "get",
        "set",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "function" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = ':' }}, .tag = .top }, // object keys
    },
};

test "javascript: function, class, call-site names tag top" {
    try expectTagged("js", "function hello() { return 1; }", "hello", .top);
    try expectTagged("javascript", "class Foo extends Bar {}", "Foo", .top);
    try expectTagged("js", "console.log(x);", "log", .top);
}

test "javascript: object key tagged top" {
    try expectTagged("js", "const o = { foo: 1, bar: 2 };", "foo", .top);
    try expectTagged("js", "const o = { foo: 1, bar: 2 };", "bar", .top);
}

test "javascript: template literal tagged high" {
    const src = "const s = `hello ${name}`;";
    const decorations = try generate(std.testing.allocator, "js", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "`") and d.tag == .high) saw = true;
    }
    try std.testing.expect(saw);
}

// TypeScript

pub const typescript: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "\"'`",
    .top_keywords = &.{ "return", "throw" },
    .high_keywords = &.{
        "null",     "true", "false", "undefined", "NaN",
        "Infinity", "this", "super",
    },
    .low_keywords = &.{
        "function",  "const",      "let",        "var",     "class",
        "extends",   "if",         "else",       "while",   "for",
        "do",        "switch",     "case",       "default", "break",
        "continue",  "try",        "catch",      "finally", "new",
        "typeof",    "instanceof", "in",         "of",      "delete",
        "void",      "yield",      "async",      "await",   "import",
        "export",    "from",       "as",         "static",  "get",
        "set",       "interface",  "type",       "enum",    "namespace",
        "declare",   "abstract",   "implements", "private", "protected",
        "public",    "readonly",   "keyof",      "infer",   "is",
        "satisfies",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "function" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "interface" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "type" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "namespace" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "typescript: interface, type, function names top" {
    try expectTagged("ts", "interface User { id: number }", "User", .top);
    try expectTagged("ts", "type Id = string;", "Id", .top);
    try expectTagged("typescript", "function greet(name: string): string { return name; }", "greet", .top);
}

// Python

pub const python: LangSpec = .{
    .line_comment = "#",
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "yield", "raise" },
    .high_keywords = &.{ "True", "False", "None", "self", "cls" },
    .low_keywords = &.{
        "def",     "class", "lambda",   "if",     "elif",
        "else",    "for",   "while",    "try",    "except",
        "finally", "with",  "as",       "import", "from",
        "pass",    "break", "continue", "and",    "or",
        "not",     "in",    "is",       "global", "nonlocal",
        "async",   "await", "del",      "assert", "match",
        "case",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@",
    .scan_string = scanTripleString,
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "def" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "python: def, class, call-site tag top" {
    try expectTagged("python", "def greet(name): return name", "greet", .top);
    try expectTagged("python", "class Foo: pass", "Foo", .top);
    try expectTagged("py", "print(x)", "print", .top);
}

test "python: triple-quoted docstring tagged high" {
    const src = "def f():\n    \"\"\"hello\n    world\"\"\"\n    pass\n";
    const decorations = try generate(std.testing.allocator, "python", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "\"\"\"") and std.mem.endsWith(u8, text, "\"\"\"") and d.tag == .high) saw = true;
    }
    try std.testing.expect(saw);
}

// Go

pub const go: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    // Includes raw strings and rune literals.
    .string_delimiters = "\"`'",
    .top_keywords = &.{"return"},
    .high_keywords = &.{ "true", "false", "nil", "iota" },
    .low_keywords = &.{
        "func",        "var",    "const",     "package",  "import",
        "type",        "struct", "interface", "map",      "chan",
        "if",          "else",   "for",       "switch",   "case",
        "default",     "select", "break",     "continue", "goto",
        "fallthrough", "defer",  "go",        "range",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "func" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "type" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "go: func and type declarations top" {
    try expectTagged("go", "func main() {}", "main", .top);
    try expectTagged("go", "type Point struct { X, Y int }", "Point", .top);
}

test "go: call-site tags ident top" {
    try expectTagged("go", "fmt.Println(x)", "Println", .top);
}

// Java

pub const java: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "throw" },
    .high_keywords = &.{ "true", "false", "null", "this", "super" },
    .low_keywords = &.{
        "class",     "interface", "enum",       "extends",      "implements",
        "package",   "import",    "public",     "private",      "protected",
        "static",    "final",     "abstract",   "synchronized", "volatile",
        "transient", "native",    "strictfp",   "default",      "if",
        "else",      "for",       "while",      "do",           "switch",
        "case",      "break",     "continue",   "try",          "catch",
        "finally",   "new",       "instanceof", "var",          "void",
        "int",       "long",      "short",      "byte",         "float",
        "double",    "boolean",   "char",       "record",       "sealed",
        "permits",   "yield",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "interface" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "record" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "java: class, interface, enum names top" {
    try expectTagged("java", "public class Foo {}", "Foo", .top);
    try expectTagged("java", "interface Bar {}", "Bar", .top);
    try expectTagged("java", "enum Color { RED, GREEN }", "Color", .top);
}

test "java: method call tags ident top" {
    try expectTagged("java", "System.out.println(x);", "println", .top);
}

// C++

pub const cpp: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "goto", "throw", "co_return" },
    .high_keywords = &.{ "NULL", "nullptr", "true", "false", "this" },
    .low_keywords = &.{
        "if",        "else",        "while",        "for",          "do",
        "switch",    "case",        "default",      "break",        "continue",
        "typedef",   "struct",      "union",        "enum",         "const",
        "static",    "extern",      "register",     "volatile",     "inline",
        "restrict",  "auto",        "sizeof",       "void",         "char",
        "short",     "int",         "long",         "float",        "double",
        "signed",    "unsigned",    "class",        "public",       "private",
        "protected", "virtual",     "override",     "final",        "template",
        "typename",  "namespace",   "using",        "new",          "delete",
        "try",       "catch",       "operator",     "friend",       "explicit",
        "mutable",   "constexpr",   "consteval",    "constinit",    "noexcept",
        "decltype",  "static_cast", "dynamic_cast", "const_cast",   "reinterpret_cast",
        "typeid",    "concept",     "requires",     "export",       "import",
        "module",    "co_await",    "co_yield",     "thread_local", "bool",
        "wchar_t",   "char8_t",     "char16_t",     "char32_t",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .scan_next = scanCPreprocessor,
    .scan_next_triggers = "#",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "struct" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "union" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "namespace" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "cpp: class, namespace, call-site top" {
    try expectTagged("cpp", "class Widget {};", "Widget", .top);
    try expectTagged("cpp", "namespace foo {}", "foo", .top);
    try expectTagged("cpp", "std::cout << x; f();", "f", .top);
}

test "cpp: preprocessor still tagged top" {
    try expectTagged("cpp", "#include <iostream>\n", "#include", .top);
}

// Ruby

pub const ruby: LangSpec = .{
    .line_comment = "#",
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "raise", "yield" },
    .high_keywords = &.{ "true", "false", "nil", "self" },
    .low_keywords = &.{
        "def",           "class",       "module",           "if",      "elsif",
        "else",          "unless",      "while",            "until",   "for",
        "do",            "end",         "begin",            "rescue",  "ensure",
        "break",         "next",        "redo",             "retry",   "and",
        "or",            "not",         "when",             "case",    "then",
        "in",            "require",     "require_relative", "include", "extend",
        "attr_accessor", "attr_reader", "attr_writer",      "lambda",  "proc",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "def" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "module" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "ruby: def, class, module names top" {
    try expectTagged("ruby", "def greet(name); name; end", "greet", .top);
    try expectTagged("ruby", "class Foo; end", "Foo", .top);
    try expectTagged("rb", "module Bar; end", "Bar", .top);
}

// Bash

pub const bash: LangSpec = .{
    .line_comment = "#",
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "exit" },
    .high_keywords = &.{ "true", "false" },
    .low_keywords = &.{
        "if",     "then",  "else",     "elif",    "fi",
        "while",  "do",    "done",     "for",     "in",
        "case",   "esac",  "function", "break",   "continue",
        "export", "local", "readonly", "declare", "typeset",
        "set",    "unset", "shift",    "source",  "select",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "function" }}, .tag = .top },
    },
};

test "bash: function keyword tags name top" {
    try expectTagged("bash", "function greet { echo hi; }", "greet", .top);
}

test "bash: if/then/fi are low" {
    try expectTagged("sh", "if true; then echo hi; fi\n", "if", .low);
}

// Lua

pub const lua: LangSpec = .{
    .line_comment = "--",
    // Basic long comments only.
    .block_comment = .{ .open = "--[[", .close = "]]" },
    .string_delimiters = "\"'",
    .top_keywords = &.{"return"},
    .high_keywords = &.{ "true", "false", "nil", "self" },
    .low_keywords = &.{
        "function", "local", "if",    "then",  "else",
        "elseif",   "end",   "for",   "while", "do",
        "repeat",   "until", "break", "goto",  "and",
        "or",       "not",   "in",
    },
    .punctuation = "{}()[];,:=!<>+-*/%^~?.",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "function" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "lua: function declaration and call top" {
    try expectTagged("lua", "function greet(name) return name end", "greet", .top);
    try expectTagged("lua", "print(x)", "print", .top);
}

test "lua: block comment recognized over line comment" {
    const src = "--[[ hello\nworld ]]\nlocal x = 1\n";
    const decorations = try generate(std.testing.allocator, "lua", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "--[[") and std.mem.endsWith(u8, text, "]]") and d.tag == .bottom) saw = true;
    }
    try std.testing.expect(saw);
}

// SQL

pub const sql: LangSpec = .{
    .line_comment = "--",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "'\"",
    .keywords_case_insensitive = true,
    // Query verbs: what this statement DOES.
    .top_keywords = &.{
        "select", "insert", "update", "delete",   "merge",
        "create", "drop",   "alter",  "truncate", "grant",
        "revoke",
    },
    .high_keywords = &.{ "null", "true", "false" },
    .low_keywords = &.{
        "from",        "where",     "join",      "left",       "right",
        "inner",       "outer",     "full",      "cross",      "on",
        "as",          "and",       "or",        "not",        "in",
        "is",          "between",   "like",      "exists",     "any",
        "all",         "union",     "intersect", "except",     "order",
        "by",          "group",     "having",    "limit",      "offset",
        "into",        "values",    "set",       "with",       "case",
        "when",        "then",      "else",      "end",        "distinct",
        "primary",     "key",       "foreign",   "references", "constraint",
        "unique",      "index",     "table",     "view",       "database",
        "schema",      "column",    "if",        "default",    "check",
        "cascade",     "restrict",  "commit",    "rollback",   "begin",
        "transaction", "savepoint", "procedure", "function",   "return",
        "returns",     "language",  "declare",   "exec",       "execute",
        "call",        "prepare",   "cast",      "coalesce",   "nullif",
        "desc",        "asc",       "using",     "natural",    "add",
        "modify",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "table" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "view" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "database" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "schema" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "index" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "sql: query verbs top regardless of case" {
    try expectTagged("sql", "SELECT * FROM users;", "SELECT", .top);
    try expectTagged("sql", "select * from users;", "select", .top);
    try expectTagged("sql", "Insert INTO t VALUES (1);", "Insert", .top);
    try expectTagged("sql", "DELETE FROM t WHERE id = 1;", "DELETE", .top);
}

test "sql: scaffolding keywords low" {
    try expectTagged("sql", "SELECT * FROM users;", "FROM", .low);
    try expectTagged("sql", "SELECT * FROM users;", "*", .low);
}

test "sql: table and view names top regardless of keyword case" {
    try expectTagged("sql", "CREATE TABLE users (id INT);", "users", .top);
    try expectTagged("sql", "DROP TABLE users;", "users", .top);
    try expectTagged("sql", "CREATE VIEW active_users AS SELECT 1;", "active_users", .top);
}

test "sql: function call top" {
    try expectTagged("sql", "SELECT COUNT(*) FROM t;", "COUNT", .top);
}

// C#

pub const csharp: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "throw", "yield" },
    .high_keywords = &.{ "true", "false", "null", "this", "base" },
    .low_keywords = &.{
        "class",      "struct",    "interface",  "enum",     "record",
        "namespace",  "using",     "public",     "private",  "protected",
        "internal",   "static",    "readonly",   "const",    "virtual",
        "override",   "abstract",  "sealed",     "partial",  "async",
        "await",      "new",       "if",         "else",     "for",
        "foreach",    "while",     "do",         "switch",   "case",
        "default",    "break",     "continue",   "goto",     "try",
        "catch",      "finally",   "is",         "as",       "typeof",
        "nameof",     "sizeof",    "operator",   "event",    "delegate",
        "params",     "ref",       "out",        "in",       "var",
        "void",       "int",       "long",       "short",    "byte",
        "sbyte",      "ushort",    "uint",       "ulong",    "float",
        "double",     "decimal",   "char",       "bool",     "string",
        "object",     "dynamic",   "get",        "set",      "add",
        "remove",     "where",     "select",     "from",     "join",
        "group",      "orderby",   "let",        "by",       "ascending",
        "descending", "into",      "init",       "required", "when",
        "unsafe",     "fixed",     "stackalloc", "lock",     "volatile",
        "checked",    "unchecked", "global",     "extern",   "implicit",
        "explicit",   "file",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@$",
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "struct" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "interface" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "record" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "namespace" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "csharp: class, struct, interface, record names top" {
    try expectTagged("csharp", "public class Foo {}", "Foo", .top);
    try expectTagged("csharp", "struct Point { }", "Point", .top);
    try expectTagged("cs", "interface IThing { }", "IThing", .top);
    try expectTagged("cs", "public record Pair(int A, int B);", "Pair", .top);
}

test "csharp: method call top" {
    try expectTagged("csharp", "Console.WriteLine(x);", "WriteLine", .top);
}

// Swift

pub const swift: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/", .nested = true },
    .string_delimiters = "\"",
    .top_keywords = &.{ "return", "throw" },
    .high_keywords = &.{ "true", "false", "nil", "self", "Self", "super" },
    .low_keywords = &.{
        "func",        "var",             "let",         "class",     "struct",
        "enum",        "protocol",        "extension",   "typealias", "init",
        "deinit",      "subscript",       "public",      "private",   "internal",
        "fileprivate", "open",            "static",      "final",     "lazy",
        "weak",        "unowned",         "import",      "as",        "is",
        "if",          "else",            "guard",       "switch",    "case",
        "default",     "for",             "in",          "while",     "repeat",
        "do",          "catch",           "break",       "continue",  "fallthrough",
        "defer",       "where",           "inout",       "try",       "throws",
        "rethrows",    "async",           "await",       "mutating",  "nonmutating",
        "override",    "associatedtype",  "convenience", "required",  "indirect",
        "dynamic",     "optional",        "Any",         "get",       "set",
        "willSet",     "didSet",          "operator",    "prefix",    "postfix",
        "infix",       "precedencegroup", "some",        "any",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@$",
    // Handles " and """...""" strings; \(expr) interpolations are not parsed.
    .scan_string = scanTripleString,
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "func" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "struct" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "protocol" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "extension" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "typealias" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "swift: func, class, struct names top" {
    try expectTagged("swift", "func greet(name: String) -> String { return name }", "greet", .top);
    try expectTagged("swift", "class Box { }", "Box", .top);
    try expectTagged("swift", "struct Point { }", "Point", .top);
    try expectTagged("swift", "protocol Greeter { }", "Greeter", .top);
}

test "swift: call-site top" {
    try expectTagged("swift", "print(x)", "print", .top);
}

test "swift: triple-quoted multiline string tagged high" {
    const src = "let s = \"\"\"\nhello\nworld\n\"\"\"\n";
    const decorations = try generate(std.testing.allocator, "swift", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "\"\"\"") and std.mem.endsWith(u8, text, "\"\"\"") and d.tag == .high) saw = true;
    }
    try std.testing.expect(saw);
}

// Dart

pub const dart: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/", .nested = true },
    .string_delimiters = "\"'",
    .top_keywords = &.{ "return", "throw", "yield", "rethrow" },
    .high_keywords = &.{ "true", "false", "null", "this", "super" },
    .low_keywords = &.{
        "class",    "interface", "enum",     "mixin",      "extension",
        "typedef",  "abstract",  "extends",  "implements", "with",
        "on",       "covariant", "late",     "required",   "final",
        "const",    "var",       "static",   "external",   "factory",
        "library",  "import",    "export",   "part",       "show",
        "hide",     "if",        "else",     "for",        "while",
        "do",       "switch",    "case",     "default",    "break",
        "continue", "try",       "catch",    "finally",    "new",
        "as",       "is",        "in",       "of",         "void",
        "dynamic",  "get",       "set",      "async",      "await",
        "sync",     "deferred",  "operator", "assert",     "when",
        "Never",    "Function",
    },
    .punctuation = "{}()[];,:=!<>+-*/%&|^~?.@$",
    .scan_string = scanTripleString,
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "class" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "enum" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "mixin" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "extension" }}, .tag = .top },
        .{ .before = &.{.{ .keyword = "typedef" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};

test "dart: class, enum, mixin, extension names top" {
    try expectTagged("dart", "class Box { }", "Box", .top);
    try expectTagged("dart", "enum Color { red, green }", "Color", .top);
    try expectTagged("dart", "mixin Greeter { }", "Greeter", .top);
    try expectTagged("dart", "extension StringX on String { }", "StringX", .top);
}

test "dart: call-site top" {
    try expectTagged("dart", "print(x);", "print", .top);
}

test "dart: triple-quoted string tagged high" {
    const src = "final s = '''\nhello\nworld\n''';\n";
    const decorations = try generate(std.testing.allocator, "dart", src);
    defer std.testing.allocator.free(decorations);
    var saw = false;
    for (decorations) |d| {
        const text = src[d.start..d.end];
        if (std.mem.startsWith(u8, text, "'''") and std.mem.endsWith(u8, text, "'''") and d.tag == .high) saw = true;
    }
    try std.testing.expect(saw);
}

// Kiki

pub const kiki: LangSpec = .{
    .line_comment = "//",
    .string_delimiters = "\"`",
    // Query heads. Namespaced chart heads (`chart.bar`, `chart.line`, ...) are scanned below.
    .top_keywords = &.{
        "select",  "filter",  "map",      "sort",    "group", "aggregate",
        "flatten", "reshape", "distinct", "reverse", "embed", "lookup",
    },
    // Literals stay normal so structural query heads and bindings stand out.
    .low_keywords = &.{"fn"},
    .punctuation = "{}()[];,:=<>+-*/%|?.~",
    .scan_next = scanKikiSpecial,
    .scan_string = scanKikiString,
    .scan_number = scanKikiNumber,
    .scan_identifier = scanKikiIdentifier,
};

fn scanKikiSpecial(s: *Cursor) ?Tag {
    const start = s.pos;
    if (scanKikiChartHead(s)) |tag| return tag;
    s.pos = start;
    return scanKikiBindingName(s);
}

fn scanKikiChartHead(s: *Cursor) ?Tag {
    const prefix = "chart.";
    if (!std.mem.startsWith(u8, s.remaining(), prefix)) return null;

    s.advance(@intCast(prefix.len));
    const mark_start = s.pos;
    const first = s.peek() orelse return null;
    if (!isIdentStart(first)) return null;
    scanKikiIdentifier(s);

    const marks = std.StaticStringMap(void).initComptime(.{
        .{"compose"},   .{"bar"},  .{"line"}, .{"point"}, .{"area"},
        .{"histogram"}, .{"rule"}, .{"band"}, .{"box"},   .{"heatmap"},
        .{"density"},   .{"pie"},
    });
    return if (marks.has(s.src[mark_start..s.pos])) .top else null;
}

/// Recognize only a document-level `> name =` or `> export name =` binding. Looking at the
/// source line avoids treating query fields and equality expressions as top-level definitions.
fn scanKikiBindingName(s: *Cursor) ?Tag {
    const first = s.peek() orelse return null;
    if (!isIdentStart(first)) return null;

    const name_start = s.pos;
    scanKikiIdentifier(s);
    const name_end = s.pos;

    return if (isKikiTopLevelBindingName(s.src, name_start, name_end)) .top else null;
}

fn isKikiTopLevelBindingName(src: []const u8, name_start: u32, name_end: u32) bool {
    var after = name_end;
    skipKikiHorizontalSpace(src, &after);
    if (after >= src.len or src[after] != '=') return false;
    if (after + 1 < src.len and (src[after + 1] == '=' or src[after + 1] == '>')) return false;

    var line_start = name_start;
    while (line_start > 0 and src[line_start - 1] != '\n') line_start -= 1;
    skipKikiHorizontalSpace(src, &line_start);
    if (line_start >= src.len or src[line_start] != '>') return false;
    line_start += 1;
    skipKikiHorizontalSpace(src, &line_start);
    if (line_start == name_start) return true;

    const export_word = "export";
    if (!std.mem.startsWith(u8, src[line_start..], export_word)) return false;
    line_start += @intCast(export_word.len);
    if (line_start >= name_start or !isKikiHorizontalSpace(src[line_start])) return false;
    skipKikiHorizontalSpace(src, &line_start);
    return line_start == name_start;
}

fn skipKikiHorizontalSpace(src: []const u8, pos: *u32) void {
    while (pos.* < src.len and isKikiHorizontalSpace(src[pos.*])) pos.* += 1;
}

fn isKikiHorizontalSpace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\r';
}

/// Kiki identifiers admit hyphens after the first character (`max-rows`, `type-of`).
fn scanKikiIdentifier(s: *Cursor) void {
    while (s.peek()) |ch| {
        if (isIdentContinue(ch) or ch == '-') s.advance(1) else break;
    }
}

/// Both double-quoted strings and backtick-quoted names are single-line in Kiki,
/// so an unterminated literal stops at `\n`.
fn scanKikiString(s: *Cursor, delim: u8) Tag {
    const start = s.pos;
    s.advance(1);
    while (s.peek()) |ch| {
        if (ch == delim) {
            s.advance(1);
            break;
        }
        if (ch == '\n') break;
        if (delim == '"' and ch == '\\' and s.peekAt(1) != null) s.advance(1);
        s.advance(1);
    }
    return if (delim == '`' and isKikiTopLevelBindingName(s.src, start, s.pos)) .top else .normal;
}

fn scanKikiNumber(s: *Cursor) Tag {
    s.advance(1);
    while (s.peek()) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '_' or ch == ':' or ch == '-') {
            s.advance(1);
            continue;
        }
        if (ch == '.') {
            const after = s.peekAt(1) orelse break;
            if (!std.ascii.isDigit(after)) break;
            s.advance(1);
            continue;
        }
        break;
    }
    return .normal;
}

test "kiki: line comments use the bottom syntax group" {
    try expectTagged("kiki", "> a = [2 // some comment\n]", "// some comment", .bottom);
}

test "kiki: top-level binding names use the top syntax group" {
    try expectTagged("kiki", "> users = |Name Age| Alice 30", "users", .top);
    try expectTagged("ki", "  > max-rows = 10", "max-rows", .top);
    try expectTagged("kiki", "> export read-table = fn path -> path", "read-table", .top);
    try expectTagged("kiki", "> `display name` = 10", "`display name`", .top);
    try expectAbsent("kiki", "> users == other", "users");
}

test "kiki: query heads use the top syntax group" {
    try expectTagged("kiki", "> users |> filter Age > 18 |> aggregate count", "filter", .top);
    try expectTagged("kiki", "> users |> filter Age > 18 |> aggregate count", "aggregate", .top);
    try expectTagged("kiki", "> users |> chart.bar x = Age", "chart.bar", .top);
    try expectTagged("kiki", "> users |> chart.line x = Age", "chart.line", .top);
    try expectAbsent("kiki", "> users |> chart.unknown x = Age", "chart.unknown");
    try expectAbsent("kiki", "> chart", "chart");
}

test "kiki: only structural syntax and inferred names are decorated" {
    const src = "> answer = fn -> if true -> \"forty two\" else -> 42";
    try expectTagged("kiki", src, "answer", .top);
    try expectTagged("kiki", src, "fn", .low);
    try expectAbsent("kiki", src, "if");
    try expectAbsent("kiki", src, "true");
    try expectAbsent("kiki", src, "\"forty two\"");
    try expectAbsent("kiki", src, "42");

    const temporal = "2026-08-15T14:30:00";
    const decorations = try generate(std.testing.allocator, "kiki", temporal);
    defer std.testing.allocator.free(decorations);
    try std.testing.expectEqual(@as(usize, 0), decorations.len);
}

// Markdown

pub const markdown: LangSpec = .{
    .string_delimiters = "",
    .punctuation = "",
    .scan_next = scanMarkdown,
    .scan_next_triggers = "#`",
};

fn scanMarkdown(s: *Cursor) ?Tag {
    const ch = s.peek() orelse return null;
    if (ch == '#') return scanMdHeader(s);
    if (ch == '`') return scanMdFence(s);
    return null;
}

fn scanMdHeader(s: *Cursor) ?Tag {
    var i = s.pos;
    while (i > 0) {
        i -= 1;
        const prev = s.src[i];
        if (prev == '\n') break;
        if (prev != ' ' and prev != '\t') return null;
    }
    var hashes: u32 = 0;
    while (s.peek() == @as(?u8, '#')) {
        s.advance(1);
        hashes += 1;
    }
    if (s.peek()) |after| {
        if (after != ' ' and after != '\t' and after != '\n' and after != '\r') return null;
    }
    while (s.peek()) |ch| {
        if (ch == '\n') break;
        s.advance(1);
    }
    return switch (hashes) {
        1 => .top,
        2 => .high,
        else => .normal,
    };
}

fn scanMdFence(s: *Cursor) ?Tag {
    if (s.peekAt(1) != @as(?u8, '`') or s.peekAt(2) != @as(?u8, '`')) return null;
    s.advance(3);
    while (s.peek()) |ch| {
        if (ch == '\n') {
            s.advance(1);
            break;
        }
        s.advance(1);
    }
    while (!s.isAtEnd()) {
        if (s.peek() == @as(?u8, '`') and s.peekAt(1) == @as(?u8, '`') and s.peekAt(2) == @as(?u8, '`')) {
            s.advance(3);
            while (s.peek()) |ch| {
                if (ch == '\n') break;
                s.advance(1);
            }
            break;
        }
        s.advance(1);
    }
    return .normal;
}

test "markdown: h1 top, h2 high" {
    try expectTagged("markdown", "# hello\n", "# hello", .top);
    try expectTagged("md", "## world\n", "## world", .high);
}

test "markdown: mid-line # or #hashtag is not a header" {
    try expectAbsent("md", "this is not # a header\n", "# a header");
    try expectAbsent("md", "#hashtag\n", "#hashtag");
}

test "markdown: code fence emits no decoration" {
    const src = "intro\n```zig\n# not a header\nconst x = 1;\n```\nafter\n# real\n";
    const decorations = try generate(std.testing.allocator, "md", src);
    defer std.testing.allocator.free(decorations);
    const fence_start = std.mem.find(u8, src, "```").?;
    const fence_end = std.mem.findLast(u8, src, "```").? + 3;
    for (decorations) |d| {
        try std.testing.expect(d.start < fence_start or d.start >= fence_end);
    }
    try expectTagged("md", src, "# real", .top);
}
