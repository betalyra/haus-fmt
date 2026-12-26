/**
 * The rule language's expressions (spec/rules.md §6): as written, checked for
 * names, and for kinds, each function's body once at its first call. What
 * they compile to, and cost, is program.ts.
 */
import { quoteText } from "../chars.js"
import type { LoadCost } from "../load-cost.js"
import type { Literal } from "./literal.js"
import { RuleError, type Expr, type LiteralSet } from "./syntax.js"

/** The kinds of rules.md §6.1: each compared-only number type is one of its own. */
export type Kind = "int" | "fraction" | "bool" | "text" | "bytes" | "collection" | ComparedOnly
export type ComparedOnly = "Int" | "UInt64" | "Decimal" | "Float32" | "Float64"
const COMPARED_ONLY: ReadonlySet<string> = new Set<ComparedOnly>(["Int", "UInt64", "Decimal", "Float32", "Float64"])
export const isComparedOnly = (k: Kind): k is ComparedOnly => COMPARED_ONLY.has(k)
export const isFloat = (k: Kind): boolean => k === "Float32" || k === "Float64"

export type Interval = readonly [bigint, bigint]
export const I64: Interval = [-(2n ** 63n), 2n ** 63n - 1n]

/** A capture in scope: its offsets in the match of the clause's `is` number `match`, and the argument that `is` reads. */
export interface Capture {
  readonly slot: number
  readonly match: number
  readonly argument: number
  /** An integer capture's range; undefined for a text. */
  readonly range: Interval | undefined
  readonly absent: boolean
}
export interface Argument { readonly index: number; readonly kind: Kind; readonly range: Interval | undefined }
/** A name in scope: a capture, or an argument that the clause's binder names. */
export type Name = { readonly k: "cap"; readonly c: Capture } | { readonly k: "arg"; readonly a: Argument }
export type Scope = Map<string, Name>
const kindOfCapture = (c: Capture): Kind => (c.range === undefined ? "text" : "int")

export interface Fn {
  readonly name: string
  /** Its number in the file, which tells its calls from those of others. */
  readonly id: number
  readonly params: number
  readonly code: Code
  /** Its parameters' kinds, fixed by its first call, and its result's (rules.md §6.4). */
  signature: { readonly params: readonly Kind[]; readonly result: Kind } | undefined
}
export type Functions = ReadonlyMap<string, Fn>

export const invalid = (msg: string): never => {
  throw new RuleError("rule-invalid", msg)
}

// ── code ─────────────────────────────────────────────────────

/** An expression as instructions for a stack of operands, in the order of the text: operands before their operator. */
export type Instruction =
  | { readonly o: "lit"; readonly v: Literal; /** Written in parentheses: no literal (rules.md §6.2). */ readonly paren: boolean }
  | { readonly o: "param"; readonly i: number }
  | { readonly o: "name" | "has"; readonly name: string }
  | { readonly o: "dflt"; readonly name: string; readonly v: Literal }
  | { readonly o: "len" | "not" | "neg" | "if" | "inr" }
  | { readonly o: "ins"; readonly set: LiteralSet }
  | { readonly o: Compare | "and" | "or" | Arithmetic }
  | { readonly o: "call"; readonly fn: Fn; readonly count: number }
export type Compare = "==" | "!=" | "<" | "<=" | ">" | ">="
export type Arithmetic = "+" | "-" | "*" | "div" | "mod"
export interface Code {
  readonly list: readonly Instruction[]
  /** Its nodes as written (rules.md §7.2). */
  readonly nodes: number
}

/** How many arguments the built-in functions take, in an object without a prototype: a schema may name a function `toString`. */
export const BUILTINS: Readonly<Record<string, number>> = Object.assign(Object.create(null) as object, { has: 1, len: 1 })

/**
 * An expression's code. Every name must be known: a parameter of the function whose body this is, or a name that
 * `known` has; every call is to a function defined before, with as many arguments as it has parameters.
 */
