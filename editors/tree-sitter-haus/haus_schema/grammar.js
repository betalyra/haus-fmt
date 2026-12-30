/**
 * @file Tree-sitter grammar for haus schema files (`.schema.haus`)
 * @license MIT
 *
 * Source of truth: the schema part of spec/grammar.ebnf and spec/README.md
 * §13–§14, and the rule language of spec/rules.md §3. Comments, whitespace and
 * the values in attribute arguments and examples are those of data files
 * (../common/common.js).
 */

/// <reference types="tree-sitter-cli/dsl" />
// @ts-check

const { LOWER_IDENTIFIER, UPPER_IDENTIFIER, commaList, externals, extras, rules, sepBy1 } = require('../common/common.js');

// A type name is lexed like a tag (`[A-Z][A-Za-z0-9_]*`): one token, named by
// where it stands.
const typeName = ($) => alias($.tag, $.type_name);
/** A name in a file path (grammar.ebnf, path_name): not `.`, `..`, a hidden name or one that ends in a dot. */
const PATH_NAME = /[A-Za-z0-9_-](?:[A-Za-z0-9_.-]*[A-Za-z0-9_-])?/;

// The rule language (spec/rules.md §3). Its words are keywords wherever the
// grammar expects one of them, so `pattern`, `in` or `ok` are never names there;
// where only a name can stand, a word is lexed as a name (`{in: "a"}`), which
// parsers reject (schema-syntax) and this grammar doesn't.

/** A number of the rule language: decimal, no sign, `_` between digits (rules.md §3.2). */
const NAT = /0|[1-9](?:_?[0-9])*/;
/** A pattern's suffix, right after its part: `?`, `*`, `*n`, `*n..m`, `*n..` (one token). */
const QUANTIFIER = /\?|\*(?:(?:0|[1-9](?:_?[0-9])*)(?:\.\.(?:0|[1-9](?:_?[0-9])*)?)?)?/;
/** A name used as a pattern or character set: `date`, `hex`, `digit`. */
const patternName = ($) => alias($.identifier, $.pattern_name);
/** Conditions separated by commas, with an optional comma after the last. */
const conditions = ($) => seq($.condition, repeat(seq(',', $.condition)), optional(','));
/** A binary operation: `left operator right`. */
const binary = (left, operator, right) => seq(field('left', left), field('operator', operator), field('right', right));

