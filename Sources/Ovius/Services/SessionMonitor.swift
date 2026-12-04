import AppKit
import Foundation

/// Counts this run of the app as a session for the crash-free and hang-free targets: started at launch, ended when
/// the app quits normally (a session never ended is a crash), with every time the main thread stops answering for
/// `ServiceLevels.hangMs` or more counted as a hang.
@MainActor
enum SessionMonitor {
    private static var started = false

    static func start(log: ServiceLevelLog = .shared) {
        guard !started else { return }
        started = true
        log.beginSession()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            log.endSession()
        }
        let watchdog = Thread { HangWatchdog.run(log: log) }
        watchdog.name = "Ovius hang watchdog"
        watchdog.qualityOfService = .utility
        watchdog.start()
    }
}

/// Asks the main thread to answer ten times a second; one that takes `ServiceLevels.hangMs` or longer is a hang, of
/// at least as long as it took to answer. The clock doesn't run while the Mac sleeps, so sleep isn't a hang.
enum HangWatchdog {
    static func run(log: ServiceLevelLog, limit: DispatchTimeInterval = .milliseconds(ServiceLevels.hangMs)) -> Never {
        while true {
            let answered = DispatchSemaphore(value: 0)
            let asked = DispatchTime.now()
            DispatchQueue.main.async { answered.signal() }
            if answered.wait(timeout: asked + limit) == .timedOut {
                answered.wait()
                let ms = Int((DispatchTime.now().uptimeNanoseconds - asked.uptimeNanoseconds) / 1_000_000)
                log.recordHang(ms: ms)
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}

/// Times every API request the shared session makes and logs whether the backend answered it, for the availability
/// and latency targets. A request's latency is from sending it to the first byte of its reply: the server's time plus
/// one network round trip. S3 transfers, and requests that got no reply, aren't counted.
final class APICallMeter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let log: ServiceLevelLog

    init(log: ServiceLevelLog) {
        self.log = log
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let url = task.originalRequest?.url, let kind = Self.kind(of: url),
              let http = task.response as? HTTPURLResponse else { return }
        let last = metrics.transactionMetrics.last
        let seconds: TimeInterval
        if let sent = last?.requestEndDate, let firstByte = last?.responseStartDate {
            seconds = firstByte.timeIntervalSince(sent)
        } else {
            seconds = metrics.taskInterval.duration
        }
        log.recordCall(kind, status: http.statusCode, latencyMs: Int((max(0, seconds) * 1_000).rounded()))
    }

    /// Upload routes and the model check's are control routes; the rest of the API is telemetry reads.
    static func kind(of url: URL) -> ServiceLevelLog.CallKind? {
        guard url.path.contains("/api/v1/") else { return nil }
        return url.path.contains("/api/v1/uploads/") || url.path.hasSuffix("/api/v1/model-check") ? .control : .read
    }
}
