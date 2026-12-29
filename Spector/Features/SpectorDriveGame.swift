import SwiftUI
import MetalKit
import AVFoundation
import Combine

enum DriveControl: String {
    case left, right, brake, gas

    /// A press always starts at full demand. A 6 pt dead band filters thumb jitter.
    /// Sliding upward eases off progressively. A sideways escape releases the key.
    static func demand(start: CGPoint, now: CGPoint, bounds: CGRect) -> Float {
        guard start.y.isFinite, contains(now, in: bounds) else { return 0 }
        let travel = max(0, start.y - now.y - 6)
        // Sub-point jitter should not rebuild the HUD at the touch sample rate.
        // Never leave an imperceptibly small brake request overriding the gas.
        return (max(0, 1 - Float(travel / 76)) * 100).rounded() / 100
    }

    static func contains(_ point: CGPoint, in bounds: CGRect) -> Bool {
        !bounds.isEmpty && point.x.isFinite && point.y.isFinite &&
            point.x >= bounds.minX - 16 && point.x <= bounds.maxX + 16 &&
            point.y <= bounds.maxY + 20
    }
}

enum DriveVehicle: Int, CaseIterable {
    case camry = 1, mercedes = 2, rover = 3, comfort = 0

    var title: String {
        switch self {
        case .camry: return "Toyota Camry"
        case .mercedes: return "Mercedes E‑Class W212"
        case .rover: return "Range Rover"
        case .comfort: return "SPECTOR Comfort"
        }
    }

    var rollingRadius: Float {
        switch self {
        case .camry: return 0.331
        case .mercedes: return 0.32932
        case .rover: return 0.3830975
        case .comfort: return 0.34888
        }
    }
}

@MainActor
final class DriveSession: ObservableObject {
    struct Dashboard: Equatable {
        var speed = 0
        var metres = DriveMotion.length
        var passes = 0
        var assisting = false
        var gear = 1
        var rpm = 0
        var signal = 0
        var angle = 0
        var flash = false
        var started = false
    }

    private(set) var peakSpeed = 0
    private(set) var visualsReduced = false
    func reduceMotion(_ reduced: Bool) {
        visualsReduced = reduced
        motion.reduceMotion = reduced
    }

    @Published private(set) var selected: DriveVehicle = .camry

    func chooseVehicle(_ model: DriveVehicle) {
        guard !covered, !motion.started || paused || done else { return }
        guard selected != model, !motion.gas || paused || done else { return }
        selected = model
        if paused || done { restart() }
        else { releaseInputs() }
    }

    @Published private(set) var hud = Dashboard()
    @Published private(set) var paused = false
    @Published private(set) var done = false
    @Published private(set) var soundOn = false
    @Published private(set) var audioFailed = false
    @Published private(set) var input: [DriveControl: Float] = [:]
    @Published private(set) var hazards = false
    @Published private(set) var headlights = true
    @Published private(set) var manualSignal = 0
    private(set) var generation: UInt = 0
    private(set) var motion = DriveMotion()
    // One verified directory for the lifetime of this session, including
    // restarts, sound reactivation and asynchronous vehicle changes.
    let resources: URL?
    private let audio: DriveSound
    private var covered = false
    private var last: CFTimeInterval?
    private var nextUpdate: CFTimeInterval = 0

    init(resources: URL? = DriveAssets.defaultDirectory) {
        self.resources = resources
        self.audio = DriveSound(resources: resources)
        hud.rpm = Int(motion.rpm.rounded())
    }

    func stepCar(_ offset: Int) {
        let all = DriveVehicle.allCases
        guard let i = all.firstIndex(of: selected) else { return }
        chooseVehicle(all[(i + all.count + offset % all.count) % all.count])
    }

    func set(_ control: DriveControl, level: Float, generation: UInt,
             at eventTime: CFTimeInterval? = nil) {
        guard !covered, !paused, !done, generation == self.generation else { return }
        let value = level.isFinite ? min(1, max(0, level)) : 0
        if input[control, default: 0] == value { return }
        // Integrate the previous demand right up to the contact transition.
        // Even a brief tap between two display frames can move the simulation.
        if let eventTime, eventTime > (last ?? 0) {
            tick(eventTime)
            guard !done, !paused, generation == self.generation else { return }
        }
        input[control] = value
        motion.gasLevel = input[.gas, default: 0]
        motion.brakeLevel = input[.brake, default: 0]
        motion.gas = motion.gasLevel > 0
        motion.brake = motion.brakeLevel > 0
        motion.left = input[.left, default: 0] > 0
        motion.right = input[.right, default: 0] > 0
        motion.steeringLevel = max(input[.left, default: 0], input[.right, default: 0])
    }

