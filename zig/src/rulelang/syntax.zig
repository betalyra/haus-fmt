//! The syntax of the rule language (spec/rules.md §3): the definitions a
//! schema file may hold beside its types (`chars`, `pattern`, `fn`) and the
//! rule after a type (`by … where … ok … bad …`), read into the trees below.
//!
//! Text is read with the data parser's lexer (`Parser`): blanks, comments
//! and strings have the codes of the core. Every tree is a flat array of
//! nodes in which a node's children come before it (the root is the last
//! node), and every reader keeps its own stack: text nested to any depth is
//! read without recursion, and so is every pass over a tree.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Parser = @import("../parser.zig").Parser;
const errors = @import("../errors.zig");
const Error = errors.Error;
const Code = errors.Code;
const Diagnostic = errors.Diagnostic;
const v = @import("../value.zig");
const Value = v.Value;
const names_mod = @import("../names.zig");
const Name = names_mod.Name;
const Names = names_mod.Names;

// ── trees ────────────────────────────────────────────────────

/// A number of the rule language (rules.md §3.2), of any length: a `nat`,
/// or in a literal a `decnum`.
pub const Num = struct {
    /// Its value when it is whole, or null beyond 2⁶⁴ − 1.
    value: ?u64,
    /// Its digits, without `_` and without zeros at the end of a fraction:
    /// two numbers are equal when these are.
    digits: []const u8,
    /// Written with a fraction, also one of zeros only (`1.0`).
    fraction: bool = false,

    /// Whether it is at most 2⁶³ − 1 (rules.md §6.5).
    pub fn fitsI64(n: Num) bool {
        return if (n.value) |x| x <= std.math.maxInt(i64) else false;
    }

    pub fn whole(n: Num) bool {
        return std.mem.indexOfScalar(u8, n.digits, '.') == null;
    }

    /// Its value capped at `cap` (for counts).
    pub fn capped(n: Num, cap: u64) u64 {
        return if (n.value) |x| @min(x, cap) else cap;
    }
};

/// The grammar's `literal`: `-`? decnum, or a string.
pub const Literal = struct {
    at: u32,
    data: union(enum) {
        num: struct { neg: bool, n: Num },
        str: []const u8,
    },
};

pub const BinOp = enum { add, sub, mul, div, mod, @"and", @"or" };
pub const CmpOp = enum { eq, ne, lt, le, gt, ge };
pub const Callee = enum { user, len, has };

/// A node of an expression.
pub const ENode = struct {
    at: u32,
    data: Data,

    pub const Data = union(enum) {
        num: Num,
        /// A negative literal: a unary minus on a number literal (§6.2).
        neglit: Num,
        str: []const u8,
        name: *Name,
        coalesce: struct { name: *Name, lit: Literal },
        call: struct { name: *Name, callee: Callee, args: []const u32 },
        neg: u32,
        not: u32,
        paren: u32,
        bin: struct { op: BinOp, l: u32, r: u32 },
        cmp: struct { op: CmpOp, l: u32, r: u32 },
        in_range: struct { x: u32, lo: u32, hi: u32 },
        in_set: struct { x: u32, items: []const Literal },
        @"if": struct { c: u32, a: u32, b: u32 },
    };
};

pub const Expr = struct {
    at: u32,
    nodes: []const ENode,

    pub fn root(e: Expr) u32 {
        return @intCast(e.nodes.len - 1);
    }
};

/// A node of a pattern.
pub const PNode = struct {
    at: u32,
    data: Data,

    pub const Count = struct {
        child: u32,
        n: Num,
        /// `*n` (m is n), `*n..m`, `*n..` (no m).
        form: enum { exact, range, open },
        m: Num,
    };

    pub const Capture = struct {
        name: *Name,
        child: u32,
        range: ?Range,
    };

    pub const Range = struct { lo: Expr, hi: Expr };

    pub const Data = union(enum) {
        /// The code points of a literal (UTF-8, after escapes).
        lit: []const u8,
        /// `"a".."f"`: both ends as written (checked later: one code point each).
        range: struct { lo: []const u8, hi: []const u8 },
        /// A character set or a named pattern (`pname`).
        ref: *Name,
        seq: []const u32,
        alt: []const u32,
        opt: u32,
        star: u32,
        count: Count,
        /// `( p )`.
        group: u32,
        capture: Capture,
    };
};

pub const Pattern = struct {
    at: u32,
    nodes: []const PNode,

    pub fn root(p: Pattern) u32 {
        return @intCast(p.nodes.len - 1);
    }
};

/// A condition: `name is pattern` or an expression, and its `otherwise`.
pub const Cond = struct {
    at: u32,
    form: union(enum) {
        is: struct { name: *Name, name_at: u32, pattern: Pattern },
        expr: Expr,
    },
    otherwise: ?[]const u8,
};

/// A binder node: `Tag` or `Tag(sub, …)`.
pub const BNode = struct {
    tag: *Name,
    at: u32,
    subs: []const Sub,

    pub const Sub = union(enum) {
        skip: u32,
        name: struct { name: *Name, at: u32 },
        /// A nested binder: its index in the binder's nodes.
        nested: u32,
    };
};

pub const Binder = struct {
    /// Children before parents; the root is the last.
    nodes: []const BNode,

    pub fn root(b: Binder) u32 {
        return @intCast(b.nodes.len - 1);
    }
};

pub const Clause = struct {
    at: u32,
    form: union(enum) {
        case: struct { binder: Binder, conds: []const Cond },
        tag: struct { pattern: Pattern, otherwise: ?[]const u8 },
    },
};

pub const Example = struct {
    at: u32,
    ok: bool,
    value: Value,
};

/// The rule after a type definition.
pub const Rule = struct {
    at: u32,
    by: []const u8,
    clauses: []const Clause,
    examples: []const Example,
};

pub const CItem = struct {
    at: u32,
    data: union(enum) {
        char: []const u8,
        range: struct { lo: []const u8, hi: []const u8 },
        name: *Name,
    },
};

pub const CharsDef = struct {
    name: *Name,
    at: u32,
    items: []const CItem,
};

pub const PatternDef = struct {
    name: *Name,
    at: u32,
    body: Pattern,
    conds: []const Cond,
};

pub const Param = struct { name: *Name, at: u32 };

pub const FnDef = struct {
    name: *Name,
    at: u32,
    params: []const Param,
    body: Expr,
};

// ── words and names ──────────────────────────────────────────

/// The words of the rule language (rules.md §3.1).
pub const words = [_][]const u8{ "type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad", "tag", "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len" };

/// The built-in character sets (rules.md §3.1, §5.1).
pub const builtin_sets = [_][]const u8{ "digit", "upper", "lower", "alpha", "alnum" };

fn member(list: []const []const u8, w: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, w)) return true;
    return false;
}

pub fn isWord(w: []const u8) bool {
    return member(&words, w);
}

