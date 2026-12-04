import CoreGraphics
import Foundation

/// A model check: frames sampled at random from the videos on this Mac, each shown with the model's boxes for a person
/// to correct (move, resize, delete, draw, and set each box's class and state). The corrected boxes are the ground
/// truth the model's boxes are scored against: mAP50 for object detection, and mAP50 and macro F1 for states.
public struct ModelCheck: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public var finishedAt: Date?
    public var frames: [Frame]
    /// When the finished check reached the backend (`POST /model-check`); nil until it has.
    public var sentAt: Date?
    /// Why the last attempt to send it failed.
    public var sendError: String?

    /// The machines the model detects. Bulldozers were dropped from training, so they're neither shown nor scored.
    public enum MachineClass: String, Codable, Sendable, CaseIterable, Hashable {
        case excavator, dumptruck

        /// The class of a box-track row (`dumptruck`, `excavator`…), or nil for any other.
        public init?(boxClass: String) {
            switch boxClass.lowercased() {
            case "dumptruck", "dump_truck", "truck": self = .dumptruck
            case "excavator": self = .excavator
            default: return nil
            }
        }

        public var title: String {
            switch self {
            case .excavator: "Excavator"
            case .dumptruck: "Truck"
            }
        }

        /// The states the pipeline gives this class.
        public var states: [MachineState] {
            switch self {
            case .excavator: [.loadingScoop, .facePrep, .idle]
            case .dumptruck: [.queuingIdle, .spotting, .beingLoaded, .departing, .idle]
            }
        }
    }

    /// A machine's box in one frame, in the video's pixels: one the model drew, or one a person confirmed or drew.
    public struct Box: Codable, Sendable, Equatable, Identifiable {
        public var id = UUID()
        public var cls: MachineClass
        public var x1: Double
        public var y1: Double
        public var x2: Double
        public var y2: Double
        public var state: MachineState?
        /// The detector's confidence; the model's boxes only.
        public var confidence: Double?
        /// The confidence of the state segment the state came from; the model's boxes only.
        public var stateConfidence: Double?
        /// The machine's label in the cycle and segment tables (`T3`); the model's boxes only.
        public var label: String?
        /// Lost by the detector and carried along by the tracker.
        public var hidden = false

        public init(cls: MachineClass, rect: CGRect, state: MachineState? = nil, confidence: Double? = nil,
                    stateConfidence: Double? = nil, label: String? = nil, hidden: Bool = false) {
            self.cls = cls
            x1 = rect.minX
            y1 = rect.minY
            x2 = rect.maxX
            y2 = rect.maxY
            self.state = state
            self.confidence = confidence
            self.stateConfidence = stateConfidence
            self.label = label
            self.hidden = hidden
        }

        public var rect: CGRect {
            get { CGRect(x: x1, y: y1, width: x2 - x1, height: y2 - y1) }
            set { x1 = newValue.minX; y1 = newValue.minY; x2 = newValue.maxX; y2 = newValue.maxY }
        }

        /// Only the class and corners are required, so boxes written by other tools read too.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
            cls = try c.decode(MachineClass.self, forKey: .cls)
            x1 = try c.decode(Double.self, forKey: .x1)
            y1 = try c.decode(Double.self, forKey: .y1)
            x2 = try c.decode(Double.self, forKey: .x2)
            y2 = try c.decode(Double.self, forKey: .y2)
            state = try c.decodeIfPresent(MachineState.self, forKey: .state)
            confidence = try c.decodeIfPresent(Double.self, forKey: .confidence)
            stateConfidence = try c.decodeIfPresent(Double.self, forKey: .stateConfidence)
            label = try c.decodeIfPresent(String.self, forKey: .label)
            hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        }
    }

    public struct Frame: Codable, Sendable, Identifiable, Equatable {
        public let recordingId: String
        public let camera: String
        public let place: String
        /// Seconds into the recording, as in the box-track file.
        public let t: Double
        public let fps: Double
        /// The video's size in pixels, which the boxes are in.
        public let width: Double
        public let height: Double
        /// The model's boxes, tracker-carried ones included.
        public let predictions: [Box]
        /// The boxes as a person corrected them; starts as a copy of the model's.
        public var truth: [Box]?
        /// The person finished this frame: `truth` is its ground truth.
        public var confirmed = false
        /// The person left it out (camera moving, frame unreadable…).
        public var skipped = false

        public init(recordingId: String, camera: String, place: String, t: Double, fps: Double, width: Double, height: Double,
                    predictions: [Box], truth: [Box]? = nil, confirmed: Bool = false, skipped: Bool = false) {
            self.recordingId = recordingId
            self.camera = camera
            self.place = place
            self.t = t
            self.fps = fps
            self.width = width
            self.height = height
            self.predictions = predictions
            self.truth = truth
            self.confirmed = confirmed
            self.skipped = skipped
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.init(recordingId: try c.decode(String.self, forKey: .recordingId),
                      camera: try c.decodeIfPresent(String.self, forKey: .camera) ?? "",
                      place: try c.decodeIfPresent(String.self, forKey: .place) ?? "",
                      t: try c.decode(Double.self, forKey: .t),
                      fps: try c.decodeIfPresent(Double.self, forKey: .fps) ?? 25,
                      width: try c.decode(Double.self, forKey: .width),
                      height: try c.decode(Double.self, forKey: .height),
                      predictions: try c.decodeIfPresent([Box].self, forKey: .predictions) ?? [],
                      truth: try c.decodeIfPresent([Box].self, forKey: .truth),
                      confirmed: try c.decodeIfPresent(Bool.self, forKey: .confirmed) ?? false,
                      skipped: try c.decodeIfPresent(Bool.self, forKey: .skipped) ?? false)
        }

        public var id: String { "\(recordingId)@\(t)" }
        public var isDone: Bool { confirmed || skipped }
        /// The frame number in the video.
        public var frameNumber: Int { Int((t * fps).rounded()) }
    }

    public var done: Int { frames.filter(\.isDone).count }
    /// The frames that count: confirmed and not skipped.
    public var labelled: [Frame] { frames.filter { $0.confirmed && !$0.skipped } }
}

