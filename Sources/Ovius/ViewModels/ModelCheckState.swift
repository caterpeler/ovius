import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers

/// The model check: frames picked at random from the recordings whose videos are on this Mac, each shown with the
/// model's boxes for a person to correct. Checks are kept in `ServiceLevelLog` after every change, so one can be left
/// and picked up later; the latest finished one gives the model's figures on the Targets page.
@Observable
@MainActor
final class ModelCheckState {
    /// The specification asks for about 100 frames a check.
    static let frameCounts = [25, 50, 100]

    /// Newest first.
    private(set) var checks: [ModelCheck] = []
    /// The check shown; nil shows the start page.
    var openId: UUID?
    /// The frame shown in the open check.
    var index = 0 {
        didSet { selection = nil }
    }
    /// The box selected in the frame shown.
    var selection: UUID?
    /// The class a newly drawn box gets.
    var newBoxClass: ModelCheck.MachineClass = .dumptruck
    var frameCount = 100
    private(set) var picking = false
    private(set) var pickProgress: String?
    var pickError: String?
    private(set) var videosOnMac = 0
    private(set) var exporting = false
    /// A finished check is being sent to the backend.
    private(set) var sending = false
    var exportMessage: String?

    @ObservationIgnored private let log: ServiceLevelLog
    @ObservationIgnored private let network: NetworkManager
    @ObservationIgnored private let videoStore: LocalVideoStore
    @ObservationIgnored private let boxTracks: BoxTrackStore
    @ObservationIgnored let images: FrameImages

    init(log: ServiceLevelLog = .shared, network: NetworkManager = .shared, videoStore: LocalVideoStore = .shared,
         boxTracks: BoxTrackStore = .shared) {
        self.log = log
        self.network = network
        self.videoStore = videoStore
        self.boxTracks = boxTracks
        images = FrameImages(videoStore: videoStore)
        reload()
    }

    var open: ModelCheck? { checks.first { $0.id == openId } }
    var unfinished: ModelCheck? { checks.first { $0.finishedAt == nil } }
    var frame: ModelCheck.Frame? { open.flatMap { $0.frames.indices.contains(index) ? $0.frames[index] : nil } }
    /// The frame's boxes as they stand: the person's, or the model's until the person changes them.
    var boxes: [ModelCheck.Box] { frame.map { $0.truth ?? $0.predictions } ?? [] }

    func reload() {
        checks = log.snapshot().checks.sorted { $0.startedAt > $1.startedAt }
        videosOnMac = videoStore.recordingIds().count
    }

    func show(_ id: UUID?) {
        openId = id
        exportMessage = nil
        // A check is picked up at its first frame not done.
        index = open?.frames.firstIndex { !$0.isDone } ?? 0
    }

    // MARK: Picking