pub fn isBuiltinSet(w: []const u8) bool {
    return member(&builtin_sets, w);
}

/// A word, `import` or a built-in character set: what can't be a type
/// parameter of a schema file (rules.md §3.1).
pub fn isReserved(w: []const u8) bool {
    return isWord(w) or isBuiltinSet(w);
}

fn lowerStart(w: []const u8) bool {
    return w.len > 0 and v.isKeyStart(w[0]);
}

/// A `name`: not `_`, a word, `import`, or a built-in character set name.
pub fn isName(w: []const u8) bool {
    return lowerStart(w) and !std.mem.eql(u8, w, "_") and !isWord(w) and !std.mem.eql(u8, w, "import") and !isBuiltinSet(w);
}

/// A `pname`: a character set or a named pattern.
pub fn isPname(w: []const u8) bool {
    return lowerStart(w) and !std.mem.eql(u8, w, "_") and !isWord(w) and !std.mem.eql(u8, w, "import");
}

// ── the reader ───────────────────────────────────────────────

/// Codes the core gives the mistakes of blanks, comments and strings, and
/// a value beyond its limits (rules.md §8.1): kept as they are in an
/// example; any other mistake in an example's value is `schema-syntax`.
pub fn isLexicalCode(code: Code) bool {
    return switch (code) {
        .@"lone-carriage-return", .@"control-character", .@"bidi-control", .@"unterminated-comment", .@"stray-slash" => true,
        .@"unterminated-string", .@"string-line-break", .@"invalid-escape", .@"invalid-unicode-escape" => true,
        .@"block-string-opening", .@"block-string-closing", .@"block-string-indent", .@"unterminated-block-string" => true,
        .@"number-too-long", .@"exponent-too-large", .@"nesting-too-deep" => true,
        else => false,
    };
}

/// The most characters of a number of the rule language, `_` counted
/// (rules.md §3.2): more is `number-too-long`.
pub const max_number_length = 1000;

/// How deep patterns, expressions and binders nest, as they are written
/// (rules.md §7.6): deeper is `rule-too-large`, found while reading.
pub const max_depth = 128;

/// The most characters of a text (`by`, `otherwise`), code points after
/// escapes (rules.md §4.1): more is `rule-too-large`.
pub const max_text_length = 512;

/// The first character of a text that messages can't show as it is
/// (rules.md §4.1): a control character, a bidirectional control, U+2028
/// or U+2029.
pub fn unshowable(text: []const u8) ?u21 {
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    while (it.nextCodepoint()) |c| switch (c) {
        0...0x1F, 0x7F...0x9F, 0x202A...0x202E, 0x2066...0x2069, 0x2028, 0x2029 => return c,
        else => {},
    };
    return null;
}

/// Whether a text says nothing: it is empty or holds only spaces.
pub fn isBlank(text: []const u8) bool {
    return std.mem.indexOfNone(u8, text, " ") == null;
}

/// What is wrong with the text of an attribute, which has the rules of
/// `by` and `otherwise` (spec §14).
pub fn textProblem(text: []const u8) ?[]const u8 {
    if (isBlank(text)) return "nothing but spaces, or no character at all";
    if (unshowable(text) != null) return "a control or bidirectional character or a line separator, which messages can't show";
    if (v.countCodePoints(text) > max_text_length) return "more than 512 characters";
    return null;
}

