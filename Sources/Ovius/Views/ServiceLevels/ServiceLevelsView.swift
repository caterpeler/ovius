import SwiftUI

/// Every target of the SLI/SLO/SLA specification, grouped as app, backend and model, each with what this Mac has
/// measured and whether that meets it.
struct ServiceLevelsView: View {
    var log: ServiceLevelLog = .shared
    @State private var indicators: [ServiceLevels.Indicator] = []
    @State private var measuredAt = Date()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ov.Space.xl) {
                OvPageHeader("Service levels", details: ["Measured on this Mac", "Last \(ServiceLevels.windowDays) days"]) {
                    OvIconButton("arrow.clockwise", shape: .round, help: "Measure again") { measure() }
                }
                summary
                ForEach(ServiceLevels.Domain.allCases) { domain in
                    domainCard(domain)
                }
                Text("Only what this Mac sees is counted: its own sessions, its own requests, and videos uploaded from it. Server-side latency, other Macs and other uploads are in the backend's CloudWatch logs.")
                    .font(.system(size: 12))
                    .foregroundStyle(Ov.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Ov.Space.page)
            .frame(maxWidth: 980, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Ov.canvas)
        .onAppear(perform: measure)
    }

    private func measure() {
        measuredAt = Date()
        indicators = ServiceLevels.indicators(log.snapshot(), now: measuredAt)
    }

    private var summary: some View {
        HStack(spacing: Ov.Space.m) {
            ForEach(ServiceLevels.Domain.allCases) { domain in
                let mine = indicators.filter { $0.domain == domain }
                let measured = mine.filter { $0.verdict != .noData }
                let missed = measured.filter { $0.verdict == .missed }.count
                VStack(alignment: .leading, spacing: 4) {
                    Text(domain.title).font(.system(size: 12.5)).foregroundStyle(missed > 0 ? Ov.negativeInk : Ov.ink2)
                    Text(measured.isEmpty ? "No data" : "\(measured.count - missed) of \(measured.count) met")
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                    Text(mine.count > measured.count ? "\(mine.count - measured.count) not measured" : "All measured")
                        .font(.system(size: 12))
                        .foregroundStyle(Ov.ink3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .ovCard(missed > 0 ? .plain : .tinted, padding: Ov.Space.l, radius: Ov.Radius.inner)
            }
        }
    }

    private func domainCard(_ domain: ServiceLevels.Domain) -> some View {
        VStack(alignment: .leading, spacing: Ov.Space.m) {
            OvCardHeader(domain.title, subtitle: domain.subtitle) { EmptyView() }
            HStack {
                Text("Indicator").frame(maxWidth: .infinity, alignment: .leading)
                Text("Target").frame(width: 84, alignment: .leading)
                Text("Measured").frame(width: 120, alignment: .trailing)
                Text("").frame(width: 84)
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Ov.ink3)
            VStack(spacing: 0) {
                ForEach(indicators.filter { $0.domain == domain }) { row($0) }
            }
        }
        .ovCard()
    }

    private func row(_ i: ServiceLevels.Indicator) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(i.name).font(.system(size: 13.5, weight: .semibold))
                Text(i.detail).font(.system(size: 12)).foregroundStyle(Ov.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(i.basis).font(.system(size: 11.5).monospacedDigit()).foregroundStyle(Ov.ink3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(i.target)
                .font(.system(size: 13).monospacedDigit())
                .frame(width: 84, alignment: .leading)
            Text(i.value ?? "—")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .foregroundStyle(i.value == nil ? Ov.ink3 : Ov.ink)
                .frame(width: 120, alignment: .trailing)
            verdict(i.verdict)
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.vertical, Ov.Space.m)
        .overlay(alignment: .top) { Rectangle().fill(Ov.hairline).frame(height: 1) }
    }

    private func verdict(_ v: ServiceLevels.Verdict) -> some View {
        switch v {
        case .met: FleetChip(text: "Met", ink: Ov.positiveInk, fill: Ov.positiveBg)
        case .missed: FleetChip(text: "Missed", ink: Ov.negativeInk, fill: Ov.negativeBg)
        case .noData: FleetChip(text: "No data")
        }
    }
}