module.exports = grammar({
  name: 'haus_schema',

  externals,
  extras,

  rules: {
    // The imports come first.
    schema_file: ($) =>
      seq(
        repeat($.import),
        repeat(choice($.type_definition, $.function_definition, $.pattern_definition, $.chars_definition)),
      ),

    // ── Imports (spec §13) ─────────────────────────────────────────────

    // import std/time (Date, Instant)
    // import @haus-fmt/money@1 (Money)
    // import ./common (Address)
    import: ($) => seq('import', field('module', $.module), '(', commaList(field('name', typeName($))), ')'),

    module: (_) =>
      token(
        choice(
          // A standard module.
          seq('std/', LOWER_IDENTIFIER),
          // A schema package is one token: everything up to the first space,
          // tab, line break or `(` (grammar.ebnf, module_char). Whether it is
          // `@org/name` with npm's rules for scoped names in lowercase, and
          // a major version without leading zeros, is checked beyond the
          // syntax (`unknown-module`, `import-version`).
          /@[^ \t\r\n(]+/,
          // A schema file, without `.schema.haus` (grammar.ebnf, path):
          // `./` or `../`s, then names that start with a letter, digit, `_`
          // or `-`, so `..` only at the start, no `.` name, no empty name
          // and no `/` at the end (`./a/../b`, `./a/`, `./` are errors).
          seq(choice('./', repeat1('../')), PATH_NAME, repeat(seq('/', PATH_NAME))),
        ),
      ),

    // ── Type definitions (spec §14) ────────────────────────────────────

    type_definition: ($) =>
      seq(
        repeat($.attribute),
        'type',
        field('name', typeName($)),
        repeat(choice(field('parameter', $.type_parameter), $._kept_word)),
        '=',
        field('type', $._type),
        optional(field('rule', $.rule)),
      ),

    // Metadata for tools, never for decoding: @deprecated("use email"). No
    // space between the name and its arguments.
    attribute: ($) =>
      seq(
        '@',
        field('name', alias(token.immediate(LOWER_IDENTIFIER), $.identifier)),
        optional(field('arguments', $.attribute_arguments)),
      ),

    attribute_arguments: ($) => seq(token.immediate('('), commaList($._value), ')'),

    _type: ($) => choice($.type_application, $._atom),

    // Array Point, Map (Maybe Int)
    type_application: ($) => seq(field('constructor', typeName($)), repeat1(field('argument', $._atom))),

    _atom: ($) => choice(typeName($), $.type_parameter, $._kept_word, $.parenthesized_type, $.record_type, $.variant_type),

    parenthesized_type: ($) => seq('(', $._type, ')'),

    // Open unless closed: other fields are ignored.
    record_type: ($) => seq(optional('closed'), '{', optional(commaList(choice($.field_declaration, $.spread))), '}'),

    // key: T, or key?: T for a field that may be missing (key ?: T too).
    field_declaration: ($) =>
      seq(
        repeat($.attribute),
        field('key', choice($.identifier, $.string)),
        optional('?'),
        ':',
        field('type', $._type),
      ),

    // Open unless closed: other tags become Unknown. `< >` has any tags, `< | >` is an error.
    variant_type: ($) =>
      seq(optional('closed'), '<', optional(seq(optional('|'), sepBy1('|', choice($.case, $.spread)))), '>'),

    // Tag { … }: named fields; Tag A B: positional.
    case: ($) => seq(repeat($.attribute), field('tag', $.tag), repeat(field('argument', $._atom))),

    // ...UserEvent: copy the named type's tags or fields here. One token
    // (spec §14): no whitespace and no comment between `...` and the name.
    spread: (_) => token(seq('...', UPPER_IDENTIFIER)),

    // Not "type", "import" or "closed", which are keywords.
    type_parameter: (_) => /[a-z][A-Za-z0-9_]*/,

    // "open" is kept for later versions (grammar.ebnf, param): always an error,
    // as the control character that would have to follow stands in no file.
    _kept_word: (_) => seq('open', '\u0001'),

    // ── Rules (spec/rules.md §4) ───────────────────────────────────────

    //   by "RFC 3339, section 5.6"
    //   where Date(s): s is date
    //   ok  Date("2024-02-29")
    //   bad Date("2025-02-29")
    rule: ($) =>
      seq('by', field('source', $.string), repeat(choice($.case_clause, $.tag_clause)), repeat1($.example)),

    // where Tag(a, _): conditions
    case_clause: ($) => seq('where', field('binder', $.binder), ':', conditions($)),

    // where tag is upper*3 otherwise "three letters"
    tag_clause: ($) =>
      seq('where', 'tag', 'is', field('pattern', $._pattern), optional(seq('otherwise', field('message', $.string)))),

    // Tag, Tag(a, _), Tag(Inner(a, _), b): written as the data is written.
    binder: ($) =>
      seq(
        field('tag', $.tag),
        optional(seq('(', sepBy1(',', field('argument', choice($.wildcard, $.identifier, $.binder))), ')')),
      ),

    wildcard: (_) => '_',

    // A condition, and the message of the error when it fails.
    condition: ($) =>
      seq(choice($.pattern_match, $._expression), optional(seq('otherwise', field('message', $.string)))),

    // s is date "T" clock
    pattern_match: ($) => seq(field('subject', $.identifier), 'is', field('pattern', $._pattern)),

    // ok VALUE, bad VALUE: values of the type that its rule accepts or rejects;
    // several separated by commas (`ok EUR, CHF`), no comma after the last.
    example: ($) => seq(choice('ok', 'bad'), sepBy1(',', field('value', $._value))),

    // ── Definitions (spec/rules.md §5.2, §5.3, §6.4) ───────────────────

    // fn days_in(y, m) = if m == 2 then 28 else 30
    function_definition: ($) =>
      seq('fn', field('name', $.identifier), field('parameters', $.parameters), '=', field('body', $._expression)),

    parameters: ($) => seq('(', optional(sepBy1(',', $.identifier)), ')'),

    // pattern date = {year: digit*4 in 0..9999} "-" … where conditions
    pattern_definition: ($) =>
      seq(
        'pattern',
        field('name', patternName($)),
        '=',
        field('pattern', $._pattern),
        optional(seq('where', conditions($))),
      ),

    // chars hex = digit | "a".."f" | "A".."F"
    chars_definition: ($) =>
      seq('chars', field('name', patternName($)), '=', sepBy1('|', choice($.string, $.character_range, patternName($)))),

    // ── Patterns (spec/rules.md §5.1) ──────────────────────────────────

    _pattern: ($) => choice($.pattern_alternative, $._pattern_sequence),

    // p | q
    pattern_alternative: ($) => seq($._pattern_sequence, repeat1(seq('|', $._pattern_sequence))),

    _pattern_sequence: ($) => choice($.pattern_sequence, $._pattern_repetition),

    // p q. Parsers want a blank between two parts, and between a number and a
    // word after it (rules.md §3.2); this grammar is lenient there.
    pattern_sequence: ($) => seq($._pattern_repetition, repeat1($._pattern_repetition)),

    _pattern_repetition: ($) => choice($.pattern_repetition, $._pattern_primary),

    // p?, p*, p*4, p*1..9, p*2..
    pattern_repetition: ($) => seq(field('pattern', $._pattern_primary), field('quantifier', $.quantifier)),

    quantifier: (_) => token.immediate(QUANTIFIER),

    _pattern_primary: ($) => choice($.string, $.character_range, patternName($), $.pattern_group, $.capture),

    // "a".."f": one token, with no blank inside (rules.md §3.2).
    character_range: ($) =>
      seq(
        field('from', $.string),
        token.immediate('..'),
        field('to', alias($._immediate_string, $.string)),
      ),

    // A string right after `..`, with no blank before it.
    _immediate_string: ($) =>
      seq(token.immediate('"'), repeat(choice($.string_content, $.escape_sequence)), token.immediate('"')),

    pattern_group: ($) => seq('(', $._pattern, ')'),

    // {name: p}, a text capture; {name: p in a..b}, an integer capture.
    capture: ($) =>
      seq(
        '{',
        field('name', $.identifier),
        ':',
        field('pattern', $._pattern),
        optional(seq('in', field('low', $._sum), '..', field('high', $._sum))),
        '}',
      ),

    // ── Conditions (spec/rules.md §6) ──────────────────────────────────
    //
    // From the loosest: if; or; and; not; comparisons and `in` (not chained);
    // + and -; *, div and mod; unary -. Binary operators group to the left.

    _expression: ($) => choice($.if_expression, $._disjunction),

    if_expression: ($) =>
      seq(
        'if',
        field('condition', $._expression),
        'then',
        field('consequence', $._expression),
        'else',
        field('alternative', $._expression),
      ),

    _disjunction: ($) => choice($._conjunction, alias($._or, $.binary_expression)),
    _or: ($) => binary($._disjunction, 'or', $._conjunction),

    _conjunction: ($) => choice($._negation, alias($._and, $.binary_expression)),
    _and: ($) => binary($._conjunction, 'and', $._negation),

    _negation: ($) => choice($._comparison, alias($._not, $.unary_expression)),
    _not: ($) => seq(field('operator', 'not'), field('operand', $._negation)),

    _comparison: ($) => choice($._sum, $.comparison, $.membership),

    comparison: ($) => binary($._sum, choice('==', '!=', '<=', '>=', '<', '>'), $._sum),

    // x in 1..12, x in {4, 6, 9, 11}
    membership: ($) => seq(field('left', $._sum), 'in', field('right', choice($.range, $.set))),

    range: ($) => seq(field('low', $._sum), '..', field('high', $._sum)),

    set: ($) => seq('{', sepBy1(',', $._literal), '}'),

    _sum: ($) => choice($._term, alias($._add, $.binary_expression)),
    _add: ($) => binary($._sum, choice('+', '-'), $._term),

    _term: ($) => choice($._unary, alias($._multiply, $.binary_expression)),
    _multiply: ($) => binary($._term, choice('*', 'div', 'mod'), $._unary),

    _unary: ($) =>
      choice(
        alias($._negative, $.unary_expression),
        $.integer,
        $.string,
        $.parenthesized_expression,
        $.call,
        $.coalesce,
        $.identifier,
      ),
    _negative: ($) => seq(field('operator', '-'), field('operand', $._unary)),

    parenthesized_expression: ($) => seq('(', $._expression, ')'),

    // days_in(y, m), len(s), has(t)
    call: ($) =>
      seq(
        field('function', choice($.identifier, 'len', 'has')),
        '(',
        optional(sepBy1(',', field('argument', $._expression))),
        ')',
      ),

    // days ?? 0: a capture that may be absent, with a default.
    coalesce: ($) => seq(field('name', $.identifier), '??', field('default', $._literal)),

    // A literal in a set or after ??: -5 is one token there (rules.md §3.2).
    _literal: ($) => choice($.integer, alias(token(seq('-', NAT)), $.integer), $.string),

    integer: (_) => NAT,

    ...rules,
  },
});