    private func releaseInputs() {
        // A delayed end/cancel from a previous layout must not release a new touch.
        generation &+= 1
        input.removeAll(keepingCapacity: true)
        motion.clearPedals()
        manualSignal = 0
        last = nil
        nextUpdate = 0
    }

    func toggleHazards() {
        guard !covered, !paused, !done else { return }
        hazards.toggle()
        motion.hazards = hazards
        manualSignal = 0
    }

    func chooseSignal(_ direction: Int) {
        guard !covered, !paused, !done else { return }
        motion.chooseSignal(direction)
        hazards = motion.hazards
        manualSignal = motion.manualSignal
    }

    func toggleLights() {
        guard !covered, !paused, !done else { return }
        headlights.toggle()
        motion.headlights = headlights
    }

    func flash() {
        guard !covered, !paused, !done else { return }
        motion.flash()
    }

    func cycleCamera() {
        guard !covered, !paused, !done else { return }
        motion.mode = (motion.mode + 1) % 4
    }

    func tick(_ time: CFTimeInterval) {
        guard !covered, !paused, !done, time.isFinite else { return }
        let dt = time - (last ?? time)
        guard dt >= 0 else { return }
        last = time
        motion.advance(Float(dt))
        peakSpeed = max(peakSpeed, Int((motion.speed * 3.6).rounded()))
        if time >= nextUpdate || motion.finished || motion.started != hud.started {
            let current = Dashboard(speed: Int((motion.speed * 3.6).rounded()),
                                    metres: max(0, Int(sd_remaining(motion.y).rounded())),
                                    passes: motion.passes, assisting: motion.traffic.assist > 0.065,
                                    gear: motion.gear, rpm: Int(motion.rpm.rounded()),
                                    signal: Int(motion.signal), angle: motion.mode, flash: motion.lightLevel > 1,
                                    started: motion.started)
            if current != hud { hud = current }
            nextUpdate = time + 1.0 / 15.0
        }
        if motion.finished {
            done = true
            releaseInputs()
            audio.stop()
        } else if soundOn {
            guard audio.isRunning else {
                // Startup is asynchronous. An unavailable output should never
                // steal a held brake, interrupt steering, or end a run.
                audioFailed = true
                soundOn = false
                audio.stop()
                return
            }
            audio.update(motion)
        }
    }

    private func startSound() {
        guard !covered else { return }
        let started = audio.start(motion)
        soundOn = started
        audioFailed = !started
    }

    func toggleSound() {
        guard !covered, !paused, !done else { return }
        if soundOn {
            soundOn = false
            audio.stop()
        } else {
            startSound()
        }
    }

    func horn() {
        guard !covered, !paused, !done else { return }
        if !soundOn { startSound() }
        if soundOn { audio.horn() }
    }

    func cover(_ covered: Bool) {
        guard self.covered != covered else { return }
        self.covered = covered
        if covered {
            releaseInputs()
            audio.stop()
        } else if soundOn && !paused && !done {
            startSound()
        }
    }

    func suspend(mute: Bool = false) {
        if mute { soundOn = false }
        if !done { paused = true }
        releaseInputs()
        audio.stop()
    }

    func resume() {
        guard !covered, paused, !done else { return }
        paused = false
        if soundOn && !covered { startSound() }
    }

    func restart() {
        guard !covered else { return }
        audio.stop()
        releaseInputs()
        motion = DriveMotion()
        motion.reduceMotion = visualsReduced
        peakSpeed = 0
        hud = Dashboard(rpm: Int(motion.rpm.rounded()))
        done = false
        hazards = false
        headlights = motion.headlights
        paused = false
        audioFailed = false
        if soundOn && !covered { startSound() }
    }
}

@MainActor
private final class DriveSurface: MTKView {
    weak var session: DriveSession?
    var renderer: DriveRenderer?
    var failed: (() -> Void)?
    var ready: ((DriveVehicle) -> Void)?
    var wantsFrames = false
    var requested: DriveVehicle?
    var loading: Task<Void, Never>?
    private var lastPolicyCheck: CFTimeInterval = -.infinity
    private var atRest = false
    private var constrained = false

    func prepare(_ model: DriveVehicle) {
        guard requested != model else { return }
        isPaused = true
        loading?.cancel()
        requested = model
        loading = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let ok: Bool
            if let renderer = self.renderer {
                ok = await renderer.select(model)
            } else {
                let scene = await DriveRenderer.prepare(in: self, model: model, resources: self.session?.resources)
                guard !Task.isCancelled else { return }
                self.renderer = scene
                ok = scene != nil
            }
            guard !Task.isCancelled, self.requested == model else { return }
            self.loading = nil
            guard ok else {
                self.session?.suspend(mute: true)
                self.failed?()
                return
            }
            self.renderer?.adjustDrawable(in: self, constrained: self.constrained)
            self.ready?(model)
            self.isPaused = !self.wantsFrames
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        renderer?.adjustDrawable(in: self, constrained: constrained)
    }