export function codeOf(e: Expr, fns: Functions, known: (name: string) => boolean, params: ReadonlyMap<string, number> = new Map()): Code {
  const list: Instruction[] = []
  let nodes = 0
  const add = (i: Instruction) => {
    list.push(i)
    nodes++
  }
  const capture = (name: string, what: string) => {
    if (params.has(name)) invalid(`${what} takes a capture, not the parameter ${quoteText(name)}`)
    if (!known(name)) invalid(`${quoteText(name)} is not defined here`)
  }
  // Recursion only where the text has brackets (rules.md §7.6: at most 128 levels); chains are loops.
  const go = (x: Expr): void => {
    switch (x.k) {
      case "lit": return add({ o: "lit", v: x.v, paren: x.paren === true })
      case "var": {
        const i = params.get(x.name)
        if (i === undefined && !known(x.name)) invalid(`${quoteText(x.name)} is not defined here`)
        return add(i === undefined ? { o: "name", name: x.name } : { o: "param", i })
      }
      case "dflt":
        capture(x.name, "??")
        return add({ o: "dflt", name: x.name, v: x.v })
      case "call": {
        const fn = fns.get(x.name)
        const arity = fn?.params ?? BUILTINS[x.name] ?? invalid(`function ${quoteText(x.name)} is not defined before its use`)
        if (arity !== x.args.length) invalid(`${quoteText(x.name)} takes ${arity} arguments`)
        if (x.name === "has") {
          const [a] = x.args
          if (a!.k !== "var" || a!.paren) return invalid("has takes a capture: a name, not in parentheses")
          capture(a!.name, "has")
          return add({ o: "has", name: a!.name })
        }
        x.args.forEach(go)
        return add(fn === undefined ? { o: "len" } : { o: "call", fn, count: arity })
      }
      case "bin":
        go(x.a)
        go(x.b)
        return add({ o: x.op as Compare })
      case "chain":
        go(x.xs[0]!)
        x.ops.forEach((op, i) => {
          go(x.xs[i + 1]!)
          add({ o: op as Arithmetic })
        })
        return
      case "not": case "neg":
        go(x.a)
        return add({ o: x.k })
      case "if":
        go(x.c)
        go(x.t)
        go(x.e)
        return add({ o: "if" })
      case "inr":
        go(x.a)
        go(x.lo)
        go(x.hi)
        return add({ o: "inr" })
      case "ins":
        go(x.a)
        nodes += x.set.items.length
        return add({ o: "ins", set: x.set })
      case "is": return invalid("`is` stands only at the start of a condition")
    }
  }
  go(e)
  return { list, nodes }
}

// ── kinds ────────────────────────────────────────────────────

/** An operand at the kind step: its kind, and the literal it is where it is written as one. */
interface Operand { readonly kind: Kind; readonly lit: Literal | undefined }

/** A float's literal is an integer the float type holds exactly (rules.md §6.6). */
const FLOAT_EXACT: Partial<Record<Kind, bigint>> = { Float64: 2n ** 53n, Float32: 2n ** 24n }

/** Checks a literal compared with a compared-only number. */
const checkLiteral = (kind: ComparedOnly, lit: Literal | undefined): void => {
  if (lit?.k !== "num") return invalid(`a ${kind} compares with another ${kind} or with a number literal`)
  if (lit.fraction && kind !== "Decimal") invalid(`only a Decimal compares with a literal with a fraction, not a ${kind}`)
  const exact = FLOAT_EXACT[kind]
  if (exact !== undefined && (lit.whole! > exact || lit.whole! < -exact)) invalid(`${quoteText(String(lit.whole))} is not exactly a ${kind}`)
}

/** A comparison (rules.md §6.2): two integers, two texts (`==` and `!=` only), or a compared-only number with one of its type (`names`) or a literal. */
const compare = (a: Operand, b: Operand, ordered: boolean, names: boolean): void => {
  if (isComparedOnly(a.kind)) return names && a.kind === b.kind ? undefined : checkLiteral(a.kind, b.lit)
  if (names && isComparedOnly(b.kind)) return checkLiteral(b.kind, a.lit)
  if (a.kind === "int" && b.kind === "int") return
  if (!ordered && a.kind === "text" && b.kind === "text") return
  invalid(`${a.kind} and ${b.kind} can't be compared${ordered ? " by order" : ""}`)
}

/**
 * The kind of an expression in a scope (rules.md §6.1, §6.4): each argument is checked where it is written; a
 * function's parameters take the kinds of its first call's arguments, where its body is checked, once. So the kind
 * step is linear in the rules. `used` collects the functions called; `tooWide` is told of an integer literal outside
 * 64 bits, an error of a later step.
 */
