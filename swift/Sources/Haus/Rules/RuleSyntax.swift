// The syntax tree of the rule language (spec/rules.md §3): the rules written
// after types, and the character sets, named patterns and functions of a
// schema file.
//
// Patterns, expressions and binders live in flat arenas, one of each per
// file, in post-order: a node's children come before it, and a node's subtree
// is the contiguous range from its `start` to itself. Every pass over them is
// a loop over a range, never a recursion, so text nested as deep as a file
// allows is read, checked and released without growing the call stack
// (§7.7).

/// A decimal natural number as written (§3.2), of any length.
struct Nat: Hashable, Comparable, Sendable, CustomStringConvertible {
    /// Its digits, without `_`, with no leading zero (but `0` itself).
    let digits: String

    init(digits: String) {
        let trimmed = digits.drop { $0 == "0" }
        self.digits = trimmed.isEmpty ? "0" : String(trimmed)
    }

    init(_ n: Int64) { self.init(digits: String(n)) }

    /// Its value, or nil above 2⁶³ − 1.
    var int64: Int64? { Int64(digits) }

    /// Its value, or `cap` when it is larger.
    func capped(_ cap: Int) -> Int {
        guard digits.count <= 18, let n = Int(digits) else { return cap }
        return min(n, cap)
    }

    var description: String { digits }

    static func < (a: Nat, b: Nat) -> Bool {
        a.digits.count != b.digits.count ? a.digits.count < b.digits.count : a.digits < b.digits
    }
}

/// A text of the rule language: its code points.
typealias Scalars = [Unicode.Scalar]

/// A `literal` of the grammar: the elements of `in { … }` and the default after `??`.
enum RuleLiteral: Hashable, Sendable {
    case number(negative: Bool, Nat)
    case text(Scalars)
}

// ── patterns ────────────────────────────────────────────────────

struct PatternNode: Sendable {
    enum Form: Sendable {
        /// `"text"`; `""` is the empty text.
        case literal(Scalars)
        /// `"a".."f"`, its ends as written (checked to be one code point each, §5.1).
        case range(Scalars, Scalars)
        /// A character set (built-in or defined) or a named pattern.
        case ref(String)
        case seq([Int32])
        case alt([Int32])
        /// `p?`
        case opt(Int32)
        /// `p*`
        case star(Int32)
        /// `p*n` (`upper` nil, `open` false), `p*n..m`, `p*n..` (`open`).
        case count(Int32, Nat, upper: Nat?, open: Bool)
        /// `( p )`
        case group(Int32)
        /// `{name: p}`, or `{name: p in a..b}` with the ends' expression roots.
        case capture(String, Int32, range: (Int32, Int32)?)
    }

    let form: Form
    /// Its byte offset in the file.
    let pos: Int
    /// The first node of its subtree.
    let start: Int32

    /// Its children, in order.
    var children: [Int32] {
        switch form {
        case .literal, .range, .ref: []
        case .seq(let items), .alt(let items): items
        case .opt(let c), .star(let c), .count(let c, _, _, _), .group(let c), .capture(_, let c, _): [c]
        }
    }
}

// ── expressions ─────────────────────────────────────────────────

enum BinaryOp: Sendable {
    case add, sub, mul, div, mod
    case eq, ne, lt, le, gt, ge
    case and, or

    var isComparison: Bool {
        switch self {
        case .eq, .ne, .lt, .le, .gt, .ge: true
        default: false
        }
    }

    /// Its level of precedence (§3.3): `or` 1, `and` 2, comparisons 4, `+ -` 5, `* div mod` 6.
    var level: Int {
        switch self {
        case .or: 1
        case .and: 2
        case .eq, .ne, .lt, .le, .gt, .ge: 4
        case .add, .sub: 5
        case .mul, .div, .mod: 6
        }
    }

    var symbol: String {
        switch self {
        case .add: "+"
        case .sub: "-"
        case .mul: "*"
        case .div: "div"
        case .mod: "mod"
        case .eq: "=="
        case .ne: "!="
        case .lt: "<"
        case .le: "<="
        case .gt: ">"
        case .ge: ">="
        case .and: "and"
        case .or: "or"
        }
    }
}

