import AVFoundation
import Foundation

/// The node captures this lifetime token, never DriveSession, a view or the engine.
/// SD audio storage is freed only after the last render block has returned.
private final class DriveMixStorage: @unchecked Sendable {
    let bus: OpaquePointer

    init?(resources: URL) {
        let url = resources.appendingPathComponent("comfort.sdb")
        guard let bank = try? Data(contentsOf: url, options: .mappedIfSafe),
              let handle = bank.withUnsafeBytes({ (raw: UnsafeRawBufferPointer) in
                  sd_create(raw.baseAddress, raw.count)
              }) else { return nil }
        bus = handle
    }

    deinit { sd_release(bus) }

    // Created outside the main actor. The real-time thread reads atomics
    // and writes two non-interleaved Float32 buffers. No dispatch or file reads.
    func node(format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [self] _, _, frames, buffers in
            if frames == 0 { return noErr }
            let channels = UnsafeMutableAudioBufferListPointer(buffers)
            let bytes = Int(frames) * MemoryLayout<Float>.stride
            guard channels.count == 2, channels[0].mNumberChannels == 1,
                  channels[1].mNumberChannels == 1,
                  Int(channels[0].mDataByteSize) >= bytes,
                  Int(channels[1].mDataByteSize) >= bytes,
                  let left = channels[0].mData?.assumingMemoryBound(to: Float.self),
                  let right = channels[1].mData?.assumingMemoryBound(to: Float.self)
            else { return -50 }
            sd_mix(bus, left, right, frames)
            return noErr
        }
    }
}

/// Each start gets its own storage and engine. Serialize session work across
/// screens too: an old screen must finish restoring the category before the
/// next one starts. Never wait on AVAudioSession or disk from the main actor.
private final class DriveSoundRun: @unchecked Sendable {
    private static let queue = DispatchQueue(label: "app.spector.drive.audio", qos: .userInitiated)

    // Control handoff only. Never held across engine/session calls or used by
    // the render callback. The worker publishes the initial state before the
    // main actor takes over sd_publish_traffic's single producer slot.
    private let lock = NSLock()
    private var cancelled = false
    private var failed = false
    private var last: DriveMotion?
    private var pendingHorn = false
    private var storage: DriveMixStorage?
    private var running: AVAudioEngine?

    // Worker-only state, including partial setup that must be rolled back.
    private var engine: AVAudioEngine?
    private var activated = false
    private var previous: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?
    private let resources: URL

    init(_ motion: DriveMotion, resources: URL) {
        self.resources = resources
        last = motion
    }

    func begin() {
        Self.queue.async { [self] in
            guard configure() else {
                lock.withLock { failed = true }
                teardown()
                return
            }
            lock.withLock { if !cancelled { running = engine } }
        }
    }

    /// Pending is a valid state. DriveSession handles a failed start or a
    /// stopped graph on its next simulation tick, without auto-reactivation.
    var isRunning: Bool {
        let (alive, audio) = lock.withLock { (!cancelled && !failed, running) }
        return alive && (audio?.isRunning ?? true)
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    private func configure() -> Bool {
        guard !isCancelled, let store = DriveMixStorage(resources: resources),
              let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)
        else { return false }
        let session = AVAudioSession.sharedInstance()
        let category = session.category
        // Leave a call, recorder or voice-guidance session alone. Ambient
        // coexists with other apps and respects the iPhone silent switch.
        guard !isCancelled, category == .ambient || category == .soloAmbient else { return false }
        do {
            if category == .soloAmbient {
                let saved = (category, session.mode, session.categoryOptions)
                try session.setCategory(.ambient, mode: .default)
                previous = saved
            }
            guard !isCancelled else { return false }
            try session.setActive(true)
            activated = true
            guard !isCancelled else { return false }
            let audio = AVAudioEngine()
            engine = audio
            let output = audio.outputNode.outputFormat(forBus: 0)
            guard output.sampleRate > 0, output.channelCount > 0 else { return false }
            let generator = store.node(format: format)
            audio.attach(generator)
            audio.connect(generator, to: audio.mainMixerNode, format: format)
            audio.prepare()
            let ready = lock.withLock {
                guard !cancelled, let motion = last else { return false }
                publish(motion, to: store)
                last = nil
                if pendingHorn { sd_horn(store.bus) }
                storage = store
                return true
            }
            guard ready, !isCancelled, session.category == .ambient else { return false }
            try audio.start()
            return audio.isRunning && !isCancelled
        } catch {
            return false
        }
    }

    private func publish(_ motion: DriveMotion, to storage: DriveMixStorage) {
        sd_publish(storage.bus, motion.vehicle, Int32(motion.signal))
        withUnsafePointer(to: motion.vehicle) { player in
            withUnsafePointer(to: motion.traffic) { flow in
                sd_publish_traffic(storage.bus, player, flow)
            }
        }
    }

    func update(_ motion: DriveMotion) {
        let current = lock.withLock {
            if storage == nil && !cancelled && !failed { last = motion }
            return storage
        }
        if let current { publish(motion, to: current) }
    }

    func horn() {
        lock.withLock {
            if let storage { sd_horn(storage.bus) }
            else if !cancelled && !failed { pendingHorn = true }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            running = nil
            if let storage { sd_retire(storage.bus) }
        }
        Self.queue.async { [self] in teardown() }
    }

    private func teardown() {
        engine?.stop()
        engine = nil
        lock.withLock { storage = nil }
        // A pre-existing ambient session may be shared with another client.
        // Only deactivate and restore a category this run actually changed.
        guard let previous else { return }
        self.previous = nil
        let session = AVAudioSession.sharedInstance()
        if session.category == .ambient && session.mode == .default {
            if activated { try? session.setActive(false, options: .notifyOthersOnDeactivation) }
            try? session.setCategory(previous.0, mode: previous.1, options: previous.2)
        }
    }
}

@MainActor
final class DriveSound {
    private let resources: URL?
    private var run: DriveSoundRun?
    var isRunning: Bool { run?.isRunning == true }

    init(resources: URL?) { self.resources = resources }

    /// Accept an explicit speaker, horn or resume request. A pending start
    /// remembers only the latest telemetry and one horn tap, never a backlog.
    func start(_ motion: DriveMotion) -> Bool {
        if isRunning { return true }
        stop()
        guard let resources, resources.isFileURL else { return false }
        let next = DriveSoundRun(motion, resources: resources)
        run = next
        next.begin()
        return true
    }

    func update(_ motion: DriveMotion) { run?.update(motion) }
    func horn() { run?.horn() }
    func stop() {
        run?.cancel()
        run = nil
    }
    deinit { run?.cancel() }
}
