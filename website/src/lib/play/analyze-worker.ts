/**
 * The playground's analysis, run once in a worker before the page runs it: a
 * schema or data that takes too long (a shared link's, say: a schema's rules
 * can cost seconds to load, rules.md §7.8) then holds up the worker, which the
 * page stops, and never the tab. See budget.ts.
 */
import { analyze } from "./analyze";

self.onmessage = (e: MessageEvent<{ readonly id: number; readonly data: string; readonly schema: string }>) => {
  const { id, data, schema } = e.data;
  try {
    analyze(data, schema);
  } catch {
    // The page's own run reports it.
  }
  self.postMessage({ id });
};
