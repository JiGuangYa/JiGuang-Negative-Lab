@testable import JNLStudio
import Darwin
import Foundation

struct Memory: Codable {
    var footprint: UInt64
    var rss: UInt64

    static func read() throws -> Memory {
        var info = task_vm_info_data_t()
        let capacity = MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.stride
        var count = mach_msg_type_number_t(capacity)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard status == KERN_SUCCESS, info.phys_footprint > 0, info.resident_size > 0 else {
            throw BenchmarkError("无法读取任务内存（\(status)）")
        }
        return Memory(footprint: info.phys_footprint, rss: info.resident_size)
    }

    mutating func include(_ sample: Memory) {
        footprint = max(footprint, sample.footprint)
        rss = max(rss, sample.rss)
    }

    var footprintMB: Double { Double(footprint) / 1e6 }
    var rssMB: Double { Double(rss) / 1e6 }
}

// A synchronous save can block the main actor for the entire measurement.
// Confine the running peaks to a separate serial queue and drain it on stop.
private final class Sampler: @unchecked Sendable {
    private let queue = DispatchQueue(label: "jnl.perf.memory", qos: .userInitiated)
    private let timer: DispatchSourceTimer
    private var peak: Memory
    private var error: Error?
    private var ticks = 0

    init(_ initial: Memory) {
        peak = initial
        timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            do {
                try self.peak.include(Memory.read())
                self.ticks += 1
            } catch {
                self.error = error
            }
        }
        timer.schedule(deadline: .now() + .milliseconds(50), repeating: .milliseconds(50))
        timer.resume()
    }

    func stop(_ final: Memory) throws -> (Memory, Int) {
        timer.cancel()
        return try queue.sync {
            if let error { throw error }
            peak.include(final)
            return (peak, ticks)
        }
    }

    deinit { timer.cancel() }
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}

struct Measurement: Codable {
    let id: String
    let name: String
    let milliseconds: Double
    let before: Memory
    var peak: Memory
    let after: Memory
    let timerSamples: Int
    var idle: Memory?
    var jobs: [Job]?
    var previewSamples: [Sample]?
    var libraryBytes: Int?
    var longestIntervalMS: Double?
    var region: Region?

    struct Region: Codable {
        let firstMS: Double
        let reuseUS: Double
        let crossMS: Double
        let cancelMS: Double
        let cancelRetries: Int?
        let layers: Memory
        let overlap: Memory
    }

    struct Job: Codable {
        let filename: String
        let milliseconds: Double
    }

    struct Sample: Codable {
        let iteration: Int
        let memory: Memory
    }

    @MainActor
    static func measure(_ id: String, _ name: String, run: () async throws -> Void) async throws -> Measurement {
        print("· \(name)")
        let before = try Memory.read()
        let sampler = Sampler(before)
        let start = ContinuousClock.now
        try await run()
        let duration = (ContinuousClock.now - start).milliseconds
        let after = try Memory.read()
        let (peak, ticks) = try sampler.stop(after)
        return Measurement(id: id, name: name, milliseconds: duration, before: before,
                           peak: peak, after: after, timerSamples: ticks)
    }

    var footprintChangeMB: Double { after.footprintMB - before.footprintMB }

    var slope: Double? {
        guard let samples = previewSamples, samples.count > 1 else { return nil }
        let mean = Double(samples.map(\.iteration).reduce(0, +)) / Double(samples.count)
        var numerator = 0.0, denominator = 0.0
        for sample in samples {
            let dx = Double(sample.iteration) - mean
            numerator += dx * sample.memory.footprintMB
            denominator += dx * dx
        }
        return denominator > 0 ? numerator / denominator * 100 : nil
    }

    // Persist the derived metrics as well as raw observations in the report.
    var metrics: [String: Double] {
        var result = [
            "milliseconds": milliseconds,
            "beforeFootprintMB": before.footprintMB, "peakFootprintMB": peak.footprintMB,
            "afterFootprintMB": after.footprintMB, "changeFootprintMB": footprintChangeMB,
            "beforeRSSMB": before.rssMB, "peakRSSMB": peak.rssMB, "afterRSSMB": after.rssMB
        ]
        if let jobs, !jobs.isEmpty {
            let times = jobs.map(\.milliseconds).sorted()
            result["medianMS"] = (times[(times.count - 1) / 2] + times[times.count / 2]) / 2
            result["slowestMS"] = times.last
        }
        result["slopeMBPer100"] = slope
        result["idleFootprintMB"] = idle?.footprintMB
        result["libraryMB"] = libraryBytes.map { Double($0) / 1e6 }
        result["longestIntervalMS"] = longestIntervalMS
        if let region {
            result["firstRegionMS"] = region.firstMS
            result["reuseUS"] = region.reuseUS
            result["crossRegionMS"] = region.crossMS
            result["cancelMS"] = region.cancelMS
            if let retries = region.cancelRetries { result["cancelRetries"] = Double(retries) }
            result["layersFootprintMB"] = region.layers.footprintMB
            result["overlapFootprintMB"] = region.overlap.footprintMB
        }
        return result
    }
}

struct BenchmarkReport: Codable {
    let machineModel: String
    let cpu: String
    let macOS: String
    let cpuCount: Int
    let memoryBytes: UInt64
    let commit: String
    let dirty: Bool
    let date: String
    let quick: Bool
    let rollCount: Int
    let measurements: [Measurement]
    let metrics: [String: [String: Double]]

