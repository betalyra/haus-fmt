/**
 * `step-budget` is a binding's own mistake: no schema that loads needs so many steps to decode (spec §15), and no
 * schema at all to load (spec §14, "A meter for loading"). So a runner that answers it fails like one that crashes,
 * also when every other runner does the same.
 */
export const STEP_BUDGET = "step-budget"
