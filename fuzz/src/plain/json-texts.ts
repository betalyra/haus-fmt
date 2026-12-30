/**
 * Short JSON texts, most of them wrong, for the codes and places of errors
 * (spec §8, §16): every text of up to three of JSON's pieces, and up to two
 * pieces after a beginning that opens something. A complete list, the same in
 * every run. Readers stop at different characters of a number that breaks off
 * or of a bad escape, and nothing but such texts shows which place they give.
 */
const PIECES = ['"', "a", "\\", "\\u", "\\u12", "\\u0041", "\\ud83d", "\\ude00", "{", "}", "[", "]", ":", ",", "1", "-", "0", ".", "e", "+", " ", "\n", "\r\n", "tru", "true", "nul", "null", "\u0001", "\u007f", "\u202e", "/", "😀", "\ufeff"]
const BEGINNINGS = ['["', '{"', '{"a":', '{"a":1,', "[1,", '["a\\n', '{"a":1,"a"', "[ \n ", '["😀', "[-1", '"\\ud83d', '{"_haus":1,"_value":']

const texts = (length: number): readonly string[] => (length === 0 ? [""] : texts(length - 1).flatMap((t) => PIECES.map((p) => t + p)))

/** With `three` false only a part: the texts of three pieces are left out, which are most of them. */
export const jsonTexts = (three = true): readonly string[] => {
  const upToTwo = [0, 1, 2].flatMap(texts)
  return [...new Set([...upToTwo, ...(three ? texts(3) : []), ...BEGINNINGS.flatMap((b) => upToTwo.map((t) => b + t))])]
}
