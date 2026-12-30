#if PREMIUM
import SwiftUI

/// The whole of Tilda Premium: a gold icon and a blue background. The copy says so, plainly.
struct PremiumView: View {
    @Environment(PremiumStore.self) private var store
    private var look: PremiumLook { .shared }

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    TildaMark(gold: true)
                        .frame(width: 112, height: 112)
                    Text("Tilda Premium")
                        .font(.title.weight(.bold))
                        .foregroundStyle(Theme.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Text(look.isUnlocked ? "Thank you. You paid for a colour, and it really does help."
                                         : "A new icon and a different background colour. That's it. That's the whole thing.")
                        .foregroundStyle(Theme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            if look.isUnlocked { switches } else { offer }
        }
        .tint(Theme.accent)
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Theme.background)
        .navigationTitle("Tilda Premium")
        .navigationBarTitleDisplayMode(.inline)
        .task { if !look.isUnlocked { await store.loadProduct() } }
        .alert("Tilda Premium", isPresented: Binding(get: { store.message != nil },
                                                     set: { if !$0 { store.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
    }

    @ViewBuilder
    private var offer: some View {
        Section {
            HStack(spacing: 12) {
                TildaMark(gold: true).frame(width: 30, height: 30)
                Text("A gold app icon").foregroundStyle(Theme.textPrimary)
            }
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.midnightBackground)
                    .strokeBorder(Color.white.opacity(0.25))
                    .frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                Text("A blue background").foregroundStyle(Theme.textPrimary)
            }
        } header: { header("What you get") }
        .listRowBackground(Theme.card)

        Section {
            Text("Nothing.").foregroundStyle(Theme.textPrimary)
        } header: { header("What else you get") } footer: {
            Text("Seriously. No extra features, no better scans, no secret menu. Everything Tilda does is already free, and it stays that way. Your money supports development, and you get to feel fancy.")
        }
        .listRowBackground(Theme.card)

        Section {
            if let product = store.product {
                Button { Task { await store.buy() } } label: {
                    Text("Buy a colour and an icon for \(product.displayPrice)")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .disabled(store.isWorking)
            } else if store.isLoading {
                ProgressView().frame(maxWidth: .infinity)
            } else {
                Button("The App Store isn't answering. Try again") { Task { await store.loadProduct() } }
            }
            Button("Restore purchase") { Task { await store.restore() } }
                .frame(maxWidth: .infinity)
                .disabled(store.isWorking)
        } footer: {
            Text("One payment, not a subscription.")
        }
        .listRowBackground(Theme.card)
    }

    private var switches: some View {
        Section {
            Toggle("Blue background", isOn: Binding(get: { look.wantsMidnight }, set: { look.wantsMidnight = $0 }))
            Toggle("Gold app icon", isOn: Binding(get: { store.usesGoldIcon },
                                                  set: { gold in Task { await store.setGoldIcon(gold) } }))
        } header: { header("Everything you bought") } footer: {
            Text("Yes, both of them.")
        }
        .listRowBackground(Theme.card)
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.footnote.weight(.semibold)).foregroundStyle(Theme.textSecondary).textCase(nil)
    }
}
#endif