struct ExprNode: Sendable {
    enum Form: Sendable {
        case number(Nat)
        case text(Scalars)
        case name(String)
        /// A unary minus (`-5` is one whose operand is a number literal).
        case neg(Int32)
        case paren(Int32)
        case not(Int32)
        case binary(BinaryOp, Int32, Int32)
        case inRange(Int32, Int32, Int32)
        case inSet(Int32, [RuleLiteral])
        case ifThen(Int32, Int32, Int32)
        /// `f(a, …)`, also `len(…)` and `has(…)`.
        case call(String, [Int32])
        /// `x ?? d`
        case coalesce(String, RuleLiteral)
    }

    let form: Form
    let pos: Int
    let start: Int32

    var children: [Int32] {
        switch form {
        case .number, .text, .name, .coalesce: []
        case .neg(let a), .paren(let a), .not(let a), .inSet(let a, _): [a]
        case .binary(_, let a, let b): [a, b]
        case .inRange(let a, let b, let c), .ifThen(let a, let b, let c): [a, b, c]
        case .call(_, let args): args
        }
    }
}

// ── binders, conditions, clauses ────────────────────────────────

/// A binder `Tag` or `Tag(sub, …)` (§4.2).
struct BinderNode: Sendable {
    enum Sub: Sendable {
        case skip(Int)
        case name(String, Int)
        /// A nested binder, by its index.
        case binder(Int32)
    }

    let tag: String
    /// nil for `Tag` without parentheses.
    let subs: [Sub]?
    let pos: Int
}

struct RuleCondition: Sendable {
    enum Form: Sendable {
        case expr(Int32)
        /// `name is pattern`
        case match(String, namePos: Int, pattern: Int32)
    }

    let form: Form
    let otherwise: String?
    let pos: Int
}

enum RuleClause: Sendable {
    /// `where Tag(…): conditions`
    case cases(binder: Int32, conditions: [RuleCondition], pos: Int)
    /// `where tag is pattern [otherwise "…"]`
    case tag(pattern: Int32, otherwise: String?, pos: Int)

    var pos: Int {
        switch self {
        case .cases(_, _, let pos), .tag(_, _, let pos): pos
        }
    }
}

struct RuleExample: Sendable {
    let ok: Bool
    let value: HausValue
    let pos: Int
}

/// The rule of a type: `by "…"`, its clauses and its examples.
struct RuleText: Sendable {
    let by: String
    let clauses: [RuleClause]
    let examples: [RuleExample]
    let pos: Int
}

// ── definitions ─────────────────────────────────────────────────

struct CharsDef: Sendable {
    enum Item: Sendable {
        case char(Scalars, Int)
        case range(Scalars, Scalars, Int)
        case name(String, Int)
    }

    let name: String
    let items: [Item]
    let pos: Int
}

struct PatternDef: Sendable {
    let name: String
    let body: Int32
    let conditions: [RuleCondition]
    let pos: Int
}

struct FnDef: Sendable {
    let name: String
    let params: [(name: String, pos: Int)]
    let body: Int32
    let pos: Int
}

/// A definition of a schema file, in source order.
enum RuleItem: Sendable {
    case chars(Int)
    case pattern(Int)
    case fn(Int)
    /// A type definition: its index in ``SchemaFile/types``.
    case type(Int)
}

/// The rule language of one schema file: its arenas and definitions.
struct RuleFile: Sendable {
    var patterns: [PatternNode] = []
    var exprs: [ExprNode] = []
    var binders: [BinderNode] = []
    var chars: [CharsDef] = []
    var patternDefs: [PatternDef] = []
    var fns: [FnDef] = []
    /// Every definition, types included, in source order.
    var items: [RuleItem] = []

    /// Whether the file has anything of the rule language.
    var isEmpty: Bool { chars.isEmpty && patternDefs.isEmpty && fns.isEmpty && !hasRules }
    var hasRules = false
}

/// The words of the rule language (§3.1).
let ruleWords: Set<String> = [
    "type", "fn", "pattern", "chars", "where", "is", "otherwise", "in", "by", "ok", "bad",
    "tag", "if", "then", "else", "and", "or", "not", "div", "mod", "has", "len",
]

/// The built-in character sets (§3.1, §5.1).
let builtinCharSets: Set<String> = ["digit", "upper", "lower", "alpha", "alnum"]

/// Whether `w` can be a name (§3.1): not `_`, a word, `import` or a built-in character set.
func canBeName(_ w: String) -> Bool {
    w != "_" && w != "import" && !ruleWords.contains(w) && !builtinCharSets.contains(w)
}

/// Whether `w` can be a `pname`: a character set or named pattern (built-in sets included).
func canBePatternName(_ w: String) -> Bool { w != "_" && w != "import" && !ruleWords.contains(w) }