    override func draw(_ rect: CGRect) {
        guard let session, let renderer, !isPaused, loading == nil,
              session.selected == renderer.selectedModel, bounds.width > 0, bounds.height > 0 else { return }
        let now = CACurrentMediaTime()
        session.tick(now)
        let idle = !session.motion.started && session.input[.gas, default: 0] == 0
        if now - lastPolicyCheck > 1 || idle != atRest {
            let process = ProcessInfo.processInfo
            let heat = process.thermalState
            let hot = heat == .critical || heat == .serious
            let lowPower = process.isLowPowerModeEnabled
            constrained = hot || lowPower
            let fps = DriveFramePolicy.requestedRate(maximum: window?.screen.maximumFramesPerSecond ?? 60,
                                                      lowPower: lowPower, hot: hot, parked: idle)
            if fps != preferredFramesPerSecond { preferredFramesPerSecond = fps }
            lastPolicyCheck = now
            atRest = idle
        }
        renderer.adjustDrawable(in: self, constrained: constrained)
        // Keep the camera steady when the drawable's dimensions are rounded.
        let ratio = Float(bounds.width / bounds.height)
        var values = session.motion.uniforms(aspect: ratio)
        if session.selected != .comfort {
            let spin = session.motion.vehicle.distance / session.selected.rollingRadius
            values[5].x = cos(spin)
            values[5].y = sin(spin)
        }
        if !renderer.render(in: self, uniforms: values, model: session.selected,
                            traffic: session.motion.visibleCars(values)) {
            isPaused = true
            session.suspend(mute: true)
            DispatchQueue.main.async { [weak self] in self?.failed?() }
        }
    }
}

@MainActor
private struct DriveCanvas: UIViewRepresentable {
    let session: DriveSession
    let model: DriveVehicle
    let active: Bool
    let ready: (DriveVehicle) -> Void
    let fail: () -> Void

    func makeUIView(context: Context) -> DriveSurface {
        let surface = DriveSurface(frame: .zero, device: MTLCreateSystemDefaultDevice())
        surface.isPaused = true
        surface.isUserInteractionEnabled = false
        surface.enableSetNeedsDisplay = false
        surface.autoResizeDrawable = false
        surface.contentScaleFactor = min(context.environment.displayScale, 2)
        surface.preferredFramesPerSecond = 30
        surface.session = session
        return surface
    }

    func updateUIView(_ view: DriveSurface, context: Context) {
        view.failed = fail
        view.ready = ready
        view.wantsFrames = active
        view.prepare(model)
        let shouldPause = !active || view.loading != nil || view.renderer == nil
        if view.isPaused != shouldPause { view.isPaused = shouldPause }
    }

    static func dismantleUIView(_ view: DriveSurface, coordinator: ()) {
        view.isPaused = true
        view.wantsFrames = false
        view.loading?.cancel()
        view.loading = nil
        view.failed = nil
        view.ready = nil
        view.session = nil
        view.renderer = nil
        view.releaseDrawables()
    }
}

/// Independent UIKit touch owners allow a second (or third) finger on another key.
/// No recognizer delay, press timeout or dependency on animation transactions.
@MainActor
private struct DriveContact: UIViewRepresentable {
    let generation: UInt
    let send: (Float) -> Void

    final class Pad: UIView {
        var send: ((Float) -> Void)?
        var generation: UInt = 0
        private var finger: UITouch?
        private var start = CGPoint.zero

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard finger == nil, let touch = touches.first else { return }
            finger = touch
            start = touch.location(in: self)
            send?(1)
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            let point = finger.location(in: self)
            let value = DriveControl.demand(start: start, now: point, bounds: bounds)
            // Upward feathering remains reversible. Escaping toward another key
            // or below the pad is a cancellation, never a surprise re-press.
            if !DriveControl.contains(point, in: bounds) {
                self.finger = nil
            }
            send?(value)
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            guard let finger, touches.contains(finger) else { return }
            self.finger = nil
            send?(0)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            touchesEnded(touches, with: event)
        }