    /// Gets the boxes and states of every recording with a video on this Mac, picks `frameCount` frames at random, and
    /// opens them as a new check.
    func pick() async {
        guard !picking else { return }
        picking = true
        pickError = nil
        defer { picking = false; pickProgress = nil }
        let ids = videoStore.recordingIds()
        videosOnMac = ids.count
        guard !ids.isEmpty else {
            pickError = "There are no videos on this Mac. Upload one, or locate a recording's video from one of its activities."
            return
        }
        do {
            pickProgress = "Finding the recordings…"
            let recordings = try await network.fetchAllRecordings(filters: TelemetryQueryFilters(recordingIds: ids))
                .filter { ids.contains($0.recordingId) }
            var sources: [ModelCheck.Source] = []
            for (k, rec) in recordings.enumerated() {
                pickProgress = "Getting boxes and states, recording \(k + 1) of \(recordings.count)…"
                let boxes = try await boxTracks.boxes(recordingId: rec.recordingId, window: 0...Double.greatestFiniteMagnitude)
                guard boxes.isAvailable, !boxes.frames.isEmpty, let url = videoStore.url(for: rec.recordingId),
                      let size = try? await AVURLAsset(url: url).loadTracks(withMediaType: .video).first?.load(.naturalSize)
                else { continue }
                let segments = try await network.fetchRecordingCyclesAndSegments(recordingId: rec.recordingId, durationS: rec.durationS).segments
                sources.append(.init(recordingId: rec.recordingId, camera: rec.cameraId, place: rec.locationTag, fps: rec.fps,
                                     width: size.width, height: size.height, boxes: boxes, segments: segments))
            }
            var rng = SystemRandomNumberGenerator()
            let frames = ModelCheck.pickFrames(from: sources, count: frameCount, using: &rng)
            guard !frames.isEmpty else {
                pickError = "None of the videos on this Mac has box tracks yet."
                return
            }
            let check = ModelCheck(id: UUID(), startedAt: Date(), frames: frames)
            log.saveCheck(check)
            reload()
            show(check.id)
        } catch {
            pickError = "Couldn't get the frames: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }
    }

    // MARK: Labelling

    /// Replaces the frame's boxes with the person's.
    func setBoxes(_ boxes: [ModelCheck.Box]) {
        change { $0.truth = boxes }
    }

    func updateSelected(_ edit: (inout ModelCheck.Box) -> Void) {
        var boxes = self.boxes
        guard let selection, let i = boxes.firstIndex(where: { $0.id == selection }) else { return }
        edit(&boxes[i])
        // A box the person has looked at is theirs, not the tracker's guess.
        boxes[i].hidden = false
        setBoxes(boxes)
    }

    func deleteSelected() {
        guard let selection else { return }
        setBoxes(boxes.filter { $0.id != selection })
        self.selection = nil
    }

    /// Accepts the frame's boxes as its ground truth and moves to the next frame not done.
    func confirm() {
        change { f in
            f.truth = f.truth ?? f.predictions
            f.confirmed = true
            f.skipped = false
        }
        advance()
    }

    /// Leaves the frame out of the scores (camera moving, frame unreadable…).
    func skip() {
        change { f in
            f.skipped = true
            f.confirmed = false
        }
        advance()
    }

    /// The model's boxes again, dropping the person's changes to this frame.
    func resetFrame() {
        change { f in
            f.truth = nil
            f.confirmed = false
            f.skipped = false
        }
        selection = nil
    }

    private func advance() {
        guard let check = open else { return }
        let after = check.frames.indices.dropFirst(index + 1).first { !check.frames[$0].isDone }
        index = after ?? check.frames.indices.first { !check.frames[$0].isDone } ?? index
    }

    /// Ends the check once every frame is done, so its scores count on the Targets page, and sends it to the backend.
    func finish() async {
        guard var check = open, check.done == check.frames.count else { return }
        check.finishedAt = Date()
        save(check)
        await send(check)
    }

    /// Sends a finished check's labels and scores to `POST /model-check`, keeping when it arrived or why it didn't.
    func send(_ check: ModelCheck) async {
        guard check.finishedAt != nil, !sending else { return }
        sending = true
        defer { sending = false }
        var sent = check
        do {
            try await network.postModelCheck(check)
            sent.sentAt = Date()
            sent.sendError = nil
        } catch {
            sent.sendError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
        // Labels may have changed while it was on its way; only the sending state is taken from this copy.
        var latest = checks.first { $0.id == check.id } ?? sent
        latest.sentAt = sent.sentAt
        latest.sendError = sent.sendError
        save(latest)
    }

    func discard(_ id: UUID) {
        log.removeCheck(id: id)
        if openId == id { openId = nil }
        reload()
    }

    private func change(_ edit: (inout ModelCheck.Frame) -> Void) {
        guard var check = open, check.frames.indices.contains(index) else { return }
        edit(&check.frames[index])
        save(check)
    }

    private func save(_ check: ModelCheck) {
        log.saveCheck(check)
        if let i = checks.firstIndex(where: { $0.id == check.id }) { checks[i] = check }
    }

    // MARK: Export

    /// Writes the check for evaluation elsewhere: `annotations.json` in COCO form (the corrected boxes as annotations,
    /// the model's as detections) and each labelled frame as a JPEG in `images/`.
    func export(_ check: ModelCheck, to folder: URL) async {
        exporting = true
        exportMessage = nil
        defer { exporting = false }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        do {
            let images = folder.appendingPathComponent("images", isDirectory: true)
            try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
            try check.coco().write(to: folder.appendingPathComponent("annotations.json"), options: .atomic)
            var missing = 0
            for frame in check.labelled {
                guard let image = await self.images.image(for: frame),
                      let dest = CGImageDestinationCreateWithURL(images.appendingPathComponent(frame.imageFileName) as CFURL,
                                                                 UTType.jpeg.identifier as CFString, 1, nil) else {
                    missing += 1
                    continue
                }
                CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
                if !CGImageDestinationFinalize(dest) { missing += 1 }
            }
            exportMessage = "Exported \(check.labelled.count - missing) frames to \(folder.lastPathComponent)"
                + (missing > 0 ? ", \(missing) without an image (video not on this Mac)." : ".")
        } catch {
            exportMessage = "Couldn't export: \(error.localizedDescription)"
        }
    }
}

/// Frames taken from the videos on this Mac, exactly at a box-track frame's time, in the video's own pixels (the
/// boxes' coordinates). The last few are kept, so going back and forth doesn't decode them again.
@MainActor
final class FrameImages {
    private let videoStore: LocalVideoStore
    private var cache: [(id: String, image: CGImage)] = []

    init(videoStore: LocalVideoStore) {
        self.videoStore = videoStore
    }

    func image(for frame: ModelCheck.Frame) async -> CGImage? {
        if let hit = cache.first(where: { $0.id == frame.id }) { return hit.image }
        guard let url = videoStore.url(for: frame.recordingId) else { return nil }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        guard let image = try? await generator.image(at: CMTime(seconds: frame.t, preferredTimescale: 600)).image else { return nil }
        cache.append((frame.id, image))
        if cache.count > 6 { cache.removeFirst() }
        return image
    }
}
