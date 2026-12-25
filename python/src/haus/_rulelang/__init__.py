"""The rule language of haus (spec/rules.md): rules on types, checked when a schema is loaded and on
every value a schema decodes.

- `_syntax`: the tree and the parser, which the schema-file parser hands the rule language's text;
- `_load`: the checks of §8, in their order, and the compiled rules;
- `_expr`: the kinds of expressions, and the programs they compile to;
- `_measure`, `_automaton`: sizes of patterns; position automata, the ambiguity check and the matcher;
- `_cost`: what a schema costs to load;
- `_runtime`: checking a value (§9).

Everything that recurses goes through `_trampoline`, so no text is too deep for Python's stack.
"""

from ._cost import MANY, MAX_LOAD_COST, LoadCost
from ._load import Arg, CaseShape, FileRules, TypeInfo, load_rules
from ._runtime import CompiledRule
from ._syntax import RESERVED, RULE_DEFINITIONS, Rule, RuleDef, RuleParser, text_problem
from ._trampoline import Step, run

__all__ = [
    "MANY",
    "MAX_LOAD_COST",
    "RESERVED",
    "RULE_DEFINITIONS",
    "Arg",
    "CaseShape",
    "CompiledRule",
    "FileRules",
    "LoadCost",
    "Rule",
    "RuleDef",
    "RuleParser",
    "Step",
    "TypeInfo",
    "load_rules",
    "run",
    "text_problem",
]