        func detach() {
            finger = nil
            send = nil
        }
    }

    func makeUIView(context: Context) -> Pad {
        let pad = Pad(frame: .zero)
        pad.backgroundColor = .clear
        pad.isExclusiveTouch = false
        pad.isMultipleTouchEnabled = false // one finger per button, independent siblings
        pad.isAccessibilityElement = false
        return pad
    }

    func updateUIView(_ view: Pad, context: Context) {
        if view.generation != generation { view.detach() }
        view.generation = generation
        view.send = send
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: Pad, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height,
              width.isFinite, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    static func dismantleUIView(_ view: Pad, coordinator: ()) {
        view.detach()
    }
}

private enum DriveInk {
    static let warm = Color(red: 1, green: 0.79, blue: 0.52)
    static let surface = Color(red: 0.06, green: 0.067, blue: 0.083)
    static let brake = Color(red: 1, green: 0.38, blue: 0.28)
    static let mint = Color(red: 0.59, green: 0.96, blue: 0.76)
}

private struct DrivePress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.70 : 1)
            .scaleEffect(configuration.isPressed && !reduced ? 0.93 : 1)
            .animation(reduced ? nil : .snappy(duration: 0.16), value: configuration.isPressed)
    }
}

private struct DriveGlass<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var opaque
    func body(content: Content) -> some View {
        content
            .background(DriveInk.surface.opacity(opaque ? 0.98 : 0.64), in: shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.11)],
                                                        startPoint: .top, endPoint: .bottom), lineWidth: 0.85)
                .allowsHitTesting(false))
    }
}

@MainActor
private struct DriveKey: View {
    let control: DriveControl
    let text: String
    let adjustmentHint: String
    let level: Float
    let generation: UInt
    let deck: DriveDeck
    let send: (Float) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var pressed: Bool { level > 0 }
    private var pedal: Bool { control == .gas || control == .brake }
    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: deck.compact ? 17 : 21, style: .continuous)
    }
    private var fill: Color {
        if control == .gas { return pressed ? DriveInk.warm : .white }
        if control == .brake && pressed { return DriveInk.brake }
        return pressed ? Color.white.opacity(0.96) : .clear
    }

    var body: some View {
        ZStack {
            if pedal {
                VStack(spacing: 6) {
                    if control == .brake {
                        VStack(spacing: 3) {
                            ForEach(0..<3, id: \.self) { _ in
                                Capsule().frame(width: 23, height: 2.4)
                            }
                        }.frame(height: 18)
                    } else {
                        Image(systemName: "chevron.up.2")
                            .font(.system(size: 18, weight: .bold)).frame(height: 18)
                    }
                    Text(verbatim: text)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.67).padding(.horizontal, 3)
                }
            } else {
                Image(systemName: control == .left ? "chevron.left" : "chevron.right")
                    .font(.system(size: 23, weight: .semibold))
            }
        }
        .foregroundStyle(pressed || control == .gas ? Color.black : Color.white)
        .frame(width: deck.keyWidth, height: deck.keyHeight)
        .background(fill, in: shape)
        .modifier(DriveGlass(shape: shape))
        .overlay(alignment: .bottom) {
            if pressed {
                Capsule().fill(Color.black.opacity(0.16))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.black).scaleEffect(x: CGFloat(level), y: 1, anchor: .leading)
                    }.frame(height: 2.5).padding(.horizontal, 11).padding(.bottom, 8)
            }
        }
        .scaleEffect(pressed && !reduced ? 0.957 : 1)
        .animation(reduced ? nil : .snappy(duration: 0.13), value: pressed)
        // A stable, rectangular hit target surrounds the animated key.
        .overlay(DriveContact(generation: generation, send: send))
        .onDisappear { if level > 0 { send(0) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityHint(Text(verbatim: adjustmentHint))
        .accessibilityValue(Text(verbatim: "\(Int((level * 100).rounded()))%"))
        .accessibilityIdentifier("drive." + control.rawValue)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { send(pressed ? 0 : 1) }
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: send(DriveDeck.adjustedLevel(level, increasing: true))
            case .decrement: send(DriveDeck.adjustedLevel(level, increasing: false))
            @unknown default: break
            }
        }
    }
}

private struct DriveGauge: View {
    let hud: DriveSession.Dashboard
    let deck: DriveDeck
    let speedUnit: String
    let rpmUnit: String
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var fraction: CGFloat { min(1, max(0, CGFloat(hud.rpm) / 7000)) }

