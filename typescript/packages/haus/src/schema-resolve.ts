/**
 * The compiled schema (spec §14, "The compiled schema and its cost"): the
 * types of the files of a schema as a graph, in which each written type of a
 * definition, and of each instance of a generic one, is one object, and the
 * members that spreads copy refer to the types they had. `resolveTypes`
 * checks the definitions (names, arities, recursion, spreads), counts what
 * the graph costs before anything of it is made, and makes it.
 *
 * References between definitions are followed in loops, never on the call
 * stack: a schema may have a chain of tens of thousands of them.
 */
import { quoteKey, quoteNames, quoteText } from "./chars.js"
import type { ErrorCode, SchemaErrorDetails } from "./errors.js"
import type { LoadCost } from "./load-cost.js"
import { reaching } from "./reach.js"
import { importHint, isBuiltin, moduleOfType, PRELUDE_ARITY, type Builtin, type StdType } from "./schema-names.js"
import { Instance, isTypeList, nodesOf, payloadNode, type Attribute, type Case, type Definition, type Field, type Payload, type RecordType, type Type, type TypeNode, type VariantType } from "./schema-types.js"
import { run, sub, type Task } from "./task.js"

// ── syntax tree ──────────────────────────────────────────────

export type Node =
  | { readonly t: "name"; readonly name: string; readonly pos: number }
  | { readonly t: "var"; readonly name: string; readonly pos: number }
  | { readonly t: "app"; readonly head: string; readonly args: readonly Node[]; readonly pos: number }
  | RecordNode
  | VariantNode

/**
 * `...Name`: the fields or cases of the named type, copied in. `at` is how
 * many own fields or cases come before it, to keep the written order.
 */
export interface SpreadNode {
  readonly name: string
  readonly at: number
  readonly pos: number
}

export interface FieldNode {
  readonly key: string
  readonly optional: boolean
  readonly type: Node
  readonly pos: number
  readonly attributes: readonly Attribute[]
}

export interface RecordNode {
  readonly t: "record"
  readonly fields: readonly FieldNode[]
  readonly spreads: readonly SpreadNode[]
  readonly closed: boolean
  readonly pos: number
}

export interface CaseNode {
  readonly tag: string
  readonly args: readonly Node[]
  readonly pos: number
  readonly attributes: readonly Attribute[]
}

export interface VariantNode {
  readonly t: "variant"
  readonly cases: readonly CaseNode[]
  readonly spreads: readonly SpreadNode[]
  readonly closed: boolean
  readonly pos: number
}

/** Calls `f` with `n` and every type node inside it, in source order (types nest at most 128 levels as written). */
export const eachNode = (n: Node, f: (n: Node) => void): void => {
  f(n)
  if (n.t === "app") for (const a of n.args) eachNode(a, f)
  else if (n.t === "record") for (const x of n.fields) eachNode(x.type, f)
  else if (n.t === "variant") for (const c of n.cases) for (const a of c.args) eachNode(a, f)
}

// ── what the files give ──────────────────────────────────────

export type Fail = (code: ErrorCode, reason: string, pos: number, details?: SchemaErrorDetails) => never

/** The file of some definitions, as far as resolving them needs it. */
export interface Scope {
  readonly root: boolean
  readonly fail: Fail
  /** Every named type in scope: the file's own definitions and imported ones. */
  readonly scope: ReadonlyMap<string, Def>
  readonly std: ReadonlyMap<string, StdType>
  /** A standard module: its types can't be spread, and cost nothing (spec §14). */
  readonly standard: boolean
}

/** A definition with its file. */
export interface Def {
  readonly name: string
  readonly params: readonly string[]
  /** The place of each parameter among them. */
  readonly paramAt: ReadonlyMap<string, number>
  readonly body: Node
  readonly pos: number
  readonly unit: Scope
  readonly definition: Definition
}

/** The type of `type Events = Stream Event`: a file is a stream of its argument. */
const streamItem = (def: Def): Node | undefined => (def.body.t === "app" && def.body.head === "Stream" ? def.body.args[0] : undefined)

// ── names (spec §14, "Implementations MUST reject") ──────────

