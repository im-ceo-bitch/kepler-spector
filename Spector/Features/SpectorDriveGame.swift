import SwiftUI
import MetalKit
import AVFoundation

@MainActor
private final class DriveSession: ObservableObject {
    struct Dashboard: Equatable {
        var speed = 0
        var metres = Int(DriveMotion.finish)
        var signal = 0
        var started = false
    }

    @Published var hud = Dashboard()
    @Published var paused = false
    @Published var done = false
    @Published var hazards = false
    var motion = DriveMotion()
    private var audio: AVAudioPlayer?
    private var last: CFTimeInterval?
    private var nextUpdate: CFTimeInterval = 0

    func tick(_ time: CFTimeInterval) {
        guard !paused && !done else { return }
        let dt = time - (last ?? time)
        last = time
        motion.hazards = hazards
        motion.advance(Float(dt))
        if time >= nextUpdate || motion.finished {
            let current = Dashboard(speed: Int((motion.speed * 3.6).rounded()),
                                    metres: Int(ceil(DriveMotion.finish - motion.y)),
                                    signal: Int(motion.signal), started: motion.started)
            if current != hud { hud = current }
            nextUpdate = time + 0.08
        }
        if motion.finished {
            done = true
            motion.clearPedals()
            audio?.stop()
        }
    }
    func horn() {
        guard !paused && !done else { return }
        if audio == nil, let url = Bundle.main.url(forResource: "horn", withExtension: "wav", subdirectory: "SpectorDrive") {
            audio = try? AVAudioPlayer(contentsOf: url)
            audio?.volume = 0.55
        }
        audio?.currentTime = 0
        audio?.play()
    }
    func suspend() {
        motion.clearPedals()
        last = nil
        audio?.stop()
        if !done { paused = true }
    }
    func restart() {
        motion = DriveMotion()
        hud = Dashboard()
        done = false
        hazards = false
        paused = false
        nextUpdate = 0
        last = nil
    }
}

@MainActor
private final class DriveSurface: MTKView {
    var session: DriveSession?
    var renderer: DriveRenderer?
    var failed: (() -> Void)?
    override func draw(_ rect: CGRect) {
        guard let session, let renderer, !isPaused, drawableSize.height > 0 else { return }
        session.tick(CACurrentMediaTime())
        let ratio = Float(drawableSize.width / drawableSize.height)
        if !renderer.render(in: self, uniforms: session.motion.uniforms(aspect: ratio)) {
            isPaused = true
            DispatchQueue.main.async { [weak self] in self?.failed?() }
        }
    }
}

@MainActor
private struct DriveCanvas: UIViewRepresentable {
    let session: DriveSession
    let active: Bool
    let fail: () -> Void

    func makeUIView(context: Context) -> DriveSurface {
        let surface = DriveSurface(frame: .zero, device: MTLCreateSystemDefaultDevice())
        surface.isPaused = true
        surface.enableSetNeedsDisplay = false
        surface.autoResizeDrawable = true
        surface.contentScaleFactor = min(UIScreen.main.scale, 2)
        surface.preferredFramesPerSecond = 60
        surface.session = session
        surface.failed = fail
        surface.renderer = DriveRenderer(view: surface)
        if surface.renderer == nil { DispatchQueue.main.async { fail() } }
        return surface
    }

    func updateUIView(_ view: DriveSurface, context: Context) {
        view.failed = fail
        view.isPaused = !active || view.renderer == nil
    }

    static func dismantleUIView(_ view: DriveSurface, coordinator: ()) {
        view.isPaused = true
        view.failed = nil
        view.session = nil
        view.renderer = nil
        view.releaseDrawables()
    }
}

private struct DriveKey: View {
    let symbol: String
    let text: String
    var showTitle = false
    var highlight = false
    var color = Color.white
    let onHold: (Bool) -> Void
    @GestureState private var pressed = false
    @State private var accessibilityHeld = false
    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 21, weight: .semibold))
            if showTitle {
                Text(verbatim: text).font(.system(size: 10, weight: .bold)).lineLimit(1).minimumScaleFactor(0.64)
            }
        }
        .frame(maxWidth: .infinity).frame(height: 65)
        .foregroundStyle(pressed || accessibilityHeld ? Color.black : color)
        .background(pressed || accessibilityHeld ? color : Color.black.opacity(0.52), in: RoundedRectangle(cornerRadius: 21))
        .overlay(RoundedRectangle(cornerRadius: 21).stroke(highlight ? Color.orange : color.opacity(0.28), lineWidth: highlight ? 2 : 1))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).updating($pressed) { _, current, _ in current = true })
        .onChange(of: pressed) { _, value in onHold(value) }
        .onDisappear { onHold(false) }
        .accessibilityLabel(Text(verbatim: text)).accessibilityAddTraits(.isButton)
        .accessibilityAction {
            accessibilityHeld.toggle()
            onHold(accessibilityHeld)
        }
    }
}

