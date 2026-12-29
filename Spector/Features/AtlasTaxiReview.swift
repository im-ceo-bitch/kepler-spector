import SwiftUI
import CoreLocation

/// Shown before the user supplies passenger credentials. No network access
/// or location request occurs when this summary appears.
struct TaxiIntentSummary: View {
    let intent: AtlasTaxiIntent
    @Environment(\.locale) private var locale

    var body: some View {
        TripCard {
            VStack(alignment: .leading, spacing: 12) {
                if let origin = intent.origin {
                    row(origin, key: "address.pickup", icon: "circle.inset.filled")
                    Divider()
                }
                row(intent.destination, key: "address.destination", icon: "flag.fill")
            }
        }
        .accessibilityIdentifier("taxi.summary")
    }

    private func row(_ stop: AtlasStop, key: String, icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: SpectorCopy.text(key, locale: locale)).font(.caption).foregroundStyle(.secondary)
                Text(verbatim: stop.title).font(.headline)
                if let number = stop.doorNumber {
                    Text(verbatim: SpectorCopy.text("journey.door", locale: locale) + " " + number.formatted(.number.locale(locale)))
                        .font(.footnote)
                }
            }
        } icon: { Image(systemName: icon) }
        .accessibilityElement(children: .combine)
    }
}

/// Road side is relative to the vehicle, including in a right-to-left UI.
/// A point-to-point offset is not a walking distance or a promise of access.
struct TaxiStopEvidence: View {
    let place: RidePlace
    @Environment(\.locale) private var locale

    var body: some View {
        if let stop = place.directedStop {
            let metres = CLLocation(latitude: stop.requested.latitude, longitude: stop.requested.longitude)
                .distance(from: CLLocation(latitude: stop.road.latitude, longitude: stop.road.longitude))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: SpectorCopy.text(stop.sideKey, locale: locale))
                if metres >= 1, metres.isFinite {
                    let value = Measurement(value: metres.rounded(), unit: UnitLength.meters)
                        .formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(locale))
                    Text(verbatim: SpectorCopy.text("taxi.offset", locale: locale) + " " + value)
                }
            }.font(.footnote).foregroundStyle(.secondary)
        }
    }
}

@MainActor
struct AtlasTaxiReview: View {
    private enum Editor: String, Identifiable {
        case pickup, dropoff
        var id: String { rawValue }
        var pickupRole: Bool { self == .pickup }
    }

    @ObservedObject var store: TripStore
    @ObservedObject var location: LocationProvider
    @State private var transfer: AtlasTaxiTransfer
    let finish: () -> Void
    @State private var editor: Editor?
    @State private var issue: String?
    @State private var applied = false
    @Environment(\.locale) private var locale
    @Environment(\.dismiss) private var dismiss

