import Foundation

/// One line of the results: the shape every language writes (`SpeedRow` in bench/size/src/results.ts).
struct Row: Encodable {
    let group: Group
    let input: Input
    let format: Format
    let impl: String
    let bytes: Int
    let docs: Int
    let hz: Double
    let mean_ms: Double
    let p75_ms: Double
    let p99_ms: Double
    let samples: Int
    let mb_s: Double
    let us_per_doc: Double
}

/// One run of a task. Foundation's objects on Apple systems wait for a pool to be freed.
private func once(_ task: Task) throws -> Int {
    #if canImport(ObjectiveC)
        try autoreleasepool(invoking: task.run)
    #else
        try task.run()
    #endif
}

private func milliseconds(_ d: Duration) -> Double {
    Double(d.components.seconds) * 1e3 + Double(d.components.attoseconds) / 1e15
}

/// The `q` quantile of sorted values, interpolated between the nearest ranks.
private func quantile(_ sorted: [Double], _ q: Double) -> Double {
    let at = q * Double(sorted.count - 1)
    let low = sorted[Int(at)], high = sorted[Int(at.rounded(.up))]
    return low + (high - low) * (at - at.rounded(.down))
}

/// Times a task: warm-up for `warmup_ms`, then samples of equal batches that
/// together take about `time_ms`. The mean is the total time over the total
/// runs; p75 and p99 are over the samples, each the mean of its batch.
/// Every run's size is added to `checksum`, so none can be left out.
func measure(_ task: Task, docs: Int, options: Settings.Options, checksum: inout Int) throws -> Row {
    let clock = ContinuousClock()
    var runs = 0
    let start = clock.now
    repeat {
        checksum &+= try once(task)
        runs += 1
    } while clock.now - start < .milliseconds(options.warmup_ms)
    let perRun = milliseconds(clock.now - start) / Double(runs)

    let samples = options.quick ? 10 : 30
    let batch = max(1, Int((Double(options.time_ms) / Double(samples) / perRun).rounded()))
    var means: [Double] = []
    for _ in 0..<samples {
        let start = clock.now
        for _ in 0..<batch { checksum &+= try once(task) }
        means.append(milliseconds(clock.now - start) / Double(batch))
    }
    let mean = means.reduce(0, +) / Double(samples)
    means.sort()
    return Row(
        group: task.group, input: task.input, format: task.format, impl: task.impl, bytes: task.bytes, docs: docs,
        hz: 1000 / mean, mean_ms: mean, p75_ms: quantile(means, 0.75), p99_ms: quantile(means, 0.99), samples: samples,
        mb_s: Double(task.bytes) / 1000 / mean, us_per_doc: mean * 1000 / Double(docs))
}
