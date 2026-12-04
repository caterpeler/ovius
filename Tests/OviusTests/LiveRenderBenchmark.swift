import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Ovius

/// The "Local Compute & Render" SLA (≤ 500 ms): each page, its data already fetched, worked out and drawn off-screen
/// at a window's size, timed from the moment its data is handed over. Run with `OVIUS_RENDER_BENCH=1`, ideally in
/// release (`swift test -c release -Xswiftc -enable-testing --filter LiveRenderBenchmark`).
@MainActor
struct LiveRenderBenchmark {
    private static let runs = 5

    /// Milliseconds to build `make()` (its compute) and render it once.
    private func time(_ make: () -> some View) -> Double {
        let start = DispatchTime.now()
        let renderer = ImageRenderer(content: make().frame(width: 1180, height: 900))
        renderer.scale = 2
        _ = renderer.nsImage
        return Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
    }

    private func report(_ name: String, _ make: () -> some View) -> Double {
        let samples = (0..<Self.runs).map { _ in time(make) }
        let first = samples[0], rest = samples.dropFirst().sorted()
        print(String(format: "RENDER %-34@ first %7.1f ms   median after %7.1f ms   max %7.1f ms",
                     name as NSString, first, rest[rest.count / 2], samples.max()!))
        return samples.max()!
    }

    private func dashboard(_ recordings: Int, inspected: Bool = false) -> some View {
        let state = FleetDashboardState()
        state.targetsSource = { FleetSnapshot.sampleTargets }
        state.clusterNameSource = { "Open-Pit Site" }
        state.show(Array(FleetSampleData.recordings.prefix(recordings)), pooled: nil)
        if inspected, let rec = state.single,
           let cycle = FleetAnalysis.judge(rec.cycles, targets: state.targets).first(where: \.isFlagged)?.cycle {
            return AnyView(FleetCycleInspector(cycle: cycle, recording: rec, state: state, scrolls: false))
        }
        return AnyView(FleetSamplePreview(state: state, scrolls: false))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["OVIUS_RENDER_BENCH"] != nil))
    func everyPageRendersWithinTheSLA() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ovius-render-bench-\(UUID().uuidString)")
        let log = ServiceLevelLog(file: dir.appendingPathComponent("ServiceLevels.json"))
        for _ in 0..<40 { log.beginSession() }
        for _ in 0..<200 { log.recordCall(.read, status: 200, latencyMs: 600) }
        let db = DatabaseManager(inMemory: true)
        let clusters = ClustersViewModel(databaseManager: db)
        clusters.reload()

        var worst = 0.0
        worst = max(worst, report("Dashboard, 1 recording") { dashboard(1) })
        worst = max(worst, report("Dashboard, 7 recordings") { dashboard(7) })
        worst = max(worst, report("Cycle inspector") { dashboard(1, inspected: true) })
        worst = max(worst, report("Clusters & Sections") { ClustersView(viewModel: clusters) })
        worst = max(worst, report("Uploads") { UploadDetailView(state: UploadsState.sample(), clustersViewModel: clusters) })
        worst = max(worst, report("Service levels: targets") { ServiceLevelsView(log: log) })
        worst = max(worst, report("Service levels: model check") {
            ModelCheckView(state: ModelCheckState(log: log, network: NetworkManager(),
                                                  videoStore: LocalVideoStore(directory: dir), boxTracks: BoxTrackStore(network: NetworkManager(), directory: dir)))
        })
        worst = max(worst, report("Settings") { SettingsView(viewModel: SettingsViewModel()) })
        print(String(format: "RENDER worst %.1f ms (target ≤ 500 ms)", worst))
        #expect(worst <= 500)
    }
}