    init(store: TripStore, location: LocationProvider, transfer: AtlasTaxiTransfer, finish: @escaping () -> Void) {
        self.store = store
        self.location = location
        _transfer = State(initialValue: transfer)
        self.finish = finish
    }

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var current: Bool { store.acceptsTaxiTransfer(transfer) && !applied }
    private var editable: Bool { current && transfer.insideRelease && store.networkAvailable }
    private var complete: Bool { transfer.pickup != nil && transfer.dropoff != nil }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    TripInlineNotice(title: "backend.sandboxNotice", symbol: "info.circle")
                    if !current && !applied {
                        TripInlineNotice(title: "booking.editUnavailable", warning: true)
                    } else if !transfer.insideRelease {
                        TaxiIntentSummary(intent: transfer.intent)
                        TripInlineNotice(title: "taxi.outside", symbol: "map", warning: true)
                            .accessibilityIdentifier("taxi.outside")
                    } else {
                        if let preferred = transfer.intent.preferredFare, !store.supportedFares.contains(preferred) {
                            TripInlineNotice(title: "passenger.changeClass", symbol: "car.side", warning: true)
                        }
                        Text(verbatim: copy("taxi.check")).font(.headline)
                        TripCard {
                            VStack(spacing: 12) {
                                endpoint(.pickup, hint: transfer.intent.origin, value: transfer.pickup)
                                Divider()
                                endpoint(.dropoff, hint: transfer.intent.destination, value: transfer.dropoff)
                            }
                        }.disabled(!editable)
                        if !store.networkAvailable {
                            TripInlineNotice(title: "sync.offline", symbol: "wifi.slash", warning: true)
                        }
                        if !transfer.scope.directed {
                            TripInlineNotice(title: "taxi.legacy", symbol: "road.lanes")
                        }
                        if let issue { TripInlineNotice(title: issue, warning: true) }
                        Text(verbatim: copy("taxi.noOrder")).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(SpectorDesign.Space.page)
            }
            .safeAreaInset(edge: .bottom) {
                if current && transfer.insideRelease {
                    SpectorPrimaryButton(title: complete ? "taxi.fares" :
                        (transfer.pickup == nil ? "pin.directedPickup" : "pin.directedDropoff"),
                        enabled: editable && editor == nil) {
                        if !complete {
                            open(transfer.pickup == nil ? .pickup : .dropoff)
                        } else if let error = store.applyTaxiTransfer(transfer) {
                            issue = error.titleKey
                        } else {
                            applied = true
                            finish()
                        }
                    }.accessibilityIdentifier("taxi.next")
                    .padding(SpectorDesign.Space.page).background(.bar)
                }
            }
            .navigationTitle(copy("taxi.request")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(copy("common.close")) { dismiss() }.accessibilityIdentifier("taxi.close")
                }
            }
            .sheet(item: $editor) { item in
                if current && transfer.insideRelease, let connection = store.connection {
                    if let hint = item.pickupRole ? transfer.intent.origin : transfer.intent.destination {
                        let previous = item.pickupRole ? transfer.pickup : transfer.dropoff
                        SpectorPinPicker(connection: connection, service: store.mapService, pickup: item.pickupRole,
                            start: hint.point,
                            source: previous?.directedStop == nil && previous?.pickupInfo != nil ? nil : previous?.passengerPin,
                            atlasHint: TaxiEntranceHint(point: hint.point, title: hint.title, number: hint.doorNumber),
                            enabled: editable) { point in
                            guard editor == item else { return }
                            issue = accept(point, item)?.titleKey
                            editor = nil
                        }
                    } else {
                        AddressSearchView(store: store, location: location, target: .pickup) { point in
                            accept(point, item)
                        }
                    }
                } else {
                    Button(copy("common.close")) { editor = nil }
                }
            }
        }
    }

    private func accept(_ point: RidePlace, _ item: Editor) -> DraftEditError? {
        guard editor == item, editable else { return .unavailable }
        do {
            try transfer.select(point, pickup: item.pickupRole)
            return nil
        } catch { return (error as? DraftEditError) ?? .invalidPoint }
    }

    private func open(_ item: Editor) {
        guard editable, editor == nil else { return }
        issue = nil
        editor = item
    }

    private func endpoint(_ item: Editor, hint: AtlasStop?, value: RidePlace?) -> some View {
        Button { open(item) } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: item.pickupRole ? "circle.inset.filled" : "flag.fill")
                    .frame(width: 22).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: copy(item.pickupRole ? "address.pickup" : "address.destination"))
                        .font(.caption).foregroundStyle(.secondary)
                    Text(verbatim: value?.name ?? hint?.title ?? copy("pin.directedPickup"))
                        .font(.body.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                    if value == nil, let number = hint?.doorNumber {
                        Text(verbatim: copy("journey.door") + " " + number.formatted(.number.locale(locale)))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let value { TaxiStopEvidence(place: value) }
                    Label(copy(value == nil ? "taxi.verify" : "taxi.selected"),
                          systemImage: value == nil ? "map" : "checkmark.circle.fill").font(.footnote.weight(.medium))
                }.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.secondary)
            }.contentShape(Rectangle()).multilineTextAlignment(.leading)
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier("taxi." + item.rawValue)
    }
}