/** Every name in a definition is a type in scope with as many arguments as it takes, or one of its parameters. */
function checkNames(def: Def, cost: LoadCost): void {
  const { fail, scope, std } = def.unit
  const arity = (shown: string, wants: number, got: number, pos: number, form = "") => {
    if (wants === got) return
    fail("wrong-arity", wants === 0 ? `${shown} takes no arguments` : `${shown} needs ${wants} argument${wants > 1 ? "s" : ""}${form}${got > 0 ? `, got ${got}` : ""}`, pos)
  }
  const checkName = (name: string, got: number, pos: number, whole: boolean): void => {
    const to = scope.get(name)
    if (to !== undefined) {
      arity(quoteText(name), to.params.length, got, pos, ` (${quoteNames([name, ...to.params], " ")})`)
      if (streamItem(to) !== undefined) fail("misplaced-stream", `${quoteText(name)} is a Stream; a stream can only be the whole file, not part of a type`, pos)
      return
    }
    const prelude = PRELUDE_ARITY[name]
    if (std.has(name) || isBuiltin(name)) return arity(name, 0, got, pos)
    if (prelude !== undefined) {
      arity(name, prelude, got, pos)
      if (name === "Stream" && !whole) fail("misplaced-stream", "Stream can only be the whole type of a definition: type Events = Stream Event", pos)
      return
    }
    const module = moduleOfType(name)
    if (module === undefined) return fail("unknown-type", `unknown type ${quoteText(name)}`, pos)
    const hint = importHint({ module, name })
    fail("unknown-type", `unknown type ${name}; ${hint}`, pos, { missingImport: { module, name }, hint: `I${hint.slice(1)}.` })
  }
  eachNode(def.body, (n) => {
    cost.step(1)
    if (n.t === "name") checkName(n.name, 0, n.pos, false)
    else if (n.t === "app") checkName(n.head, n.args.length, n.pos, n === def.body)
    else if (n.t === "var" && !def.paramAt.has(n.name)) fail("unknown-parameter", `unknown type parameter ${quoteText(n.name)}`, n.pos)
  })
}

// ── growing recursion (spec §9.10) ───────────────────────────

/**
 * The strongly connected components of a graph on 0…n−1 (Tarjan's algorithm, with a stack of its own rather than
 * recursion): the number of each node's component.
 */
function components(next: readonly (readonly number[])[], cost: LoadCost): Int32Array {
  const n = next.length
  const index = new Int32Array(n).fill(-1)
  const low = new Int32Array(n)
  const component = new Int32Array(n).fill(-1)
  const stack: number[] = []
  const work: { readonly node: number; at: number }[] = []
  let [visited, count] = [0, 0]
  const visit = (node: number) => {
    cost.step(1 + next[node]!.length)
    index[node] = low[node] = visited++
    stack.push(node)
    work.push({ node, at: 0 })
  }
  for (let start = 0; start < n; start++) {
    if (index[start] !== -1) continue
    visit(start)
    while (work.length > 0) {
      const frame = work[work.length - 1]!
      const { node } = frame
      const to = next[node]![frame.at++]
      if (to !== undefined) {
        if (index[to] === -1) visit(to)
        else if (component[to] === -1) low[node] = Math.min(low[node]!, index[to]!)
        continue
      }
      work.pop()
      const parent = work[work.length - 1]
      if (parent !== undefined) low[parent.node] = Math.min(low[parent.node]!, low[node]!)
      if (low[node] !== index[node]) continue
      let member: number
      do {
        member = stack.pop()!
        component[member] = count
      } while (member !== node)
      count++
    }
  }
  return component
}

/**
 * §9.10, the expansive-cycle rule: a graph with one node per type parameter of
 * every definition, and for each reference `B t₁ … tₙ` in the body of `A`, an
 * edge from each parameter of `A` that occurs in `tᵢ` to the i-th parameter of
 * `B`, expanding when `tᵢ` isn't that parameter itself. An expanding edge on a
 * cycle (both ends in one strongly connected component) means instances could
 * grow without bound; without one there are finitely many. A `tᵢ` that is more
 * than a parameter is a node of its own, between the parameters in it (through
 * the arguments it is nested in) and B's, so that the graph is as large as the
 * definitions are.
 */
