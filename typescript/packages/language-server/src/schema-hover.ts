/** Hovering a type name in a schema file: its definition, or where a standard or extension type comes from. */
import { codeBlock, importHint, missingImports, moduleOfType, type SchemaFile } from "@haus-fmt/haus/internal"

export interface SchemaHover {
  readonly start: number
  readonly end: number
  readonly markdown: string
}

/** What to show at `offset`; `file` is the last valid version of the schema, if there was one. */
export function schemaHoverAt(text: string, offset: number, file: SchemaFile | undefined): SchemaHover | undefined {
  let start = offset
  let end = offset
  while (start > 0 && /[A-Za-z0-9_]/.test(text[start - 1]!)) start--
  while (end < text.length && /[A-Za-z0-9_]/.test(text[end]!)) end++
  const name = text.slice(start, end)
  const definition = file?.definition(name)
  if (definition) return { start, end, markdown: codeBlock(definition.source) }
  const module = moduleOfType(name)
  if (!module) return undefined
  const missing = missingImports(text).some((m) => m.name === name)
  return { start, end, markdown: `\`${name}\` is from \`${module}\`${missing ? `: ${importHint({ module, name })}` : ""}` }
}
