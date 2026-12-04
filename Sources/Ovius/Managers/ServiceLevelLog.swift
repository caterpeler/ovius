import Foundation

/// What this Mac has measured for the SLI/SLO/SLA specification: the app's sessions (crashes and hangs), the API as
/// the app sees it, the GPU jobs of videos uploaded from here, and the model checks (`ModelCheck`) done here. Kept in
/// one JSON file in Application Support; nothing is sent anywhere.
///
/// Not an actor: ending a session has to be saved before the app exits, from `willTerminate`, which can't wait.
public final class ServiceLevelLog: @unchecked Sendable {
    public static let shared = ServiceLevelLog()

    /// One run of the app, launch to quit.
    public struct Session: Codable, Sendable, Equatable {
        public let id: UUID
        public let startedAt: Date
        public var endedAt: Date?
        /// Found still open at the next launch: the app crashed, was force quit, or the Mac lost power.
        public var crashed = false
        /// Times the main thread didn't answer for `ServiceLevels.hangMs` or longer.
        public var hangs = 0
        public var longestHangMs = 0
    }

    /// Control routes are the uploads ones; read routes are the telemetry ones.
    public enum CallKind: String, Codable, Sendable, CaseIterable {
        case control, read

        public var limitMs: Int {
            switch self {
            case .control: ServiceLevels.controlLatencyMs
            case .read: ServiceLevels.readLatencyMs
            }
        }
    }

    /// One UTC day's API requests of one kind that got a reply. Requests that got none (this Mac's network) aren't
    /// counted, as the specification excludes client network failures.
    public struct CallDay: Codable, Sendable, Equatable {
        /// `yyyy-MM-dd`, UTC.
        public let day: String
        public let kind: CallKind
        public var total = 0
        /// Replies of HTTP 500 or above.
        public var failed = 0
        /// Replies slower than the kind's limit.
        public var slow = 0
        public var slowestMs = 0
        public var totalMs = 0
    }

    /// A video uploaded from this Mac, from being queued for the GPU worker to its result.
    public struct GPUJob: Codable, Sendable, Equatable {
        public let recordingId: String
        public let videoS: Double
        /// When its upload finished and it was queued.
        public let queuedAt: Date
        /// When the worker was first seen processing it.
        public var processingStartedAt: Date?
        public let finishedAt: Date
        public let completed: Bool
        /// The worker's own real-time factor, from its last progress line.
        public var workerRTF: Double?

        /// Worker start to result, over the video's length.
        public var processingRTF: Double? {
            guard let processingStartedAt, videoS > 0 else { return nil }
            return finishedAt.timeIntervalSince(processingStartedAt) / videoS
        }

        /// Queued to result, GPU start-up included, over the video's length.
        public var endToEndRTF: Double? {
            videoS > 0 ? finishedAt.timeIntervalSince(queuedAt) / videoS : nil
        }
    }

    public struct Snapshot: Sendable {
        public var sessions: [Session] = []
        public var calls: [CallDay] = []
        public var jobs: [GPUJob] = []
        public var checks: [ModelCheck] = []
        /// This run's session, still open.
        public var currentSessionId: UUID?
    }

    private struct Records: Codable {
        var sessions: [Session] = []
        var calls: [CallDay] = []
        var jobs: [GPUJob] = []
        var checks: [ModelCheck] = []

        /// Model checks are kept under `modelChecks`: the first, yes-or-no checks used `checks`, and are dropped.
        private enum CodingKeys: String, CodingKey {
            case sessions, calls, jobs
            case checks = "modelChecks"
        }

        init() {}