@MainActor
struct SpectorDriveGame: View {
    let active: Bool
    let fail: () -> Void
    @EnvironmentObject private var preferences: AppPreferences
    @StateObject private var session = DriveSession()

    private func tr(_ key: String) -> String { preferences.localized("drive." + key) }
    private func icon(_ symbol: String, _ key: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(on ? Color.orange : .white)
                .frame(width: 44, height: 44)
                .background(.black.opacity(0.42), in: Circle())
        }.buttonStyle(.plain).accessibilityLabel(Text(verbatim: tr(key)))
    }

    private var controls: some View {
        VStack {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tr("place")).font(.headline).lineLimit(1).minimumScaleFactor(0.65)
                    Text(verbatim: "\(session.hud.metres) " + tr("unit")).font(.subheadline.monospacedDigit())
                }.shadow(radius: 4)
                Spacer(minLength: 2)
                icon("speaker.wave.2.fill", "horn") { session.horn() }
                icon("exclamationmark.triangle", "hazard", on: session.hazards) { session.hazards.toggle() }
                icon("camera.rotate", "camera") { session.motion.mode = (session.motion.mode + 1) % 4 }
                icon("pause.fill", "pause") { session.suspend() }
            }
            Spacer()
            if !session.hud.started {
                Text(verbatim: tr("hold")).font(.footnote.weight(.medium))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.black.opacity(0.55), in: Capsule())
            }
            HStack(alignment: .center, spacing: 6) {
                DriveKey(symbol: "chevron.left", text: tr("left"), highlight: session.hud.signal == -1 || session.hud.signal == 2) { session.motion.left = $0 }
                DriveKey(symbol: "chevron.right", text: tr("right"), highlight: session.hud.signal >= 1) { session.motion.right = $0 }
                VStack(spacing: 0) {
                    Text(verbatim: String(session.hud.speed))
                        .font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
                    Text(verbatim: tr("speed")).font(.system(size: 10, weight: .medium))
                }.frame(width: 57).shadow(radius: 5)
                DriveKey(symbol: "line.3.horizontal", text: tr("brake"), showTitle: true, color: .init(red: 1, green: 0.61, blue: 0.56)) { session.motion.brake = $0 }
                DriveKey(symbol: "chevron.up.2", text: tr("gas"), showTitle: true, color: .init(red: 0.76, green: 1, blue: 0.79)) { session.motion.gas = $0 }
            }.environment(\.layoutDirection, .leftToRight)
        }.padding(.horizontal, 13).padding(.vertical, 12)
    }
    var body: some View {
        ZStack {
            DriveCanvas(session: session, active: active && !session.paused && !session.done, fail: fail)
            LinearGradient(colors: [.black.opacity(0.28), .clear, .clear, .clear, .black.opacity(0.4)],
                           startPoint: .top, endPoint: .bottom).allowsHitTesting(false)
            if session.paused || session.done {
                Color.black.opacity(0.42)
                VStack(spacing: 16) {
                    Text(verbatim: tr(session.done ? "finish" : "pause")).font(.title2.bold())
                    if !session.done {
                        Button { session.paused = false } label: {
                            Text(verbatim: tr("resume")).font(.headline).padding()
                                .frame(maxWidth: 240).foregroundStyle(.black).background(.white, in: Capsule())
                        }
                    }
                    Button { session.restart() } label: {
                        Text(verbatim: tr("reset")).font(.headline).padding()
                            .frame(maxWidth: 240).background(.black.opacity(0.64), in: Capsule())
                    }
                }.buttonStyle(.plain)
            } else {
                controls
            }
        }
        .foregroundStyle(.white)
        .onChange(of: active) { _, value in if !value { session.suspend() } }
        .onDisappear { session.suspend() }
    }
}