// MARK: - Scoring

/// The model's boxes scored against the corrected ones, the way the detection benchmark scores them: boxes match at
/// IoU ≥ 0.5 within their class, the highest scores first, and AP is the 1,000-point interpolated area under the
/// precision–recall curve. Only the model's own boxes count unless `includeTrackerBoxes`: boxes the tracker carried
/// through a gap are tracking, not detection.
public enum ModelScore {
    public static let iouThreshold = 0.5

    /// A machine class and one of its states: the classes state mAP50 and F1 are worked out over.
    public struct StateClass: Hashable, Sendable, Comparable {
        public let cls: ModelCheck.MachineClass
        public let state: MachineState

        public var title: String { "\(cls.title) · \(state.title)" }

        public static func < (a: StateClass, b: StateClass) -> Bool {
            (a.cls.rawValue, a.state.rawValue) < (b.cls.rawValue, b.state.rawValue)
        }
    }

    public struct Result: Sendable, Equatable {
        public var frames = 0
        public var truthBoxes = 0
        public var predictedBoxes = 0
        /// AP50 of each class with at least one true box.
        public var detectionAP: [ModelCheck.MachineClass: Double] = [:]
        /// AP50 of each class-and-state with at least one true box, a box's state having to match too.
        public var stateAP: [StateClass: Double] = [:]
        /// F1 of each class-and-state, over the true boxes the model found (IoU ≥ 0.5): how well it names the state
        /// of a machine it has detected.
        public var stateF1: [StateClass: Double] = [:]

        public var detectionMAP50: Double? { mean(detectionAP.values) }
        public var stateMAP50: Double? { mean(stateAP.values) }
        public var stateMacroF1: Double? { mean(stateF1.values) }

        private func mean<C: Collection>(_ values: C) -> Double? where C.Element == Double {
            values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
        }
    }

    public static func score(_ check: ModelCheck, includeTrackerBoxes: Bool = false) -> Result {
        score(frames: check.labelled, includeTrackerBoxes: includeTrackerBoxes)
    }