/// Reads rule syntax from a schema file's parser. `arena` holds the trees,
/// `gpa` the stacks (freed as soon as a reader returns).
pub const Reader = struct {
    p: *Parser,
    arena: Allocator,
    gpa: Allocator,
    names: *Names,

    // ── tokens ───────────────────────────────────────────────

    fn ws(r: *Reader) Error!void {
        try r.p.skipWs();
    }

    fn eof(r: *const Reader) bool {
        return r.p.pos >= r.p.end;
    }

    fn peek(r: *const Reader) u8 {
        return if (r.p.pos < r.p.end) r.p.text[r.p.pos] else 0;
    }

    fn peekAt(r: *const Reader, i: usize) u8 {
        return if (i < r.p.end) r.p.text[i] else 0;
    }

    fn here(r: *const Reader) u32 {
        return @intCast(r.p.pos);
    }

    /// The word at `at`: a run of `[A-Za-z0-9_]` starting with a letter or
    /// `_`, or empty.
    pub fn wordAt(r: *const Reader, at: usize) []const u8 {
        if (at >= r.p.end) return "";
        const c = r.p.text[at];
        if (!(std.ascii.isAlphabetic(c) or c == '_')) return "";
        var i = at;
        while (i < r.p.end and v.isIdentChar(r.p.text[i])) i += 1;
        return r.p.text[at..i];
    }

    fn word(r: *const Reader) []const u8 {
        return r.wordAt(r.p.pos);
    }

    fn isAt(r: *const Reader, w: []const u8) bool {
        return std.mem.eql(u8, r.word(), w);
    }

    /// Whether the next word (after blanks) is `w`; the position is kept.
    fn nextIs(r: *Reader, w: []const u8) Error!bool {
        const save = r.p.pos;
        try r.ws();
        const yes = r.isAt(w);
        r.p.pos = save;
        return yes;
    }

    fn fail(r: *Reader, at: usize, comptime fmt: []const u8, args: anytype) Error {
        return r.p.fail(.@"schema-syntax", at, fmt, args);
    }

    /// "expected …, found X".
    fn expected(r: *Reader, comptime what: []const u8) Error {
        var buf: [errors.quote_size]u8 = undefined;
        const w = r.word();
        const found = if (w.len > 0) errors.quoteText(&buf, w) else r.p.found(r.p.pos, &buf);
        return r.fail(r.p.pos, "expected " ++ what ++ ", found {s}", .{found});
    }

    fn expectChar(r: *Reader, c: u8, comptime what: []const u8) Error!void {
        if (r.peek() != c) return r.expected(what);
        r.p.pos += 1;
    }

    fn expectWord(r: *Reader, w: []const u8, comptime what: []const u8) Error!void {
        if (!r.isAt(w)) return r.expected(what);
        r.p.pos += w.len;
    }

    fn string(r: *Reader) Error![]const u8 {
        if (r.peek() != '"') return r.expected("a string");
        return r.p.basicString();
    }

    /// A `nat` (rules.md §3.2), and with `fraction` a `decnum`: `0`, or a
    /// digit 1–9 and digits with single `_` between them, then maybe `.`
    /// and digits; not directly followed by a letter, a digit, `_` or a
    /// `.` that doesn't start `..`.
    fn number(r: *Reader, fraction: bool) Error!Num {
        const start = r.p.pos;
        const text = r.p.text[0..r.p.end];
        var i = start;
        if (i >= text.len or !std.ascii.isDigit(text[i])) return r.expected("a number");
        // Its extent first: the length is checked before anything is
        // converted (rules.md §3.2, core §7.1).
        i = if (text[i] == '0') i + 1 else digitsEnd(text, i);
        const point = i;
        if (fraction and i + 1 < text.len and text[i] == '.' and std.ascii.isDigit(text[i + 1])) i = digitsEnd(text, i + 1);
        if (i - start > max_number_length) {
            return r.p.fail(.@"number-too-long", start, "a number of the rule language has more than {d} characters", .{max_number_length});
        }
        if (i < text.len) {
            const c = text[i];
            const dots = c == '.' and i + 1 < text.len and text[i + 1] == '.';
            if (v.isIdentChar(c) or (c == '.' and !dots)) {
                var buf: [16]u8 = undefined;
                return r.fail(i, "a number can't be followed by {s}", .{r.p.found(i, &buf)});
            }
        }
        var digits: std.ArrayList(u8) = .empty;
        for (text[start..i]) |c| if (c != '_') try digits.append(r.arena, c);
        r.p.pos = i;
        if (point < i) {
            while (digits.items[digits.items.len - 1] == '0') digits.items.len -= 1;
            if (digits.items[digits.items.len - 1] == '.') digits.items.len -= 1;
        }
        return .{ .value = std.fmt.parseInt(u64, digits.items, 10) catch null, .digits = digits.items, .fraction = point < i };
    }

    /// The end of digits with single `_` between them.
    fn digitsEnd(text: []const u8, start: usize) usize {
        var i = start;
        while (i < text.len) : (i += 1) {
            if (std.ascii.isDigit(text[i])) continue;
            if (text[i] != '_' or i + 1 == text.len or !std.ascii.isDigit(text[i + 1])) break;
        }
        return i;
    }

    /// A `literal`: `-`? decnum (no blank after the minus) or a string.
    fn literal(r: *Reader) Error!Literal {
        const at = r.here();
        if (r.peek() == '"') return .{ .at = at, .data = .{ .str = try r.string() } };
        var neg = false;
        if (r.peek() == '-') {
            if (!std.ascii.isDigit(r.peekAt(r.p.pos + 1))) return r.expected("a number or a string");
            neg = true;
            r.p.pos += 1;
        }
        if (!std.ascii.isDigit(r.peek())) return r.expected("a number or a string");
        return .{ .at = at, .data = .{ .num = .{ .neg = neg, .n = try r.number(true) } } };
    }

    /// A `name` where one is defined or bound: a word, `import` or a
    /// built-in character set name there is `schema-syntax` (§3.1).
    fn defName(r: *Reader, comptime what: []const u8) Error!*Name {
        const w = r.word();
        if (!lowerStart(w)) return r.expected(what);
        if (!isName(w)) {
            var buf: [errors.quote_size]u8 = undefined;
            return r.fail(r.p.pos, "{s} can't be a name: it is a word of the rule language, import, _ or a built-in character set", .{errors.quoteText(&buf, w)});
        }
        r.p.pos += w.len;
        return r.names.intern(w);
    }

    // ── definitions ──────────────────────────────────────────

    /// `chars name = item | item | …`, at `chars`.
    pub fn charsDef(r: *Reader) Error!CharsDef {
        r.p.pos += "chars".len;
        try r.ws();
        const at = r.here();
        const name = try r.defName("a character set name");
        try r.ws();
        try r.expectChar('=', "'='");
        try r.ws();
        var items: std.ArrayList(CItem) = .empty;
        while (true) {
            const item_at = r.here();
            if (r.peek() == '"') {
                const lo = try r.string();
                if (r.p.startsWith(r.p.pos, "..")) {
                    r.p.pos += 2;
                    if (r.peek() != '"') return r.expected("a string after '..'");
                    const hi = try r.string();
                    try items.append(r.arena, .{ .at = item_at, .data = .{ .range = .{ .lo = lo, .hi = hi } } });
                } else {
                    try items.append(r.arena, .{ .at = item_at, .data = .{ .char = lo } });
                }
            } else {
                const w = r.word();
                if (!isPname(w)) return r.expected("a character, a range or a character set");
                r.p.pos += w.len;
                try items.append(r.arena, .{ .at = item_at, .data = .{ .name = try r.names.intern(w) } });
            }
            const save = r.p.pos;
            try r.ws();
            if (r.peek() == '|') {
                r.p.pos += 1;
                try r.ws();
                continue;
            }
            r.p.pos = save;
            break;
        }
        return .{ .name = name, .at = at, .items = items.items };
    }

    /// `pattern name = pattern [where cond, …]`, at `pattern`.
    pub fn patternDef(r: *Reader) Error!PatternDef {
        r.p.pos += "pattern".len;
        try r.ws();
        const at = r.here();
        const name = try r.defName("a pattern name");
        try r.ws();
        try r.expectChar('=', "'='");
        try r.ws();
        const body = try r.pattern();
        var conds: std.ArrayList(Cond) = .empty;
        const save = r.p.pos;
        try r.ws();
        if (r.isAt("where")) {
            r.p.pos += "where".len;
            try r.ws();
            while (true) {
                try conds.append(r.arena, try r.cond());
                const after = r.p.pos;
                try r.ws();
                if (r.peek() != ',') {
                    r.p.pos = after;
                    break;
                }
                r.p.pos += 1;
                const comma = r.p.pos;
                try r.ws();
                // A trailing comma: the conditions end where a definition,
                // an import, an attribute or the end of the file follows.
                const w = r.word();
                if (r.eof() or r.peek() == '@' or std.mem.eql(u8, w, "type") or std.mem.eql(u8, w, "fn") or std.mem.eql(u8, w, "pattern") or std.mem.eql(u8, w, "chars") or std.mem.eql(u8, w, "import")) {
                    r.p.pos = comma;
                    break;
                }
            }
        } else r.p.pos = save;
        return .{ .name = name, .at = at, .body = body, .conds = conds.items };
    }

    /// `fn name(a, …) = expr`, at `fn`.
    pub fn fnDef(r: *Reader) Error!FnDef {
        r.p.pos += "fn".len;
        try r.ws();
        const at = r.here();
        const name = try r.defName("a function name");
        try r.ws();
        try r.expectChar('(', "'('");
        try r.ws();
        var params: std.ArrayList(Param) = .empty;
        if (r.peek() != ')') {
            while (true) {
                const p_at = r.here();
                try params.append(r.arena, .{ .name = try r.defName("a parameter name"), .at = p_at });
                try r.ws();
                if (r.peek() == ',') {
                    r.p.pos += 1;
                    try r.ws();
                    continue;
                }
                break;
            }
        }
        try r.expectChar(')', "',' or ')'");
        try r.ws();
        try r.expectChar('=', "'='");
        try r.ws();
        const body = try r.expr(.full);
        return .{ .name = name, .at = at, .params = params.items, .body = body };
    }

    /// The rule after a type, at `by`.
    pub fn rule(r: *Reader) Error!Rule {
        const at = r.here();
        r.p.pos += "by".len;
        try r.ws();
        const by = try r.string();
        var clauses: std.ArrayList(Clause) = .empty;
        while (try r.nextIs("where")) {
            try r.ws();
            try clauses.append(r.arena, try r.clause());
        }
        var examples: std.ArrayList(Example) = .empty;
        while (true) {
            const save = r.p.pos;
            try r.ws();
            const ok = r.isAt("ok");
            if (!ok and !r.isAt("bad")) {
                r.p.pos = save;
                break;
            }
            r.p.pos += if (ok) "ok".len else "bad".len;
            try r.ws();
            // `ok A, B` is `ok A` then `ok B`: each value one example (§4.4).
            while (true) {
                const ex_at = r.here();
                try examples.append(r.arena, .{ .at = ex_at, .ok = ok, .value = try r.example() });
                const after = r.p.pos;
                try r.ws();
                if (r.peek() != ',') {
                    r.p.pos = after;
                    break;
                }
                const comma = r.here();
                r.p.pos += 1;
                try r.ws();
                if (r.eof() or r.peek() == ',' or r.isAt("ok") or r.isAt("bad"))
                    return r.fail(comma, "a comma after an example's last value", .{});
            }
        }
        if (examples.items.len == 0) {
            try r.ws();
            return r.expected("an example (ok or bad): a rule has at least one");
        }
        return .{ .at = at, .by = by, .clauses = clauses.items, .examples = examples.items };
    }

    /// An example's value: a haus value within the default limits. Its
    /// mistakes of blanks, comments and strings keep their codes; any other
    /// is `schema-syntax` (rules.md §3.3, §8.1).
    fn example(r: *Reader) Error!Value {
        if (r.eof()) return r.expected("a value");
        var local: Diagnostic = .{};
        const outer = r.p.diag;
        r.p.diag = &local;
        r.p.depth = 0;
        const val = r.p.value() catch |e| {
            r.p.diag = outer;
            if (e != error.Haus) return e;
            const code: Code = if (isLexicalCode(local.code)) local.code else .@"schema-syntax";
            return r.p.fail(code, local.offset, "an example that is not a haus value: {s}", .{local.message()});
        };
        r.p.diag = outer;
        return val;
    }

    /// `where Binder: conds` or `where tag is pattern`, at `where`.
    fn clause(r: *Reader) Error!Clause {
        const at = r.here();
        r.p.pos += "where".len;
        try r.ws();
        if (r.isAt("tag")) {
            r.p.pos += "tag".len;
            try r.ws();
            try r.expectWord("is", "'is' after 'where tag'");
            try r.ws();
            const pat = try r.pattern();
            const otherwise = try r.otherwiseText();
            return .{ .at = at, .form = .{ .tag = .{ .pattern = pat, .otherwise = otherwise } } };
        }
        const binder = try r.binderTree();
        try r.ws();
        try r.expectChar(':', "':' after the binder");
        try r.ws();
        var conds: std.ArrayList(Cond) = .empty;
        while (true) {
            try conds.append(r.arena, try r.cond());
            const after = r.p.pos;
            try r.ws();
            if (r.peek() != ',') {
                r.p.pos = after;
                break;
            }
            r.p.pos += 1;
            const comma = r.p.pos;
            try r.ws();
            // A trailing comma: the clause ends where `where`, `ok` or `bad` follows.
            if (r.isAt("where") or r.isAt("ok") or r.isAt("bad")) {
                r.p.pos = comma;
                break;
            }
        }
        return .{ .at = at, .form = .{ .case = .{ .binder = binder, .conds = conds.items } } };
    }

    /// `[ws otherwise ws string]`.
    fn otherwiseText(r: *Reader) Error!?[]const u8 {
        const save = r.p.pos;
        try r.ws();
        if (!r.isAt("otherwise")) {
            r.p.pos = save;
            return null;
        }
        r.p.pos += "otherwise".len;
        try r.ws();
        return try r.string();
    }

    /// A binder, `Tag` or `Tag(sub, …)` with nested binders, read with a
    /// stack of its own.
    fn binderTree(r: *Reader) Error!Binder {
        var nodes: std.ArrayList(BNode) = .empty;
        var stack: std.ArrayList(OpenBinder) = .empty;
        defer {
            for (stack.items) |*o| o.subs.deinit(r.gpa);
            stack.deinit(r.gpa);
        }
        while (true) {
            if (stack.items.len == 0 or v.isTagStart(r.peek())) {
                // A binder: the root, or a nested one.
                if (!v.isTagStart(r.peek())) return r.expected("a tag");
                const at = r.here();
                // Each binder inside another is a level (§7.6).
                if (stack.items.len > max_depth) return r.p.fail(.@"rule-too-large", at, "binders nested deeper than {d} levels", .{max_depth});
                const tag = try r.names.intern(r.word());
                r.p.pos += tag.text.len;
                const save = r.p.pos;
                try r.ws();
                if (r.peek() == '(') {
                    r.p.pos += 1;
                    try r.ws();
                    try stack.append(r.gpa, .{ .tag = tag, .at = at, .subs = .empty });
                    continue;
                }
                r.p.pos = save;
                try nodes.append(r.arena, .{ .tag = tag, .at = at, .subs = &.{} });
                if (stack.items.len == 0) return .{ .nodes = nodes.items };
                const top = &stack.items[stack.items.len - 1];
                try top.subs.append(r.gpa, .{ .nested = @intCast(nodes.items.len - 1) });
            } else {
                const top = &stack.items[stack.items.len - 1];
                if (std.mem.eql(u8, r.word(), "_")) {
                    try top.subs.append(r.gpa, .{ .skip = r.here() });
                    r.p.pos += 1;
                } else {
                    const n_at = r.here();
                    const name = try r.defName("_, a name or a binder");
                    try top.subs.append(r.gpa, .{ .name = .{ .name = name, .at = n_at } });
                }
            }
            if (try r.afterSub(&stack, &nodes)) |b| return b;
        }
    }

    const OpenBinder = struct { tag: *Name, at: u32, subs: std.ArrayList(BNode.Sub) };

    /// After a sub: `,` (another sub follows) or `)` (closes binders).
    /// Returns the binder when its root closes.
    fn afterSub(r: *Reader, stack: *std.ArrayList(OpenBinder), nodes: *std.ArrayList(BNode)) Error!?Binder {
        while (true) {
            try r.ws();
            if (r.peek() == ',') {
                r.p.pos += 1;
                try r.ws();
                return null;
            }
            if (r.peek() != ')') return r.expected("',' or ')'");
            r.p.pos += 1;
            var open = stack.pop().?;
            defer open.subs.deinit(r.gpa);
            try nodes.append(r.arena, .{ .tag = open.tag, .at = open.at, .subs = try r.arena.dupe(BNode.Sub, open.subs.items) });
            if (stack.items.len == 0) return .{ .nodes = nodes.items };
            const top = &stack.items[stack.items.len - 1];
            try top.subs.append(r.gpa, .{ .nested = @intCast(nodes.items.len - 1) });
        }
    }

    /// A condition: `name is pattern` or an expression, and `otherwise`.
    fn cond(r: *Reader) Error!Cond {
        const at = r.here();
        const w = r.word();
        if (isName(w)) {
            const save = r.p.pos;
            r.p.pos += w.len;
            try r.ws();
            if (r.isAt("is")) {
                r.p.pos += "is".len;
                try r.ws();
                const pat = try r.pattern();
                return .{ .at = at, .form = .{ .is = .{ .name = try r.names.intern(w), .name_at = at, .pattern = pat } }, .otherwise = try r.otherwiseText() };
            }
            r.p.pos = save;
        }
        const e = try r.expr(.full);
        return .{ .at = at, .form = .{ .expr = e }, .otherwise = try r.otherwiseText() };
    }

    // ── patterns ─────────────────────────────────────────────

    /// Whether a part of a pattern starts here: a string, `(`, `{` or a pname.
    fn partStarts(r: *const Reader) bool {
        const c = r.peek();
        if (c == '"' or c == '(' or c == '{') return true;
        return isPname(r.word());
    }

    /// A pattern, read with a stack of its own (rules.md §3.3): it goes on
    /// while the next token can start a part or is `|`. The parts and
    /// alternatives of every open frame share two stacks, so nesting costs
    /// no allocation per level.
    pub fn pattern(r: *Reader) Error!Pattern {
        const Frame = struct {
            kind: enum { top, group, capture },
            at: u32,
            name: *Name = undefined,
            /// Where its sequence's parts and its alternatives start.
            parts: u32,
            alts: u32,
        };
        var nodes: std.ArrayList(PNode) = .empty;
        var stack: std.ArrayList(Frame) = .empty;
        defer stack.deinit(r.gpa);
        var parts: std.ArrayList(u32) = .empty;
        defer parts.deinit(r.gpa);
        var alts: std.ArrayList(u32) = .empty;
        defer alts.deinit(r.gpa);
        const start = r.here();
        try stack.append(r.gpa, .{ .kind = .top, .at = start, .parts = 0, .alts = 0 });
        // Each turn reads one part (a primary and its suffix), then what
        // follows it.
        while (true) {
            const at = r.here();
            const c = r.peek();
            var node: PNode = undefined;
            if (c == '"') {
                const lo = try r.string();
                if (r.p.startsWith(r.p.pos, "..")) {
                    r.p.pos += 2;
                    if (r.peek() != '"') return r.expected("a string after '..'");
                    const hi = try r.string();
                    node = .{ .at = at, .data = .{ .range = .{ .lo = lo, .hi = hi } } };
                } else node = .{ .at = at, .data = .{ .lit = lo } };
            } else if (c == '(') {
                // Each group and capture is a level of §7.6 (the top frame
                // is none).
                if (stack.items.len > max_depth) return r.p.fail(.@"rule-too-large", at, "a pattern nested deeper than {d} levels", .{max_depth});
                r.p.pos += 1;
                try r.ws();
                try stack.append(r.gpa, .{ .kind = .group, .at = at, .parts = @intCast(parts.items.len), .alts = @intCast(alts.items.len) });
                continue;
            } else if (c == '{') {
                if (stack.items.len > max_depth) return r.p.fail(.@"rule-too-large", at, "a pattern nested deeper than {d} levels", .{max_depth});
                r.p.pos += 1;
                try r.ws();
                const name = try r.defName("a capture name");
                try r.ws();
                try r.expectChar(':', "':' after the capture's name");
                try r.ws();
                try stack.append(r.gpa, .{ .kind = .capture, .at = at, .name = name, .parts = @intCast(parts.items.len), .alts = @intCast(alts.items.len) });
                continue;
            } else if (isPname(r.word())) {
                const w = r.word();
                r.p.pos += w.len;
                node = .{ .at = at, .data = .{ .ref = try r.names.intern(w) } };
            } else return r.expected("a pattern: a string, a character set, a named pattern, ( or {{");

            var idx = try r.withSuffix(&nodes, node);
            // What follows the part: another part, `|`, or the end of the
            // innermost frame (which closes it, and may close more).
            while (true) {
                const top = stack.items[stack.items.len - 1];
                try parts.append(r.gpa, idx);
                const save = r.p.pos;
                try r.ws();
                if (r.partStarts()) {
                    if (r.p.pos == save) return r.fail(save, "a blank stands between the parts of a pattern", .{});
                    break;
                }
                if (r.peek() == '|') {
                    r.p.pos += 1;
                    try r.ws();
                    try alts.append(r.gpa, try r.joined(&nodes, &parts, top.parts, .seq));
                    break;
                }
                // The frame's pattern ends here.
                try alts.append(r.gpa, try r.joined(&nodes, &parts, top.parts, .seq));
                const body = try r.joined(&nodes, &alts, top.alts, .alt);
                switch (top.kind) {
                    .top => {
                        r.p.pos = save;
                        return .{ .at = start, .nodes = nodes.items };
                    },
                    .group => {
                        try r.expectChar(')', "')'");
                        _ = stack.pop();
                        idx = try r.withSuffix(&nodes, .{ .at = top.at, .data = .{ .group = body } });
                    },
                    .capture => {
                        var range: ?PNode.Range = null;
                        if (r.isAt("in")) {
                            r.p.pos += "in".len;
                            try r.ws();
                            // Its expressions are inside the capture (§7.6).
                            const lo = try r.exprAt(.sum, @intCast(stack.items.len - 1));
                            try r.ws();
                            if (!r.p.startsWith(r.p.pos, "..")) return r.expected("'..' in the capture's range");
                            r.p.pos += 2;
                            try r.ws();
                            const hi = try r.exprAt(.sum, @intCast(stack.items.len - 1));
                            try r.ws();
                            range = .{ .lo = lo, .hi = hi };
                        }
                        try r.expectChar('}', "'}}'");
                        _ = stack.pop();
                        idx = try r.withSuffix(&nodes, .{ .at = top.at, .data = .{ .capture = .{ .name = top.name, .child = body, .range = range } } });
                    },
                }
            }
        }
    }

    /// The items of `list` from `from` on as one node (a sequence or an
    /// alternative of two or more, or the one item), taken off the list.
    fn joined(r: *Reader, nodes: *std.ArrayList(PNode), list: *std.ArrayList(u32), from: u32, comptime kind: enum { seq, alt }) Error!u32 {
        const items = list.items[from..];
        defer list.shrinkRetainingCapacity(from);
        if (items.len == 1) return items[0];
        const at = nodes.items[items[0]].at;
        const copy = try r.arena.dupe(u32, items);
        try nodes.append(r.arena, .{ .at = at, .data = if (kind == .seq) .{ .seq = copy } else .{ .alt = copy } });
        return @intCast(nodes.items.len - 1);
    }

    /// Appends a primary and its suffix (`?`, `*`, `*n`, `*n..m`, `*n..`),
    /// which follows it directly; returns the part's index.
    fn withSuffix(r: *Reader, nodes: *std.ArrayList(PNode), node: PNode) Error!u32 {
        try nodes.append(r.arena, node);
        const child: u32 = @intCast(nodes.items.len - 1);
        const at = node.at;
        switch (r.peek()) {
            '?' => {
                r.p.pos += 1;
                try nodes.append(r.arena, .{ .at = at, .data = .{ .opt = child } });
            },
            '*' => {
                r.p.pos += 1;
                if (std.ascii.isDigit(r.peek())) {
                    const n = try r.number(false);
                    var count: PNode.Count = .{ .child = child, .n = n, .form = .exact, .m = n };
                    if (r.p.startsWith(r.p.pos, "..")) {
                        r.p.pos += 2;
                        if (std.ascii.isDigit(r.peek())) {
                            count.form = .range;
                            count.m = try r.number(false);
                        } else count.form = .open;
                    }
                    try nodes.append(r.arena, .{ .at = at, .data = .{ .count = count } });
                } else {
                    try nodes.append(r.arena, .{ .at = at, .data = .{ .star = child } });
                }
            },
            else => return child,
        }
        return @intCast(nodes.items.len - 1);
    }

    // ── expressions ──────────────────────────────────────────

    pub const Level = enum {
        /// `expr`: a condition, a function's body, an argument.
        full,
        /// `sum`: an end of a capture's range.
        sum,
    };

    /// An expression, read by operator precedence with stacks of its own
    /// (rules.md §3.3, §7.6): chains of any length and nesting of any depth
    /// take no recursion.
    pub fn expr(r: *Reader, level: Level) Error!Expr {
        return r.exprAt(level, 0);
    }

    /// `outer`: the levels it is inside of already.
    fn exprAt(r: *Reader, level: Level, outer: u32) Error!Expr {
        var x: ExprReader = .{ .r = r, .levels = outer };
        defer x.deinit();
        return x.run(level);
    }
};

