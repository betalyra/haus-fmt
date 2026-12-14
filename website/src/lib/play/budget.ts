/**
 * A time budget for the playground's analysis (security round 2, R1-L3).
 * Everything the playground computes runs in the page, and a schema from a
 * shared link is anyone's: its rules may take seconds to load (rules.md §7.8
 * bounds the cost, not to milliseconds), a check of long strings longer. So
 * each pair of texts is first analysed in a worker; only when that finishes
 * within `BUDGET_MS` does the page analyse them itself (fast: the worker just
 * did the same work). Past the budget the worker is stopped, and the page
 * shows the data without the schema and says why, instead of hanging the tab.
 */

/** How long one analysis may take in the worker. */
export const BUDGET_MS = 3000;

/** What the worker found: in time, or not (`slow`); `stale` when a newer pair replaced this one. */
export type Verdict = "ok" | "slow" | "stale";

interface Job {
  readonly id: number;
  readonly data: string;
  readonly schema: string;
  readonly done: (v: Verdict) => void;
}

/**
 * The budget: `check(data, schema)` resolves `ok` when the analysis of the two
 * texts finishes in a worker within BUDGET_MS, `slow` when it doesn't (the
 * worker is stopped and a new one started for the next pair), `stale` when a
 * newer pair was given while it ran (it is stopped too). Without workers (or when the worker
 * can't start) every pair is `ok`: the page analyses as before.
 */
export function analysisBudget(): { readonly check: (data: string, schema: string) => Promise<Verdict> } {
  let worker: Worker | undefined;
  let usable = typeof Worker !== "undefined";
  let running: (Job & { readonly timer: number }) | undefined;
  let ids = 0;
  /** The last pair found in time: typing elsewhere (the schema switched off and on) asks again for nothing. */
  let lastOk: string | undefined;

  const spawn = (): Worker | undefined => {
    if (!usable) return undefined;
    try {
      const w = new Worker(new URL("./analyze-worker.ts", import.meta.url), { type: "module" });
      w.onmessage = (e: MessageEvent<{ readonly id: number }>) => finish(e.data.id, "ok");
      // A worker that can't load: the page analyses on its own from now on.
      w.onerror = () => {
        usable = false;
        if (running) finish(running.id, "ok");
      };
      return w;
    } catch {
      usable = false;
      return undefined;
    }
  };

  const start = (job: Job) => {
    worker ??= spawn();
    if (!worker) return job.done("ok");
    const timer = window.setTimeout(() => {
      worker?.terminate();
      worker = undefined;
      finish(job.id, "slow");
    }, BUDGET_MS);
    running = { ...job, timer };
    worker.postMessage({ id: job.id, data: job.data, schema: job.schema });
  };

  function finish(id: number, verdict: Verdict) {
    if (!running || running.id !== id) return;
    clearTimeout(running.timer);
    const job = running;
    running = undefined;
    if (verdict === "ok") lastOk = key(job.data, job.schema);
    job.done(verdict);
  }

  const key = (data: string, schema: string) => `${data.length}:${data}\u0000${schema}`;

  return {
    check: (data, schema) =>
      new Promise<Verdict>((done) => {
        if (lastOk === key(data, schema)) return done("ok");
        const job: Job = { id: ++ids, data, schema, done };
        // One at a time, the newest: a pair still running is replaced (its worker stopped, a new one started).
        if (running) {
          clearTimeout(running.timer);
          running.done("stale");
          running = undefined;
          worker?.terminate();
          worker = undefined;
        }
        start(job);
      }),
  };
}
