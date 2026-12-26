/**
 * `step-budget` is a binding's own mistake: no schema that loads needs so many steps to decode (spec §15), and no
 * schema at all to load (spec §14, "A meter for loading"). So a runner that answers it fails like one that crashes,
 * also when every other runner does the same.
 */
export const STEP_BUDGET = "step-budget"

/** An outcome as it is judged: an error with this code is a crash. */
export const noStepBudget = <O extends { readonly kind: string }>(o: O): O | { readonly kind: "crash"; readonly reason: string } =>
  "code" in o && o.code === STEP_BUDGET ? { kind: "crash", reason: `CRASH: ${STEP_BUDGET}, a mistake in the binding: ${"reason" in o ? String(o.reason) : ""}`.slice(0, 300) } : o

/** Whether a runner's line is this error: `err CODE`, `err PLACE CODE …`, `err LINE COLUMN CODE …`, after a rule runner's file and case. */
export const saysStepBudget = (line: string): boolean => /^(?:\d{5} (?:load|\d+) )?err (?:\S+ ){0,2}step-budget(?: |$)/.test(line)