export function kindOf(code: Code, scope: Scope, used: Set<Fn>, tooWide: (why: string) => void, cost: LoadCost): Kind {
  const stack: Operand[] = []
  // The bodies being checked, each called from the one before.
  const frames: { readonly list: readonly Instruction[]; at: number; readonly params: readonly Kind[]; readonly fn: Fn | undefined }[] = [{ list: code.list, at: 0, params: [], fn: undefined }]
  cost.step(code.nodes)
  const result = (kind: Kind) => void stack.push({ kind, lit: undefined })
  /** An operand that is an integer, checked as one: a literal must fit 64 bits, before its minus (rules.md §6.5). */
  const integer = (x: Operand): void => {
    if (x.kind !== "int") invalid(isComparedOnly(x.kind) ? `a ${x.kind} is compared only` : `expected an integer, found ${x.kind}`)
    whole(x)
  }
  const whole = (x: Operand): void => {
    if (x.lit?.k === "num" && x.lit.whole !== undefined && (x.lit.whole > I64[1] || -x.lit.whole > I64[1])) tooWide(`${x.lit.whole} is outside 64 bits`)
  }
  const condition = (x: Operand): void => {
    if (x.kind !== "bool") invalid(`expected a condition, found ${x.kind}`)
  }
  const capture = (name: string): Capture => {
    const v = scope.get(name)
    return v?.k === "cap" ? v.c : invalid(`${quoteText(name)} is not a capture`)
  }
  for (;;) {
    const frame = frames[frames.length - 1]!
    const i = frame.list[frame.at++]
    if (i === undefined) {
      frames.pop()
      const x = stack.pop()!
      const { kind } = x
      whole(x)
      if (frame.fn === undefined) return kind
      frame.fn.signature = { params: frame.params, result: kind }
      result(kind)
      continue
    }
    switch (i.o) {
      case "lit":
        stack.push({ kind: i.v.k === "str" ? "text" : i.v.fraction ? "fraction" : "int", lit: i.paren ? undefined : i.v })
        if (i.paren && i.v.k === "num") whole({ kind: "int", lit: i.v })
        break
      case "param": result(frame.params[i.i]!); break
      case "name": {
        const v = scope.get(i.name)!
        if (v.k === "cap" && v.c.absent) invalid(`${quoteText(i.name)} may be absent: write has(${quoteText(i.name)}) or ${quoteText(i.name)} ?? …`)
        result(v.k === "arg" ? v.a.kind : kindOfCapture(v.c))
        break
      }
      case "has":
        capture(i.name)
        result("bool")
        break
      case "dflt": {
        const kind = kindOfCapture(capture(i.name))
        if (kind === "int" ? i.v.k !== "num" || i.v.fraction : i.v.k !== "str") invalid(`the default of ${quoteText(i.name)} is of another kind`)
        if (kind === "int") whole({ kind, lit: i.v })
        result(kind)
        break
      }
      case "len": {
        const { kind } = stack.pop()!
        if (kind !== "text" && kind !== "bytes" && kind !== "collection") invalid(`len takes a text, bytes, an array or a map, not ${kind}`)
        result("int")
        break
      }
      case "not": condition(stack.pop()!); result("bool"); break
      case "neg": integer(stack.pop()!); result("int"); break
      case "if": {
        const [f, t, c] = [stack.pop()!, stack.pop()!, stack.pop()!]
        condition(c)
        if (t.kind !== f.kind || (t.kind !== "int" && t.kind !== "bool")) invalid("if chooses between two integers or two conditions")
        whole(t)
        whole(f)
        result(t.kind)
        break
      }
      case "inr": {
        const [hi, lo, a] = [stack.pop()!, stack.pop()!, stack.pop()!]
        compare(a, lo, true, false)
        compare(a, hi, true, false)
        if (a.kind === "int") [a, lo, hi].forEach(whole)
        result("bool")
        break
      }
      case "ins": {
        const a = stack.pop()!
        for (const lit of i.set.items) {
          if (isComparedOnly(a.kind)) checkLiteral(a.kind, lit)
          else if (!(a.kind === "int" ? lit.k === "num" && !lit.fraction : a.kind === "text" && lit.k === "str")) invalid(`in { … } takes literals of the kind on its left, ${a.kind}`)
        }
        whole(a)
        result("bool")
        break
      }
      case "and": case "or":
        condition(stack.pop()!)
        condition(stack.pop()!)
        result("bool")
        break
      case "==": case "!=": case "<": case "<=": case ">": case ">=": {
        const [b, a] = [stack.pop()!, stack.pop()!]
        compare(a, b, i.o !== "==" && i.o !== "!=", true)
        if (a.kind === "int" && b.kind === "int") [a, b].forEach(whole)
        result("bool")
        break
      }
      case "+": case "-": case "*": case "div": case "mod": {
        const [b, a] = [stack.pop()!, stack.pop()!]
        if (i.o === "*" && a.lit === undefined && b.lit === undefined) invalid("* takes a literal on one side")
        if ((i.o === "div" || i.o === "mod") && !(b.lit?.k === "num" && !b.lit.fraction && b.lit.whole! > 0n)) invalid(`${i.o} takes a positive literal on its right`)
        integer(a)
        integer(b)
        result("int")
        break
      }
      case "call": {
        const args = stack.splice(stack.length - i.count, i.count)
        for (const a of args) {
          if (a.kind === "fraction") invalid(`a number with a fraction can't be an argument of ${quoteText(i.fn.name)}`)
          whole(a)
        }
        used.add(i.fn)
        const known = i.fn.signature
        if (known === undefined) {
          cost.step(i.fn.code.nodes)
          frames.push({ list: i.fn.code.list, at: 0, params: args.map((a) => a.kind), fn: i.fn })
          break
        }
        if (!known.params.every((k, n) => k === args[n]!.kind)) invalid(`${quoteText(i.fn.name)} was called before with arguments of other kinds`)
        result(known.result)
      }
    }
  }
}
