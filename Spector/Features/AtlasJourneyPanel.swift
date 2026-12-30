import SwiftUI

/// Explicitly opt in to handing one pin back to the connected picker. Neither
/// the local route nor an atlas place identifier can become part of an order.
struct AtlasRidePick {
    let scope: AtlasPassengerScope
    let pickup: Bool
    let choose: (AtlasStop) -> Void
}

struct AtlasStopActions: View {
    let stop: AtlasStop
    let picker: AtlasRidePick?
    let isCurrent: () -> Bool
    let choose: (AtlasJourney.Side) -> Void
    @Environment(\.locale) private var locale
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    @Environment(\.dynamicTypeSize) private var type
    private func endpoint(_ side: AtlasJourney.Side, title: String, icon: String, primary: Bool) -> some View {
        Button { if isCurrent() { choose(side) } } label: {
            ViewThatFits(in: .horizontal) {
                Label(copy(title), systemImage: icon).fixedSize()
                Text(verbatim: copy(title)).fixedSize()
                Text(verbatim: copy(title)).minimumScaleFactor(0.85)
            }
                .font(.body.weight(.semibold)).multilineTextAlignment(.center)
                .foregroundStyle(primary ? Color.spectorSurface : Color.primary)
                .padding(.horizontal, 8).padding(.vertical, 6)
                .frame(maxWidth: .infinity, minHeight: 50)
                .background(primary ? Color.primary : Color.spectorField, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(SpectorPressStyle())
        .accessibilityIdentifier(title)
    }

    var body: some View {
        HStack(spacing: 10) {
            if let picker {
                let allowed = picker.scope.accepts(stop)
                let key = picker.pickup ? "journey.verifyStart" : "journey.verifyEnd"
                Button {
                    if allowed && isCurrent() { picker.choose(stop) }
                } label: {
                    Text(verbatim: copy(allowed ? key : "journey.outside"))
                        .multilineTextAlignment(.center).foregroundStyle(Color.spectorSurface)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Color.primary, in: Capsule())
                }
                .buttonStyle(SpectorPressStyle()).disabled(!allowed).opacity(allowed ? 1 : 0.45)
                .accessibilityIdentifier("journey.verify")
            } else {
                let layout = type.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 8))
                    : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    endpoint(.start, title: "journey.from", icon: "circle.circle.fill", primary: false)
                    endpoint(.end, title: "journey.to", icon: "mappin", primary: true)
                }
            }
        }.controlSize(.large).font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity)
    }
}

extension Color {
    static var atlasRouteAccent: Color { Color(red: 0.035, green: 0.49, blue: 0.99) }
}