    public static func score(frames: [ModelCheck.Frame], includeTrackerBoxes: Bool = false) -> Result {
        let truth = frames.map { $0.truth ?? [] }
        let predicted = frames.map { $0.predictions.filter { includeTrackerBoxes || !$0.hidden } }
        var r = Result()
        r.frames = frames.count
        r.truthBoxes = truth.reduce(0) { $0 + $1.count }
        r.predictedBoxes = predicted.reduce(0) { $0 + $1.count }

        for cls in ModelCheck.MachineClass.allCases {
            r.detectionAP[cls] = averagePrecision(
                predictions: predicted.enumerated().flatMap { f, boxes in
                    boxes.filter { $0.cls == cls }.map { (f, $0.rect, $0.confidence ?? 1) }
                },
                truth: truth.map { $0.filter { $0.cls == cls }.map(\.rect) }
            )
        }

        let stateClasses = Set(truth.joined().compactMap(stateClass)).union(predicted.joined().compactMap(stateClass))
        for sc in stateClasses {
            r.stateAP[sc] = averagePrecision(
                predictions: predicted.enumerated().flatMap { f, boxes in
                    boxes.filter { stateClass($0) == sc }.map { (f, $0.rect, ($0.confidence ?? 1) * ($0.stateConfidence ?? 1)) }
                },
                truth: truth.map { $0.filter { stateClass($0) == sc }.map(\.rect) }
            )
        }

        // States of the machines the model found: each true box paired with its best-overlapping model box.
        var counts: [StateClass: (tp: Int, fp: Int, fn: Int)] = [:]
        for f in frames.indices {
            for (t, p) in pairs(truth[f], predicted[f]) {
                guard let trueState = t.state else { continue }
                let want = StateClass(cls: t.cls, state: trueState)
                if p.state == trueState {
                    counts[want, default: (0, 0, 0)].tp += 1
                } else {
                    counts[want, default: (0, 0, 0)].fn += 1
                    if let s = p.state { counts[StateClass(cls: p.cls, state: s), default: (0, 0, 0)].fp += 1 }
                }
            }
        }
        for (sc, c) in counts where 2 * c.tp + c.fp + c.fn > 0 {
            r.stateF1[sc] = Double(2 * c.tp) / Double(2 * c.tp + c.fp + c.fn)
        }
        return r
    }

    private static func stateClass(_ box: ModelCheck.Box) -> StateClass? {
        box.state.map { StateClass(cls: box.cls, state: $0) }
    }

    /// One-to-one pairs of true and model boxes of the same class overlapping at IoU ≥ 0.5, the largest overlaps first.
    static func pairs(_ truth: [ModelCheck.Box], _ predicted: [ModelCheck.Box]) -> [(ModelCheck.Box, ModelCheck.Box)] {
        var candidates: [(iou: Double, t: Int, p: Int)] = []
        for (i, t) in truth.enumerated() {
            for (j, p) in predicted.enumerated() where p.cls == t.cls {
                let overlap = iou(t.rect, p.rect)
                if overlap >= iouThreshold { candidates.append((overlap, i, j)) }
            }
        }
        var usedT = Set<Int>(), usedP = Set<Int>(), out: [(ModelCheck.Box, ModelCheck.Box)] = []
        for c in candidates.sorted(by: { $0.iou > $1.iou }) where !usedT.contains(c.t) && !usedP.contains(c.p) {
            usedT.insert(c.t)
            usedP.insert(c.p)
            out.append((truth[c.t], predicted[c.p]))
        }
        return out
    }

    /// AP at IoU 0.5 of one class: `predictions` are (frame index, box, score), `truth` the true boxes of each frame.
    /// Nil when the class has no true box, as AP is then undefined.
    static func averagePrecision(predictions: [(frame: Int, rect: CGRect, score: Double)], truth: [[CGRect]]) -> Double? {
        let total = truth.reduce(0) { $0 + $1.count }
        guard total > 0 else { return nil }
        var matched = truth.map { Array(repeating: false, count: $0.count) }
        var tp = 0, fp = 0
        var curve: [(recall: Double, precision: Double)] = []
        for p in predictions.sorted(by: { $0.score > $1.score }) {
            let candidates = p.frame < truth.count ? truth[p.frame] : []
            var best = -1, bestIoU = iouThreshold
            for (i, t) in candidates.enumerated() where !matched[p.frame][i] {
                let overlap = iou(p.rect, t)
                if overlap >= bestIoU { best = i; bestIoU = overlap }
            }
            if best >= 0 {
                matched[p.frame][best] = true
                tp += 1
            } else {
                fp += 1
            }
            curve.append((Double(tp) / Double(total), Double(tp) / Double(tp + fp)))
        }
        // The precision envelope: at each recall, the best precision at that recall or beyond.
        var envelope = curve
        for i in stride(from: envelope.count - 2, through: 0, by: -1) {
            envelope[i].precision = max(envelope[i].precision, envelope[i + 1].precision)
        }
        let points = 1_000
        var sum = 0.0, k = 0
        for n in 0..<points {
            let r = Double(n) / Double(points - 1)
            while k < envelope.count && envelope[k].recall < r { k += 1 }
            if k < envelope.count { sum += envelope[k].precision }
        }
        return sum / Double(points)
    }