function checkGrowth(defs: readonly Def[], cost: LoadCost): void {
  const next: number[][] = []
  const owner: { readonly def: Def; readonly param: number | undefined }[] = []
  const node = (def: Def, param: number | undefined): number => {
    owner.push({ def, param })
    return next.push([]) - 1
  }
  const paramsOf = new Map(defs.map((def) => [def, def.params.map((_, i) => node(def, i))] as const))
  const expanding: { readonly from: number; readonly to: number; readonly ref: Extract<Node, { t: "app" }>; readonly def: Def; readonly target: Def; readonly param: number }[] = []
  for (const def of defs) {
    if (def.params.length === 0) continue // no parameter occurs in it
    cost.at = def
    const own = (name: string) => paramsOf.get(def)![def.paramAt.get(name)!]!
    // `around`: the argument that the node is inside, if any.
    const walk = (n: Node, around: number | undefined): void => {
      cost.step(1)
      switch (n.t) {
        case "name": return
        case "var": if (around !== undefined) next[own(n.name)]!.push(around); return
        case "record": for (const f of n.fields) walk(f.type, around); return
        case "variant": for (const c of n.cases) for (const a of c.args) walk(a, around); return
        case "app": {
          const target = def.unit.scope.get(n.head)
          n.args.forEach((arg, i) => {
            if (target === undefined) return walk(arg, around)
            const to = paramsOf.get(target)![i]!
            if (arg.t === "var") {
              next[own(arg.name)]!.push(to)
              return walk(arg, around)
            }
            const whole = node(def, undefined)
            next[whole]!.push(to)
            if (around !== undefined) next[whole]!.push(around)
            expanding.push({ from: whole, to, ref: n, def, target, param: i })
            walk(arg, whole)
          })
        }
      }
    }
    walk(def.body, undefined)
  }
  const component = components(next, cost)
  const growing = expanding.find((e) => component[e.from] === component[e.to])
  if (growing === undefined) return
  const { def, target, ref } = growing
  const inside = (n: number) => component[n] === component[growing.from]
  // The shortest way from the argument back to it, by the parameters on it: the first is B's, the last A's.
  const back = new Map<number, number>([[growing.to, -1]])
  const queue = [growing.to]
  for (let i = 0; i < queue.length && !back.has(growing.from); i++) {
    for (const m of next[queue[i]!]!) if (inside(m) && !back.has(m)) back.set(m, queue[i]!), queue.push(m)
  }
  const cycle: { readonly def: Def; readonly param: number }[] = []
  for (let n = back.get(growing.from) ?? -1; n !== -1; n = back.get(n)!) {
    const { def, param } = owner[n]!
    if (param !== undefined) cycle.push({ def, param })
  }
  cycle.reverse()
  const from = cycle[cycle.length - 1]!
  const [name, param] = [quoteText(def.name), quoteText(from.def.params[from.param]!)]
  const names = [def, ...cycle.map((c) => c.def)].map((d) => d.name)
  def.unit.fail("growing-recursion", cycle.length === 1
    ? `${name} passes its parameter ${param} to itself inside a bigger type: instances could grow without bound`
    : `${name} passes its parameter ${param} to ${target === def ? "itself" : quoteText(target.name)} inside a bigger type, and it comes back (${quoteNames(names, " → ")}): instances could grow without bound`, ref.pos)
}

// ── what a definition stands for ─────────────────────────────

/**
 * What a type stands for once names are followed, through aliases and instances (spec §15, "Variants"): a record or
 * variant, where it is written; a parameter of the definition it is in; or another type (a prelude type, a
 * `Secret`). It is decided on the definitions, so it is the same in every instance.
 */
type Shape = { readonly k: "node"; readonly node: RecordNode | VariantNode } | { readonly k: "param"; readonly index: number } | { readonly k: "other" }
/** `secret`: what is behind a `Secret`, which guards no recursion (spec §9.9) and is no record. */
interface Stands { readonly shape: Shape; readonly secret: boolean; /** The definitions the names led through. */ readonly via: readonly Def[] }

/** What each definition stands for. A name that leads back to itself is `unguarded-recursion`. */
class Meanings {
  private readonly known = new Map<Def, Stands>()
  private readonly open = new Set<Def>()

  constructor(private readonly cost: LoadCost) {}

  of(def: Def): Stands {
    return this.known.get(def) ?? run(this.define(def))
  }

  /** What a type written in `def` stands for, all definitions being known. */
  ofNode(n: Node, def: Def): Shape {
    const { shape, secret } = run(this.follow(n, def))
    return secret ? { k: "other" } : shape
  }