    var body: some View {
        let diameter = min(deck.keyHeight + 2, deck.gaugeWidth - 2)
        ZStack {
            ZStack {
                Circle().trim(from: 0, to: 0.69)
                    .stroke(.white.opacity(0.24), style: StrokeStyle(lineWidth: 2.7, lineCap: .round))
                Circle().trim(from: 0, to: 0.69 * fraction)
                    .stroke(hud.rpm >= 5_500 ? DriveInk.brake : DriveInk.warm,
                            style: StrokeStyle(lineWidth: 2.7, lineCap: .round))
                    .animation(reduced ? nil : .linear(duration: 0.065), value: hud.rpm)
            }.rotationEffect(.degrees(145.8)).frame(width: diameter, height: diameter)
            VStack(spacing: 0) {
                Text(verbatim: "D\(hud.gear)")
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(DriveInk.warm)
                Text(verbatim: String(hud.speed))
                    .font(.system(size: diameter * 0.414, weight: .semibold, design: .rounded))
                    .tracking(-0.8).frame(height: diameter * 0.49)
                Text(verbatim: speedUnit).font(.system(size: 11, weight: .medium)).opacity(0.85)
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.72).offset(y: 4)
        }
        .shadow(color: .black.opacity(0.46), radius: 3, y: 1)
        .frame(width: deck.gaugeWidth, height: deck.keyHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(hud.speed) \(speedUnit), D\(hud.gear), \(hud.rpm) \(rpmUnit)"))
        .accessibilityIdentifier("drive.instruments")
    }
}

@MainActor
struct SpectorDriveGame: View {
    let active: Bool
    let deck: DriveDeck
    let fail: () -> Void
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @StateObject private var session: DriveSession
    @State private var showSources = false
    @State private var loadedModel: DriveVehicle?
    @State private var confirmRestart = false
    @State private var pendingChoice: DriveVehicle?
    @State private var showHelp = false
    @State private var recentlyPassed = false

    init(resources: URL, active: Bool, deck: DriveDeck, fail: @escaping () -> Void) {
        self.active = active
        self.deck = deck
        self.fail = fail
        _session = StateObject(wrappedValue: DriveSession(resources: resources))
    }

    private var loaded: Bool { loadedModel == session.selected }
    private var stopped: Bool { session.paused || session.done }
    private var animated: Animation? { reduced ? nil : .smooth(duration: 0.23) }
    private var localeDirection: LayoutDirection { preferences.direction }
    private var selectorName: String { session.selected.title }
    private var remaining: String {
        if session.hud.metres < 1000 { return "\(session.hud.metres) " + tr("unit") }
        let point = preferences.locale.decimalSeparator ?? "."
        return DriveDeck.kilometres(session.hud.metres, separator: point) + " " + tr("km")
    }
    private func tr(_ key: String) -> String { preferences.localized("drive." + key) }
    private func feedback(_ weight: CGFloat = 0.48) {
        guard preferences.hapticsEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: weight)
    }