const Prec = struct {
    const @"or" = 1;
    const @"and" = 2;
    const not = 3;
    const cmp = 4;
    const add = 5;
    const mul = 6;
    const neg = 7;
};

const ExprReader = struct {
    r: *Reader,
    nodes: std.ArrayList(ENode) = .empty,
    operands: std.ArrayList(u32) = .empty,
    ops: std.ArrayList(Op) = .empty,
    /// The brackets open on `ops`, and the root's precedence.
    brackets: u32 = 0,
    root_min: u8 = 0,
    /// The levels of §7.6 open on `ops` (`isLevel`).
    levels: u32 = 0,

    const Op = union(enum) {
        root: u8,
        bin: struct { op: BinOp, at: u32 },
        cmp: struct { op: CmpOp, at: u32 },
        in_range: struct { at: u32, hi: bool },
        /// An `in {…}` already built: a comparison that can't chain.
        cmp_done,
        neg: u32,
        not: u32,
        paren: u32,
        call: struct { at: u32, name: *Name, callee: Callee, base: u32 },
        @"if": struct { at: u32, stage: enum { cond, then, @"else" } },

        fn prec(op: Op) ?u8 {
            return switch (op) {
                .bin => |b| switch (b.op) {
                    .@"or" => Prec.@"or",
                    .@"and" => Prec.@"and",
                    .add, .sub => Prec.add,
                    .mul, .div, .mod => Prec.mul,
                },
                .cmp, .in_range, .cmp_done => Prec.cmp,
                .neg => Prec.neg,
                .not => Prec.not,
                else => null,
            };
        }
    };

    fn deinit(x: *ExprReader) void {
        x.operands.deinit(x.r.gpa);
        x.ops.deinit(x.r.gpa);
    }

    fn push(x: *ExprReader, node: ENode) Error!u32 {
        try x.nodes.append(x.r.arena, node);
        const i: u32 = @intCast(x.nodes.items.len - 1);
        try x.operands.append(x.r.gpa, i);
        return i;
    }

    fn popOperand(x: *ExprReader) u32 {
        return x.operands.pop().?;
    }

    fn isBracket(op: Op) bool {
        return op == .paren or op == .call or op == .@"if";
    }

    /// Whether an operator opens a level of §7.6: `( e )`, `not e`, `-e`,
    /// an `if`, and a call with its arguments, `len` and `has` included.
    fn isLevel(op: Op) bool {
        return switch (op) {
            .paren, .not, .neg, .@"if", .call => true,
            else => false,
        };
    }

    fn pushOp(x: *ExprReader, op: Op) Error!void {
        if (isLevel(op)) {
            x.levels += 1;
            if (x.levels > max_depth) return x.r.p.fail(.@"rule-too-large", x.r.p.pos, "an expression nested deeper than {d} levels", .{max_depth});
        }
        try x.ops.append(x.r.gpa, op);
        if (op == .root) x.root_min = op.root;
        if (isBracket(op)) x.brackets += 1;
    }

    fn popOp(x: *ExprReader) void {
        const op = x.ops.pop().?;
        if (isBracket(op)) x.brackets -= 1;
        if (isLevel(op)) x.levels -= 1;
    }

    /// The precedence below which an operator ends the expression: that of
    /// the root, unless a bracket (parenthesis, call, if) is open.
    fn ceiling(x: *const ExprReader) u8 {
        return if (x.brackets > 0) 0 else x.root_min;
    }

    /// Builds the operators on the stack whose precedence is at least `min`.
    fn reduce(x: *ExprReader, min: u8) Error!void {
        while (x.ops.items.len > 0) {
            const top = x.ops.items[x.ops.items.len - 1];
            const p = top.prec() orelse return;
            if (p < min) return;
            x.popOp();
            switch (top) {
                .bin => |b| {
                    const rhs = x.popOperand();
                    const lhs = x.popOperand();
                    _ = try x.push(.{ .at = b.at, .data = .{ .bin = .{ .op = b.op, .l = lhs, .r = rhs } } });
                },
                .cmp => |c| {
                    const rhs = x.popOperand();
                    const lhs = x.popOperand();
                    _ = try x.push(.{ .at = c.at, .data = .{ .cmp = .{ .op = c.op, .l = lhs, .r = rhs } } });
                },
                .in_range => |ir| {
                    if (!ir.hi) return x.r.expected("'..' in a range");
                    const hi = x.popOperand();
                    const lo = x.popOperand();
                    const val = x.popOperand();
                    _ = try x.push(.{ .at = ir.at, .data = .{ .in_range = .{ .x = val, .lo = lo, .hi = hi } } });
                },
                .cmp_done => {},
                .neg => |at| _ = try x.push(.{ .at = at, .data = .{ .neg = x.popOperand() } }),
                .not => |at| _ = try x.push(.{ .at = at, .data = .{ .not = x.popOperand() } }),
                else => unreachable,
            }
        }
    }

    /// Reduces everything down to the innermost bracket, building every
    /// `if` that is complete on the way; returns that bracket (on the stack).
    fn closeTo(x: *ExprReader) Error!Op {
        while (true) {
            try x.reduce(0);
            const top = x.ops.items[x.ops.items.len - 1];
            if (top == .@"if" and top.@"if".stage == .@"else") {
                x.popOp();
                const b = x.popOperand();
                const a = x.popOperand();
                const c = x.popOperand();
                _ = try x.push(.{ .at = top.@"if".at, .data = .{ .@"if" = .{ .c = c, .a = a, .b = b } } });
                continue;
            }
            return top;
        }
    }

    fn run(x: *ExprReader, level: Reader.Level) Error!Expr {
        const r = x.r;
        const start = r.here();
        const root_min: u8 = if (level == .sum) Prec.add else 0;
        try x.pushOp(.{ .root = root_min });
        var allow_if = level == .full;
        var allow_not = level == .full;
        operand: while (true) {
            // ── an operand ──
            const at = r.here();
            const w = r.word();
            const c = r.peek();
            if (std.mem.eql(u8, w, "if")) {
                if (!allow_if) return r.fail(at, "an if inside an operand is written in parentheses", .{});
                r.p.pos += 2;
                try r.ws();
                try x.pushOp(.{ .@"if" = .{ .at = at, .stage = .cond } });
                allow_if = true;
                allow_not = true;
                continue :operand;
            }
            if (std.mem.eql(u8, w, "not")) {
                if (!allow_not) return r.fail(at, "'not' here needs parentheses", .{});
                r.p.pos += 3;
                try r.ws();
                try x.pushOp(.{ .not = at });
                allow_if = false;
                continue :operand;
            }
            if (c == '-') {
                r.p.pos += 1;
                try r.ws();
                if (std.ascii.isDigit(r.peek())) {
                    _ = try x.push(.{ .at = at, .data = .{ .neglit = try r.number(true) } });
                } else {
                    try x.pushOp(.{ .neg = at });
                    allow_if = false;
                    allow_not = false;
                    continue :operand;
                }
            } else if (c == '(') {
                r.p.pos += 1;
                try r.ws();
                try x.pushOp(.{ .paren = at });
                allow_if = true;
                allow_not = true;
                continue :operand;
            } else if (std.ascii.isDigit(c)) {
                _ = try x.push(.{ .at = at, .data = .{ .num = try r.number(true) } });
            } else if (c == '"') {
                _ = try x.push(.{ .at = at, .data = .{ .str = try r.string() } });
            } else if (std.mem.eql(u8, w, "len") or std.mem.eql(u8, w, "has") or isName(w)) {
                const callee: Callee = if (std.mem.eql(u8, w, "len")) .len else if (std.mem.eql(u8, w, "has")) .has else .user;
                const name = try r.names.intern(w);
                r.p.pos += w.len;
                const save = r.p.pos;
                try r.ws();
                if (r.peek() == '(') {
                    r.p.pos += 1;
                    try r.ws();
                    try x.pushOp(.{ .call = .{ .at = at, .name = name, .callee = callee, .base = @intCast(x.operands.items.len) } });
                    if (r.peek() == ')') {
                        r.p.pos += 1;
                        x.popOp();
                        _ = try x.push(.{ .at = at, .data = .{ .call = .{ .name = name, .callee = callee, .args = &.{} } } });
                    } else {
                        allow_if = true;
                        allow_not = true;
                        continue :operand;
                    }
                } else if (callee != .user) {
                    return r.fail(at, "{s} stands only as a call: {s}(…)", .{ w, w });
                } else if (r.p.startsWith(r.p.pos, "??")) {
                    r.p.pos += 2;
                    try r.ws();
                    const lit = try r.literal();
                    _ = try x.push(.{ .at = at, .data = .{ .coalesce = .{ .name = name, .lit = lit } } });
                } else {
                    r.p.pos = save;
                    _ = try x.push(.{ .at = at, .data = .{ .name = name } });
                }
            } else return r.expected("an expression");

            // ── what follows an operand ──
            while (true) {
                const save = r.p.pos;
                try r.ws();
                const op_at = r.here();
                const ow = r.word();
                const oc = r.peek();
                var bin: ?BinOp = null;
                var cmp: ?CmpOp = null;
                if (oc == '+') {
                    bin = .add;
                } else if (oc == '-') {
                    bin = .sub;
                } else if (oc == '*') {
                    bin = .mul;
                } else if (std.mem.eql(u8, ow, "div")) {
                    bin = .div;
                } else if (std.mem.eql(u8, ow, "mod")) {
                    bin = .mod;
                } else if (std.mem.eql(u8, ow, "and")) {
                    bin = .@"and";
                } else if (std.mem.eql(u8, ow, "or")) {
                    bin = .@"or";
                } else if (r.p.startsWith(r.p.pos, "==")) {
                    cmp = .eq;
                } else if (r.p.startsWith(r.p.pos, "!=")) {
                    cmp = .ne;
                } else if (r.p.startsWith(r.p.pos, "<=")) {
                    cmp = .le;
                } else if (r.p.startsWith(r.p.pos, ">=")) {
                    cmp = .ge;
                } else if (oc == '<') {
                    cmp = .lt;
                } else if (oc == '>') {
                    cmp = .gt;
                }
                const ceil = x.ceiling();
                if (bin) |b| {
                    const p: u8 = switch (b) {
                        .@"or" => Prec.@"or",
                        .@"and" => Prec.@"and",
                        .add, .sub => Prec.add,
                        .mul, .div, .mod => Prec.mul,
                    };
                    if (p < ceil) {
                        r.p.pos = save;
                        break;
                    }
                    try x.reduce(p);
                    r.p.pos += switch (b) {
                        .add, .sub, .mul => 1,
                        .div, .mod, .@"or", .@"and" => ow.len,
                    };
                    try r.ws();
                    try x.pushOp(.{ .bin = .{ .op = b, .at = op_at } });
                    allow_if = false;
                    allow_not = b == .@"and" or b == .@"or";
                    continue :operand;
                }
                const is_in = std.mem.eql(u8, ow, "in");
                if (cmp != null or is_in) {
                    if (Prec.cmp < ceil) {
                        r.p.pos = save;
                        break;
                    }
                    try x.reduce(Prec.cmp + 1);
                    const top = x.ops.items[x.ops.items.len - 1];
                    if (top == .cmp or top == .in_range or top == .cmp_done) {
                        return r.fail(op_at, "comparisons don't chain: write a < b and b < c", .{});
                    }
                    if (cmp) |o| {
                        r.p.pos += if (o == .lt or o == .gt) 1 else 2;
                        try r.ws();
                        try x.pushOp(.{ .cmp = .{ .op = o, .at = op_at } });
                        allow_if = false;
                        allow_not = false;
                        continue :operand;
                    }
                    r.p.pos += 2;
                    try r.ws();
                    if (r.peek() == '{') {
                        r.p.pos += 1;
                        try r.ws();
                        var items: std.ArrayList(Literal) = .empty;
                        while (true) {
                            try items.append(r.arena, try r.literal());
                            try r.ws();
                            if (r.peek() == ',') {
                                r.p.pos += 1;
                                try r.ws();
                                continue;
                            }
                            try r.expectChar('}', "',' or '}}'");
                            break;
                        }
                        const val = x.popOperand();
                        _ = try x.push(.{ .at = op_at, .data = .{ .in_set = .{ .x = val, .items = items.items } } });
                        try x.pushOp(.cmp_done);
                        continue;
                    }
                    try x.pushOp(.{ .in_range = .{ .at = op_at, .hi = false } });
                    allow_if = false;
                    allow_not = false;
                    continue :operand;
                }
                if (r.p.startsWith(r.p.pos, "..")) {
                    // The upper end of `a in x..y`.
                    try x.reduce(Prec.add);
                    const top = &x.ops.items[x.ops.items.len - 1];
                    if (top.* == .in_range and !top.in_range.hi) {
                        top.in_range.hi = true;
                        r.p.pos += 2;
                        try r.ws();
                        allow_if = false;
                        allow_not = false;
                        continue :operand;
                    }
                    r.p.pos = save;
                    break;
                }
                if (oc == ')' or oc == ',' or std.mem.eql(u8, ow, "then") or std.mem.eql(u8, ow, "else")) {
                    const bracket = try x.closeTo();
                    switch (bracket) {
                        .root => {
                            r.p.pos = save;
                            break;
                        },
                        .paren => |p_at| {
                            if (oc != ')') return r.expected("')'");
                            r.p.pos += 1;
                            x.popOp();
                            const inner = x.popOperand();
                            _ = try x.push(.{ .at = p_at, .data = .{ .paren = inner } });
                            continue;
                        },
                        .call => |call| {
                            if (oc == ',') {
                                r.p.pos += 1;
                                try r.ws();
                                allow_if = true;
                                allow_not = true;
                                continue :operand;
                            }
                            if (oc != ')') return r.expected("',' or ')'");
                            r.p.pos += 1;
                            x.popOp();
                            const args = try r.arena.dupe(u32, x.operands.items[call.base..]);
                            x.operands.shrinkRetainingCapacity(call.base);
                            _ = try x.push(.{ .at = call.at, .data = .{ .call = .{ .name = call.name, .callee = call.callee, .args = args } } });
                            continue;
                        },
                        .@"if" => |*f| {
                            const top = &x.ops.items[x.ops.items.len - 1];
                            if (f.stage == .cond and std.mem.eql(u8, ow, "then")) {
                                top.@"if".stage = .then;
                                r.p.pos += 4;
                            } else if (f.stage == .then and std.mem.eql(u8, ow, "else")) {
                                top.@"if".stage = .@"else";
                                r.p.pos += 4;
                            } else return if (f.stage == .cond) r.expected("'then'") else r.expected("'else'");
                            try r.ws();
                            allow_if = true;
                            allow_not = true;
                            continue :operand;
                        },
                        else => unreachable,
                    }
                }
                r.p.pos = save;
                break;
            }
            // The end of the expression.
            const bracket = try x.closeTo();
            switch (bracket) {
                .root => {},
                .paren => return r.expected("')'"),
                .call => return r.expected("',' or ')'"),
                .@"if" => |f| return if (f.stage == .cond) r.expected("'then'") else r.expected("'else'"),
                else => unreachable,
            }
            std.debug.assert(x.operands.items.len == 1);
            return .{ .at = start, .nodes = x.nodes.items };
        }
    }
};