    static func iou(_ a: CGRect, _ b: CGRect) -> Double {
        let inter = a.intersection(b)
        guard !inter.isNull, inter.width > 0, inter.height > 0 else { return 0 }
        let i = Double(inter.width * inter.height)
        let u = Double(a.width * a.height + b.width * b.height) - i
        return u > 0 ? i / u : 0
    }
}

// MARK: - Picking frames

extension ModelCheck {
    /// A recording to pick frames from: its boxes, its machines' state segments, and its video's size.
    public struct Source: Sendable {
        public let recordingId: String
        public let camera: String
        public let place: String
        public let fps: Double
        public let width: Double
        public let height: Double
        public let boxes: ActivityBoxes
        public let segments: [StateSegmentDTO]

        public init(recordingId: String, camera: String, place: String, fps: Double, width: Double, height: Double,
                    boxes: ActivityBoxes, segments: [StateSegmentDTO]) {
            self.recordingId = recordingId
            self.camera = camera
            self.place = place
            self.fps = fps
            self.width = width
            self.height = height
            self.boxes = boxes
            self.segments = segments
        }
    }

    /// Up to `count` sampled frames drawn at random from all the recordings' frames, at least `minGap` seconds apart
    /// within a recording so neighbouring frames don't count twice, ordered by recording and time. Each comes with the
    /// model's excavator and truck boxes, each with the state its machine's segment gives it then.
    public static func pickFrames<R: RandomNumberGenerator>(from sources: [Source], count: Int, minGap: Double = 2,
                                                             using rng: inout R) -> [Frame] {
        let pool = sources.indices.flatMap { s in sources[s].boxes.frames.indices.map { (s, $0) } }
        var chosen: [(source: Int, frame: Int)] = []
        for (s, f) in pool.shuffled(using: &rng) {
            guard chosen.count < count else { break }
            let t = sources[s].boxes.frames[f].t
            if chosen.contains(where: { $0.source == s && abs(sources[s].boxes.frames[$0.frame].t - t) < minGap }) { continue }
            chosen.append((s, f))
        }
        return chosen
            .sorted { (sources[$0.source].recordingId, sources[$0.source].boxes.frames[$0.frame].t)
                    < (sources[$1.source].recordingId, sources[$1.source].boxes.frames[$1.frame].t) }
            .map { s, f in
                let src = sources[s]
                let (t, tracked) = src.boxes.frames[f]
                let boxes = tracked.compactMap { b -> Box? in
                    guard let cls = MachineClass(boxClass: b.cls) else { return nil }
                    let segment = b.machineLabel.flatMap { src.segments.segment(of: $0, at: t) }
                    return Box(cls: cls, rect: b.rect, state: segment?.typedState, confidence: b.confidence,
                               stateConfidence: segment?.confidence, label: b.machineLabel, hidden: b.hidden)
                }
                return Frame(recordingId: src.recordingId, camera: src.camera, place: src.place, t: t, fps: src.fps,
                             width: src.width, height: src.height, predictions: boxes)
            }
    }
}

// MARK: - Export

extension ModelCheck.Frame {
    /// The frame's image file in an export: `<recording_id>_f<frame number>.jpg`.
    public var imageFileName: String { "\(recordingId)_f\(String(format: "%06d", frameNumber)).jpg" }
}

