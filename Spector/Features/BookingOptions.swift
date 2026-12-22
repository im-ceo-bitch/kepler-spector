import SwiftUI

@MainActor
struct PaymentPicker: View {
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(PaymentMethod.allCases) { method in
                        Button { store.payment = method; selectionHaptic(); dismiss() } label: {
                            HStack { SectionRow(icon: method.symbol, title: LocalizedStringKey(method.titleKey)); if store.payment == method { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.spectorGreen) } }
                        }.buttonStyle(.plain)
                    }
                } footer: { Text("payment.demoDisclaimer") }
            }.navigationTitle("payment.title").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("common.close") { dismiss() } } }
        }
    }
}

@MainActor
struct RidePreferencesView: View {
    @ObservedObject var store: TripStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                ForEach(RidePreference.allCases) { preference in
                    Toggle(isOn: Binding(get: { store.preferences.contains(preference) }, set: { value in if value { store.preferences.insert(preference) } else { store.preferences.remove(preference) }; selectionHaptic() })) {
                        Label(LocalizedStringKey(preference.titleKey), systemImage: preference.symbol)
                    }
                }
                Section { Text("preferences.disclaimer").font(.footnote).foregroundStyle(.secondary) }
            }.navigationTitle("preferences.title").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } } }
        }
    }
}

@MainActor
struct FareDetailView: View {
    let fare: FareClass
    let quote: FareQuote?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(fare.image).resizable().scaledToFit().clipShape(RoundedRectangle(cornerRadius: 22)).accessibilityLabel(Text(verbatim: "Spector \(fare.title)"))
                    Text(verbatim: fare.title).font(.largeTitle.bold())
                    Text(LocalizedStringKey(fare.descriptionKey)).foregroundStyle(.secondary)
                    if let quote {
                        HStack { Text(verbatim: quote.total.display).font(.title2.bold()); Spacer(); HStack { Text("map.pickup"); Text(verbatim: "\(quote.pickupMinutes)"); Text("common.min") }.font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Label("fare.fourSeats", systemImage: "person.2.fill")
                    DemoNotice()
                }.padding()
            }.navigationTitle("fare.details").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("common.done") { dismiss() } } }
        }
    }
}
