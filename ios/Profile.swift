import SwiftUI

/// Round avatar: the initials of the selected account, or a person glyph until an account exists.
struct AvatarView: View {
    var size: CGFloat = 32
    @EnvironmentObject private var store: AccountStore

    var body: some View {
        ZStack {
            Circle().fill(Theme.brand.opacity(0.18))
            if let a = store.selected, !a.initials.isEmpty {
                Text(a.initials).font(.system(size: size * 0.4, weight: .semibold, design: .rounded)).foregroundStyle(Theme.brand)
            } else {
                Image(systemName: "person.fill").font(.system(size: size * 0.46)).foregroundStyle(Theme.brand)
            }
        }
        .frame(width: size, height: size)
        .overlay(Circle().stroke(Theme.brand.opacity(0.6), lineWidth: 1))
    }
}

/// The avatar in the top-left of a navigation bar, without the system's glass capsule behind it (iOS 26 adds one by default).
/// A View modifier rather than ToolbarContent: choosing between two toolbar items needs iOS 16, choosing between two Views works on iOS 15.
extension View {
    @ViewBuilder func profileToolbar() -> some View {
        if #available(iOS 26.0, *) {
            toolbar { ToolbarItem(placement: .topBarLeading) { ProfileButton() }.sharedBackgroundVisibility(.hidden) }
        } else {
            toolbar { ToolbarItem(placement: .topBarLeading) { ProfileButton() } }
        }
    }
}

/// Top-left avatar. Tapping it opens the system menu (Liquid Glass on iOS 26, like the profile menu in Messages):
/// "Accounts", then "Settings".
struct ProfileButton: View {
    enum Destination: String, Identifiable { case accounts, settings; var id: String { rawValue } }
    @State private var destination: Destination?

    var body: some View {
        Menu {
            Button { destination = .accounts } label: { Label("Accounts", systemImage: "person.crop.circle") }
            Button { destination = .settings } label: { Label("Settings", systemImage: "gearshape") }
        } label: {
            AvatarView(size: 32)
        }
        .accessibilityLabel("Accounts and settings")
        .sheet(item: $destination) { d in
            switch d {
            case .accounts: ProfileView()
            case .settings: SettingsView()
            }
        }
    }
}

struct ProfileView: View {
    @EnvironmentObject var engine: SIPEngine
    @EnvironmentObject var store: AccountStore
    @State private var editing: Account?
    @State private var adding = false           // "Add account" shows the welcome screen over this, so adding one feels like the first
    @State private var addSigningIn = false
    @State private var removing: Account?       // set by a swipe: nothing is removed until the question is answered

    var body: some View {
        AppNavStack {
            List {
                Section {
                    ForEach(store.accounts) { a in
                        HStack(spacing: 12) {
                            Button { store.select(a.id) } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: store.selected?.id == a.id ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(store.selected?.id == a.id ? Theme.brand : Theme.muted)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(a.title).foregroundStyle(Theme.text)
                                        Text("\(a.username)@\(a.domain)").font(.footnote).foregroundStyle(Theme.muted)
                                        status(engine.registration[a.id])
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            Button { editing = a } label: { Image(systemName: "info.circle").foregroundStyle(Theme.brand) }
                                .buttonStyle(.plain)
                        }
                    }
                    .onDelete { idx in removing = idx.first.map { store.accounts[$0] } }
                    Button { adding = true } label: { Label("Add account", systemImage: "plus.circle.fill") }
                }
                .listRowBackground(Theme.surface)
            }
            .refreshable { engine.refreshRegistrations(); try? await Task.sleep(nanoseconds: 1_500_000_000) }          // pull down: sign in again everywhere
            .confirmationDialog("Remove \(removing?.title ?? "this account")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
                Button("Remove account", role: .destructive) { if let a = removing { store.removeCompletely(a.id, engine: engine) }; removing = nil }
            } message: { Text("Its chats and call history on this phone are deleted too.") }
            .sheetPage("Accounts", close: .doneBold)
            .sheet(item: $editing) { AccountEditor(account: $0) }
            .fullScreenCover(isPresented: $adding) { WelcomeView(signingIn: $addSigningIn, onClose: { adding = false }) }
        }
    }

    @ViewBuilder private func status(_ s: String?) -> some View {
        let ok = s == "Registered"
        HStack(spacing: 6) {
            Circle().fill(ok ? Theme.brand : (s == nil ? Theme.muted : Theme.danger)).frame(width: 8, height: 8)
            Text(s ?? "Not registered").font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
        }
    }
}
