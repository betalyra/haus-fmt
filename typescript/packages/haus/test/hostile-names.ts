/**
 * Names for a schema whose generated code must not run them: each ends what a name may stand in (a string, a template,
 * a comment, a line, a member access), then has code that sets `globalThis.hausInjected`; and the names that mean
 * something to JavaScript.
 */
const CODE = "globalThis.hausInjected=1"

export const HOSTILE: readonly string[] = [
  ...["\"", "'", "`", "\\\"", "\\", "\n", "\r", "\r\n", "\u2028", "\u2029", "*/", "//", "]", "\"]", "\\u0022", "\\u2028", "\\n", "\0"].map((end) => `${end};${CODE};//`),
  ...["\"+(X)+\"", "'+(X)+'", "`+(X)+`", "${X}", "`${X}`", "*/X/*", "//\nX\n//", "\u2028X\u2029", "\"]:0,[(X)]:0,[\"", "}X{", "\\\u2028X", "é\u2028X"].map((t) => t.replace("X", CODE)),
  "__proto__", "constructor", "prototype", "toString", "hasOwnProperty", "_tag", "return", "", "é", "\ud83d\ude00",
]
