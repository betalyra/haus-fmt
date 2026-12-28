/**
 * Every text of up to three of the characters that open, close or end
 * something, and then nothing, a comma, or a byte that is no UTF-8: a complete
 * list, the same in every run. A stream reader decides after each character
 * whether an item has ended, or waits for the next one, and the mistakes are
 * in such short texts: `"`, a line break and a broken byte, for example.
 */
const CHARACTERS = ['"', "\n", "\r", "/", "*", "\\", "x", ",", "1", "[", " "]
const ENDS: readonly (readonly number[])[] = [[], [0x2c], [0xff]]
const LONGEST = 3

const texts = (length: number): readonly string[] => (length === 0 ? [""] : texts(length - 1).flatMap((t) => CHARACTERS.map((c) => t + c)))

export const shortTexts = (): readonly Uint8Array[] =>
  Array.from({ length: LONGEST + 1 }, (_, n) => texts(n)).flat().flatMap((t) => ENDS.map((end) => new Uint8Array([...Buffer.from(t), ...end])))