    private func icon(_ symbol: String, _ key: String, width: CGFloat = 44,
                      tint: Color = .white, selected: Bool = false, value: String = "",
                      action: @escaping () -> Void) -> some View {
        Button {
            feedback()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: width, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(DrivePress())
        .accessibilityLabel(Text(verbatim: tr(key)))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("drive." + key)
    }

    private func key(_ id: DriveControl) -> some View {
        let epoch = session.generation
        return DriveKey(control: id, text: tr(id.rawValue), adjustmentHint: tr("adjust"),
                        level: session.input[id, default: 0],
                        generation: epoch, deck: deck) { value in
            guard epoch == session.generation else { return }
            let first = value > 0 && session.input[id, default: 0] == 0
            session.set(id, level: value, generation: epoch, at: CACurrentMediaTime())
            if first && session.generation == epoch && session.input[id, default: 0] > 0 { feedback(0.34) }
        }
    }

    private var vehiclePicker: some View {
        HStack(spacing: 0) {
            icon("chevron.left", "previous") { session.stepCar(-1) }
            Menu {
                ForEach(DriveVehicle.allCases, id: \.rawValue) { model in
                    Button {
                        session.chooseVehicle(model)
                    } label: {
                        if model == session.selected {
                            Label { Text(verbatim: model.title) } icon: { Image(systemName: "checkmark") }
                        } else {
                            Text(verbatim: model.title)
                        }
                    }
                }
                Divider()
                Button { showSources = true } label: {
                    Label { Text(verbatim: tr("credits")) } icon: { Image(systemName: "info.circle") }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(verbatim: selectorName)
                        .font(.system(size: 16, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.69)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                }.padding(.horizontal, 5).frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(Text(verbatim: tr("vehicle") + ", " + selectorName))
            .accessibilityIdentifier("drive.vehicle")
            icon("chevron.right", "next") { session.stepCar(1) }
        }
        .frame(width: min(290, deck.width - 2 * deck.inset))
        .modifier(DriveGlass(shape: Capsule()))
        .environment(\.layoutDirection, .leftToRight)
    }
    private var credits: some View {
        NavigationStack {
            List {
                Section {
                    Text(verbatim: "NYPD Toyota Camry · Suzanne Studio")
                    sourceLink("BlenderKit · Royalty Free", "https://www.blenderkit.com/asset-gallery-detail/113a1553-9cbc-4d8a-a90c-3555a5da0e73/")
                }
                Section {
                    sourceLink("Mercedes E Class W212 · Peter_D", "https://sketchfab.com/3d-models/mercedes-e-class-w212-119c5e10733142b197aa53b86f6aeb04")
                    sourceLink("CC BY 4.0", "https://creativecommons.org/licenses/by/4.0/")
                    sourceLink("Objaverse 1.0 · Allen Institute for AI", "https://objaverse.allenai.org/objaverse-1.0/")
                }
                Section {
                    Text(verbatim: "Range Rover · Dariusz Ślanda")
                    sourceLink("HARFANG · Sample Projects", "https://github.com/harfang3d/sample-projects/tree/main/range-rover")
                }
                Section { Text(verbatim: tr("changes")) }
            }
            .navigationTitle(Text(verbatim: tr("credits")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { showSources = false } label: { Image(systemName: "xmark.circle.fill") }
                        .accessibilityLabel(Text(verbatim: tr("closeSources")))
                }
            }
        }
    }

    @ViewBuilder
    private func sourceLink(_ label: String, _ address: String) -> some View {
        if let url = URL(string: address) {
            Link(destination: url) { Text(verbatim: label) }
        }
    }

    private var dashboard: some View {
        VStack(spacing: deck.compact ? 6 : 11) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: tr("place"))
                        .font(.system(size: deck.compact ? 22 : 26, weight: .bold))
                    Text(verbatim: remaining)
                        .font(.system(size: 14, weight: .medium))
                        .monospacedDigit().foregroundStyle(.white.opacity(0.92))
                        .accessibilityLabel(Text(verbatim: tr("remaining") + " " + remaining))
                }.lineLimit(1).minimumScaleFactor(0.75)
                    .shadow(color: .black.opacity(0.48), radius: 3, y: 1)
                Spacer(minLength: 0)
                HStack(spacing: 0) {
                    icon(session.soundOn ? "speaker.wave.2.fill" : "speaker.slash.fill",
                         session.soundOn ? "mute" : "unmute") { session.toggleSound() }
                    icon("camera.rotate", "camera", value: tr(["quarter", "follow", "side", "front"][session.hud.angle])) {
                        session.cycleCamera()
                    }
                    icon("pause.fill", "pause") { session.suspend() }
                }.modifier(DriveGlass(shape: Capsule()))
            }.frame(height: deck.compact ? 46 : 52)
            HStack(spacing: 12) {
                GeometryReader { geo in
                    let fraction = DriveDeck.progress(remaining: session.hud.metres, total: DriveMotion.length)
                    let offset = max(0, geo.size.width - 7) * fraction
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.38)).frame(height: 2.5)
                        Capsule().fill(DriveInk.warm).frame(width: offset + 3.5, height: 2.5)
                        Circle().fill(DriveInk.warm).frame(width: 7, height: 7).offset(x: offset)
                    }
                    .frame(maxHeight: .infinity)
                    .animation(reduced ? nil : .linear(duration: 0.065), value: session.hud.metres)
                }.frame(height: 10).environment(\.layoutDirection, .leftToRight).accessibilityHidden(true)
                HStack(spacing: 7) {
                    Text(verbatim: tr("passes")).font(.system(size: 13, weight: .medium))
                    Text(verbatim: String(session.hud.passes)).monospacedDigit()
                        .font(.system(size: 16, weight: .bold))
                        .contentTransition(.numericText(value: Double(session.hud.passes)))
                }
                .foregroundStyle(recentlyPassed ? DriveInk.warm : Color.white)
                .shadow(color: .black.opacity(0.65), radius: 3, y: 1)
                .animation(animated, value: session.hud.passes)
                .animation(animated, value: recentlyPassed)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("drive.passes")
            }.frame(height: 20)
        }
        .padding(.horizontal, deck.inset + 3)
    }

    private func signal(_ side: Int) -> some View {
        let lit = session.hud.signal == side || session.hud.signal == 2
        let manual = session.manualSignal == side
        return icon(side < 0 ? "arrow.left" : "arrow.right", side < 0 ? "signalLeft" : "signalRight",
                    width: deck.buttonSize, tint: lit ? DriveInk.warm : (manual ? DriveInk.warm.opacity(0.55) : .white),
                    selected: manual) { session.chooseSignal(side) }
    }

    private var facilities: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                signal(-1)
                icon("exclamationmark.triangle", "hazard", width: deck.buttonSize,
                     tint: session.hazards ? DriveInk.brake : .white, selected: session.hazards) {
                    session.toggleHazards()
                }
                signal(1)
            }.modifier(DriveGlass(shape: Capsule()))
            Spacer(minLength: 0)
            if !session.hud.started {
                icon("questionmark.circle", "help") { showHelp = true }.disabled(session.motion.gas)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                icon("megaphone", session.soundOn ? "horn" : "soundHorn", width: deck.buttonSize) { session.horn() }
                icon("headlight.low.beam", "lights", width: deck.buttonSize,
                     tint: session.headlights ? DriveInk.mint : .white, selected: session.headlights) {
                    session.toggleLights()
                }
                icon("bolt.fill", "flash", width: deck.buttonSize, tint: session.hud.flash ? DriveInk.warm : .white) {
                    session.flash()
                }
            }.modifier(DriveGlass(shape: Capsule()))
        }.frame(width: max(deck.span, 2 * deck.railWidth + 44))
    }

    private var message: String? {
        if session.hud.assisting { return tr("assist") }
        if session.audioFailed { return tr("soundUnavailable") }
        if !session.hud.started { return tr("coach") }
        return nil
    }

    private var cockpit: some View {
        VStack(spacing: deck.railGap) {
            facilities
            HStack(spacing: deck.gap) {
                key(.left)
                key(.right)
                DriveGauge(hud: session.hud, deck: deck, speedUnit: tr("speed"), rpmUnit: tr("rpm"))
                key(.brake)
                key(.gas)
            }
        }
        .environment(\.layoutDirection, .leftToRight)
        .frame(width: deck.span, height: deck.bottomHeight)
        .overlay(alignment: .top) {
            if let message {
                Text(verbatim: message).font(.system(size: 14, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.73)
                    .foregroundStyle(session.hud.started ? DriveInk.warm : Color.white)
                    .shadow(color: .black.opacity(0.75), radius: 3, y: 1)
                    .padding(.horizontal, 11).frame(height: 26)
                    .background(.black.opacity(session.hud.started || opaque ? 0.63 : 0), in: Capsule())
                    .environment(\.layoutDirection, localeDirection)
                    .offset(y: deck.messageY - deck.deckY)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .animation(animated, value: message)
    }

    private var controls: some View {
        ZStack(alignment: .top) {
            dashboard.padding(.top, deck.titleY)
            if !session.hud.started {
                vehiclePicker.disabled(session.motion.gas).padding(.top, deck.selectY)
                    .transition(.opacity)
            }
            cockpit.padding(.top, deck.deckY)
        }
        .frame(width: deck.width, height: deck.height, alignment: .top)
        .animation(animated, value: session.hud.started)
        .allowsHitTesting(active && loaded && !showHelp && !showSources)
        .disabled(!active || !loaded || showHelp || showSources)
    }

    private func stat(_ value: String, _ title: String) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: value).font(.system(size: 23, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
            Text(verbatim: tr(title)).font(.subheadline).foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.75)
        }.frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
    }

    private func action(_ name: String, primary: Bool = false,
                        run: @escaping () -> Void) -> some View {
        Button {
            feedback()
            run()
        } label: {
            Text(verbatim: tr(name)).font(.headline)
                .padding(.horizontal, 14).padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 50)
                .foregroundStyle(primary ? Color.black : Color.white)
                .background(primary ? Color.white : Color.white.opacity(0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(DrivePress())
        .accessibilityIdentifier("drive." + name)
    }

    @ViewBuilder
    private var menuLinks: some View {
        Button { showHelp = true } label: { Text(verbatim: tr("help")).frame(minHeight: 44) }
        Button { showSources = true } label: { Text(verbatim: tr("credits")).frame(minHeight: 44) }
    }

    private var menu: some View {
        let seconds = Int(session.motion.elapsed)
        let contacts = Int(session.motion.traffic.contacts)
        return ScrollView {
            VStack(spacing: 15) {
                VStack(spacing: 5) {
                    Text(verbatim: tr("place") + "  ·  " + selectorName)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(DriveInk.warm)
                    Text(verbatim: tr(session.done ? "finish" : "pause"))
                        .font(.largeTitle.bold())
                }
                if session.hud.started {
                    HStack(alignment: .top, spacing: 8) {
                        stat(String(format: "%d:%02d", seconds / 60, seconds % 60), "time")
                        stat(String(session.hud.passes), "passes")
                        stat("\(session.peakSpeed) " + tr("speed"), "peak")
                    }.padding(.vertical, 10)
                    if session.done {
                        Text(verbatim: contacts == 0 ? tr("clean") : tr("contacts") + "  " + String(contacts))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(contacts == 0 ? DriveInk.mint : Color.white)
                    }
                }
                if session.done {
                    action("reset", primary: true) { session.restart() }
                } else {
                    action("resume", primary: true) { session.resume() }
                    if session.hud.started {
                        action("reset") { pendingChoice = nil; confirmRestart = true }
                    }
                }
                if session.hud.started {
                    Menu {
                        ForEach(DriveVehicle.allCases.filter { $0 != session.selected }, id: \.rawValue) { car in
                            Button {
                                if session.done { session.chooseVehicle(car) }
                                else { pendingChoice = car; confirmRestart = true }
                            } label: { Text(verbatim: car.title) }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(verbatim: tr("change")).font(.headline)
                            Image(systemName: "chevron.up.chevron.down").font(.footnote)
                        }
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(.white.opacity(0.12), in: Capsule())
                    }.accessibilityIdentifier("drive.change")
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18) { menuLinks }.fixedSize(horizontal: true, vertical: false)
                    VStack(spacing: 4) { menuLinks }
                }.font(.subheadline).buttonStyle(DrivePress())
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 360)
            .padding(.horizontal, deck.inset + 5)
            .padding(.vertical, 14)
            // Center short menus; keep the title and resume button at the
            // top when Dynamic Type makes the menu taller than its viewport.
            .frame(maxWidth: .infinity, minHeight: deck.menuHeight)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .padding(.top, deck.upper + deck.headerHeight)
        .padding(.bottom, deck.lower)
        .confirmationDialog(Text(verbatim: tr("newConfirm")), isPresented: $confirmRestart, titleVisibility: .visible) {
            Button(role: .destructive) {
                if let pendingChoice { session.chooseVehicle(pendingChoice) }
                else { session.restart() }
            } label: {
                Text(verbatim: pendingChoice?.title ?? tr("reset"))
            }
            Button(role: .cancel) {} label: { Text(verbatim: tr("cancel")) }
        }
    }

    private var gradients: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(0.73), .black.opacity(0.44), .clear],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: deck.titleY + 144)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.86)],
                           startPoint: .top, endPoint: .bottom)
                .frame(height: deck.height - deck.deckY + 86)
        }.allowsHitTesting(false)
    }

    var body: some View {
        ZStack {
            DriveCanvas(session: session, model: session.selected, active: active && !showSources && !showHelp && !stopped,
                        ready: { model in if model == session.selected { loadedModel = model } },
                        fail: fail)
                .frame(width: deck.width, height: deck.height)
                .allowsHitTesting(false)
            gradients
            if !loaded {
                Color.black.opacity(loadedModel == nil ? 0.86 : 0.20)
                ProgressView().tint(.white).controlSize(.large)
                    .accessibilityLabel(Text(verbatim: tr("loading")))
            } else if stopped {
                Color.black.opacity(opaque ? 0.92 : 0.65)
                menu.disabled(!active)
            } else {
                controls
            }
        }
        .frame(width: deck.width, height: deck.height)
        .foregroundStyle(.white)
        .animation(animated, value: stopped)
        .animation(animated, value: loaded)
        .sheet(isPresented: $showSources) { credits }
        .sheet(isPresented: $showHelp) {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(verbatim: tr("help")).font(.title2.bold())
                    Spacer()
                    Button { showHelp = false } label: {
                        Image(systemName: "xmark.circle.fill").font(.title2).frame(width: 44, height: 44)
                    }.accessibilityLabel(Text(verbatim: tr("closeSources")))
                }
                ScrollView { Text(verbatim: tr("guide")).font(.body).lineSpacing(4).frame(maxWidth: .infinity, alignment: .leading) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .foregroundStyle(.primary).padding(22)
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .onChange(of: showSources || showHelp) { _, covered in
            if !active && !covered { session.suspend(mute: true) }
            session.cover(covered)
        }
        .onChange(of: reduced, initial: true) { _, value in session.reduceMotion(value) }
        .onChange(of: active, initial: true) { _, value in if !value { session.suspend(mute: true) } }
        .onChange(of: session.hud.passes) { old, new in
            if new > old && active && !stopped { feedback(0.74) }
        }
        .task(id: session.hud.passes) {
            guard session.hud.passes > 0 else { recentlyPassed = false; return }
            recentlyPassed = true
            do { try await Task.sleep(for: .milliseconds(850)) } catch { return }
            recentlyPassed = false
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)) { note in
            if let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue {
                session.suspend(mute: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { note in
            if let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
               reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                session.suspend(mute: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereLostNotification)
            .merge(with: NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification))
            .receive(on: RunLoop.main)) { _ in session.suspend(mute: true) }
        .onDisappear { session.suspend(mute: true) }
    }
}
