; haus schema files, with Helix's capture names. In Helix the first pattern
; that matches a node wins, so specific patterns come first.

[
  (line_comment)
  (block_comment)
] @comment

"type" @keyword.storage.type

"import" @keyword.control.import

"closed" @keyword.storage.modifier

(module) @namespace

; Rules (spec/rules.md): definitions, clauses, patterns and conditions
"fn" @keyword.function

[
  "pattern"
  "chars"
] @keyword.storage.type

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
] @keyword.control.conditional

[
  "is"
  "in"
  "and"
  "or"
  "not"
  "div"
  "mod"
] @keyword.operator

"tag" @variable.builtin

(function_definition
  name: (identifier) @function)

(parameters
  (identifier) @variable.parameter)

(call
  function: (identifier) @function)

[
  "len"
  "has"
] @function.builtin

((pattern_name) @constant.builtin
  (#any-of? @constant.builtin "digit" "upper" "lower" "alpha" "alnum"))

(pattern_name) @type

(binder
  tag: (tag) @constructor)

(binder
  argument: (identifier) @variable.parameter)

(wildcard) @variable.builtin

(capture
  name: (identifier) @variable.parameter)

(integer) @constant.numeric.integer

(quantifier) @operator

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

(attribute
  "@" @attribute
  name: (identifier) @attribute)

((type_name) @type.builtin
  (#any-of? @type.builtin
    "Bool" "Maybe" "Result" "String" "Bytes" "Array" "Map" "Int" "Int8" "Int16" "Int32" "Int64"
    "UInt8" "UInt16" "UInt32" "UInt64" "Float32" "Float64" "Decimal" "Any" "Secret" "Stream"))

(type_name) @type

(type_parameter) @type.parameter

((tag) @constant.builtin.boolean
  (#any-of? @constant.builtin.boolean "True" "False"))

((tag) @constant.builtin
  (#eq? @constant.builtin "None"))

(case
  tag: (tag) @constructor)

(variant
  tag: (tag) @constructor)

(field_declaration
  key: (_) @variable.other.member)

(field
  key: (_) @variable.other.member)

; Names in rules: variables unless a pattern above says more
(identifier) @variable

(escape_sequence) @constant.character.escape

[
  (string)
  (block_string)
] @string

(bytes) @string.special

(number) @constant.numeric

; ...Name is one token (spec §14).
(spread) @type

[
  "="
  "|"
  "?"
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
