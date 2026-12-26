/** The CPU time that `f` takes, in seconds: on a busy machine, tests that bound a time judge by it. */
export const cpuSeconds = (f: () => void): number => {
  const start = process.cpuUsage()
  f()
  const { user, system } = process.cpuUsage(start)
  return (user + system) / 1e6
}
