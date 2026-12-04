import Foundation

/// Raw machine state intervals emitted by upstream telemetry into `ovius-state-segment`.
public enum MachineState: String, Codable, Sendable, CaseIterable, Hashable {
    case loadingScoop = "loading_scoop"
    case facePrep = "face_prep"
    case queuingIdle = "queuing_idle"
    case spotting
    case beingLoaded = "being_loaded"
    case departing
    case idle
    case outOfFrame = "out_of_frame"

    /// The state in words, for people.
    public var title: String {
        switch self {
        case .loadingScoop: "Loading"
        case .facePrep: "Face prep"
        case .queuingIdle: "Queuing"
        case .spotting: "Spotting"
        case .beingLoaded: "Being loaded"
        case .departing: "Departing"
        case .idle: "Idle"
        case .outOfFrame: "Out of frame"
        }
    }
}

public extension Array where Element == StateSegmentDTO {
    /// The machine's state at `time`, from the segment covering that moment.
    func state(of machineId: String, at time: Double) -> MachineState? {
        segment(of: machineId, at: time)?.typedState
    }

    /// The machine's segment covering `time`.
    func segment(of machineId: String, at time: Double) -> StateSegmentDTO? {
        last { $0.machineId == machineId && $0.startS <= time && time < $0.endS }
    }
}

/// Observation status of a `haul_cycle` record (Business Rule 4.2).
public enum CycleStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case complete
    case incomplete
    case inProgress = "in_progress"
    case queuedOnly = "queued_only"
}
