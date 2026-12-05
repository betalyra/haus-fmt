; Type names are defined for the whole file; type parameters for their
; definition.

(schema_file) @local.scope

(type_definition) @local.scope

((type_definition
  name: (type_name) @local.definition.type)
  (#set! definition.type.scope "parent"))

(import
  name: (type_name) @local.definition.import)

(type_definition
  parameter: (type_parameter) @local.definition.parameter)

(type_name) @local.reference

(type_parameter) @local.reference

; Rules (spec/rules.md): functions, character sets and named patterns are
; defined for the whole file; parameters for their function; binder names and
; captures for their clause or named pattern.

(function_definition) @local.scope

(pattern_definition) @local.scope

(case_clause) @local.scope

((function_definition
  name: (identifier) @local.definition.function)
  (#set! definition.function.scope "parent"))

((pattern_definition
  name: (pattern_name) @local.definition.type)
  (#set! definition.type.scope "parent"))

((chars_definition
  name: (pattern_name) @local.definition.type)
  (#set! definition.type.scope "parent"))

(parameters
  (identifier) @local.definition.parameter)

(binder
  argument: (identifier) @local.definition.parameter)

(capture
  name: (identifier) @local.definition.var)

(pattern_name) @local.reference

(identifier) @local.reference