  private *define(def: Def): Task<Stands> {
    const known = this.known.get(def)
    if (known !== undefined) return known
    if (this.open.has(def)) return def.unit.fail("unguarded-recursion", `type ${quoteText(def.name)} refers to itself without a record, array or variant in between`, def.pos)
    this.open.add(def)
    const stands = yield* this.follow(streamItem(def) ?? def.body, def)
    this.open.delete(def)
    this.known.set(def, stands)
    return stands
  }

  private *follow(start: Node, def: Def): Task<Stands> {
    const via: Def[] = []
    let secret = false
    for (let n = start; ; ) {
      this.cost.step(1)
      if (n.t === "record" || n.t === "variant") return { shape: { k: "node", node: n }, secret, via }
      if (n.t === "var") return { shape: { k: "param", index: def.paramAt.get(n.name)! }, secret, via }
      const to = def.unit.scope.get(n.t === "name" ? n.name : n.head)
      if (to === undefined) {
        if (n.t !== "app" || n.head !== "Secret") return { shape: { k: "other" }, secret, via }
        secret = true
        n = n.args[0]!
        continue
      }
      via.push(to)
      const stands = this.known.get(to) ?? (yield* sub(this.define(to)))
      secret ||= stands.secret
      if (stands.shape.k !== "param") return { shape: stands.shape, secret, via }
      n = (n as Extract<Node, { t: "app" }>).args[stands.shape.index]!
    }
  }
}

/** The record or variant a spread copies from, checked (spec §14). */
function spreadSource(sp: SpreadNode, want: "record" | "variant", def: Def, meanings: Meanings): { readonly node: RecordNode | VariantNode; readonly target: Def } {
  const { fail, scope, std } = def.unit
  const target = scope.get(sp.name)
  const shown = quoteText(sp.name)
  if (target === undefined) {
    // A prelude or standard type is known, and no record or variant of a file; any other name is unknown.
    if (std.has(sp.name) || isBuiltin(sp.name) || sp.name in PRELUDE_ARITY) return fail("invalid-spread", `${shown} is not a ${want}, so it can't be spread here`, sp.pos)
    const module = moduleOfType(sp.name)
    if (module === undefined) return fail("unknown-type", `unknown type ${shown}`, sp.pos)
    const hint = importHint({ module, name: sp.name })
    return fail("unknown-type", `unknown type ${sp.name}; ${hint}`, sp.pos, { missingImport: { module, name: sp.name }, hint: `I${hint.slice(1)}.` })
  }
  if (target.unit.standard) fail("invalid-spread", `${shown} is a standard type, so it can't be spread here`, sp.pos)
  if (target.params.length > 0) fail("invalid-spread", `${shown} has parameters (${quoteNames([sp.name, ...target.params], " ")}); only a type without parameters can be spread`, sp.pos)
  if (streamItem(target) !== undefined) fail("invalid-spread", `${shown} is a Stream and can't be spread`, sp.pos)
  const { shape, secret } = meanings.of(target)
  if (secret || shape.k !== "node" || shape.node.t !== want) return fail("invalid-spread", `${shown} is not a ${want}, so it can't be spread here`, sp.pos)
  return { node: shape.node, target }
}

/** What a record or variant holds after its spreads, as far as it is known before they are copied. */
interface Members {
  readonly count: number
  /** The spreads that copy something: no instance looks at the others again. */
  readonly spreads: readonly SpreadNode[]
  /** A field of a record that schema-based JSON uses itself (spec §16.3). */
  readonly reserved: string | undefined
}

/**
 * The definitions in an order in which each comes after those it spreads, and what each record and variant holds.
 * A type that spreads itself, directly or through other types and names, is `spread-cycle`.
 */
