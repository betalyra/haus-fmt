/**
 * Reads a text with the grammar itself: is it right, which ways through the grammar does it take, and if it is wrong,
 * where does it stop being the start of a right text, and what could have stood there? It knows nothing that the grammar
 * and ./words.ts don't say, so it is a second opinion about the parsers, slow and short.
 */
import { Array, Option, Record, Result, String } from "effect"
import { type Derivation, Part, rowsOf } from "./derivation.ts"
import { Expr, type Grammar } from "./w3c.ts"
import { BLANKS, CONDITIONS, type Condition, isKeyword, NEEDED_BLANKS, WORDS } from "./words.ts"

/** The furthest place that a reading came to, and what it looked for there: signs, and names of words. */
export interface Miss {
  readonly at: number
  readonly wanted: ReadonlyArray<string>
}

/** What was read, the last part first. */
type Trail = Option.Option<{ readonly part: Part; readonly before: Trail }>
interface State {
  readonly at: number
  readonly trail: Trail
}
interface Step {
  readonly states: ReadonlyArray<State>
  readonly miss: Miss
}

const NOWHERE: Miss = { at: -1, wanted: [] }
const further = (a: Miss, b: Miss): Miss => (a.at > b.at ? a : b.at > a.at ? b : a.wanted === b.wanted ? a : { at: a.at, wanted: [...a.wanted, ...b.wanted] })
const reach = (states: ReadonlyArray<State>): Step => ({ states, miss: NOWHERE })
const missing = (at: number, wanted: ReadonlyArray<string>): Step => ({ states: [], miss: { at, wanted } })
/** Of two readings that end at one place the first counts. The states come out by their place. */
const distinct = (states: ReadonlyArray<State>): ReadonlyArray<State> =>
  states.length < 2 ? states : Record.values(Record.fromIterableBy(Array.reverse(states), (s) => `${s.at}`))
const merge = (steps: ReadonlyArray<Step>): Step => ({
  states: distinct(Array.flatMap(steps, (s) => s.states)),
  miss: Array.reduce(steps, NOWHERE, (miss, s) => further(miss, s.miss)),
})

const past = (state: State, part: Part, length: number): State => ({ at: state.at + length, trail: Option.some({ part, before: state.trail }) })
const partsIn = (trail: Trail): Derivation => Array.reverse(Array.unfold(trail, Option.map(({ part, before }) => [part, before] as const)))

const rowsIn = (trail: Trail): ReadonlyArray<string> => trail.pipe(partsIn, rowsOf)

const holds = (condition: RegExp | undefined, text: string, at: number): boolean => condition !== undefined && condition.test(String.slice(at, at + 40)(text))

export const read = (grammar: Grammar, start: string) => {
  const conditions = Record.map(grammar, (_, name) => Array.filter(CONDITIONS, (c) => c.of === name))
  const applies = (name: string, inside: string): ReadonlyArray<Condition> =>
    Array.filter(conditions[name] ?? [], (c) => c.inside === undefined || c.inside === inside)

  return (text: string): Result.Result<Derivation, Miss> => {
    const between = (from: number, to: number): string => String.slice(from, to)(text)

    /** A definition from `at` on, by itself, with its conditions. */
    const definition = (name: string, inside: string, at: number): Step => {
      const said = applies(name, inside)
      if (Array.some(said, (c) => holds(c.not, text, at))) return reach([])
      const { states, miss } = walk(grammar[name] ?? Expr.Nothing(), name, { at, trail: Option.none() })
      return { states: Array.filter(states, (s) => !Array.some(said, (c) => holds(c.before, text, s.at))), miss }
    }

    const refer = (name: string, inside: string, state: State): Step => {
      const { states, miss } = definition(name, inside, state.at)
      if (Array.contains(BLANKS, name)) {
        // What follows blanks never starts with one, so only the longest run can lead on.
        return reach(Array.map(Array.takeRight(states, 1), (s) =>
          past(state, Part.Gap({ sameLine: false, needed: name === NEEDED_BLANKS, text: between(state.at, s.at), rows: [name, ...rowsIn(s.trail)] }), s.at - state.at)))
      }
      if (Record.has(WORDS, name)) {
        return Array.isReadonlyArrayEmpty(states)
          ? missing(state.at, [name])
          : reach(Array.map(states, (s) => past(state, Part.Token({ of: name, text: between(state.at, s.at), rows: rowsIn(s.trail) }), s.at - state.at)))
      }
      return { states: Array.map(states, (s) => past(state, Part.Inside({ of: name, parts: partsIn(s.trail) }), s.at - state.at)), miss }
    }

    const literal = (wanted: string, state: State): Step => {
      const end = state.at + wanted.length
      return between(state.at, end) === wanted && !(isKeyword(wanted) && /\w/.test(between(end, end + 1)))
        ? reach([past(state, Part.Token({ of: "", text: wanted, rows: [] }), wanted.length)])
        : missing(state.at, [wanted])
    }

    const character = (set: RegExp, state: State): Step =>
      Option.match(Option.map(String.codePointAt(text, state.at), (code) => globalThis.String.fromCodePoint(code)), {
        onNone: () => reach([]),
        onSome: (found) => reach(set.test(found) ? [{ ...state, at: state.at + found.length }] : []),
      })

    /** `inside` is the definition that `expr` stands in. */
    const walk = (expr: Expr, inside: string, state: State): Step =>
      Expr.$match(expr, {
        Nothing: () => reach([state]),
        Text: (e) => literal(e.text, state),
        Chars: (e) => character(e.set, state),
        Ref: (e) => refer(e.name, inside, state),
        Then: ({ first, rest }) => {
          const { states, miss } = walk(first, inside, state)
          return merge([{ states: [], miss }, ...Array.map(states, (s) => walk(rest, inside, s))])
        },
        Choice: ({ options }) => merge(Array.map(options, (o) => walk(o.expr, inside, past(state, Part.Took({ row: o.row }), 0)))),
        Many: (e) => {
          const rounds = Array.unfold([past(state, Part.Took({ row: e.some }), 0)], (from) => {
            if (Array.isReadonlyArrayEmpty(from)) return Option.none()
            const step = merge(Array.map(from, (s) => walk(e.of, inside, s)))
            return Option.some([step, Array.filter(step.states, (s) => !Array.some(from, (f) => f.at >= s.at))] as const)
          })
          return merge([reach([past(state, Part.Took({ row: e.none }), 0)]), ...rounds])
        },
      })

    // A byte order mark is no part of the text.
    const { states, miss } = walk(Expr.Ref({ name: start }), "", { at: String.startsWith("\uFEFF")(text) ? 1 : 0, trail: Option.none() })
    return Array.findFirst(states, (s) => s.at === text.length).pipe(
      Option.match({ onNone: () => Result.fail(miss), onSome: (s) => Result.succeed(partsIn(s.trail)) }),
    )
  }
}
