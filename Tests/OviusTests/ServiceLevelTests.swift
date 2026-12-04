import CoreGraphics
import Foundation
import Testing
@testable import Ovius

struct ServiceLevelTests {
    private func tempLog() -> (ServiceLevelLog, URL) {
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("ovius-service-levels-\(UUID().uuidString).json")
        return (ServiceLevelLog(file: file), file)
    }

    /// The indicator, with decimals written with a point whatever this Mac's locale.
    private func indicator(_ id: String, _ log: ServiceLevelLog, now: Date = Date()) throws -> ServiceLevels.Indicator {
        let i = try #require(ServiceLevels.indicators(log.snapshot(), now: now).first { $0.id == id })
        let separator = NSRegularExpression.escapedPattern(for: Locale.current.decimalSeparator ?? ".")
        let point = { (s: String) in s.replacingOccurrences(of: "(\\d)\(separator)(\\d)", with: "$1.$2", options: .regularExpression) }
        return ServiceLevels.Indicator(id: i.id, domain: i.domain, name: i.name, detail: i.detail, target: i.target,
                                       value: i.value.map(point), verdict: i.verdict, basis: point(i.basis))
    }

    // MARK: Sessions

    @Test func aSessionNeverEndedIsACrashAtTheNextLaunch() throws {
        let (first, file) = tempLog()
        first.beginSession()
        first.recordHang(ms: 900)
        // The app dies here: no endSession.

        let second = ServiceLevelLog(file: file)
        second.beginSession()
        second.endSession()
        let third = ServiceLevelLog(file: file)
        third.beginSession()

        let sessions = third.snapshot().sessions
        #expect(sessions.map(\.crashed) == [true, false, false])
        #expect(sessions[0].hangs == 1 && sessions[0].longestHangMs == 900)

        // The running session isn't judged: one crashed of two finished.
        let crashFree = try indicator("crash-free", third)
        #expect(crashFree.value == "50%")
        #expect(crashFree.verdict == .missed)
        #expect(try indicator("hang-free", third).value == "50%")
    }

    @Test func noSessionsIsNoData() throws {
        let (log, _) = tempLog()
        log.beginSession()
        let crashFree = try indicator("crash-free", log)
        #expect(crashFree.value == nil)
        #expect(crashFree.verdict == .noData)
        #expect(try indicator("render", log).verdict == .noData)
    }

    // MARK: API

    @Test func requestsAreCountedByDayAndKind() async throws {
        let (log, file) = tempLog()
        let now = Date()
        for _ in 0..<98 { log.recordCall(.read, status: 200, latencyMs: 300, at: now) }
        log.recordCall(.read, status: 503, latencyMs: 4_200, at: now)
        log.recordCall(.read, status: 404, latencyMs: 100, at: now)
        log.recordCall(.control, status: 200, latencyMs: 640, at: now)
        // Older than the window.
        log.recordCall(.control, status: 500, latencyMs: 2_000, at: now.addingTimeInterval(-40 * 86_400))

        let availability = try indicator("availability", log, now: now)
        #expect(availability.value == "99%")       // 100 of 101 without a server error; 404 is the client's
        #expect(availability.verdict == .met)
        let read = try indicator("read-latency", log, now: now)
        #expect(read.value == "4.2 s slowest")
        #expect(read.verdict == .missed)            // the budget is 0%: one slow reply misses it
        let control = try indicator("control-latency", log, now: now)
        #expect(control.value == "640 ms slowest")
        #expect(control.verdict == .met)

        // Written a moment later, together.
        try await Task.sleep(for: .seconds(2.5))
        #expect(ServiceLevelLog(file: file).snapshot().calls.reduce(0) { $0 + $1.total } == 102)
    }

