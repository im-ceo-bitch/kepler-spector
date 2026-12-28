import Foundation
import CoreLocation
import Combine
import UIKit

/// No background entitlement, auto-resume, location forwarding, or diagnostic logging.
/// Only this panel owns the manager. Authorization and recording require separate actions.
@MainActor
final class FieldRecorder: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var saved: FieldJournal.Header?
    @Published private(set) var mode: FieldJournal.Mode?
    @Published private(set) var samples = 0
    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var status: String?
    @Published private(set) var review = [FieldJournal.Record]()
    @Published private(set) var hasArchive = false
    private let manager = CLLocationManager()
    private var journal: FieldJournal?
    private var vault: FieldVault?
    private var area: AtlasCatalog.Region?
    private var began = ContinuousClock.now
    private var nextSample = ContinuousClock.now
    private var deadline: Task<Void, Never>?
    var permitted: Bool { authorization == .authorizedWhenInUse || authorization == .authorizedAlways }
    var active: Bool { mode == .recording || mode == .paused }

    override init() {
        super.init()
        authorization = manager.authorizationStatus
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        manager.distanceFilter = kCLDistanceFilterNone
        manager.delegate = self
    }

    func refresh() {
        guard !active else { return }
        do {
            let existing = try FieldVault.open()
            saved = existing?.manifest.header
            hasArchive = existing != nil
            if !hasArchive { review = []; samples = 0; mode = nil }
        } catch {
            review = []
            saved = nil
            status = "field.failure"
            hasArchive = FieldVault.exists
        }
    }

    func requestPermission() {
        guard !active, authorization == .notDetermined else { return }
        manager.requestWhenInUseAuthorization()
    }

    func start(_ region: AtlasCatalog.Region, consent: Bool, language: String) {
        guard UIApplication.shared.applicationState == .active, permitted, !active, !hasArchive, consent else { return }
        do {
            let now = Date()
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown"
            let fresh = try FieldJournal(consent: consent, region: region, at: now, build: build, language: language)
            vault = try FieldVault.start(fresh.header)
            journal = fresh
            saved = fresh.header
            area = region
            hasArchive = true
            began = .now
            nextSample = began
            status = nil
            append(.start)
            guard mode == .recording else { return }
            manager.startUpdatingLocation()
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3600)) } catch { return }
                if self?.active == true { self?.stop(.limit) }
            }
        } catch { status = "field.failure"; refresh() }
    }

    func pause(_ event: FieldJournal.Event = .pause) {
        if mode == .recording { manager.stopUpdatingLocation(); append(event) }
    }

    func resume() {
        guard UIApplication.shared.applicationState == .active, mode == .paused, permitted else { return }
        status = nil
        append(.resume)
        if mode == .recording { nextSample = .now; manager.startUpdatingLocation() }
    }

    func stop(_ reason: FieldJournal.Event = .stop) {
        guard active else { return }
        manager.stopUpdatingLocation()
        append(reason)
    }

    func inactive() {
        review = []
        pause(.inactive)
    }

    func erase() {
        manager.stopUpdatingLocation()
        clearActive()
        review = []
        saved = nil
        samples = 0
        mode = nil
        do { try FieldVault.erase(); hasArchive = false; status = nil }
        catch { hasArchive = FieldVault.exists; status = "field.failure" }
    }

    func inspect() {
        guard !active, UIApplication.shared.applicationState == .active else { return }
        do {
            guard let vault = try FieldVault.open() else { refresh(); return }
            review = try vault.records()
            samples = review.filter { $0.event == .sample }.count
        } catch { status = "field.failure" }
    }

    private func clearActive() {
        deadline?.cancel()
        deadline = nil
        journal = nil
        vault = nil
        area = nil
    }

    private func append(_ event: FieldJournal.Event, value: FieldJournal.Observation? = nil) {
        guard var log = journal, var storage = vault else { return }
        let elapsed = began.duration(to: .now).components
        let ms = Int(elapsed.seconds * 1000 + elapsed.attoseconds / 1_000_000_000_000_000)
        do {
            let record = try log.append(event, received: Date(), ms: ms, observation: value)
            try storage.save(record)
            journal = log
            vault = storage
            samples = log.samples
            mode = log.mode
            if log.mode == .ended {
                manager.stopUpdatingLocation()
                clearActive()
                if record.event == .limit { status = "field.limit" }
            }
        } catch FieldJournal.Issue.invalid {
            // Reject stale cached fixes from before consent and out-of-order updates.
        } catch {
            manager.stopUpdatingLocation()
            clearActive()
            mode = .ended
            status = "field.failure"
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if !permitted && active { stop(.revoked); status = "field.denied" }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard mode == .recording else { return }
        if (error as? CLError)?.code == .denied { stop(.revoked); status = "field.denied" }
        else { pause(); status = "field.unavailable" }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard mode == .recording, permitted, UIApplication.shared.applicationState == .active, let area,
              let fix = locations.last, ContinuousClock.now >= nextSample else { return }
        let stationary = fix.speed >= 0 && fix.speed < 0.7
        nextSample = .now.advanced(by: .milliseconds(stationary ? 4500 : 850))
        let point = GeoPoint(fix.coordinate)
        guard point.isValid else { append(.unavailable); return }
        guard area.contains(point) else { append(.outside); status = "field.outside"; return }
        status = nil
        let value = FieldJournal.Observation(point: point, sourceUTC: fix.timestamp, received: Date(),
            reducedPrecision: manager.accuracyAuthorization == .reducedAccuracy,
            simulated: fix.sourceInformation?.isSimulatedBySoftware, accessory: fix.sourceInformation?.isProducedByAccessory,
            horizontal: fix.horizontalAccuracy, vertical: fix.verticalAccuracy, altitude: fix.altitude,
            course: fix.course, courseAccuracy: fix.courseAccuracy, speed: fix.speed, speedAccuracy: fix.speedAccuracy)
        append(.sample, value: value)
    }
}
