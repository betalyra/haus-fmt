/** The literals of the rule language, and decimals compared by value (spec/rules.md §6.6, §7.2). */

/** A decimal as sign, significant digits without zeros at either end (none for zero) and the power of 10 of the last one. */
export interface Decimal { readonly neg: boolean; readonly digits: string; readonly exp: number }

/** A number literal: `id` is the same for equal values, `whole` its integer if it is one, `fraction` whether it is written with one. */
export interface NumberLiteral {
  readonly k: "num"
  readonly id: string
  readonly decimal: Decimal
  readonly whole: bigint | undefined
  readonly fraction: boolean
}
/** A string literal and its length in code points; equal ones of a file are one object. */
export interface TextLiteral { readonly k: "str"; readonly id: string; readonly value: string; readonly length: number }
export type Literal = NumberLiteral | TextLiteral

/** The parts of a decimal literal (a haus number in its normalized form, or one of the rule language without `_`). */
export const decimalOf = (s: string): Decimal => {
  let i = 0
  const neg = s[0] === "-"
  if (neg || s[0] === "+") i++
  let eAt = s.indexOf("e", i)
  if (eAt < 0) eAt = s.indexOf("E", i)
  const mantissa = eAt < 0 ? s.slice(i) : s.slice(i, eAt)
  const exp = eAt < 0 ? 0 : Number(s.slice(eAt + 1))
  const dot = mantissa.indexOf(".")
  const fraction = dot < 0 ? "" : mantissa.slice(dot + 1)
  const all = dot < 0 ? mantissa : mantissa.slice(0, dot) + fraction
  let from = 0
  while (from < all.length && all.charCodeAt(from) === 48) from++
  let to = all.length
  while (to > from && all.charCodeAt(to - 1) === 48) to--
  return { neg: neg && to > from, digits: all.slice(from, to), exp: to === from ? 0 : exp - fraction.length + all.length - to }
}

/** A text that equal decimals share. */
export const decimalId = ({ neg, digits, exp }: Decimal): string => (digits === "" ? "0" : `${neg ? "-" : ""}${digits}e${exp}`)

/** Two decimals compared by value, in time linear in their digits. */
export const compareDecimals = (x: Decimal, y: Decimal): number => {
  const sign = (d: Decimal) => (d.digits === "" ? 0 : d.neg ? -1 : 1)
  const [sx, sy] = [sign(x), sign(y)]
  if (sx !== sy || sx === 0) return Math.sign(sx - sy)
  const magnitude = Math.sign(x.digits.length + x.exp - (y.digits.length + y.exp))
  // Digits without zeros at the end, at one magnitude: their order as texts is that of the numbers.
  return sx * (magnitude !== 0 ? magnitude : x.digits < y.digits ? -1 : x.digits > y.digits ? 1 : 0)
}

/** A number literal from its characters, `_` left out. */
export const numberLiteral = (text: string, negative = false): NumberLiteral => {
  const fraction = text.includes(".")
  const plain = decimalOf(text)
  const decimal = { ...plain, neg: negative && plain.digits !== "" }
  const size = !fraction ? BigInt(text) : plain.digits === "" ? 0n : plain.exp >= 0 ? BigInt(text.slice(0, text.indexOf("."))) : undefined
  return { k: "num", id: decimalId(decimal), decimal, whole: size === undefined ? undefined : negative ? -size : size, fraction }
}
