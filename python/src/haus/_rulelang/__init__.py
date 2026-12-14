"""The rule language of haus (spec/rules.md): rules on types, checked when a schema is loaded and on
every value a schema decodes.

- `_syntax`: the tree and the parser, which the schema-file parser hands the rule language's text;
- `_load`: the checks of §8, in their order, and the compiled rules;
- `_expr`, `_measure`, `_automaton`: kinds, intervals and sizes of expressions; sizes of patterns;
  position automata, the ambiguity check and the matcher;
- `_runtime`: checking a value (§9).

Everything that recurses goes through `_trampoline`, so no text is too deep for Python's stack.
"""

from ._load import MAX_LOAD_COST, Arg, CaseShape, LoadBudget, TypeInfo, load_rules
from ._runtime import CompiledRule
from ._syntax import RESERVED, RULE_DEFINITIONS, Rule, RuleDef, RuleParser

__all__ = [
    "MAX_LOAD_COST",
    "RESERVED",
    "RULE_DEFINITIONS",
    "Arg",
    "CaseShape",
    "CompiledRule",
    "LoadBudget",
    "Rule",
    "RuleDef",
    "RuleParser",
    "TypeInfo",
    "load_rules",
]
