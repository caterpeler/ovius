import Foundation

/// The targets of the "SLI, SLO, and SLA Specification" (SQE, Team 8), and where each stands on what this Mac has
/// measured (`ServiceLevelLog`).
public enum ServiceLevels {
    /// The error budgets are counted over 28 days.
    public static let windowDays = 28

    public static let crashFreeTarget = 0.95
    public static let hangFreeTarget = 0.95
    public static let hangMs = 250
    public static let renderMs = 500
    public static let availabilityTarget = 0.99
    public static let controlLatencyMs = 800
    public static let readLatencyMs = 4_000
    public static let jobCompletionTarget = 0.99
    public static let turnaroundTarget = 0.95
    public static let maxRTF = 0.5
    public static let detectionTarget = 0.85
    public static let statesTarget = 0.85
    public static let timingDriftS = 30.0

    public enum Domain: String, CaseIterable, Identifiable, Sendable {
        case frontend, backend, model

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .frontend: "App"
            case .backend: "Backend"
            case .model: "Model"
            }
        }

        public var subtitle: String {
            switch self {
            case .frontend: "This Mac's sessions, last \(windowDays) days"
            case .backend: "The API as this Mac sees it, and videos uploaded from here, last \(windowDays) days"
            case .model: "The latest finished model check"
            }
        }
    }

    public enum Verdict: Sendable, Equatable {
        case met, missed, noData
    }

    public struct Indicator: Identifiable, Sendable {
        public let id: String
        public let domain: Domain
        public let name: String
        public let detail: String
        /// The target, in words: "≥ 95%".
        public let target: String
        /// What was measured, in words; nil when nothing was.
        public let value: String?
        public let verdict: Verdict
        /// What the value is worked out from.
        public let basis: String
    }

    // MARK: Evaluation

    public static func indicators(_ s: ServiceLevelLog.Snapshot, now: Date = Date()) -> [Indicator] {
        let since = now.addingTimeInterval(-Double(windowDays) * 86_400)
        return frontend(s, since: since) + backend(s, since: since) + model(s)
    }

    private static func frontend(_ s: ServiceLevelLog.Snapshot, since: Date) -> [Indicator] {
        // The session running now isn't judged until it's over.
        let sessions = s.sessions.filter { $0.startedAt >= since && $0.id != s.currentSessionId && ($0.endedAt != nil || $0.crashed) }
        let crashed = sessions.filter(\.crashed).count
        let hung = sessions.filter { $0.hangs > 0 }.count
        let counted = "\(sessions.count) session\(sessions.count == 1 ? "" : "s")"
        return [
            share(id: "crash-free", domain: .frontend, name: "Crash-free sessions",
                  detail: "Sessions that ended with the app quitting normally. A force quit or power loss counts as a crash.",
                  good: sessions.count - crashed, of: sessions.count, target: crashFreeTarget,
                  basis: "\(counted), \(crashed) crashed"),
            share(id: "hang-free", domain: .frontend, name: "Hang-free sessions",
                  detail: "Sessions where the app never stopped responding for \(hangMs) ms or more.",
                  good: sessions.count - hung, of: sessions.count, target: hangFreeTarget,
                  basis: "\(counted), \(hung) with a hang" + longestHang(sessions)),
            Indicator(id: "render", domain: .frontend, name: "Render time",
                      detail: "Slowest view to draw once its data has arrived, on an M5 MacBook Pro.",
                      target: "≤ \(renderMs) ms", value: nil, verdict: .noData, basis: "Not measured yet"),
        ]
    }

    private static func longestHang(_ sessions: [ServiceLevelLog.Session]) -> String {
        let longest = sessions.map(\.longestHangMs).max() ?? 0
        return longest > 0 ? ", longest \(ms(longest))" : ""
    }

    private static func backend(_ s: ServiceLevelLog.Snapshot, since: Date) -> [Indicator] {
        let days = s.calls.filter { $0.day >= ServiceLevelLog.dayKey(since) }
        let total = days.reduce(0) { $0 + $1.total }
        let failed = days.reduce(0) { $0 + $1.failed }
        let jobs = s.jobs.filter { $0.finishedAt >= since }
        let completed = jobs.filter(\.completed)
        let timed = completed.compactMap(\.processingRTF)
        let withinRTF = timed.filter { $0 <= maxRTF }.count
        let endToEnd = completed.compactMap(\.endToEndRTF)

        var turnaroundBasis = "\(timed.count) job\(timed.count == 1 ? "" : "s"), worker start to result"
        if let median = median(endToEnd) {
            turnaroundBasis += "; with GPU start-up, median \(rtf(median))"
        }
        return [
            share(id: "availability", domain: .backend, name: "API availability",
                  detail: "Requests answered without a server error (HTTP 5xx). Requests that got no reply at all are left out, as client network failures are.",
                  good: total - failed, of: total, target: availabilityTarget,
                  basis: "\(total) request\(total == 1 ? "" : "s") from this Mac, \(failed) failed"),
            latency(.control, days: days, id: "control-latency", name: "Control API latency",
                    detail: "Upload routes. Time from sending a request to the first byte of its reply, so it includes one network round trip."),
            latency(.read, days: days, id: "read-latency", name: "Telemetry read latency",
                    detail: "Telemetry routes. Time from sending a request to the first byte of its reply, so it includes one network round trip."),
            share(id: "gpu-completion", domain: .backend, name: "GPU job completion",
                  detail: "Videos uploaded from this Mac that the worker finished rather than failed.",
                  good: completed.count, of: jobs.count, target: jobCompletionTarget,
                  basis: "\(jobs.count) job\(jobs.count == 1 ? "" : "s"), \(jobs.count - completed.count) failed"),
            share(id: "turnaround", domain: .backend, name: "Processing turnaround",
                  detail: "Jobs the worker processed in at most half the video's length (≤ \(rtf(maxRTF))), timed from when it started on the video. GPU start-up isn't counted.",
                  good: withinRTF, of: timed.count, target: turnaroundTarget, basis: turnaroundBasis),
        ]
    }

    private static func latency(_ kind: ServiceLevelLog.CallKind, days: [ServiceLevelLog.CallDay], id: String, name: String,
                                detail: String) -> Indicator {
        let mine = days.filter { $0.kind == kind }
        let total = mine.reduce(0) { $0 + $1.total }
        let slow = mine.reduce(0) { $0 + $1.slow }
        let slowest = mine.map(\.slowestMs).max() ?? 0
        let mean = total > 0 ? mine.reduce(0) { $0 + $1.totalMs } / total : 0
        // The budget is 0%: one slow reply misses it.
        return Indicator(
            id: id, domain: .backend, name: name, detail: detail, target: "< \(ms(kind.limitMs))",
            value: total > 0 ? "\(ms(slowest)) slowest" : nil,
            verdict: total == 0 ? .noData : (slow == 0 ? .met : .missed),
            basis: total > 0 ? "\(total) request\(total == 1 ? "" : "s"), \(slow) over, mean \(ms(mean))" : "No requests yet"
        )
    }

    private static func model(_ s: ServiceLevelLog.Snapshot) -> [Indicator] {
        let check = latestFinishedCheck(s.checks)
        let score = check.map { ModelScore.score($0) }
        let when = check?.finishedAt.map { " · \($0.formatted(date: .abbreviated, time: .omitted))" } ?? ""
        let counted = score.map { "\($0.frames) frames, \($0.truthBoxes) labelled boxes\(when)" } ?? "No model check yet"
        func perClass<K: Hashable>(_ values: [K: Double], _ name: (K) -> String) -> String {
            values.sorted { name($0.key) < name($1.key) }.map { "\(name($0.key)) \(percent($0.value))" }.joined(separator: ", ")
        }
        return [
            ratio(id: "detection", name: "Object detection",
                  detail: "2-class macro mAP50 (excavators and trucks) of the model's boxes against the boxes a reviewer corrected, at IoU 0.5. Boxes the tracker carried through a gap aren't counted.",
                  value: score?.detectionMAP50, target: detectionTarget, metric: "mAP50",
                  basis: score.flatMap { $0.detectionAP.isEmpty ? nil : counted + "; " + perClass($0.detectionAP, \.title) } ?? counted),
            ratio(id: "states", name: "State classification",
                  detail: "Macro F1 of the states the model gave the machines it found (IoU 0.5), against the states a reviewer set.",
                  value: score?.stateMacroF1, target: statesTarget, metric: "F1", basis: counted),
            ratio(id: "state-map", name: "State mAP50",
                  detail: "mAP50 over each class and state: a box counts only when its box and its state are both right. Not in the specification; held to the same 85%.",
                  value: score?.stateMAP50, target: statesTarget, metric: "mAP50", basis: counted),
            Indicator(id: "timing-drift", domain: .model, name: "Dashboard timing drift",
                      detail: "Cycle, loading and idle times against times measured by hand.",
                      target: "≤ \(Int(timingDriftS)) s", value: nil, verdict: .noData, basis: "Not measured by the model check"),
        ]
    }

    /// A model figure between 0 and 1 against its target, or no data.
    private static func ratio(id: String, name: String, detail: String, value: Double?, target: Double,
                              metric: String, basis: String) -> Indicator {
        Indicator(id: id, domain: .model, name: name, detail: detail, target: "≥ \(percent(target)) \(metric)",
                  value: value.map(percent), verdict: value.map { $0 >= target ? .met : .missed } ?? .noData, basis: basis)
    }

    public static func latestFinishedCheck(_ checks: [ModelCheck]) -> ModelCheck? {
        checks.filter { $0.finishedAt != nil }.max { $0.finishedAt! < $1.finishedAt! }
    }

    // MARK: Pieces

    private static func share(id: String, domain: Domain, name: String, detail: String, good: Int, of total: Int,
                              target: Double, basis: String) -> Indicator {
        let value = total > 0 ? Double(good) / Double(total) : nil
        return Indicator(
            id: id, domain: domain, name: name, detail: detail, target: "≥ \(percent(target))",
            value: value.map(percent),
            verdict: value.map { $0 >= target ? .met : .missed } ?? .noData,
            basis: basis
        )
    }

    static func percent(_ fraction: Double) -> String {
        let p = (fraction * 1_000).rounded() / 10
        return p == p.rounded() ? "\(Int(p))%" : p.formatted(.number.precision(.fractionLength(1))) + "%"
    }

    static func ms(_ value: Int) -> String {
        value >= 1_000 ? (Double(value) / 1_000).formatted(.number.precision(.fractionLength(1))) + " s" : "\(value) ms"
    }

    static func rtf(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(2))) + "×"
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
