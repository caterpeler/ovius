import SwiftUI

/// What the Service levels page shows: every target, or the model check.
enum ServiceLevelsPage: Hashable {
    case targets, modelCheck
}

/// The Service levels list column: the targets, the model check, and every check done on this Mac.
struct ServiceLevelsColumn: View {
    @Binding var page: ServiceLevelsPage
    let modelCheck: ModelCheckState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Ov.Space.s) {
                Text("Service levels")
                    .font(.system(size: 17, weight: .semibold))
                    .tracking(-0.2)
                    .padding(.bottom, Ov.Space.s)
                row("Targets", subtitle: "Every target in the SLA, and where it stands", systemImage: "target",
                    on: page == .targets) { page = .targets }
                row("Model check", subtitle: "Correct the model's boxes on random frames for mAP50",
                    systemImage: "checkmark.circle", on: page == .modelCheck && modelCheck.openId == nil) {
                    page = .modelCheck
                    modelCheck.show(nil)
                }
            }
            .padding(Ov.Space.l)

            if !modelCheck.checks.isEmpty {
                OvSectionLabel("Checks")
                    .padding(.horizontal, Ov.Space.l)
                ScrollView {
                    LazyVStack(spacing: Ov.Space.s) {
                        ForEach(modelCheck.checks) { check in
                            checkCard(check)
                        }
                    }
                    .padding(.horizontal, Ov.Space.l)
                    .padding(.vertical, Ov.Space.s)
                }
            }
            Spacer(minLength: 0)
        }
        .onAppear { modelCheck.reload() }
    }

    private func row(_ title: String, subtitle: String, systemImage: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Ov.Space.m) {
                Image(systemName: systemImage)
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 30, height: 30)
                    .background(on ? Ov.card : Ov.sunken, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 14, weight: on ? .semibold : .medium))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Ov.ink2).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(Ov.Space.s)
            .background(on ? Ov.sage : .clear, in: RoundedRectangle(cornerRadius: Ov.Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func checkCard(_ check: ModelCheck) -> some View {
        let on = page == .modelCheck && modelCheck.openId == check.id
        let n = check.frames.count
        return Button {
            page = .modelCheck
            modelCheck.show(check.id)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(check.startedAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    if check.finishedAt == nil {
                        FleetChip(text: "In progress", ink: Ov.warningInk, fill: Ov.warningBg)
                    } else if check.sentAt == nil {
                        FleetChip(text: "Not sent", ink: Ov.warningInk, fill: Ov.warningBg)
                    }
                }
                Group {
                    if check.finishedAt == nil {
                        Text("\(check.done) of \(n) frames done")
                    } else {
                        let score = ModelScore.score(check)
                        Text("mAP50 \(score.detectionMAP50.map(ServiceLevels.percent) ?? "—") · State F1 \(score.stateMacroF1.map(ServiceLevels.percent) ?? "—")")
                    }
                }
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(Ov.ink2)
            }
            .padding(Ov.Space.m)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? Ov.sage : Ov.card, in: RoundedRectangle(cornerRadius: Ov.Radius.inner, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Ov.Radius.inner, style: .continuous)
                .strokeBorder(on ? Ov.sageStrong : Ov.hairline, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