function spreadOrder(defs: readonly Def[], meanings: Meanings, cost: LoadCost): { readonly order: readonly Def[]; readonly members: ReadonlyMap<Node, Members> } {
  const order: Def[] = []
  const members = new Map<Node, Members>()
  const state = new Map<Def, "open" | "done">()
  const work: { readonly def: Def; readonly needs: readonly Def[]; readonly nodes: readonly (RecordNode | VariantNode)[]; at: number }[] = []
  const visit = (def: Def) => {
    cost.at = def
    state.set(def, "open")
    const needs = new Set(meanings.of(def).via)
    const nodes: (RecordNode | VariantNode)[] = []
    eachNode(def.body, (n) => {
      cost.step(1)
      if (n.t !== "record" && n.t !== "variant") return
      cost.step(n.spreads.length)
      nodes.push(n)
      for (const sp of n.spreads) needs.add(spreadSource(sp, n.t, def, meanings).target)
    })
    work.push({ def, needs: [...needs], nodes, at: 0 })
  }
  for (const start of defs) {
    if (state.has(start)) continue
    visit(start)
    while (work.length > 0) {
      const frame = work[work.length - 1]!
      const { def } = frame
      const next = frame.needs[frame.at++]
      if (next !== undefined) {
        const known = state.get(next)
        if (known === "open") next.unit.fail("spread-cycle", `type ${quoteText(next.name)} spreads itself (directly or through another type)`, next.pos)
        if (known === undefined) visit(next)
        continue
      }
      work.pop()
      for (const n of frame.nodes) {
        const spreads: SpreadNode[] = []
        cost.step(1 + n.spreads.length)
        let count = n.t === "record" ? n.fields.length : n.cases.length
        let reserved = n.t === "record" ? n.fields.find((f) => f.key === "_tag" || f.key === "_args")?.key : undefined
        for (const sp of n.spreads) {
          const from = members.get(spreadSource(sp, n.t, def, meanings).node)!
          if (from.count > 0) spreads.push(sp)
          count += from.count
          reserved ??= from.reserved
        }
        members.set(n, { count, spreads, reserved })
      }
      state.set(def, "done")
      order.push(def)
    }
  }
  return { order, members }
}

// ── the graph ────────────────────────────────────────────────

/** What each type parameter stands for in an instance. */
type Env = ReadonlyMap<string, Type>

export interface Resolved {
  /** The instance of a definition: itself, or for a generic one its template, with the parameters as `param` types. */
  readonly template: (def: Def) => Instance
  /** The definitions without parameters and the instances of the schema, each once. */
  readonly instances: readonly Instance[]
  /** What schema-based JSON can't write (spec §16.3): the reserved field of a record case. */
  readonly reservedIn: (c: CaseNode, def: Def) => string | undefined
  /** Whether a definition, or one that its names lead through, is among those that `own` marks. */
  readonly through: (own: (def: Def) => boolean) => (def: Def) => boolean
  /** The entries of a definition: its type nodes and members (spec §14, "The load cost"). */
  readonly entries: (def: Def) => number
}

/** Checks the definitions of a schema's files and makes their graph, every part of it paid from `cost` before. */
export const resolveTypes = (defs: readonly Def[], cost: LoadCost): Resolved => cost.metered(() => resolved(defs, cost))

