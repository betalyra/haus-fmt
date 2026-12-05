; haus schema files. Capture names of nvim-treesitter, which Zed and
; `tree-sitter highlight` share. In Neovim a later pattern wins over an
; earlier one for the same node, so general patterns come first.

[
  (line_comment)
  (block_comment)
] @comment @spell

; Names in rules (spec/rules.md): variables unless a pattern below says more
(identifier) @variable

"type" @keyword.type

"import" @keyword.import

"closed" @keyword.modifier

(module) @module

; Values (attribute arguments) and quoted keys
(number) @number

[
  (string)
  (block_string)
] @string

(escape_sequence) @string.escape

(bytes) @string.special

; Types
(type_name) @type

((type_name) @type.builtin
  (#any-of? @type.builtin
    "Bool" "Maybe" "Result" "String" "Bytes" "Array" "Map" "Int" "Int8" "Int16" "Int32" "Int64"
    "UInt8" "UInt16" "UInt32" "UInt64" "Float32" "Float64" "Decimal" "Any" "Secret" "Stream"))

(type_definition
  name: (type_name) @type.definition)

(type_parameter) @variable.parameter

; Tags: the cases of variant types, and variants in attribute arguments
(case
  tag: (tag) @constructor)

(variant
  tag: (tag) @constructor)

((tag) @boolean
  (#any-of? @boolean "True" "False"))

((tag) @constant.builtin
  (#eq? @constant.builtin "None"))

; ...Name is one token (spec §14).
(spread) @type

; Fields: key: T, or key?: T for a field that may be missing
(field_declaration
  key: (_) @property)

(field_declaration
  "?" @operator)

(field
  key: (_) @property)

; Attributes: @deprecated("use email")
(attribute
  "@" @attribute
  name: (identifier) @attribute)

; Rules (spec/rules.md): definitions, clauses, patterns and conditions
"fn" @keyword.function

[
  "pattern"
  "chars"
] @keyword.type

[
  "by"
  "where"
  "ok"
  "bad"
  "otherwise"
] @keyword

[
  "if"
  "then"
  "else"
] @keyword.conditional

"tag" @variable.builtin

(function_definition
  name: (identifier) @function)

(parameters
  (identifier) @variable.parameter)

(call
  function: (identifier) @function.call)

[
  "len"
  "has"
] @function.builtin

(pattern_name) @constant

((pattern_name) @constant.builtin
  (#any-of? @constant.builtin "digit" "upper" "lower" "alpha" "alnum"))

(pattern_definition
  name: (pattern_name) @constant)

(chars_definition
  name: (pattern_name) @constant)

(binder
  tag: (tag) @constructor)

(binder
  argument: (identifier) @variable.parameter)

(wildcard) @character.special

(capture
  name: (identifier) @variable.parameter)

(integer) @number

(quantifier) @string.regexp

[
  "="
  "|"
] @operator

[
  "{"
  "}"
  "["
  "]"
  "("
  ")"
  "<"
  ">"
] @punctuation.bracket

[
  ","
  ":"
] @punctuation.delimiter

; Operators of conditions, after the brackets: `<` and `>` compare here.
(comparison
  operator: _ @operator)

(binary_expression
  operator: _ @operator)

(unary_expression
  operator: _ @operator)

[
  ".."
  "??"
] @operator

; Word operators, after the operator fields above (a later pattern wins).
[
  "is"
  "in"
  "and"
  "or"
  "not"
  "div"
  "mod"
] @keyword.operator

; The literals of a pattern, as a regular expression's, apart from messages.
(pattern_match pattern: (string) @string.regexp)
(pattern_definition pattern: (string) @string.regexp)
(pattern_alternative (string) @string.regexp)
(pattern_sequence (string) @string.regexp)
(pattern_repetition pattern: (string) @string.regexp)
(pattern_group (string) @string.regexp)
(capture pattern: (string) @string.regexp)
(chars_definition (string) @string.regexp)
(character_range (string) @string.regexp)
