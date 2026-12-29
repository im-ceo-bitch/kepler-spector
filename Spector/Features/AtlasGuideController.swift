import AVFoundation
import Combine
import CoreLocation
import UIKit

struct AtlasDriveLaunch: Identifiable {
    let id = UUID()
    let planner: AtlasRouting
    let catalog: AtlasCatalog
    let region: AtlasCatalog.Region
    let start: GeoPoint
    let destination: AtlasStop
    let priority: AtlasRoutePriority
    let language: String
    let locale: Locale
    var traffic: AtlasTrafficStore? = nil
}

/// Owns one foreground navigation session. These fixes are deliberately
/// independent of pickup selection, the field recorder and ride telemetry.
@MainActor
final class AtlasGuideController: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var trip: AtlasDriveSession
    @Published private(set) var muted: Bool
    @Published private(set) var manualPause = false
    @Published private(set) var signalTimeout = false
    let launch: AtlasDriveLaunch
    let words: AtlasGuideText
    let voice: AVSpeechSynthesisVoice?
    private let speech = AVSpeechSynthesizer()
    private let manager = CLLocationManager()
    private var active = false
    private var started: Date?
    private var previousIdlePolicy: Bool?
    private var calculating: UUID?
    private var task: Task<Void, Never>?
    private var lastSpokenStep: Int?
    private var lastReception: Date?
    private var observedRevision: UUID?

    init(launch: AtlasDriveLaunch) {
        self.launch = launch
        let text = AtlasGuideText(locale: launch.locale)
        words = text
        // A device can have only another regional voice for this language.
        // Never substitute a voice that does not understand the directions.
        voice = AVSpeechSynthesisVoice(language: text.voice)
            ?? AVSpeechSynthesisVoice.speechVoices().first {
                Locale(identifier: $0.language).language.languageCode?.identifier == text.code
            }
        muted = UserDefaults.standard.bool(forKey: "spector.guidance.muted")
        trip = AtlasDriveSession(region: launch.region, destination: launch.destination.point, priority: launch.priority)
        super.init()
        // The report can expire while the map or location permission loads.
        refreshTraffic(at: Date(), force: true)
        speech.usesApplicationAudioSession = false
        manager.activityType = .automotiveNavigation
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.delegate = self
    }

    func activate() {
        guard !manualPause, !active, trip.state != .arrived else { return }
        active = true
        signalTimeout = false
        trip.resume()
        authorize()
    }

    private func authorize() {
        guard active else { return }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            guard manager.accuracyAuthorization == .fullAccuracy else {
                deactivate(.denied)
                return
            }
            guard started == nil else { return }
            started = Date()
            lastReception = nil
            previousIdlePolicy = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            manager.startUpdatingLocation()
        default: deactivate(.denied)
        }
    }

    private func stopUpdates() {
        active = false
        started = nil
        lastReception = nil
        manager.stopUpdatingLocation()
        if let previousIdlePolicy {
            UIApplication.shared.isIdleTimerDisabled = previousIdlePolicy
            self.previousIdlePolicy = nil
        }
        task?.cancel()
        task = nil
        calculating = nil
    }

    func deactivate(_ cause: AtlasDriveSession.State = .paused) {
        stopUpdates()
        silence()
        trip.suspend(cause)
    }

    func pause() {
        manualPause = true
        deactivate()
    }

    func retry() {
        manualPause = false
        deactivate()
        activate()
    }

    func toggleVoice() {
        muted.toggle()
        UserDefaults.standard.set(muted, forKey: "spector.guidance.muted")
        if muted { silence() } else { repeatInstruction() }
    }

    func repeatInstruction() {
        let now = Date()
        if refreshTraffic(at: now) { respond(); return }
        guard let next = trip.next, let gap = trip.distanceToNext, gap >= 10,
              let stamp = trip.current?.timestamp, (0...8).contains(now.timeIntervalSince(stamp)) else { return }
        say(words.instruction(next, in: gap), step: next.id)
    }

    private func silence() {
        speech.stopSpeaking(at: .immediate)
        lastSpokenStep = nil
    }

    private func say(_ text: String, step: Int? = nil) {
        guard active, UIApplication.shared.applicationState == .active, !muted, let voice else { return }
        silence()
        lastSpokenStep = step
        let phrase = AVSpeechUtterance(string: text)
        phrase.voice = voice
        phrase.rate = AVSpeechUtteranceDefaultSpeechRate
        speech.speak(phrase)
    }

    private func currentTraffic(at now: Date) -> AtlasTrafficSnapshot? {
        guard let snapshot = launch.traffic?.snapshot, snapshot.regionID == launch.region.id,
              snapshot.graph == launch.region.graph_sha256, snapshot.fresh(at: now) else { return nil }
        return snapshot
    }

    @discardableResult
    private func refreshTraffic(at now: Date, force: Bool = false) -> Bool {
        let revision = launch.traffic?.revision
        let unavailable = trip.trafficExpires != nil && launch.traffic?.snapshot == nil
        let missedReport = active && launch.traffic?.withdrawn == true && !trip.closuresUnverified
        guard force || revision != observedRevision || trip.trafficExpired(at: now) || unavailable || missedReport
        else { return false }
        observedRevision = revision
        let changed = trip.updateTraffic(currentTraffic(at: now), now: now)
        // If guidance opened after an expiry, even the last closure IDs
        // may be unknown. Wait for a fresh report before starting a route.
        if missedReport && !trip.closuresUnverified && trip.state != .noRoute {
            trip.suspend(.noRoute)
            return true
        }
        return changed
    }

    /// A closure must also interrupt a prompt already playing.
    func trafficChanged() {
        // Continue to remember exactly which roads were reported while paused.
        if refreshTraffic(at: Date()), active { respond() }
    }

    func tick(now: Date) {
        guard active, let started else { return }
        trip.expire(now: now)
        if refreshTraffic(at: now) { respond() }
        if trip.state != .tracking { silence() }
        if trip.request == nil && calculating != nil {
            task?.cancel()
            task = nil
            calculating = nil
        }
        let timeout = now.timeIntervalSince(lastReception ?? started) > 15
        if timeout != signalTimeout { signalTimeout = timeout }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) { authorize() }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard active else { return }
        if (error as? CLError)?.code == .denied {
            deactivate(.denied)
        } else {
            silence()
            task?.cancel()
            calculating = nil
            trip.suspend(.uncertain)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard active, let started, let fix = locations.last, fix.timestamp >= started,
              UIApplication.shared.applicationState == .active else { return }
        let now = Date()
        guard (0...8).contains(now.timeIntervalSince(fix.timestamp)) else { tick(now: now); return }
        let speed = AtlasDriveSpeed.measured(fix.speed, accuracy: fix.speedAccuracy)
        let heading = (0...35).contains(fix.courseAccuracy) && (0..<360).contains(fix.course) ? fix.course : -1
        // The matcher models a minimum radius of one metre. Accept a more
        // precise receiver without ever rounding a negative accuracy up.
        let radius = fix.horizontalAccuracy
        let point = AtlasProgress.Fix(point: GeoPoint(fix.coordinate), timestamp: fix.timestamp,
            accuracy: (0..<1).contains(radius) ? 1 : radius, speed: speed ?? -1, course: heading)
        trip.consume(point, now: now)
        refreshTraffic(at: now)
        if trip.current?.timestamp == fix.timestamp { lastReception = now; signalTimeout = false }
        respond()
    }

    private func respond() {
        guard active else { return }
        if trip.state != .tracking || (lastSpokenStep != nil && trip.next?.id != lastSpokenStep) { silence() }
        switch trip.speech {
        case .instruction(let cue):
            // If a second maneuver was folded into this utterance, keep it
            // alive long enough to finish after passing the first turn.
            say(words.spoken(.instruction(cue)), step: cue.then == nil ? cue.step.id : nil)
        case .rerouted: say(words.spoken(.rerouted))
        case .arrived:
            say(words.spoken(.arrived))
            stopUpdates()
            return
        case nil: break
        }
        guard let request = trip.request else {
            if calculating != nil { task?.cancel(); task = nil; calculating = nil }
            return
        }
        guard request.id != calculating else { return }
        task?.cancel()
        calculating = request.id
        let input = launch
        let revision = input.traffic?.revision
        let snapshot = currentTraffic(at: Date())
        // Retain closure IDs even if the report expires during calculation.
        trip.updateTraffic(snapshot, now: Date())
        task = Task { [weak self] in
            let result: Result<AtlasDrivePath, Error>
            do {
                result = .success(try await request.calculate(planner: input.planner, catalog: input.catalog,
                    region: input.region, language: input.language, traffic: snapshot))
            } catch { result = .failure(error) }
            guard !Task.isCancelled, let self, self.active, self.calculating == request.id else { return }
            self.calculating = nil
            self.task = nil
            let now = Date()
            self.refreshTraffic(at: now, force: true)
            if case .failure = result, revision != input.traffic?.revision || snapshot?.fresh(at: now) == false {
                self.trip.replaceCalculation(request.id, now: now)
            } else {
                self.trip.complete(request.id, result: result, now: now)
                // An update could arrive while the graph/turns were loading.
                // Recheck before any instruction or ETA can escape this task.
                self.refreshTraffic(at: now, force: true)
            }
            self.respond()
        }
    }
}
