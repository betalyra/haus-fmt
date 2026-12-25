/**
 * Whether a part of a graph is, or reaches through its parts, one that `own`
 * marks. Each part is looked at once, however many ask, and in a loop, so a
 * graph of any size and any depth takes linear time and no stack.
 */
export const reaching = <P extends object>(own: (part: P) => boolean, partsOf: (part: P) => Iterable<P>): ((root: P) => boolean) => {
  const known = new WeakMap<P, boolean>()
  return (root) => {
    const before = known.get(root)
    if (before !== undefined) return before
    // The parts not looked at yet, with who is made of each; then back from those marked.
    const users = new Map<P, P[]>([[root, []]])
    const marked = new Set<P>()
    for (const [part] of users) {
      const answer = known.get(part)
      if (answer === true || own(part)) marked.add(part)
      if (answer !== undefined) continue
      known.set(part, false)
      for (const inner of partsOf(part)) {
        const list = users.get(inner)
        if (list === undefined) users.set(inner, [part])
        else list.push(part)
      }
    }
    for (const part of marked) {
      known.set(part, true)
      for (const user of users.get(part)!) marked.add(user)
    }
    return known.get(root)!
  }
}