extension ModelCheck {
    /// The labelled frames in COCO form, for scoring with standard tools (e.g. faster-coco-eval): `images`, the
    /// corrected boxes as `annotations`, and the model's boxes as `detections` (COCO results). Every box also carries
    /// its machine state, and every image the recording and time it was taken from. `scores` holds the app's own
    /// scores of the same boxes. This is also the body sent to `POST /model-check`.
    public func coco() throws -> Data {
        let categories = MachineClass.allCases.enumerated().map { ($1, $0 + 1) }
        let categoryId = Dictionary(uniqueKeysWithValues: categories)
        var images: [[String: Any]] = []
        var annotations: [[String: Any]] = []
        var detections: [[String: Any]] = []
        func bbox(_ b: Box) -> [Double] { [b.x1, b.y1, b.x2 - b.x1, b.y2 - b.y1].map { ($0 * 100).rounded() / 100 } }
        for (n, frame) in labelled.enumerated() {
            let imageId = n + 1
            images.append(["id": imageId, "file_name": frame.imageFileName, "width": Int(frame.width), "height": Int(frame.height),
                           "recording_id": frame.recordingId, "camera_id": frame.camera, "t": frame.t, "frame": frame.frameNumber])
            for b in frame.truth ?? [] {
                let box = bbox(b)
                annotations.append(["id": annotations.count + 1, "image_id": imageId, "category_id": categoryId[b.cls]!,
                                    "bbox": box, "area": box[2] * box[3], "iscrowd": 0,
                                    "state": b.state?.rawValue ?? NSNull()])
            }
            for b in frame.predictions {
                detections.append(["image_id": imageId, "category_id": categoryId[b.cls]!, "bbox": bbox(b),
                                   "score": b.confidence ?? 1, "state": b.state?.rawValue ?? NSNull(),
                                   "state_score": b.stateConfidence ?? NSNull(), "track": b.label ?? NSNull(),
                                   "tracker_filled": b.hidden])
            }
        }
        let iso = ISO8601DateFormatter()
        let doc: [String: Any] = [
            "info": ["description": "OVIUS model check", "check_id": id.uuidString,
                     "date_created": iso.string(from: finishedAt ?? startedAt),
                     "started_at": iso.string(from: startedAt),
                     "finished_at": finishedAt.map(iso.string(from:)) ?? NSNull(),
                     "frames_picked": frames.count,
                     "frames_skipped": frames.filter(\.skipped).count,
                     "note": "annotations are the boxes as a reviewer corrected them; detections are the deployed pipeline's boxes (confidence ≥ 0.55; tracker_filled ones were carried through a gap by the tracker)."],
            "categories": categories.map { ["id": $1, "name": $0.rawValue] },
            "images": images,
            "annotations": annotations,
            "detections": detections,
            "scores": scoresDocument(),
        ]
        return try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted, .sortedKeys])
    }

    /// The app's scores, as on the Targets page: each figure, its parts, its target and whether it's met.
    func scoresDocument() -> [String: Any] {
        let score = ModelScore.score(self)
        func round4(_ v: Double) -> Double { (v * 10_000).rounded() / 10_000 }
        func figure(_ name: String, _ value: Double?, _ parts: [String: Double], target: Double) -> [String: Any] {
            [name: value.map(round4) ?? NSNull(), "by_class": parts.mapValues(round4), "target": target,
             "met": value.map { $0 >= target } ?? NSNull()]
        }
        func key(_ sc: ModelScore.StateClass) -> String { "\(sc.cls.rawValue)/\(sc.state.rawValue)" }
        return [
            "iou_threshold": ModelScore.iouThreshold,
            "ap_interpolation_points": 1_000,
            "tracker_boxes_counted": false,
            "frames": score.frames,
            "labelled_boxes": score.truthBoxes,
            "model_boxes": score.predictedBoxes,
            "detection": figure("map50", score.detectionMAP50,
                                Dictionary(uniqueKeysWithValues: score.detectionAP.map { ($0.key.rawValue, $0.value) }),
                                target: ServiceLevels.detectionTarget),
            "state_classification": figure("macro_f1", score.stateMacroF1,
                                           Dictionary(uniqueKeysWithValues: score.stateF1.map { (key($0.key), $0.value) }),
                                           target: ServiceLevels.statesTarget),
            "state_detection": figure("map50", score.stateMAP50,
                                      Dictionary(uniqueKeysWithValues: score.stateAP.map { (key($0.key), $0.value) }),
                                      target: ServiceLevels.statesTarget),
        ]
    }
}
