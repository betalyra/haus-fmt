/** The requests about which schema a data file has, and what a schema can write: the features behind the protocol. */
import type { Value } from "@haus-fmt/haus/internal"
import type { CancellationToken, Connection } from "vscode-languageserver/node"
import type { TextDocument } from "vscode-languageserver-textdocument"
import { candidatesFor } from "./candidates.js"
import { fromJson } from "./json.js"
import { newFile } from "./new-file.js"
import { inPauses } from "./pauses.js"
import {
  CHOOSE, FROM_JSON, NEW_FILE, TYPES,
  type ChooseParams, type FromJsonParams, type FromJsonResult, type NewFileParams, type NewFileResult, type OfferedType, type TypesParams, type TypesResult,
} from "./protocol.js"
import { rank, sampleOf, type Ranked } from "./rank.js"
import { isUnusable, type Schemas } from "./schemas.js"

/** What the requests need of the server. */
export interface Documents {
  readonly get: (uri: string) => TextDocument | undefined
  /** The values of a data document as it is now, or as it last was without syntax errors. */
  readonly values: (document: TextDocument) => readonly Value[] | undefined
  /** Check it again: its schema is another one. */
  readonly recheck: (document: TextDocument) => void
}

const offeredOf = ({ candidate, fit, errors, unlisted }: Ranked): OfferedType => ({ ...candidate.offered, fit, errors, unlisted })

export function serveSchemas(connection: Connection, schemas: Schemas, documents: Documents): void {
  connection.onRequest(CHOOSE, ({ uri, ref }: ChooseParams): null => {
    schemas.choose(uri, ref ?? undefined)
    const document = documents.get(uri)
    if (document !== undefined) documents.recheck(document)
    return null
  })

  connection.onRequest(TYPES, async ({ uri }: TypesParams, token: CancellationToken): Promise<TypesResult | null> => {
    const stopped = () => token.isCancellationRequested
    const document = uri === undefined ? undefined : documents.get(uri)
    const found = await inPauses(candidatesFor(schemas, uri), stopped)
    if (found === undefined) return null
    const { candidates, partial, unusable } = found
    const data = document && documents.values(document)
    if (data === undefined || data.length === 0) {
      const types = candidates.map((candidate) => offeredOf({ candidate, fit: "unchecked", errors: 0, unlisted: 0 }))
      return { types, partial, unusable, ...(document !== undefined && data === undefined ? { unreadable: true } : {}) }
    }
    const ranked = await inPauses(rank(sampleOf(data), candidates), stopped)
    return ranked === undefined ? null : { types: ranked.map(offeredOf), partial, unusable }
  })

  connection.onRequest(NEW_FILE, ({ ref }: NewFileParams): NewFileResult => {
    try {
      const text = newFile(schemas.compileType(ref.from, ref).file, ref.type)
      return text === undefined ? null : { text }
    } catch (e) {
      if (isUnusable(e)) return null
      throw e
    }
  })

  connection.onRequest(FROM_JSON, ({ uri, range, json, offer }: FromJsonParams): FromJsonResult => {
    const document = documents.get(uri)
    if (document === undefined) return null
    return fromJson(document.getText(), { start: document.offsetAt(range.start), end: document.offsetAt(range.end) }, json, schemas.usable(uri), offer) ?? null
  })
}
