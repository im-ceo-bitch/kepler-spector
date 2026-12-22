import SwiftUI

@MainActor
struct ActiveRidePanel: View {
    @ObservedObject var store: TripStore
    let onSafety: () -> Void
    @State private var confirmingCancel = false
    @State private var rating = 0
    var body: some View {
        if let ride = store.ride {
            VStack(spacing: 0) {
                Capsule().fill(Color.secondary.opacity(0.3)).frame(width: 35, height: 4).padding(.vertical, 12)
                ScrollView {
                    VStack(alignment: .leading, spacing: 13) {
                        DemoNotice()
                        HStack {
                            VStack(alignment: .leading, spacing: 5) { Text(LocalizedStringKey(ride.phase.titleKey)).font(.title2.bold()); Text(verbatim: "SPECTOR · \(ride.displayID)").font(.caption.monospaced()).foregroundStyle(.secondary) }
                            Spacer(); if ride.phase == .searching { ProgressView() }
                        }
                        HStack(spacing: 12) {
                            Image(ride.request.quote.fare.image).resizable().scaledToFill().frame(width: 112, height: 55).clipped().clipShape(RoundedRectangle(cornerRadius: 11)).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) { Text(verbatim: ride.request.quote.fare.title).font(.headline); if ride.phase != .searching { Text("ride.demoDriver").font(.caption).foregroundStyle(.secondary) }; Text(verbatim: ride.request.quote.total.display).font(.subheadline.monospacedDigit()) }
                            Spacer()
                        }.padding(9).background(Color.spectorField, in: RoundedRectangle(cornerRadius: 18))
                        if !ride.phase.isTerminal {
                            VStack(spacing: 9) {
                                HStack { Image(systemName: "circle.inset.filled"); Text(verbatim: ride.request.draft.pickup.name).lineLimit(1); Spacer() }
                                HStack { Image(systemName: "flag.fill"); Text(verbatim: ride.request.draft.destination?.name ?? "").lineLimit(1); Spacer() }
                            }.font(.subheadline)
                            Button(action: onSafety) { SectionRow(icon: "shield.checkered", title: "safety.title") }.buttonStyle(.plain)
                        }
                        if ride.phase == .completed {
                            Text("ride.rate").font(.headline)
                            HStack(spacing: 5) { ForEach(1...5, id: \.self) { value in Button { rating = value; Task { await store.rate(value) } } label: { Image(systemName: value <= (ride.rating ?? rating) ? "star.fill" : "star").font(.title2).frame(maxWidth: .infinity, minHeight: 44) }.buttonStyle(.plain).disabled(store.actionBusy).accessibilityLabel(Text(verbatim: "\(value) / 5")) } }
                        }
                    }.padding(.horizontal, 15).padding(.bottom, 10)
                }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize)
                VStack(spacing: 8) {
                    if ride.phase.isTerminal { SpectorPrimaryButton(title: "ride.new", busy: store.actionBusy) { store.closeTrip() } }
                    else if store.isDemo {
                        SpectorPrimaryButton(title: "ride.demoAdvance", busy: store.actionBusy) { Task { await store.advanceDemo() } }
                        if ride.phase != .inProgress { Button("ride.cancel", role: .destructive) { confirmingCancel = true }.font(.subheadline.weight(.medium)).frame(minHeight: 35).disabled(store.actionBusy) }
                    }
                }.padding(.horizontal, 15).padding(.bottom, 12)
            }
            .background(Color.spectorSurface, in: RoundedRectangle(cornerRadius: 30))
            .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(Color.spectorLine, lineWidth: 0.6))
            .shadow(color: .black.opacity(0.14), radius: 16, y: -3)
            .confirmationDialog("ride.cancelConfirm", isPresented: $confirmingCancel, titleVisibility: .visible) { Button("ride.cancel", role: .destructive) { Task { await store.cancel() } }; Button("common.back", role: .cancel) {} }
        }
    }
}

@MainActor
struct SafetyView: View {
    let ride: Ride?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("safety.title") {
                    Label("safety.checkCar", systemImage: "car.side")
                    Label("safety.emergency", systemImage: "exclamationmark.shield")
                    if let ride { ShareLink(item: "SPECTOR DEMO · \(ride.displayID)") { Label("safety.shareDemo", systemImage: "square.and.arrow.up") } }
                } footer: { Text("safety.disclaimer") }
            }.navigationTitle("safety.title").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } } }
        }
    }
}
