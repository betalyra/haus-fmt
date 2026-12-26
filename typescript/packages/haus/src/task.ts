/**
 * A computation that asks for sub-computations by yielding them (`yield* sub(task)`): `run` keeps them on an
 * explicit stack, so what follows references between definitions or files nests on the heap, whatever the host's
 * stack.
 */
export type Task<T> = Generator<Task<unknown>, T, unknown>

/** A sub-computation's result, typed: `const x = yield* sub(task)`. */
export function* sub<T>(task: Task<T>): Generator<Task<unknown>, T, unknown> {
  return (yield task) as T
}

/** Runs a task and the tasks it asks for, depth first, in a loop. */
export function run<T>(task: Task<T>): T {
  const stack: Task<unknown>[] = [task]
  let input: unknown
  for (;;) {
    const step = stack[stack.length - 1]!.next(input)
    if (!step.done) {
      stack.push(step.value)
      input = undefined
      continue
    }
    stack.pop()
    if (stack.length === 0) return step.value as T
    input = step.value
  }
}
