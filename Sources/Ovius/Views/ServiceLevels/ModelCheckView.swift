import AppKit
import SwiftUI

/// The model check: a start page that picks the frames, then each frame with the model's boxes for a person to
/// correct, and the scores against the corrected boxes.
struct ModelCheckView: View {
    @Bindable var state: ModelCheckState
    @State private var confirmingDiscard = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ov.Space.xl) {
                if let check = state.open {
                    checkPage(check)
                } else {
                    startPage
                }
            }
            .padding(Ov.Space.page)
            .frame(maxWidth: 1000, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Ov.canvas)
    }

    // MARK: Start

    private var startPage: some View {
        VStack(alignment: .leading, spacing: Ov.Space.xl) {
            OvPageHeader("Model check", details: ["\(state.videosOnMac) video\(state.videosOnMac == 1 ? "" : "s") on this Mac"])
            VStack(alignment: .leading, spacing: Ov.Space.m) {
                OvCardHeader("How it works") { EmptyView() }
                step(1, "Frames are picked at random from the recordings whose videos are on this Mac, at least 2 seconds apart.")
                step(2, "Each frame shows the model's truck and excavator boxes, each labelled with the state the model gave it.")
                step(3, "Correct them: move or resize a box, delete one on something that isn't a machine, draw one around a machine the model missed, and set each box's class and state. Then confirm the frame.")
                step(4, "The model's boxes are scored against yours: mAP50 for detection, macro F1 and mAP50 for states, against 85% on the Targets page.")
                HStack(spacing: Ov.Space.m) {
                    Text("Frames").font(.system(size: 13)).foregroundStyle(Ov.ink2)
                    OvSegmentedControl(selection: $state.frameCount, options: ModelCheckState.frameCounts.map { ($0, "\($0)") })
                        .fixedSize()
                    Text("The specification asks for about 100.").font(.system(size: 12)).foregroundStyle(Ov.ink3)
                }
                .padding(.top, Ov.Space.s)
                HStack(spacing: Ov.Space.m) {
                    if let unfinished = state.unfinished {
                        Button("Continue the check from \(unfinished.startedAt.formatted(date: .abbreviated, time: .omitted))") {
                            state.show(unfinished.id)
                        }
                        .buttonStyle(.ovPrimary)
                    }
                    Button(action: { Task { await state.pick() } }) {
                        if state.picking {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Pick \(state.frameCount) frames", systemImage: "shuffle")
                        }
                    }
                    .buttonStyle(state.unfinished == nil ? .ovPrimary : .ovSecondary)
                    .disabled(state.picking || state.videosOnMac == 0)
                    if let progress = state.pickProgress {
                        Text(progress).font(.system(size: 12.5)).foregroundStyle(Ov.ink2)
                    }
                }
                if let error = state.pickError {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Ov.negativeInk)
                } else if state.videosOnMac == 0 {
                    Text("There are no videos on this Mac yet. Videos uploaded from here are kept automatically.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Ov.ink2)
                }
            }
            .ovCard()
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Ov.Space.m) {
            Text("\(n)")
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .frame(width: 22, height: 22)
                .background(Ov.sunken, in: Circle())
            Text(text).font(.system(size: 13)).foregroundStyle(Ov.ink2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Check

    private func checkPage(_ check: ModelCheck) -> some View {
        let index = min(state.index, check.frames.count - 1)
        let frame = check.frames[index]
        return VStack(alignment: .leading, spacing: Ov.Space.l) {
            OvPageHeader("Model check", details: [check.startedAt.formatted(date: .abbreviated, time: .shortened),
                                                  "\(check.done) of \(check.frames.count) frames done"]) {
                if !check.labelled.isEmpty {
                    Button(action: { chooseExportFolder(check) }) {
                        if state.exporting { ProgressView().controlSize(.small) } else { Label("Export…", systemImage: "square.and.arrow.up") }
                    }
                    .buttonStyle(OvButtonStyle(.secondary, size: .small))
                    .disabled(state.exporting)
                    .help("Write the labelled frames and both sets of boxes in COCO form, for scoring elsewhere")
                }
                Button("Discard", role: .destructive) { confirmingDiscard = true }
                    .buttonStyle(OvButtonStyle(.quiet, size: .small))
            }
            .confirmationDialog("Discard this check?", isPresented: $confirmingDiscard) {
                Button("Discard check", role: .destructive) { state.discard(check.id) }
            } message: {
                Text("Its labels are removed from this Mac and from the targets. This can't be undone.")
            }
            if let message = state.exportMessage {
                Text(message).font(.system(size: 12.5)).foregroundStyle(Ov.ink2)
            }
            if check.finishedAt != nil { sendStatus(check) }

            if !check.labelled.isEmpty { ScoreCards(check: check) }
            progress(check, current: index)

            VStack(alignment: .leading, spacing: Ov.Space.m) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: Ov.Space.s) {
                            FleetChip(text: frame.camera, ink: Ov.sageInk, fill: Ov.sage)
                            if frame.confirmed { FleetChip(text: "Confirmed", ink: Ov.positiveInk, fill: Ov.positiveBg) }
                            if frame.skipped { FleetChip(text: "Skipped") }
                        }
                        Text("\(FleetAnalysis.dur(frame.t)) into the video · frame \(frame.frameNumber)")
                            .font(.system(size: 18, weight: .semibold).monospacedDigit())
                        Text([frame.place, frame.recordingId].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.system(size: 12.5))
                            .foregroundStyle(Ov.ink2)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Text("\(index + 1) of \(check.frames.count)")
                        .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Ov.ink2)
                }
                FrameImageView(frame: frame, images: state.images) { image in
                    FrameEditor(frame: frame, image: image, boxes: state.boxes, selection: $state.selection,
                                newClass: state.newBoxClass) { state.setBoxes($0) }
                }
                .id(frame.id)
                toolbar
                inspector
            }
            .ovCard()

            actions(check, index: index)
        }
    }

    private func progress(_ check: ModelCheck, current: Int) -> some View {
        HStack(spacing: Ov.Space.m) {
            Button { state.index = max(0, current - 1) } label: { Image(systemName: "chevron.left") }
                .buttonStyle(OvButtonStyle(.secondary, size: .small))
                .keyboardShortcut(.leftArrow, modifiers: [.command])
                .disabled(current == 0)
                .help("Previous frame (⌘←)")
            Button { state.index = min(check.frames.count - 1, current + 1) } label: { Image(systemName: "chevron.right") }
                .buttonStyle(OvButtonStyle(.secondary, size: .small))
                .keyboardShortcut(.rightArrow, modifiers: [.command])
                .disabled(current == check.frames.count - 1)
                .help("Next frame (⌘→)")
            GeometryReader { geo in
                HStack(spacing: 1) {
                    ForEach(Array(check.frames.enumerated()), id: \.element.id) { k, f in
                        Rectangle()
                            .fill(k == current ? Ov.ink : (f.confirmed ? Ov.positiveInk : (f.skipped ? Ov.ink3 : Ov.sunken)))
                            .frame(width: max(1, (geo.size.width - CGFloat(check.frames.count - 1)) / CGFloat(check.frames.count)))
                            .contentShape(Rectangle())
                            .onTapGesture { state.index = k }
                    }
                }
            }
            .frame(height: 10)
            .clipShape(RoundedRectangle(cornerRadius: 3))
        }
    }

    /// The class new boxes get, and how to edit.
    private var toolbar: some View {
        HStack(spacing: Ov.Space.m) {
            Text("New boxes").font(.system(size: 12.5)).foregroundStyle(Ov.ink2)
            OvSegmentedControl(selection: $state.newBoxClass, options: ModelCheck.MachineClass.allCases.reversed().map { ($0, $0.title) })
                .fixedSize()
            Text("Drag on empty space to draw a box; drag a box to move it, or its corners to resize it. Dashed boxes are the tracker's guesses: check them.")
                .font(.system(size: 11.5))
                .foregroundStyle(Ov.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var inspector: some View {
        if let id = state.selection, let box = state.boxes.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: Ov.Space.s) {
                HStack(spacing: Ov.Space.m) {
                    Text("Selected box").font(.system(size: 13, weight: .semibold))
                    OvSegmentedControl(selection: Binding(
                        get: { box.cls },
                        set: { cls in state.updateSelected { b in
                            b.cls = cls
                            if let s = b.state, !cls.states.contains(s) { b.state = nil }
                        } }
                    ), options: ModelCheck.MachineClass.allCases.reversed().map { ($0, $0.title) })
                    .fixedSize()
                    Spacer()
                    Button(role: .destructive, action: state.deleteSelected) { Label("Delete", systemImage: "trash") }
                        .buttonStyle(OvButtonStyle(.destructive, size: .small))
                        .keyboardShortcut(.delete, modifiers: [])
                        .help("Delete the box (⌫): it isn't on a machine")
                }
                HStack(spacing: 6) {
                    Text("State").font(.system(size: 12.5)).foregroundStyle(Ov.ink2).frame(width: 40, alignment: .leading)
                    ForEach([nil] + box.cls.states.map(Optional.some), id: \.self) { s in
                        let on = box.state == s
                        Button(s?.title ?? "None") { state.updateSelected { $0.state = s } }
                            .buttonStyle(.plain)
                            .font(.system(size: 12.5, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? Ov.onInverse : Ov.ink)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(on ? Ov.inverse : Ov.sunken, in: Capsule())
                    }
                }
            }
            .padding(Ov.Space.m)
            .background(Ov.sunken.opacity(0.5), in: RoundedRectangle(cornerRadius: Ov.Radius.inner, style: .continuous))
        } else {
            Text("Click a box to set its class and state, or delete it.")
                .font(.system(size: 12.5))
                .foregroundStyle(Ov.ink3)
        }
    }

    private func actions(_ check: ModelCheck, index: Int) -> some View {
        let unlabelled = state.boxes.filter { $0.state == nil }.count
        return HStack(spacing: Ov.Space.m) {
            Button("Skip frame", action: state.skip)
                .buttonStyle(.ovSecondary)
                .help("Leave this frame out of the scores, e.g. the camera is moving or the picture is unreadable")
            Button("Reset", action: state.resetFrame)
                .buttonStyle(.ovQuiet)
                .help("Back to the model's boxes")
            Spacer()
            if unlabelled > 0 {
                Text("\(unlabelled) box\(unlabelled == 1 ? "" : "es") without a state: not counted for states")
                    .font(.system(size: 12))
                    .foregroundStyle(Ov.ink3)
                    .help("Leave a machine without a state when it isn't doing any of them, e.g. a truck driving past")
            }
            if check.done == check.frames.count && check.finishedAt == nil {
                Button("Finish check") { Task { await state.finish() } }
                    .buttonStyle(.ovPrimary)
                    .disabled(state.sending)
                    .help("Count this check on the Targets page and send it to the backend")
            } else {
                Button("Confirm frame", action: state.confirm)
                    .buttonStyle(.ovPrimary)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .help("These boxes are right (⌘↩)")
            }
        }
    }

    /// Whether the finished check reached the backend, and a way to send it again when it didn't.
    private func sendStatus(_ check: ModelCheck) -> some View {
        HStack(spacing: Ov.Space.m) {
            if state.sending {
                ProgressView().controlSize(.small)
                Text("Sending the results to the backend…")
            } else if let sentAt = check.sentAt {
                Image(systemName: "checkmark.icloud").foregroundStyle(Ov.positiveInk)
                Text("Sent to the backend \(sentAt.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Image(systemName: "exclamationmark.icloud").foregroundStyle(Ov.warningInk)
                Text(check.sendError.map { "Not sent to the backend: \($0)" } ?? "Not sent to the backend yet")
                    .lineLimit(2)
                    .help(check.sendError ?? "")
                Button("Send again") { Task { await state.send(check) } }
                    .buttonStyle(OvButtonStyle(.secondary, size: .small))
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Ov.ink2)
    }

    private func chooseExportFolder(_ check: ModelCheck) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose a folder for annotations.json and the frame images."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task { await state.export(check, to: folder) }
    }
}

/// The check's scores against the frames labelled so far.
private struct ScoreCards: View {
    let check: ModelCheck

    var body: some View {
        let score = ModelScore.score(check)
        VStack(alignment: .leading, spacing: Ov.Space.s) {
            HStack(spacing: Ov.Space.m) {
                card("Object detection", "mAP50", score.detectionMAP50, ServiceLevels.detectionTarget,
                     score.detectionAP.sorted { $0.key.title < $1.key.title }.map { "\($0.key.title) \(ServiceLevels.percent($0.value))" })
                card("State classification", "macro F1", score.stateMacroF1, ServiceLevels.statesTarget,
                     ["\(score.stateF1.count) states seen"])
                card("States", "mAP50", score.stateMAP50, ServiceLevels.statesTarget,
                     ["Box and state both right"])
            }
            Text("\(check.finishedAt == nil ? "So far: " : "")\(score.frames) frames, \(score.truthBoxes) labelled boxes, \(score.predictedBoxes) model boxes. The model's boxes are the deployed pipeline's, cut at confidence 0.55; the tracker's guesses aren't counted.")
                .font(.system(size: 11.5))
                .foregroundStyle(Ov.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func card(_ title: String, _ metric: String, _ value: Double?, _ target: Double, _ notes: [String]) -> some View {
        let met = value.map { $0 >= target }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.system(size: 12.5)).foregroundStyle(Ov.ink2)
                Spacer()
                if let met {
                    FleetChip(text: met ? "Met" : "Missed", ink: met ? Ov.positiveInk : Ov.negativeInk,
                              fill: met ? Ov.positiveBg : Ov.negativeBg)
                }
            }
            Text(value.map(ServiceLevels.percent) ?? "—")
                .font(.system(size: 22, weight: .semibold).monospacedDigit())
            Text("\(metric) · target \(ServiceLevels.percent(target))").font(.system(size: 12)).foregroundStyle(Ov.ink3)
            Text(notes.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(Ov.ink3).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .ovCard(met == true ? .tinted : .plain, padding: Ov.Space.l, radius: Ov.Radius.inner)
    }
}

/// Loads the frame's picture from the video on this Mac, then shows `content` with it.
private struct FrameImageView<Content: View>: View {
    let frame: ModelCheck.Frame
    let images: FrameImages
    @ViewBuilder let content: (CGImage?) -> Content
    @State private var image: CGImage?
    @State private var missing = false

    var body: some View {
        ZStack {
            content(image)
            if image == nil {
                VStack(spacing: Ov.Space.s) {
                    if missing {
                        Image(systemName: "film").foregroundStyle(Ov.ink3)
                        Text("This recording's video isn't on this Mac, so the frame can't be shown. Skip it.")
                            .font(.system(size: 12.5)).foregroundStyle(Ov.ink2)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
            }
        }
        .task {
            image = await images.image(for: frame)
            missing = image == nil
        }
    }
}

/// A frame with its boxes, editable: drag a box to move it, its corners to resize it, or empty space to draw a new one.
struct FrameEditor: View {
    let frame: ModelCheck.Frame
    let image: CGImage?
    let boxes: [ModelCheck.Box]
    @Binding var selection: UUID?
    let newClass: ModelCheck.MachineClass
    let onChange: ([ModelCheck.Box]) -> Void

    static let truckColor = Color(red: 0.98, green: 0.74, blue: 0.18)
    static let excavatorColor = Color(red: 0.30, green: 0.78, blue: 0.95)

    private enum Corner: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight }
    private enum Drag {
        case move(UUID, CGRect)
        case resize(UUID, Corner, CGRect)
        case draw(CGPoint)
    }

    @State private var drag: Drag?
    /// The boxes while a drag is under way; written back when it ends.
    @State private var live: [ModelCheck.Box]?
    @State private var drawing: CGRect?

    var body: some View {
        let size = CGSize(width: frame.width, height: frame.height)
        GeometryReader { geo in
            let scale = geo.size.width / max(1, size.width)
            ZStack(alignment: .topLeading) {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.medium)
                } else {
                    Ov.sunken
                }
                Canvas { context, _ in
                    for box in live ?? boxes { draw(box, in: &context, scale: scale) }
                    if let drawing {
                        let r = drawing.applying(CGAffineTransform(scaleX: scale, y: scale))
                        context.stroke(Path(r), with: .color(color(newClass)), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    }
                }
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { changed($0, scale: scale, size: size) }
                .onEnded { ended($0, scale: scale) })
        }
        .aspectRatio(size, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: Ov.Radius.inner, style: .continuous))
    }

    private func color(_ cls: ModelCheck.MachineClass) -> Color {
        cls == .dumptruck ? Self.truckColor : Self.excavatorColor
    }

    private func draw(_ box: ModelCheck.Box, in context: inout GraphicsContext, scale: CGFloat) {
        let r = box.rect.applying(CGAffineTransform(scaleX: scale, y: scale))
        let on = box.id == selection
        let c = color(box.cls)
        context.stroke(Path(r), with: .color(c), style: StrokeStyle(lineWidth: on ? 3 : 2, dash: box.hidden ? [5, 3] : []))
        let label = box.cls.title + " · " + (box.state?.title ?? "no state")
        let text = context.resolve(Text(label).font(.system(size: 10, weight: .bold)).foregroundStyle(.black))
        let ts = text.measure(in: CGSize(width: 400, height: 40))
        let tag = CGRect(x: r.minX, y: max(0, r.minY - ts.height - 2), width: ts.width + 6, height: ts.height + 2)
        context.fill(Path(tag), with: .color(box.state == nil ? Color.white.opacity(0.8) : c))
        context.draw(text, at: CGPoint(x: tag.minX + 3, y: tag.minY + 1), anchor: .topLeading)
        if on {
            for p in corners(of: r).values {
                let h = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
                context.fill(Path(h), with: .color(.white))
                context.stroke(Path(h), with: .color(c), lineWidth: 1.5)
            }
        }
    }

    private func corners(of r: CGRect) -> [Corner: CGPoint] {
        [.topLeft: CGPoint(x: r.minX, y: r.minY), .topRight: CGPoint(x: r.maxX, y: r.minY),
         .bottomLeft: CGPoint(x: r.minX, y: r.maxY), .bottomRight: CGPoint(x: r.maxX, y: r.maxY)]
    }

    private func changed(_ value: DragGesture.Value, scale: CGFloat, size: CGSize) {
        let bounds = CGRect(origin: .zero, size: size)
        func pixel(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x / scale, 0), size.width), y: min(max(p.y / scale, 0), size.height))
        }
        let start = pixel(value.startLocation), now = pixel(value.location)
        if drag == nil {
            let handle = 10 / scale
            if let id = selection, let box = boxes.first(where: { $0.id == id }),
               let corner = corners(of: box.rect).first(where: { hypot($0.value.x - start.x, $0.value.y - start.y) <= handle })?.key {
                drag = .resize(id, corner, box.rect)
            } else if let box = boxes.filter({ $0.rect.insetBy(dx: -handle / 2, dy: -handle / 2).contains(start) })
                        .min(by: { $0.rect.width * $0.rect.height < $1.rect.width * $1.rect.height }) {
                selection = box.id
                drag = .move(box.id, box.rect)
            } else {
                selection = nil
                drag = .draw(start)
            }
        }
        switch drag {
        case .move(let id, let from):
            var r = from.offsetBy(dx: now.x - start.x, dy: now.y - start.y)
            r.origin.x = min(max(r.minX, 0), size.width - r.width)
            r.origin.y = min(max(r.minY, 0), size.height - r.height)
            live = replacing(id, with: r)
        case .resize(let id, let corner, let from):
            let fixed: CGPoint = switch corner {
            case .topLeft: CGPoint(x: from.maxX, y: from.maxY)
            case .topRight: CGPoint(x: from.minX, y: from.maxY)
            case .bottomLeft: CGPoint(x: from.maxX, y: from.minY)
            case .bottomRight: CGPoint(x: from.minX, y: from.minY)
            }
            live = replacing(id, with: CGRect(x: min(fixed.x, now.x), y: min(fixed.y, now.y),
                                              width: abs(now.x - fixed.x), height: abs(now.y - fixed.y)).intersection(bounds))
        case .draw(let origin):
            drawing = CGRect(x: min(origin.x, now.x), y: min(origin.y, now.y), width: abs(now.x - origin.x), height: abs(now.y - origin.y))
        case nil:
            break
        }
    }

    private func ended(_ value: DragGesture.Value, scale: CGFloat) {
        defer { drag = nil; live = nil; drawing = nil }
        let moved = hypot(value.translation.width, value.translation.height) > 2
        switch drag {
        case .move, .resize:
            if moved, let live { onChange(live) }
        case .draw:
            let minimum = 6 / scale
            if let r = drawing, r.width >= minimum, r.height >= minimum {
                let box = ModelCheck.Box(cls: newClass, rect: r)
                onChange(boxes + [box])
                selection = box.id
            }
        case nil:
            break
        }
    }

    private func replacing(_ id: UUID, with rect: CGRect) -> [ModelCheck.Box] {
        boxes.map { b in
            guard b.id == id else { return b }
            var c = b
            c.rect = rect
            c.hidden = false
            return c
        }
    }
}