// ── passes over trees ────────────────────────────────────────

/// The children of an expression node.
pub fn exprChildren(n: ENode, buf: *[3]u32) []const u32 {
    return switch (n.data) {
        .num, .neglit, .str, .name, .coalesce => buf[0..0],
        .call => |c| c.args,
        .neg, .not, .paren => |c| blk: {
            buf[0] = c;
            break :blk buf[0..1];
        },
        .bin => |b| blk: {
            buf[0] = b.l;
            buf[1] = b.r;
            break :blk buf[0..2];
        },
        .cmp => |b| blk: {
            buf[0] = b.l;
            buf[1] = b.r;
            break :blk buf[0..2];
        },
        .in_range => |b| blk: {
            buf[0] = b.x;
            buf[1] = b.lo;
            buf[2] = b.hi;
            break :blk buf[0..3];
        },
        .in_set => |b| blk: {
            buf[0] = b.x;
            break :blk buf[0..1];
        },
        .@"if" => |b| blk: {
            buf[0] = b.c;
            buf[1] = b.a;
            buf[2] = b.b;
            break :blk buf[0..3];
        },
    };
}

/// The children of a pattern node.
pub fn patternChildren(n: PNode, buf: *[1]u32) []const u32 {
    return switch (n.data) {
        .lit, .range, .ref => buf[0..0],
        .seq, .alt => |s| s,
        .opt, .star, .group => |c| blk: {
            buf[0] = c;
            break :blk buf[0..1];
        },
        .count => |c| blk: {
            buf[0] = c.child;
            break :blk buf[0..1];
        },
        .capture => |c| blk: {
            buf[0] = c.child;
            break :blk buf[0..1];
        },
    };
}

// ── tests ────────────────────────────────────────────────────

const testing = std.testing;

test "an expression reads by precedence" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var p = Parser.init(arena, testing.allocator, "not a + 2 * -3 < len(s) and (if x then 1 else 2) == 1", .{}, null);
    defer p.deinit();
    var names = try Names.init(arena);
    var r: Reader = .{ .p = &p, .arena = arena, .gpa = testing.allocator, .names = &names };
    const e = try r.expr(.full);
    const root = e.nodes[e.root()];
    try testing.expect(root.data == .bin and root.data.bin.op == .@"and");
    const lhs = e.nodes[root.data.bin.l];
    try testing.expect(lhs.data == .not);
    try testing.expect(e.nodes[lhs.data.not].data == .cmp);
}

test "chained comparisons are no expression" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var p = Parser.init(arena, testing.allocator, "0 < a < 3", .{}, null);
    defer p.deinit();
    var names = try Names.init(arena);
    var r: Reader = .{ .p = &p, .arena = arena, .gpa = testing.allocator, .names = &names };
    try testing.expectError(error.Haus, r.expr(.full));
}