function resolved(defs: readonly Def[], cost: LoadCost): Resolved {
  for (const def of defs) checkNames((cost.at = def), cost)
  const meanings = new Meanings(cost)
  for (const def of defs) meanings.of((cost.at = def))
  checkGrowth(defs, cost)
  const { order, members } = spreadOrder(defs, meanings, cost)

  const sizes = new Map<Def, number>()
  /** The entries paid for each generic definition and its instances so far. */
  const paid = new Map<Def, number>()
  const pay = (def: Def, entries: number, fail: Fail, pos: number) => {
    if (def.unit.standard) return
    const before = paid.get(def) ?? 0
    if (def.params.length > 0) paid.set(def, before + entries)
    cost.turn(def.definition.id, def.name, before)
    if (!cost.pay(entries)) fail("schema-too-large", cost.over(), pos)
  }
  for (const def of order) {
    cost.at = def
    let size = 0
    eachNode(def.body, (n) => {
      cost.step(1)
      size += 1 + (members.get(n)?.count ?? 0)
    })
    sizes.set(def, size)
    pay(def, size, def.unit.fail, def.pos)
  }

  // Keys tell instances apart (spec §14, "Instances"): a type by its name; an application, and a record or variant
  // written as an argument, by a number of its own for each different one.
  const numbers = new Map<string, string>()
  const numbered = (shape: string): string => {
    let key = numbers.get(shape)
    if (key === undefined) numbers.set(shape, (key = `~${numbers.size}`))
    return key
  }
  const keys = new Map<Type, string>()
  const keyOf = (t: Type): string => {
    if (t.kind === "builtin" || t.kind === "std") return t.name
    if (t.kind === "param") return `'${t.name}`
    if (t.kind === "ref") return `#${serial.get(t.instance)}`
    return keys.get(t)!
  }
  /** The parameters that occur in a type written as an argument, and a number for it. */
  const written = new Map<Node, { readonly id: number; readonly params: readonly string[] }>()
  const placeOf = (n: Node) => {
    let place = written.get(n)
    if (place === undefined) {
      const params = new Set<string>()
      eachNode(n, (x) => {
        cost.step(1)
        if (x.t === "var") params.add(x.name)
      })
      written.set(n, (place = { id: written.size, params: [...params] }))
    }
    return place
  }

  /** By the numbers of their definitions and the keys of their arguments: a definition's name can be long. */
  const instances = new Map<string, Instance>()
  const numberOf = new Map(defs.map((def, i) => [def, i] as const))
  const serial = new Map<Instance, number>()
  const defOf = new Map<Instance, Def>()
  const reached: Instance[] = []
  const secrets: { readonly type: Extract<Type, { kind: "secret" }>; readonly def: Def; readonly pos: number }[] = []

  /**
   * An instance, evaluated when its body is first asked for. `counts`: it is reached from the definitions without
   * parameters; an application in a generic definition by itself stands for no instance of the schema.
   */
  const instance = (def: Def, args: readonly Type[], counts: boolean, user: Def, pos: number): Instance => {
    const { name, id } = def.definition
    const named = def.unit.root ? name : id
    const of = args.length === 0 ? "" : `(${args.map(keyOf).join(",")})`
    const key = `${numberOf.get(def)}${of}`
    let inst = instances.get(key)
    if (inst === undefined) {
      const env: Env = new Map(def.params.map((p, i) => [p, args[i]!]))
      const made: Instance = new Instance(def.definition, args, named + of, streamItem(def) !== undefined, () => evaluate(streamItem(def) ?? def.body, env, def, counted.has(made)))
      inst = made
      serial.set(inst, instances.size)
      instances.set(key, inst)
      defOf.set(inst, def)
    }
    if (counts && !counted.has(inst)) {
      counted.add(inst)
      if (args.length > 0) pay(def, sizes.get(def)!, user.unit.fail, pos)
      reached.push(inst)
    }
    return inst
  }
  const counted = new Set<Instance>()

  const evaluate = (n: Node, env: Env, def: Def, counts: boolean): Type => {
    cost.step(1)
    const { scope, std } = def.unit
    switch (n.t) {
      case "var": return env.get(n.name)!
      case "record": return record(n, env, def, counts)
      case "variant": return variant(n, env, def, counts)
      case "name": {
        const to = scope.get(n.name)
        if (to !== undefined) return { kind: "ref", instance: instance(to, [], true, def, n.pos) }
        const time = std.get(n.name)
        return time !== undefined ? { kind: "std", name: time } : { kind: "builtin", name: n.name as Builtin }
      }
      case "app": {
        const args = n.args.map((a) => argument(a, env, def, counts))
        const to = scope.get(n.head)
        if (to !== undefined) return { kind: "ref", instance: instance(to, args, counts, def, n.pos) }
        const applied = apply(n.head, args)
        keys.set(applied, numbered(`${n.head}(${args.map(keyOf).join(",")})`))
        if (applied.kind === "secret" && counts) secrets.push({ type: applied, def, pos: n.pos })
        return applied
      }
    }
  }
  /** A type written as an argument: a record or variant is the same as another when it is written at the same place, with the same arguments for the parameters in it. */
  const argument = (n: Node, env: Env, def: Def, counts: boolean): Type => {
    const t = evaluate(n, env, def, counts)
    if (n.t === "record" || n.t === "variant") {
      const { id, params } = placeOf(n)
      cost.step(params.length)
      keys.set(t, numbered(`@${id}(${params.map((p) => keyOf(env.get(p)!)).join(",")})`))
    }
    return t
  }

  /** Own members and spread ones, in the order they are written, each name once; `from`: the spread it came by. */
  const inOrder = <T>(n: RecordNode | VariantNode, what: "field" | "tag", own: readonly { readonly x: T; readonly pos: number }[], name: (x: T) => string, copied: (sp: SpreadNode) => readonly T[], def: Def): T[] => {
    const { count, spreads } = members.get(n)!
    cost.step(count + spreads.length)
    const out: T[] = []
    const seen = new Map<string, string>()
    const add = (x: T, from: string, pos: number) => {
      const before = seen.get(name(x))
      if (before !== undefined) {
        const where = [before, from].filter((s) => s !== "").map((s) => `from ...${quoteText(s)}`).join(" and ")
        def.unit.fail(what === "field" ? "duplicate-field" : "duplicate-tag", `${what} ${what === "field" ? quoteKey(name(x)) : quoteText(name(x))} appears twice${where === "" ? "" : ` (${where})`}`, pos)
      }
      seen.set(name(x), from)
      out.push(x)
    }
    let next = 0
    for (let i = 0; i <= own.length; i++) {
      for (; next < spreads.length && spreads[next]!.at === i; next++) for (const x of copied(spreads[next]!)) add(x, spreads[next]!.name, spreads[next]!.pos)
      if (i < own.length) add(own[i]!.x, "", own[i]!.pos)
    }
    return out
  }
  /** What a spread copies from: made before, as `order` has it. */
  const source = (sp: SpreadNode, def: Def): Type => template(def.unit.scope.get(sp.name)!).target

  // Open or closed is decided by the record or variant itself, never by what is spread in.
  const record = (n: RecordNode, env: Env, def: Def, counts: boolean): RecordType => ({
    kind: "record",
    fields: inOrder<Field>(n, "field", n.fields.map((f) => ({ x: { key: f.key, optional: f.optional, type: evaluate(f.type, env, def, counts), attributes: f.attributes }, pos: f.pos })),
      (f) => f.key, (sp) => (source(sp, def) as RecordType).fields, def),
    closed: n.closed,
  })
  const variant = (n: VariantNode, env: Env, def: Def, counts: boolean): VariantType => ({
    kind: "variant",
    cases: inOrder<Case>(n, "tag", n.cases.map((c) => ({ x: { tag: c.tag, payload: payload(c, env, def, counts), attributes: c.attributes }, pos: c.pos })),
      (c) => c.tag, (sp) => (source(sp, def) as VariantType).cases, def),
    open: !n.closed,
  })
  const payload = (c: CaseNode, env: Env, def: Def, counts: boolean): Payload => {
    if (c.args.length === 0) return { kind: "none" }
    const [first] = c.args
    if (c.args.length > 1 || recordOf(first!, def) === undefined) return { kind: "positional", items: c.args.map((a) => evaluate(a, env, def, counts)) }
    if (first!.t === "record") return { kind: "record", record: record(first!, env, def, counts) }
    // Named: the record is that of the name, which may be the type being made (`type C = { s: < S C > }`).
    const named = evaluate(first!, env, def, counts) as Extract<Type, { kind: "ref" }>
    return {
      kind: "record", named,
      get record() {
        return named.instance.target as RecordType
      },
    }
  }
  /** The record that a case's one argument stands for (spec §15): what is written decides, never what a parameter stands for. */
  const recordOf = (n: Node, def: Def): RecordNode | undefined => {
    const shape = meanings.ofNode(n, def)
    return shape.k === "node" && shape.node.t === "record" ? shape.node : undefined
  }

  const templates = new Map<Def, Instance>()
  const template = (def: Def): Instance => {
    let inst = templates.get(def)
    if (inst === undefined) templates.set(def, (inst = instance(def, def.params.map((name): Type => ({ kind: "param", name })), def.params.length === 0, def, def.pos)))
    return inst
  }
  // Each definition after those it spreads: a spread finds what it copies made.
  for (const def of order) void template((cost.at = def)).body
  // An instance's body reaches others, which join the list.
  for (let i = 0; i < reached.length; i++) {
    cost.at = defOf.get(reached[i]!)
    void reached[i]!.body
  }
  checkSecrets(secrets, cost)

  return {
    template,
    instances: reached,
    entries: (def) => sizes.get(def)!,
    reservedIn: (c, def) => {
      const node = c.args.length === 1 ? recordOf(c.args[0]!, def) : undefined
      return node === undefined ? undefined : members.get(node)!.reserved
    },
    through: (own) => reaching(own, (def) => {
      const { via } = meanings.of(def)
      cost.step(1 + via.length)
      return via
    }),
  }
}