        /// Each kind is read on its own, so one that can't be read doesn't lose the others.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            sessions = (try? c.decodeIfPresent([Session].self, forKey: .sessions)) ?? []
            calls = (try? c.decodeIfPresent([CallDay].self, forKey: .calls)) ?? []
            jobs = (try? c.decodeIfPresent([GPUJob].self, forKey: .jobs)) ?? []
            checks = (try? c.decodeIfPresent([ModelCheck].self, forKey: .checks)) ?? []
        }
    }

    public let file: URL
    private let lock = NSLock()
    private var records: Records
    private var currentSessionId: UUID?
    private var saveScheduled = false
    private let saveQueue = DispatchQueue(label: "ovius.service-levels", qos: .utility)
    /// Sessions, requests and jobs older than this are dropped; model checks are kept.
    private static let keepFor: TimeInterval = 180 * 86_400

    public init(file: URL? = nil, now: Date = Date()) {
        if let file {
            self.file = file
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.file = support.appendingPathComponent("Ovius/ServiceLevels.json")
        }
        var loaded = (try? Data(contentsOf: self.file)).flatMap { try? Self.decoder.decode(Records.self, from: $0) } ?? Records()
        let cutoff = now.addingTimeInterval(-Self.keepFor)
        loaded.sessions.removeAll { $0.startedAt < cutoff }
        loaded.calls.removeAll { $0.day < Self.dayKey(cutoff) }
        loaded.jobs.removeAll { $0.finishedAt < cutoff }
        records = loaded
    }

    public func snapshot() -> Snapshot {
        lock.withLock {
            Snapshot(sessions: records.sessions, calls: records.calls, jobs: records.jobs, checks: records.checks,
                     currentSessionId: currentSessionId)
        }
    }

    // MARK: Sessions

    /// Starts this run's session. A session still open from an earlier run never quit normally, so it crashed.
    @discardableResult
    public func beginSession(now: Date = Date()) -> UUID {
        let id = UUID()
        lock.withLock {
            for i in records.sessions.indices where records.sessions[i].endedAt == nil {
                records.sessions[i].crashed = true
            }
            records.sessions.append(Session(id: id, startedAt: now))
            currentSessionId = id
        }
        saveNow()
        return id
    }

    /// Ends this run's session; called as the app quits, so saved at once.
    public func endSession(now: Date = Date()) {
        lock.withLock {
            guard let id = currentSessionId, let i = records.sessions.firstIndex(where: { $0.id == id }) else { return }
            records.sessions[i].endedAt = now
            currentSessionId = nil
        }
        saveNow()
    }

    public func recordHang(ms: Int) {
        lock.withLock {
            guard let id = currentSessionId, let i = records.sessions.firstIndex(where: { $0.id == id }) else { return }
            records.sessions[i].hangs += 1
            records.sessions[i].longestHangMs = max(records.sessions[i].longestHangMs, ms)
        }
        // Saved at once: a hang is rare, and is sometimes followed by the crash that would lose it.
        saveNow()
    }

    // MARK: API

    public func recordCall(_ kind: CallKind, status: Int, latencyMs: Int, at date: Date = Date()) {
        let day = Self.dayKey(date)
        lock.withLock {
            let i = records.calls.firstIndex { $0.day == day && $0.kind == kind } ?? {
                records.calls.append(CallDay(day: day, kind: kind))
                return records.calls.count - 1
            }()
            records.calls[i].total += 1
            if status >= 500 { records.calls[i].failed += 1 }
            if latencyMs > kind.limitMs { records.calls[i].slow += 1 }
            records.calls[i].slowestMs = max(records.calls[i].slowestMs, latencyMs)
            records.calls[i].totalMs += latencyMs
        }
        saveSoon()
    }

    // MARK: GPU jobs

    public func recordJob(_ job: GPUJob) {
        lock.withLock { records.jobs.append(job) }
        saveNow()
    }

    // MARK: Model checks

    /// Adds the check, or replaces the one with its ID.
    public func saveCheck(_ check: ModelCheck) {
        lock.withLock {
            if let i = records.checks.firstIndex(where: { $0.id == check.id }) {
                records.checks[i] = check
            } else {
                records.checks.append(check)
            }
        }
        saveNow()
    }

    public func removeCheck(id: UUID) {
        lock.withLock { records.checks.removeAll { $0.id == id } }
        saveNow()
    }

    // MARK: Saving

    /// Requests come often, so they're written a couple of seconds later, together.
    private func saveSoon() {
        let schedule = lock.withLock {
            defer { saveScheduled = true }
            return !saveScheduled
        }
        guard schedule else { return }
        saveQueue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.saveNow() }
    }

    private func saveNow() {
        let data: Data? = lock.withLock {
            saveScheduled = false
            return try? Self.encoder.encode(records)
        }
        guard let data else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    public static func dayKey(_ date: Date) -> String {
        let c = DashboardFilterState.utcCalendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