    @Test func requestsAreSortedIntoControlAndRead() {
        let base = "https://d1zj4agypqh81v.cloudfront.net/api/v1/"
        #expect(APICallMeter.kind(of: URL(string: base + "uploads/sessions")!) == .control)
        #expect(APICallMeter.kind(of: URL(string: base + "uploads/sessions/up_1/heartbeat")!) == .control)
        #expect(APICallMeter.kind(of: URL(string: base + "model-check")!) == .control)
        #expect(APICallMeter.kind(of: URL(string: base + "metrics/cycles?recording_id=r")!) == .read)
        #expect(APICallMeter.kind(of: URL(string: "https://4jg1b9qut2.execute-api.ap-southeast-3.amazonaws.com/v1/api/v1/bboxes")!) == .read)
        #expect(APICallMeter.kind(of: URL(string: "https://bucket.s3.amazonaws.com/rec_1/boxes.parquet?X-Amz-Expires=3600")!) == nil)
    }

    @Test func theMeterLogsRequestsMadeThroughItsSession() async throws {
        let (log, _) = tempLog()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MeterStub.self]
        let session = URLSession(configuration: config, delegate: APICallMeter(log: log), delegateQueue: nil)
        _ = try await session.data(from: URL(string: "https://api.test/api/v1/metrics/recordings")!)
        _ = try await session.data(from: URL(string: "https://api.test/api/v1/uploads/sessions/u1")!)
        _ = try await session.data(from: URL(string: "https://s3.test/part")!)
        for _ in 0..<50 where log.snapshot().calls.reduce(0, { $0 + $1.total }) < 2 {
            try await Task.sleep(for: .milliseconds(20))
        }
        let calls = log.snapshot().calls
        #expect(calls.map(\.kind).sorted { $0.rawValue < $1.rawValue } == [.control, .read])
        #expect(calls.allSatisfy { $0.total == 1 && $0.failed == 0 })
    }

    // MARK: GPU jobs

    @Test func turnaroundIsTimedFromTheWorkerStarting() throws {
        let (log, _) = tempLog()
        let t0 = Date()
        // 10 minutes of GPU start-up, then 0.3× of a 10-minute video.
        log.recordJob(.init(recordingId: "a", videoS: 600, queuedAt: t0, processingStartedAt: t0.addingTimeInterval(600),
                            finishedAt: t0.addingTimeInterval(780), completed: true, workerRTF: 0.28))
        // 0.6×: too slow.
        log.recordJob(.init(recordingId: "b", videoS: 600, queuedAt: t0, processingStartedAt: t0.addingTimeInterval(10),
                            finishedAt: t0.addingTimeInterval(370), completed: true))
        log.recordJob(.init(recordingId: "c", videoS: 600, queuedAt: t0, processingStartedAt: nil,
                            finishedAt: t0.addingTimeInterval(60), completed: false))

        let now = t0.addingTimeInterval(800)
        let completion = try indicator("gpu-completion", log, now: now)
        #expect(completion.value == "66.7%")
        #expect(completion.verdict == .missed)
        let turnaround = try indicator("turnaround", log, now: now)
        #expect(turnaround.value == "50%")
        #expect(turnaround.basis.contains("with GPU start-up, median 0.96×"))
    }

    @Test func theWorkersRealTimeFactorIsReadFromItsProgressLine() {
        #expect(UploadsState.workerRTF(in: "Frame 225/411 (68.9s/127.0s, skip=8) | 13.2 fps | RTF 0.24x | ETA 14s") == 0.24)
        #expect(UploadsState.workerRTF(in: "Queued") == nil)
        #expect(UploadsState.workerRTF(in: nil) == nil)
    }

    // MARK: Model check

    private func segment(_ id: String, _ machine: String, _ state: String, _ start: Double, _ end: Double) -> StateSegmentDTO {
        StateSegmentDTO(segmentId: id, recordingId: "rec-1", cycleId: "NONE", cycleSortKey: nil, machineId: machine,
                        scoopNumber: nil, state: state, startS: start, endS: end, confidence: 0.9)
    }

    @Test func theStateAtAMomentComesFromTheSegmentCoveringIt() {
        let segments = [segment("a", "T1", "queuing_idle", 0, 30), segment("b", "T1", "spotting", 30, 50),
                        segment("c", "E1", "idle", 0, 50)]
        #expect(segments.state(of: "T1", at: 10) == .queuingIdle)
        #expect(segments.state(of: "T1", at: 30) == .spotting)
        #expect(segments.state(of: "T1", at: 50) == nil)
        #expect(segments.state(of: "T9", at: 10) == nil)
    }

    private func r(_ x: Double, _ y: Double, _ w: Double = 100, _ h: Double = 100) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }

    @Test func averagePrecisionFollowsTheBenchmarksRules() throws {
        // Every box found, nothing else: 1.
        #expect(ModelScore.averagePrecision(predictions: [(0, r(0, 0), 0.9), (1, r(0, 0), 0.8)], truth: [[r(0, 0)], [r(0, 0)]]) == 1)
        // Half the boxes found, then a false box: precision 1 up to recall 0.5, nothing after.
        let half = try #require(ModelScore.averagePrecision(predictions: [(0, r(0, 0), 0.9), (0, r(500, 500), 0.8)],
                                                            truth: [[r(0, 0), r(200, 200)]]))
        #expect(abs(half - 0.5) < 0.001)
        // A false box scored above the true one: precision 0.5 all the way.
        let late = try #require(ModelScore.averagePrecision(predictions: [(0, r(500, 500), 0.95), (0, r(0, 0), 0.9)], truth: [[r(0, 0)]]))
        #expect(abs(late - 0.5) < 0.001)
        // A second box on the same machine is a false one; a box overlapping by IoU < 0.5 doesn't count.
        let twice = try #require(ModelScore.averagePrecision(predictions: [(0, r(0, 0), 0.9), (0, r(5, 5), 0.8)], truth: [[r(0, 0)]]))
        #expect(twice == 1)
        #expect(ModelScore.averagePrecision(predictions: [(0, r(60, 60), 0.9)], truth: [[r(0, 0)]]) == 0)
        // No true box: undefined.
        #expect(ModelScore.averagePrecision(predictions: [(0, r(0, 0), 0.9)], truth: [[]]) == nil)
    }

    private func box(_ cls: ModelCheck.MachineClass, _ rect: CGRect, _ state: MachineState?, conf: Double? = nil,
                     hidden: Bool = false) -> ModelCheck.Box {
        ModelCheck.Box(cls: cls, rect: rect, state: state, confidence: conf, stateConfidence: conf == nil ? nil : 0.8, hidden: hidden)
    }

    private func frame(_ t: Double, predictions: [ModelCheck.Box], truth: [ModelCheck.Box]?, confirmed: Bool = true) -> ModelCheck.Frame {
        var f = ModelCheck.Frame(recordingId: "rec-1", camera: "CAM-1", place: "Bench", t: t, fps: 25, width: 1920, height: 1080,
                                 predictions: predictions)
        f.truth = truth
        f.confirmed = confirmed
        return f
    }

    /// Frame 1: the truck found with the right state, the excavator found with the wrong one, and a tracker-carried
    /// box. Frame 2: a truck the model missed.
    private var scoredFrames: [ModelCheck.Frame] {
        [
            frame(1, predictions: [box(.dumptruck, r(0, 0), .queuingIdle, conf: 0.9), box(.excavator, r(200, 200), .idle, conf: 0.8),
                                   box(.dumptruck, r(500, 500), .queuingIdle, conf: 0.7, hidden: true)],
                  truth: [box(.dumptruck, r(0, 0), .queuingIdle), box(.excavator, r(200, 200), .loadingScoop)]),
            frame(2, predictions: [], truth: [box(.dumptruck, r(0, 0), .spotting)]),
        ]
    }

    @Test func checksAreScoredForDetectionAndStates() throws {
        let score = ModelScore.score(frames: scoredFrames)
        #expect(score.frames == 2 && score.truthBoxes == 3 && score.predictedBoxes == 2)
        #expect(abs(try #require(score.detectionAP[.dumptruck]) - 0.5) < 0.001)
        #expect(score.detectionAP[.excavator] == 1)
        #expect(abs(try #require(score.detectionMAP50) - 0.75) < 0.001)
        // States of the machines it found: the truck's right, the excavator's wrong.
        #expect(score.stateF1[.init(cls: .dumptruck, state: .queuingIdle)] == 1)
        #expect(score.stateF1[.init(cls: .excavator, state: .loadingScoop)] == 0)
        #expect(score.stateF1[.init(cls: .excavator, state: .idle)] == 0)
        #expect(abs(try #require(score.stateMacroF1) - 1.0 / 3) < 0.001)
        // State mAP50 over the states with a true box: truck queuing found, excavator loading and truck spotting not.
        #expect(score.stateAP.count == 3)
        #expect(abs(try #require(score.stateMAP50) - 1.0 / 3) < 0.001)
        // The tracker's guess, counted, is one more false truck after the true one.
        let withTracker = ModelScore.score(frames: scoredFrames, includeTrackerBoxes: true)
        #expect(withTracker.predictedBoxes == 3)
        #expect(abs(try #require(withTracker.detectionAP[.dumptruck]) - 0.5) < 0.001)
    }

    @Test func framesArePickedApartWithTheModelsBoxesAndStates() throws {
        // 30 sampled frames, 0.32 s apart, each with a truck, an excavator and a bulldozer.
        let times = (0..<30).map { Double($0) * 0.32 }
        let rows = times.flatMap { t in [(t, 1, "dumptruck"), (t, 2, "excavator"), (t, 3, "bulldozer")] }
        let table = ParquetTable(rowCount: rows.count, columns: [
            "t": .double(rows.map(\.0)), "id": .int64(rows.map { Int64($0.1) }), "cls": .string(rows.map(\.2)),
            "conf": .double(rows.map { _ in 0.8 }), "x1": .double(rows.map { _ in 10 }), "y1": .double(rows.map { _ in 10 }),
            "x2": .double(rows.map { _ in 60 }), "y2": .double(rows.map { _ in 60 }), "hidden": .bool(rows.map { _ in false }),
        ])
        let source = ModelCheck.Source(
            recordingId: "rec-1", camera: "CAM-1", place: "Bench", fps: 25, width: 1920, height: 1080,
            boxes: try ActivityBoxes(table: table, window: 0...Double.greatestFiniteMagnitude),
            segments: [segment("t1", "T1", "queuing_idle", 0, 5), segment("t2", "T1", "spotting", 5, 10),
                       segment("e2", "E2", "loading_scoop", 0, 10)]
        )
        var rng = SplitMix64(seed: 3)
        let frames = ModelCheck.pickFrames(from: [source], count: 100, using: &rng)
        #expect((3...5).contains(frames.count))
        for (a, b) in zip(frames, frames.dropFirst()) { #expect(b.t - a.t >= 2) }
        for f in frames {
            #expect(f.predictions.map(\.cls) == [.dumptruck, .excavator])
            let truck = try #require(f.predictions.first)
            #expect(truck.label == "T1" && truck.confidence == 0.8 && truck.stateConfidence == 0.9)
            #expect(truck.state == (f.t < 5 ? .queuingIdle : .spotting))
            #expect(f.predictions[1].state == .loadingScoop)
            #expect(f.truth == nil && !f.isDone)
        }
    }

    /// A network manager whose requests go to `ModelCheckBackend` instead of AWS.
    private func stubbedNetwork(host: String) -> NetworkManager {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelCheckBackend.self]
        return NetworkManager(session: URLSession(configuration: config),
                              configuration: .init(primaryBaseURL: URL(string: "https://\(host)/api/v1")!, fallbackBaseURL: nil))
    }

    @MainActor
    @Test func aCheckIsLabelledFrameByFrameExportedAndSent() async throws {
        let host = "sent.test"
        ModelCheckBackend.reset(host, status: 201)
        let (log, file) = tempLog()
        var frames = scoredFrames.map { f -> ModelCheck.Frame in
            var c = f
            c.truth = nil
            c.confirmed = false
            return c
        }
        frames.append(frame(3, predictions: [], truth: nil, confirmed: false))
        log.saveCheck(ModelCheck(id: UUID(), startedAt: Date(), frames: frames))
        let dir = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let state = ModelCheckState(log: log, network: stubbedNetwork(host: host), videoStore: LocalVideoStore(directory: dir),
                                    boxTracks: BoxTrackStore(network: NetworkManager(), directory: dir))
        state.show(state.checks.first?.id)
        #expect(state.index == 0 && state.boxes.count == 3)

        // Frame 1: delete the tracker's guess, fix the excavator's state.
        state.selection = state.boxes[2].id
        state.deleteSelected()
        state.selection = state.boxes[1].id
        state.updateSelected { $0.state = .loadingScoop }
        state.confirm()
        #expect(state.index == 1)
        // Frame 2: draw the missed truck. Frame 3: skip it.
        state.setBoxes([box(.dumptruck, r(0, 0), .spotting)])
        state.confirm()
        state.skip()
        #expect(state.open?.done == 3)
        await state.finish()

        let check = try #require(ServiceLevelLog(file: file).snapshot().checks.first)
        #expect(check.finishedAt != nil && check.labelled.count == 2)
        #expect(check.frames[0].truth?.map(\.state) == [.queuingIdle, .loadingScoop])
        // The model's boxes are left as they were.
        #expect(check.frames[0].predictions.count == 3)
        let detection = try indicator("detection", ServiceLevelLog(file: file))
        #expect(detection.value == "75%")
        #expect(detection.verdict == .missed)
        #expect(try indicator("states", ServiceLevelLog(file: file)).value == "33.3%")

        let coco = try #require(JSONSerialization.jsonObject(with: try check.coco()) as? [String: Any])
        let images = try #require(coco["images"] as? [[String: Any]])
        #expect(images.count == 2)
        #expect(images[0]["file_name"] as? String == "rec-1_f000025.jpg")
        #expect((coco["annotations"] as? [[String: Any]])?.count == 3)
        let detections = try #require(coco["detections"] as? [[String: Any]])
        #expect(detections.count == 3)
        #expect(detections.contains { $0["tracker_filled"] as? Bool == true })
        #expect((coco["categories"] as? [[String: Any]])?.map { $0["name"] as? String } == ["excavator", "dumptruck"])

        // The app's scores travel with the labels.
        let scores = try #require(coco["scores"] as? [String: Any])
        #expect(scores["frames"] as? Int == 2 && scores["labelled_boxes"] as? Int == 3 && scores["model_boxes"] as? Int == 2)
        let detectionScores = try #require(scores["detection"] as? [String: Any])
        #expect(detectionScores["map50"] as? Double == 0.75)
        #expect((detectionScores["by_class"] as? [String: Double]) == ["excavator": 1, "dumptruck": 0.5])
        #expect(detectionScores["met"] as? Bool == false)
        let stateScores = try #require(scores["state_classification"] as? [String: Any])
        #expect(stateScores["macro_f1"] as? Double == 0.3333)
        #expect((stateScores["by_class"] as? [String: Double])?["dumptruck/queuing_idle"] == 1)
        #expect((scores["state_detection"] as? [String: Any])?["map50"] as? Double == 0.3333)

        // Finishing sent the same document to the backend.
        let sent = try #require(ModelCheckBackend.received(host).first)
        #expect(ModelCheckBackend.received(host).count == 1)
        #expect(sent.method == "POST" && sent.path == "/api/v1/model-check")
        let body = try #require(JSONSerialization.jsonObject(with: sent.body) as? [String: Any])
        #expect((body["info"] as? [String: Any])?["check_id"] as? String == check.id.uuidString)
        #expect((body["scores"] as? [String: Any])?["frames"] as? Int == 2)
        #expect(check.sentAt != nil && check.sendError == nil)
    }

    @MainActor
    @Test func aCheckTheBackendRefusedCanBeSentAgain() async throws {
        let host = "refused.test"
        ModelCheckBackend.reset(host, status: 405, body: #"{"error":"Method Not Allowed","allowed":["GET","OPTIONS"]}"#)
        let (log, file) = tempLog()
        var frame = frame(1, predictions: [], truth: [box(.dumptruck, r(0, 0), .spotting)])
        frame.confirmed = true
        log.saveCheck(ModelCheck(id: UUID(), startedAt: Date(), frames: [frame]))
        let dir = file.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let state = ModelCheckState(log: log, network: stubbedNetwork(host: host), videoStore: LocalVideoStore(directory: dir),
                                    boxTracks: BoxTrackStore(network: NetworkManager(), directory: dir))
        state.show(state.checks.first?.id)
        await state.finish()

        var check = try #require(ServiceLevelLog(file: file).snapshot().checks.first)
        // Finished and scored all the same; only the sending failed.
        #expect(check.finishedAt != nil && check.sentAt == nil)
        #expect(check.sendError == "HTTP 405: Method Not Allowed")

        ModelCheckBackend.reset(host, status: 200, body: "")
        await state.send(try #require(state.open))
        check = try #require(ServiceLevelLog(file: file).snapshot().checks.first)
        #expect(check.sentAt != nil && check.sendError == nil)
        #expect(ModelCheckBackend.received(host).count == 1)
    }

    @Test func anOlderLogWithYesOrNoChecksStillLoads() throws {
        let (_, file) = tempLog()
        let old = """
        {"sessions":[{"id":"2B1A4C9E-1111-4D2B-9C3A-000000000001","startedAt":"2026-11-25T01:00:00Z","endedAt":"2026-11-25T02:00:00Z","crashed":false,"hangs":0,"longestHangMs":0}],
         "checks":[{"id":"2B1A4C9E-1111-4D2B-9C3A-000000000002","startedAt":"2026-11-25T01:00:00Z","items":[]}]}
        """
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(old.utf8).write(to: file)
        let snapshot = ServiceLevelLog(file: file, now: ISO8601DateFormatter().date(from: "2026-11-26T00:00:00Z")!).snapshot()
        #expect(snapshot.sessions.count == 1)
        #expect(snapshot.checks.isEmpty)
    }
}

/// A seeded random number generator, so a test's random pick is the same every run.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// Answers every request with an empty 200.
final class MeterStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

/// A stand-in for the backend's `POST /model-check`, one per host so tests running at once don't mix: keeps what it
/// was sent and answers with a set status.
final class ModelCheckBackend: URLProtocol {
    struct Request { let method: String; let path: String; let body: Data }
    private struct Host { var received: [Request] = []; var status = 201; var reply = Data("{}".utf8) }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: [String: Host] = [:]

    static func reset(_ host: String, status: Int, body: String = "{}") {
        lock.withLock { hosts[host] = Host(received: [], status: status, reply: Data(body.utf8)) }
    }

    static func received(_ host: String) -> [Request] {
        lock.withLock { hosts[host]?.received ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        let host = request.url?.host ?? ""
        let answer: Host = Self.lock.withLock {
            Self.hosts[host, default: Host()].received.append(.init(method: request.httpMethod ?? "", path: request.url?.path ?? "", body: body))
            return Self.hosts[host]!
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.reply)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