/** A prelude type applied to its arguments. */
const apply = (name: string, args: readonly Type[]): Type => {
  const [a, b] = args as [Type, Type]
  switch (name) {
    case "Array": return { kind: "array", item: a }
    case "Map": return { kind: "map", value: a }
    case "Maybe": return { kind: "maybe", item: a }
    case "Secret": return { kind: "secret", item: a }
    default: return {
      kind: "variant", open: false,
      cases: [{ tag: "Err", payload: { kind: "positional", items: [a] } }, { tag: "Ok", payload: { kind: "positional", items: [b] } }],
    }
  }
}

/** `Secret`s directly around each other, also through names (spec §14). */
const MAX_SECRETS = 4
function checkSecrets(secrets: readonly { readonly type: Extract<Type, { kind: "secret" }>; readonly def: Def; readonly pos: number }[], cost: LoadCost): void {
  const depth = new Map<Type, number>()
  const inside = (t: Type): Type => (t.kind === "ref" ? t.instance.target : t)
  for (const { type, def, pos } of secrets) {
    const chain: Type[] = []
    let t: Type = type
    for (; t.kind === "secret" && !depth.has(t); t = inside(t.item)) chain.push(t)
    cost.step(1 + chain.length)
    let n = depth.get(t) ?? 0
    for (let i = chain.length - 1; i >= 0; i--) depth.set(chain[i]!, ++n)
    if (depth.get(type)! > MAX_SECRETS) def.unit.fail("type-too-deep", `more than ${MAX_SECRETS} Secrets directly around each other`, pos)
  }
}