@MainActor
struct AtlasJourneyPanel: View {
    @State private var handoff: MapHandoff?
    let journey: AtlasJourney
    let withdrawn: Bool
    let blocked: Bool
    let overview: Bool
    let locating: Bool
    let locate: () -> Void
    let details: () -> Void
    let drive: () -> Void
    let taxi: ((AtlasTaxiIntent) -> Void)?
    let canSearch: Bool
    let search: () -> Void
    let nearby: () -> Void
    let favorites: () -> Void
    let prefer: (AtlasRoutePriority) -> Void
    let swap: () -> Void
    let clear: () -> Void
    let fit: () -> Void
    let retry: () -> Void
    // The atlas also has a standalone overview. The SwiftUI sheet owns
    // expansion and all vertical gestures when hosting this panel.
    var compact = false
    var expand: (() -> Void)? = nil
    var hosted = false
    var catalog: AtlasCatalog? = nil
    var language = "en"
    var selectRoad: ((AtlasRoadSection) -> Void)? = nil
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var preferences: AppPreferences

    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }
    private var format: AtlasDriveFormat { AtlasDriveFormat(locale: locale) }
    private var blue: Color { .atlasRouteAccent }

    private var updatingTimes: Bool { journey.waitingForEstimate }

    private func option(_ priority: AtlasRoutePriority) -> some View {
        let active = priority == journey.priority
        let title = copy(priority == .time ? "journey.time" : "journey.distance")
        let updating = updatingTimes
        let plan = updating ? nil : (active ? journey.route : journey.alternative)
        let waiting = plan == nil && (updating || journey.comparing || journey.pending)
        let unavailable = withdrawn && plan == nil && !waiting
        let fallback = unavailable ? "traffic.conditions" : "common.retry"
        let shape = SpectorDesign.card(19)
        return Button {
            if unavailable { details() } else { prefer(priority) }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 4) {
                    Text(verbatim: title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(active ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if active {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body.weight(.semibold)).foregroundStyle(blue)
                            .accessibilityHidden(true)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.8).combined(with: .opacity))
                    }
                }
                if let plan {
                    ViewThatFits(in: .horizontal) {
                        Text(verbatim: format.summary(plan)).fixedSize()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: format.duration(plan.seconds))
                            Text(verbatim: format.distance(plan.metres)).font(.subheadline)
                        }
                    }
                    .font(.headline).monospacedDigit()
                    .accessibilityIdentifier(active ? "journey.result" : "journey.alternative")
                } else if waiting {
                    ProgressView().controlSize(.small).frame(minHeight: 20)
                } else {
                    Label(copy(fallback), systemImage: unavailable ? "info.circle" : "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12).padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 65, alignment: .leading)
            .background(active ? blue.opacity(0.11) : Color.spectorField, in: shape)
            .overlay { shape.strokeBorder(active ? blue : Color.clear, lineWidth: 1.5) }
            .contentShape(shape)
            .animation(SpectorMotion.selection(reduceMotion: reduceMotion), value: active)
        }
        .disabled(waiting)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(Text(verbatim: plan.map { format.summary($0) }
            ?? copy(waiting ? (updating ? "traffic.updating" : "journey.calculating") : fallback)))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("journey.priority." + priority.rawValue)
    }

    private func action(_ symbol: String, _ key: String, _ handler: @escaping () -> Void) -> some View {
        Button(action: handler) {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: 38, height: 38)
                .background(Color.spectorField, in: Circle())
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel(copy(key)).accessibilityIdentifier(key)
    }

    private func endpoint(_ stop: AtlasStop?, start: Bool) -> some View {
        HStack(spacing: 9) {
            Image(systemName: start ? "circle.circle.fill" : "mappin")
                .foregroundStyle(start ? blue : Color.primary)
                .font(.body.weight(.semibold)).dynamicTypeSize(...DynamicTypeSize.xLarge)
                .frame(width: 18)
                .accessibilityHidden(true)
            Text(verbatim: stop?.title ?? copy(start ? "journey.pickStart" : "journey.pickEnd"))
                .foregroundStyle(stop == nil ? Color.secondary : Color.primary)
                .lineLimit(type.isAccessibilitySize ? nil : (stop == nil || type >= .xxLarge ? 2 : 1))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let number = stop?.doorNumber {
                let label = number.formatted(.number.locale(locale))
                Label(label, systemImage: "door.left.hand.open")
                    .font(.caption.bold()).monospacedDigit()
                    .fixedSize()
                    .accessibilityLabel(copy("journey.door") + " " + label)
            }
        }
    }

    private func stopDescription(_ stop: AtlasStop?, start: Bool) -> String {
        guard let stop else { return copy(start ? "journey.pickStart" : "journey.pickEnd") }
        let side = copy(start ? "road.origin" : "map.destination")
        let entrance = stop.doorNumber.map { copy("journey.door") + " " + $0.formatted(.number.locale(locale)) }
        return [side, stop.title, entrance].compactMap { $0 }.joined(separator: ", ")
    }

    private var stops: some View {
        let layout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))
        return layout {
            Button(action: search) {
                VStack(alignment: .leading, spacing: 7) {
                    endpoint(journey.start, start: true)
                    endpoint(journey.end, start: false)
                }
                .font(.body.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 52)
                .contentShape(Rectangle())
            }
            .disabled(!canSearch)
            .accessibilityLabel(Text(verbatim: stopDescription(journey.start, start: true) + ", " +
                                      stopDescription(journey.end, start: false)))
            .accessibilityHint(copy("atlas.search"))
            .accessibilityIdentifier("journey.stops")
            HStack(spacing: 4) {
                if type.isAccessibilitySize { Spacer(minLength: 0) }
                if journey.start != nil && journey.end != nil {
                    action("arrow.up.arrow.down", "journey.swap", swap)
                }
                action("xmark", "journey.clear", clear)
            }
        }
    }

    private func travelLabel(_ key: String, icon: String, primary: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            Label(copy(key), systemImage: icon).fixedSize()
            Text(verbatim: copy(key)).fixedSize()
            Text(verbatim: copy(key)).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline.weight(.semibold))
        .multilineTextAlignment(.center)
        .foregroundStyle(primary ? Color.spectorSurface : Color.primary)
        .padding(.horizontal, 10).padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(primary ? Color.primary : Color.spectorField, in: Capsule())
        .contentShape(Capsule())
    }

    private var canDrive: Bool { journey.route?.source == .localCar }
    private var hasActions: Bool { canDrive || (taxi != nil && AtlasTaxiIntent(journey) != nil) }

    private var travelActions: some View {
        let layout = type >= .xxLarge
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            if canDrive {
                Button(action: withdrawn ? details : drive) {
                    travelLabel(withdrawn ? "traffic.conditions" : "guide.drive",
                                icon: withdrawn ? "info.circle" : "location.fill", primary: true)
                }
                .disabled(updatingTimes)
                .opacity(updatingTimes ? 0.45 : 1)
                .accessibilityIdentifier("drive.launch")
            }
            // Taxi service coverage is independent of the private-car graph.
            if let taxi, let intent = AtlasTaxiIntent(journey) {
                Button { taxi(intent) } label: {
                    travelLabel("taxi.request", icon: "car.fill", primary: !canDrive)
                }
                .accessibilityIdentifier("taxi.start")
            }
        }
    }

    private var emptyPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Button(action: search) {
                    Label(copy(overview ? "road.towns" : "atlas.search"), systemImage: "magnifyingglass")
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(Color.spectorField, in: Capsule())
                }.accessibilityIdentifier("journey.begin")
                if !overview {
                    Button(action: nearby) { Image(systemName: "scope").frame(width: 44, height: 44) }
                        .accessibilityLabel(copy("near.title")).accessibilityIdentifier("atlas.nearby")
                }
                Button(action: favorites) { Image(systemName: "star").frame(width: 44, height: 44) }
                    .accessibilityLabel(copy("favorites.title")).accessibilityIdentifier("atlas.favorites")
            }.disabled(!canSearch)
            if overview {
                Text(verbatim: copy("journey.overview")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var updating: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small)
            Text(verbatim: copy(updatingTimes ? "traffic.updating" : "journey.calculating"))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("journey.updating")
    }

    @ViewBuilder private func preview(_ route: AtlasRoutePlan) -> some View {
        if route.source.bundled && !journey.sameRoads {
            let layout = type >= .xxLarge
                ? AnyLayout(VStackLayout(spacing: 8))
                : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
            layout {
                option(.time)
                option(.distance)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(copy("journey.priority"))
        }
        let infoLayout = type.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 4))
        infoLayout {
            VStack(alignment: .leading, spacing: 3) {
                if updatingTimes {
                    updating
                } else {
                    if journey.sameRoads || route.source == .testMotorcar {
                        Text(verbatim: format.summary(route)).font(.headline.monospacedDigit())
                            .accessibilityIdentifier("journey.result")
                    }
                    if let end = journey.end {
                        AtlasArrivalPreview(plan: route, regionID: end.regionID, withdrawn: withdrawn)
                    }
                    if journey.sameRoads {
                        Text(verbatim: copy("road.same")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if route.startOffset > 5 || route.endOffset > 5 {
                    Text(verbatim: format.gaps(route)).font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                if type.isAccessibilitySize { Spacer(minLength: 0) }
                action("info", "road.details", details)
                action("viewfinder", "journey.fit", fit)
            }
        }
    }

    private func problemText(_ problem: AtlasJourney.Problem) -> String {
        copy(blocked && problem == .noRoute ? "traffic.blocked" : "journey.error." + problem.rawValue)
    }

    @ViewBuilder private var status: some View {
        if let route = journey.route {
            preview(route)
        } else if withdrawn {
            Button(action: details) {
                Label(copy("traffic.withdrawn"), systemImage: "info.circle")
                    .font(.footnote).frame(minHeight: 44)
                    .multilineTextAlignment(.leading)
            }
        } else if let problem = journey.problem {
            HStack(spacing: 4) {
                Text(verbatim: problemText(problem)).font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("journey.problem")
                action("info", "road.details", details)
                if problem == .unavailable || problem == .budget {
                    action("arrow.clockwise", "common.retry", retry)
                }
            }
            if let a = journey.start, let b = journey.end, !a.point.represents(b.point) {
                MapHandoffButton(target: .directions(a.point, b.point), pending: $handoff)
                    .buttonStyle(.bordered).controlSize(.regular).buttonBorderShape(.capsule)
            }
        } else if journey.pending {
            updating
        }
    }

    private var routeRows: some View {
        VStack(alignment: .leading, spacing: 10) {
            stops
            if journey.start == nil {
                Button(action: locate) {
                    HStack(spacing: 8) {
                        if locating { ProgressView().controlSize(.small) }
                        Label(copy("road.fromGPS"), systemImage: "location.fill")
                    }
                    .font(.body.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(Color.spectorField, in: Capsule())
                    .contentShape(Capsule())
                }
                .disabled(locating)
                .accessibilityIdentifier("road.fromGPS")
            }
            status
        }
    }

    private var compactSummary: String {
        if withdrawn { return copy("traffic.withdrawn") }
        if updatingTimes { return copy("traffic.updating") }
        if let route = journey.route { return format.summary(route) }
        if let problem = journey.problem { return problemText(problem) }
        if journey.pending { return copy("journey.calculating") }
        return copy(journey.start == nil ? "journey.pickStart" : "journey.pickEnd")
    }

    private var routeBar: some View {
        HStack(spacing: 6) {
            Button {
                if let expand { expand() } else { search() }
            } label: {
                HStack(spacing: 9) {
                    Image(systemName: "car.fill").font(.body).foregroundStyle(Color.spectorSurface)
                        .frame(width: 34, height: 34).background(Color.primary, in: Circle())
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: journey.end?.title ?? journey.start?.title ?? copy("journey.open"))
                            .font(.body.weight(.semibold))
                        Text(verbatim: compactSummary).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .lineLimit(1)
                    Image(systemName: "chevron.up").font(.caption.bold()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 48).contentShape(Rectangle())
            }
            .accessibilityHint(copy("journey.open"))
            .accessibilityIdentifier("journey.compact")
            action("xmark", "journey.clear", clear)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private struct Stops: Hashable {
        let origin, destination: GeoPoint?
        let originDoor, destinationDoor: String?
    }

    private var stopsIdentity: Stops {
        Stops(origin: journey.start?.point, destination: journey.end?.point,
              originDoor: journey.start?.doorID, destinationDoor: journey.end?.doorID)
    }

    /// Keep both actions within reach, without stealing the last visible
    /// rows on compact landscapes or when the user needs large text.
    private var sheet: some View {
        GeometryReader { proxy in
            let pinActions = hasActions && proxy.size.height >= 222 && type < .xxLarge
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        routeRows
                        if hasActions && !pinActions { travelActions }
                        if proxy.size.height > 440, let plan = journey.route,
                           plan.source.bundled, !updatingTimes,
                           let catalog, let selectRoad {
                            AtlasRoadRows(catalog: catalog, plan: plan, language: language,
                                          revision: journey.revision, priority: journey.priority,
                                          embedded: true, select: selectRoad)
                                .padding(.top, 8)
                        }
                    }
                    .padding(.horizontal, 16).padding(.vertical, 8)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .vertical)
                // New stops should open at the route header. Preserve the
                // current offset when times refresh for the same pair.
                .id(stopsIdentity)
                if pinActions {
                    travelActions
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background(Color.spectorSurface)
                }
            }
        }
    }

    var body: some View {
        Group {
            if journey.empty {
                emptyPanel.padding(.horizontal, 16).padding(.vertical, 8)
            } else if hosted && compact {
                routeBar.padding(.horizontal, 16).padding(.vertical, 6)
            } else if hosted {
                sheet
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    routeRows
                    if hasActions { travelActions }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
            }
        }
        .font(.subheadline.weight(.medium))
        .buttonStyle(SpectorPressStyle())
        .background(Color.spectorSurface)
        .onChange(of: journey.priority) { _, _ in
            if preferences.hapticsEnabled, journey.alternative != nil, !journey.waitingForEstimate {
                RideFeedback.changed()
            }
        }
        .mapHandoff($handoff)
    }
}

/// All content is drawn from the mounted city and the user's local favorites.
/// No additional lookups or requests are started by a change of sheet height.
@MainActor
struct AtlasBrowsePanel: View {
    let region: AtlasCatalog.Region
    let ready: Bool
    let collapsed: Bool
    let search: () -> Void
    let nearby: (AtlasDiscoveryKind) -> Void
    let favorites: () -> Void
    let restore: (AtlasFavorite) -> Void
    @EnvironmentObject private var saved: AtlasSavedModel
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    private func copy(_ key: String) -> String { SpectorCopy.text(key, locale: locale) }

    private var savedPins: [AtlasFavorite] {
        guard saved.ready else { return [] }
        let city = region
        return Array(saved.items.lazy.filter { $0.regionID == city.id && $0.isCurrent(in: city) }.prefix(2))
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Button(action: search) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .frame(width: 20).accessibilityHidden(true)
                    Text(verbatim: copy("atlas.search")).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.body).foregroundStyle(.secondary)
                .padding(.horizontal, 14).frame(height: 48)
                .background(Color.spectorField, in: Capsule())
                .contentShape(Capsule())
            }
            .accessibilityIdentifier("atlas.search")
            Button(action: favorites) {
                Image(systemName: "star").font(.title3.weight(.medium))
                    .frame(width: 48, height: 48)
                    .background(Color.spectorField, in: Circle())
                    .contentShape(Circle())
            }
            .accessibilityLabel(copy("favorites.title"))
            .accessibilityIdentifier("atlas.favorites")
        }
        .padding(.horizontal, 16).padding(.vertical, 7)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .layoutPriority(1)
    }

    private func savedRow(_ pin: AtlasFavorite, duplicate: Bool) -> some View {
        let original = pin.kind == "pin" ? copy("atlas.pin") : pin.name
        let title = pin.label ?? original
        return Button { restore(pin) } label: {
            HStack(spacing: 12) {
                AtlasCategoryBadge(symbol: AtlasPlace.mapSymbol(pin.kind))
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(.body.weight(.semibold))
                        .lineLimit(type.isAccessibilitySize ? nil : 2)
                    if title != original && pin.kind != "pin" {
                        Text(verbatim: original).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(type.isAccessibilitySize ? nil : 2)
                    }
                    if let number = pin.doorNumber {
                        Label(copy("atlas.entrance") + " " + number.formatted(.number.locale(locale)),
                              systemImage: "door.left.hand.open")
                            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                    }
                    if pin.kind == "pin" || duplicate {
                        Text(verbatim: AtlasCardText.coordinates(pin.point))
                            .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.forward").font(.caption.bold())
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.vertical, 10).frame(minHeight: 58)
            .contentShape(Rectangle())
        }
        .disabled(saved.busy)
    }

    private func bookmarks(_ pins: [AtlasFavorite]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: copy("favorites.title")).font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(pins) { pin in
                    if pin.id != pins.first?.id { Divider().padding(.leading, 46) }
                    let duplicate = pins.contains { $0.id != pin.id && $0.title == pin.title &&
                        $0.doorNumber == pin.doorNumber }
                    savedRow(pin, duplicate: duplicate)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 3)
            .background(Color.spectorField, in: SpectorDesign.card(SpectorDesign.Radius.compact))
        }
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button { nearby(.all) } label: {
                HStack(spacing: 6) {
                    Text(verbatim: copy("near.title")).font(.title3.weight(.semibold))
                    Image(systemName: "chevron.forward").font(.subheadline.bold())
                        .foregroundStyle(.secondary).accessibilityHidden(true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("atlas.nearby")
            let column = GridItem(.flexible(), spacing: 12, alignment: .leading)
            LazyVGrid(columns: Array(repeating: column, count: type >= .xxLarge ? 1 : 2), spacing: 4) {
                ForEach(AtlasDiscoveryKind.allCases.filter { $0 != .all }, id: \.self) { category in
                    Button { nearby(category) } label: {
                        HStack(spacing: 10) {
                            AtlasCategoryBadge(symbol: category == .bank ? "banknote.fill" : category.icon)
                                .frame(width: 34, height: 34)
                            Text(verbatim: copy(category.key)).font(.subheadline.weight(.medium))
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("atlas.browse." + category.rawValue)
                }
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let pins = savedPins
                    if !pins.isEmpty { bookmarks(pins) }
                    categories
                }
                .padding(.horizontal, 16).padding(.top, 6).padding(.bottom, 22)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .frame(maxHeight: collapsed ? 0 : .infinity)
            .clipped()
            .allowsHitTesting(!collapsed)
            .accessibilityHidden(collapsed)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.spectorSurface)
        .buttonStyle(SpectorPressStyle())
        .disabled(!ready)
    }
}