    init(plan: BenchmarkPlan) throws {
        let info = ProcessInfo.processInfo
        let env = info.environment
        machineModel = env["JNL_PERF_MODEL"] ?? ""
        cpu = env["JNL_PERF_CPU"] ?? ""
        macOS = info.operatingSystemVersionString
        cpuCount = info.processorCount
        memoryBytes = info.physicalMemory
        commit = env["JNL_PERF_COMMIT"] ?? ""
        dirty = env["JNL_PERF_DIRTY"] == "1"
        date = ISO8601DateFormatter().string(from: .now)
        quick = plan.quick
        rollCount = plan.count
        measurements = try plan.scenarios.flatMap { scenario in
            let url = plan.root.appendingPathComponent("\(scenario)-result.json")
            return try JSONDecoder().decode([Measurement].self, from: Data(contentsOf: url))
        }
        metrics = Dictionary(uniqueKeysWithValues: measurements.map { ($0.id, $0.metrics) })
    }

    func write(to output: String, compare: String) throws {
        let folder = URL(fileURLWithPath: output, isDirectory: true)
        let old = compare.isEmpty ? nil : try JSONDecoder().decode(
            Self.self, from: Data(contentsOf: URL(fileURLWithPath: compare))
        )
        let text = markdown(comparedTo: old)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: folder.appendingPathComponent("results.json"), options: .atomic)
        try text.write(to: folder.appendingPathComponent("results.md"), atomically: true, encoding: .utf8)
        print(text)
        print("结果目录：\(folder.path)")
    }

    private var description: String {
        "\(date) · \(quick ? "快速" : "完整") · \(machineModel) · \(cpu)（\(cpuCount) 核）· "
            + "\(memoryBytes >> 30) GiB · macOS \(macOS) · " + commit.prefix(12) + (dirty ? "（有未提交改动）" : "")
    }

    private func markdown(comparedTo old: Self?) -> String {
        var lines = ["# JNL 性能基准", "", description, ""]
        if let old {
            lines += ["对比基线 \(old.description)", "",
                      "变化超过 ±15% 加粗并标 ★。规模不同、缺项或基线为零时显示 —。",
                      "增量与斜率的变化用差值除以旧值的绝对值。", ""]
            if metrics["preview"] != nil, old.metrics["preview"] != nil,
               (metrics["export"] == nil) != (old.metrics["export"] == nil) {
                lines += ["**两次预览的前置条件不同。** 只有一轮在同一进程中先跑了导出，内存和耗时可能受影响。", ""]
            }
        }
        let comparison = old == nil ? "" : " 变化 |"
        let rule = old == nil ? "" : "---:|"
        lines += ["| 项目 | 指标 | 本次 |" + comparison, "|---|---|---:|" + rule]
        let fields = [
            ("milliseconds", "耗时 ms"), ("medianMS", "单张中位 ms"), ("slowestMS", "最慢单张 ms"),
            ("longestIntervalMS", "主线程最大间隔 ms"), ("libraryMB", "library.json MB"),
            ("firstRegionMS", "首次区域 ms"), ("reuseUS", "区内复用 μs/次"),
            ("crossRegionMS", "跨区 ms"), ("cancelMS", "反向取消至退出 ms"),
            ("cancelRetries", "取消重采次数"),
            ("layersFootprintMB", "三层 footprint MB"), ("overlapFootprintMB", "新旧区域共存 footprint MB"),
            ("beforeFootprintMB", "起始 footprint MB"), ("peakFootprintMB", "峰值 footprint MB"),
            ("afterFootprintMB", "结束 footprint MB"), ("changeFootprintMB", "footprint 增量 MB"),
            ("idleFootprintMB", "空闲 2 秒后 footprint MB"),
            ("slopeMBPer100", "footprint 斜率 MB/100 次"), ("beforeRSSMB", "起始 RSS MB"),
            ("peakRSSMB", "峰值 RSS MB"), ("afterRSSMB", "结束 RSS MB")
        ]
        for measurement in measurements {
            let id = measurement.id
            let baseline = old?.measurements.first { $0.id == id && $0.name == measurement.name }
            for (key, title) in fields {
                guard let value = metrics[id]?[key] else { continue }
                var row = "| \(measurement.name) | \(title) | \(String(format: "%.2f", value)) |"
                if let old {
                    var change = "—"
                    if baseline != nil, let previous = old.metrics[id]?[key], previous != 0 {
                        let percent = (value - previous) / abs(previous) * 100
                        change = String(format: "%+.1f%%", percent)
                        if abs(percent) > 15 { change = "**\(change) ★**" }
                    }
                    row += " \(change) |"
                }
                lines.append(row)
            }
        }
        for measurement in measurements {
            if let job = measurement.jobs?.max(by: { $0.milliseconds < $1.milliseconds }) {
                lines += ["", "最慢单张为 \(job.filename)。"]
            }
            if let samples = measurement.previewSamples {
                lines += ["", "| 预览次数 | footprint MB | RSS MB |", "|---:|---:|---:|"]
                for sample in samples {
                    lines.append(String(format: "| %d | %.2f | %.2f |", sample.iteration,
                                        sample.memory.footprintMB, sample.memory.rssMB))
                }
            }
        }
        lines += ["", "内存按十进制 MB 计。每 50 ms 采样，峰值含起止两次读数。主线程间隔含 50 ms 等待。", ""]
        return lines.joined(separator: "\n")
    }
}