// ── types without a value (spec §14) ─────────────────────────

/** What a type waits for to have a value: every one of these, or for a closed variant (`any`) one of its payloads (none is had at once). */
type Needs = { readonly all: readonly TypeNode[] } | { readonly any: readonly (TypeNode | undefined)[] }

const needsOf = (t: TypeNode): Needs => {
  if (t instanceof Instance) return { all: [t.body] }
  if (isTypeList(t)) return { all: t }
  switch (t.kind) {
    case "ref": return { all: [t.instance] }
    case "secret": return { all: [t.item] }
    case "record": return { all: t.fields.filter((f) => !f.optional).map((f) => f.type) }
    case "variant": return t.open ? { all: [] } : { any: t.cases.map(payloadNode) }
    default: return { all: [] } // also an array, a map and a `Maybe`: the empty one
  }
}
/**
 * The instances that no finite value has and that lead back to themselves (`uninhabited-type`): those of the
 * recursive ones that a least fixpoint, in time linear in the graph, never finds a value for.
 */
export function uninhabited(instances: readonly Instance[], cost: LoadCost): readonly Instance[] {
  // The graph: each instance, each type in one and each list of arguments, once.
  const index = new Map<TypeNode, number>()
  const types: TypeNode[] = []
  const add = (t: TypeNode): number => {
    const node = "kind" in t && t.kind === "ref" ? t.instance : t
    let i = index.get(node)
    if (i === undefined) index.set(node, (i = types.push(node) - 1))
    return i
  }
  for (const inst of instances) add(inst)
  const parts: number[][] = []
  for (let i = 0; i < types.length; i++) {
    const inside = nodesOf(types[i]!)
    cost.step(1 + inside.length)
    parts.push(inside.map(add))
  }
  const component = components(parts, cost)
  const size = new Int32Array(types.length)
  for (const c of component) size[c]!++
  const recursive = instances.filter((inst) => size[component[index.get(inst)!]!]! > 1)
  if (recursive.length === 0) return []

  // What still waits for something, and who waits for each type; `found` lists the types that have a value.
  const has = new Uint8Array(types.length)
  const users: { left: number; readonly type: number }[][] = types.map(() => [])
  const found: number[] = []
  const wait = (type: number, group: readonly TypeNode[]) => {
    cost.step(1 + 2 * group.length) // now, and when each has a value
    if (group.length === 0) found.push(type)
    const w = { left: group.length, type }
    for (const t of group) users[add(t)]!.push(w)
  }
  types.forEach((t, i) => {
    const needs = needsOf(t)
    if ("all" in needs) wait(i, needs.all)
    else for (const payload of needs.any) wait(i, payload === undefined ? [] : [payload])
  })
  while (found.length > 0) {
    const i = found.pop()!
    if (has[i] === 1) continue
    has[i] = 1
    for (const w of users[i]!) if (--w.left === 0) found.push(w.type)
  }
  return recursive.filter((inst) => has[index.get(inst)!] === 0)
}
