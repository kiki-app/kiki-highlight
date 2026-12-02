# kiki highlight (kh)

A small, fast syntax highlighter written in Zig with a C API and CLI.

- **Importance, not grammar**: each language decides what deserves attention.
- **Minimal output**: five highlight levels (`top`, `high`, `normal`, `low`, `bottom`).
- **Fast**: single-pass comptime-specialized lexer, ~250 MB/s.
- **Compact**: 18 built-in languages and a small `LangSpec` API in a single source file.

Rationale:

- There are many syntax highlighters in JS, but few lightweight options in low-level languages. Tree-sitter is great, though heavier to set up.
- Prefer simplicity over full semantic accuracy, since LSPs often own semantic coloring anyway.
- Prefer a lexer over regexes or parsers so scanning is guaranteed linear.

Live demo in Kiki editor: https://kikiai.app/playground/ydIHb4Br-vXg

## Highlight levels

Colors should convey meaning. Scanning highlighted spans should reveal the structure and flow of code.

| level    | typical use                                    |
| -------- | ---------------------------------------------- |
| `top`    | top-level declarations, important control flow |
| `high`   | strings, numbers, selected literals/keywords   |
| `normal` | variables, identifiers (never emitted)         |
| `low`    | scaffolding keywords, punctuation, operators   |
| `bottom` | comments                                       |

## Supported languages

Language names and file extensions are matched ASCII case-insensitively:

`zig`, `c` (`h`), `cpp` (`c++`, `cxx`, `cc`, `hpp`, `hxx`, `hh`), `rust` (`rs`), `javascript` (`js`, `mjs`, `cjs`, `jsx`), `typescript` (`ts`, `tsx`), `python` (`py`, `pyi`), `go`, `java`, `ruby` (`rb`), `bash` (`sh`), `lua`, `sql`, `csharp` (`cs`, `c#`), `swift`, `dart`, `markdown` (`md`), `kiki` (`ki`).

## Usage

### Build & CLI

Requires Zig 0.17.0.

```sh
zig build -Doptimize=fast
./zig-out/bin/kh <file>            # colored output
./zig-out/bin/kh -n <file>         # with line numbers
./zig-out/bin/kh -s <file>         # raw "start..end tag" lines
./zig-out/bin/kh --list            # list supported languages
cat file.py | ./zig-out/bin/kh -l py
```

### In Zig

```sh
zig fetch --save git+https://github.com/kiki-app/kiki-highlight
```

```zig
const kh = b.dependency("kh", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("kh", kh.module("kh"));
```

```zig
const kh = @import("kh");

const decorations = try kh.generate(allocator, "js", "console.log(123)");
defer allocator.free(decorations);
for (decorations) |d| std.debug.print("{}..{} {s}\n", .{ d.start, d.end, @tagName(d.tag) });
```

### In C

See [`include/kh.h`](include/kh.h) for the full header.

```c
// demo.c
#include "kh.h"
#include <stdio.h>
#include <string.h>

static void emit(void *user_data, uint32_t start, uint32_t end, int tag) {
    printf("%u..%u %d\n", start, end, tag);
}

int main(void) {
    const char *src = "console.log(123)";
    return kh_scan("js", src, strlen(src), emit, NULL);
}
```

```sh
zig build -Doptimize=fast
cc demo.c -Izig-out/include zig-out/lib/libkh.a -o demo && ./demo
```

### Test & Benchmark

```sh
zig build test
zig build bench -- src/highlight.zig
```

## Adding a language

Each language is a compile-time `LangSpec` in [`src/highlight.zig`](src/highlight.zig):

```zig
pub const example: LangSpec = .{
    .line_comment = "//",
    .block_comment = .{ .open = "/*", .close = "*/" },
    .string_delimiters = "\"'",
    .top_keywords = &.{"return"},
    .high_keywords = &.{ "true", "false", "null" },
    .low_keywords = &.{ "fn", "if", "else", "while" },
    .identifier_rules = &.{
        .{ .before = &.{.{ .keyword = "fn" }}, .tag = .top },
        .{ .after = &.{.{ .punctuation = '(' }}, .tag = .top },
    },
};
```

Register the new spec in `Language` and `Language.fromName`, and add unit tests next to the spec.
