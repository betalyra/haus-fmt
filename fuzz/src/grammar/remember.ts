/** Keeps what a function gave for an object and a number. Counting a grammar asks for the same small sums again and again. */
import { MutableHashMap, Option } from "effect"

export const remember = <K extends object, A>(make: (key: K, n: number) => A): (key: K, n: number) => A => {
  const known = new WeakMap<K, MutableHashMap.MutableHashMap<number, A>>()
  return (key, n) => {
    const ofKey = known.get(key) ?? MutableHashMap.empty<number, A>()
    known.set(key, ofKey)
    return Option.getOrElse(MutableHashMap.get(ofKey, n), () => {
      const made = make(key, n)
      MutableHashMap.set(ofKey, n, made)
      return made
    })
  }
}
