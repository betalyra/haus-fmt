/**
 * The time for making findings smaller. Each try runs every runner, so a
 * binding that is wrong on common inputs would keep a run busy for hours:
 * once the time of the whole run is spent, findings are reported as they are.
 */
const BUDGET = Number(process.env.HAUS_FUZZ_SHRINK_SECONDS ?? 300) * 1000
let until: number | undefined

/** Whether there is time left to make a finding smaller; it starts with the first question. */
export const mayShrink = (): boolean => Date.now() < (until ??= Date.now() + BUDGET)

/**
 * Says at once what was found: the report at the end has it smaller, but a
 * runner that uses up its budget of hangs or crashes stops the run before.
 * With the run's seed the case comes again.
 */
export const noteFinding = (pattern: string): void => console.error(`found: ${pattern.slice(0, 500)}`)
