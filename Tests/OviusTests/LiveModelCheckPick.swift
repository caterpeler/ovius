import Foundation
import Testing
@testable import Ovius

/// Picks a real model check from the videos on this Mac into the log file `OVIUS_PICK_OUT` (reads the backend only).
struct LiveModelCheckPick {
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OVIUS_PICK_OUT"] != nil))
    func pickFromThisMac() async throws {
        let out = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OVIUS_PICK_OUT"]!)
        let state = ModelCheckState(log: ServiceLevelLog(file: out), network: NetworkManager())
        state.frameCount = Int(ProcessInfo.processInfo.environment["OVIUS_PICK_FRAMES"] ?? "") ?? 100
        await state.pick()
        #expect(state.pickError == nil, "\(state.pickError ?? "")")
        let check = try #require(state.open)
        for frame in check.frames {
            print("PICKED \(frame.recordingId) t=\(frame.t) " + frame.predictions.map { "\($0.label ?? "?")=\($0.state?.rawValue ?? "-")\($0.hidden ? "(tracker)" : "")" }.joined(separator: " "))
        }
    }
}

/// Exports the first model check in the log file `OVIUS_EXPORT_FROM` to the folder `OVIUS_EXPORT_TO`, frame images
/// included (they come from the videos on this Mac).
struct LiveModelCheckExport {
    @MainActor
    @Test(.enabled(if: ProcessInfo.processInfo.environment["OVIUS_EXPORT_FROM"] != nil))
    func exportCheck() async throws {
        let env = ProcessInfo.processInfo.environment
        let log = ServiceLevelLog(file: URL(fileURLWithPath: env["OVIUS_EXPORT_FROM"]!))
        let check = try #require(log.snapshot().checks.first)
        let state = ModelCheckState(log: log, network: NetworkManager())
        await state.export(check, to: URL(fileURLWithPath: env["OVIUS_EXPORT_TO"]!, isDirectory: true))
        print("EXPORT \(state.exportMessage ?? "")")
        let score = ModelScore.score(check)
        print("SCORE frames \(score.frames) truth \(score.truthBoxes) model \(score.predictedBoxes)")
        print("SCORE detection mAP50 \(score.detectionMAP50.map { String($0) } ?? "-") per class \(score.detectionAP.map { "\($0.key.rawValue)=\($0.value)" })")
        print("SCORE state F1 \(score.stateMacroF1.map { String($0) } ?? "-") \(score.stateF1.map { "\($0.key.title)=\($0.value)" })")
        print("SCORE state mAP50 \(score.stateMAP50.map { String($0) } ?? "-") \(score.stateAP.map { "\($0.key.title)=\($0.value)" })")
    }
}
