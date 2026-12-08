import SwiftUI
import UIKit

/// L1ne runs on iOS 15 and up. A few SwiftUI features only arrived in iOS 16 or 17, so each one has a stand-in here:
/// on a new iOS the real thing is used, on iOS 15 the nearest older equivalent (or nothing, where it only polishes).
/// Keep every `#available` check in this file so the rest of the app reads the same on every version.
enum Compat {
    /// Called once at launch. On iOS 15 a Form or List sits on a UITableView with its own grey background; clearing it lets
    /// the app's own background show (what `scrollContentBackground(.hidden)` does on iOS 16 and up).
    static func prepare() {
        UITableView.appearance().backgroundColor = .clear
        UITableView.appearance().sectionHeaderTopPadding = 0
    }
}

extension View {
    /// iOS 16+: hide the system background behind a Form or List. iOS 15: handled by `Compat.prepare()`.
    @ViewBuilder func hideScrollBackground() -> some View {
        if #available(iOS 16.0, *) { self.scrollContentBackground(.hidden) } else { self }
    }

    /// iOS 16+: stop a ScrollView or List scrolling. iOS 15: it just keeps scrolling.
    @ViewBuilder func scrollDisabledCompat(_ disabled: Bool) -> some View {
        if #available(iOS 16.0, *) { self.scrollDisabled(disabled) } else { self }
    }

    /// iOS 16.4+: no rubber-banding when the content fits.
    @ViewBuilder func scrollBounceOnlyWhenNeeded() -> some View {
        if #available(iOS 16.4, *) { self.scrollBounceBehavior(.basedOnSize) } else { self }
    }

    /// iOS 16+: drag to dismiss the keyboard.
    @ViewBuilder func dismissKeyboardOnScroll() -> some View {
        if #available(iOS 16.0, *) { self.scrollDismissesKeyboard(.interactively) } else { self }
    }

    /// iOS 17+: a chat starts at its newest message. Older: the view scrolls there itself (see ThreadView).
    @ViewBuilder func startAtBottom() -> some View {
        if #available(iOS 17.0, *) { self.defaultScrollAnchor(.bottom) } else { self }
    }

    /// Sheet heights. iOS 16+: a half-height or fixed-height card with a drag handle. iOS 15: a normal full sheet.
    @ViewBuilder func sheetCard(_ size: SheetSize, handle: Bool = true) -> some View {
        if #available(iOS 16.0, *) {
            switch size {
            case .height(let h): self.presentationDetents([.height(h)]).presentationDragIndicator(handle ? .visible : .hidden)
            case .heightLarge(let h): self.presentationDetents([.height(h), .large]).presentationDragIndicator(handle ? .visible : .hidden)
            case .medium: self.presentationDetents([.medium]).presentationDragIndicator(handle ? .visible : .hidden)
            case .mediumLarge: self.presentationDetents([.medium, .large]).presentationDragIndicator(handle ? .visible : .hidden)
            }
        } else { self }
    }

    /// iOS 16.4+: a popover stays a popover on iPhone instead of turning into a sheet.
    @ViewBuilder func compactPopover() -> some View {
        if #available(iOS 16.4, *) { self.presentationCompactAdaptation(.popover) } else { self }
    }

    /// `onChange` that hands you the old and the new value, on every iOS version.
    func onChangeCompat<V: Equatable>(of value: V, _ action: @escaping (_ old: V, _ new: V) -> Void) -> some View {
        modifier(ChangeCompat(value: value, action: action))
    }

    /// Push a screen when an optional becomes non-nil (iOS 17: the real navigationDestination(item:); older: a hidden link).
    @ViewBuilder func navDestination<Item: Identifiable & Hashable, Destination: View>(item: Binding<Item?>, @ViewBuilder destination: @escaping (Item) -> Destination) -> some View {
        if #available(iOS 17.0, *) {
            self.navigationDestination(item: item, destination: destination)
        } else {
            self.background(
                NavigationLink(isActive: Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })) {
                    if let i = item.wrappedValue { destination(i) }
                } label: { EmptyView() }.hidden()
            )
        }
    }
}

enum SheetSize { case height(CGFloat), heightLarge(CGFloat), medium, mediumLarge }

private struct ChangeCompat<V: Equatable>: ViewModifier {
    let value: V
    let action: (V, V) -> Void
    @State private var previous: V
    init(value: V, action: @escaping (V, V) -> Void) { self.value = value; self.action = action; _previous = State(initialValue: value) }
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.onChange(of: value) { old, new in action(old, new) }
        } else {
            content.onChange(of: value) { new in let old = previous; previous = new; action(old, new) }
        }
    }
}

/// A NavigationStack on iOS 16+, a stacked NavigationView on iOS 15.
struct AppNavStack<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        if #available(iOS 16.0, *) { NavigationStack { content() } }
        else { NavigationView { content() }.navigationViewStyle(.stack) }
    }
}

/// "Nothing here yet" page. iOS 17+: the system ContentUnavailableView. Older: the same idea, drawn by hand.
struct EmptyState: View {
    var title: String
    var systemImage: String
    var description: Text?
    init(_ title: String, systemImage: String, description: Text? = nil) { self.title = title; self.systemImage = systemImage; self.description = description }
    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView { Label(title, systemImage: systemImage) } description: { description }
        } else {
            VStack(spacing: 10) {
                Image(systemName: systemImage).font(.system(size: 44)).foregroundStyle(.secondary)
                Text(title).font(.title2.weight(.bold))
                description.font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The message box: grows up to five lines on iOS 16+, a single line (that scrolls sideways) on iOS 15.
struct MessageField: View {
    @Binding var text: String
    var body: some View {
        if #available(iOS 16.0, *) { TextField("Message", text: $text, axis: .vertical).lineLimit(1...5) }
        else { TextField("Message", text: $text) }
    }
}

/// A "title ... value" row (LabeledContent on iOS 16+).
struct ValueRow: View {
    var title: String
    var value: String
    init(_ title: String, value: String) { self.title = title; self.value = value }
    var body: some View {
        if #available(iOS 16.0, *) { LabeledContent(title, value: value) }
        else { HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary) } }
    }
}

/// Share a file: the system ShareLink on iOS 16+, the classic share sheet on iOS 15.
struct ShareFileButton<Label: View>: View {
    var url: URL
    @ViewBuilder var label: () -> Label
    @State private var sharing = false
    var body: some View {
        if #available(iOS 16.0, *) { ShareLink(item: url, label: label) }
        else {
            Button { sharing = true } label: { label() }
                .buttonStyle(.plain)
                .sheet(isPresented: $sharing) { ActivitySheet(items: [url]) }
        }
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

extension View {
    /// For fields that take addresses, URLs and numbers: no capital letters, no autocorrect, and the right keyboard.
    func plainInput(_ keyboard: UIKeyboardType = .default) -> some View {
        textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(keyboard)
    }
}

// MARK: Wide windows: the list and what is open beside each other

extension EnvironmentValues {
    /// An iPad, or the iPhone Duo opened: room for the list on the left and what is open on the right.
    var isWide: Bool { horizontalSizeClass == .regular }
}

/// On a wide window the list and the open item sit side by side; on a phone only the list shows and the item is pushed on top of it.
struct ListAndDetail<ListContent: View, DetailContent: View>: View {
    @Environment(\.isWide) private var wide
    let list: () -> ListContent
    let detail: () -> DetailContent
    init(@ViewBuilder list: @escaping () -> ListContent, @ViewBuilder detail: @escaping () -> DetailContent) { self.list = list; self.detail = detail }

    var body: some View {
        if wide {
            HStack(spacing: 0) {
                list().frame(width: 380)
                Divider()
                detail()
            }
        } else { list() }
    }
}

/// The right-hand side of a wide window while nothing is open.
struct NothingSelected: View {
    let title: String, systemImage: String, hint: String
    var body: some View {
        EmptyState(title, systemImage: systemImage, description: Text(hint)).frame(maxWidth: .infinity, maxHeight: .infinity).mainBackground()
    }
}

extension View {
    /// Pushes a page for the selected item on a phone; on a wide window the item is shown beside the list instead, so nothing is pushed.
    func navDestination<Item: Identifiable & Hashable, Destination: View>(item: Binding<Item?>, unless wide: Bool, @ViewBuilder destination: @escaping (Item) -> Destination) -> some View {
        navDestination(item: wide ? .constant(nil) : item, destination: destination)
    }
}

// MARK: Pages and sheets

/// The button that closes a sheet: Cancel on the left, or Done (plain or bold) on the right.
enum SheetClose { case cancel, done, doneBold }

extension View {
    /// L1ne's background and a small inline title: what every page in the app starts with.
    func l1nePage(_ title: String) -> some View {
        l1neBackground().navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }

    /// A page in a sheet: the same, plus the button that closes the sheet. Other toolbar buttons (Save, Fetch) are added with `.toolbar` as usual.
    func sheetPage(_ title: String, close: SheetClose = .cancel) -> some View {
        l1nePage(title).toolbar { CloseItem(close: close) }
    }
}

private struct CloseItem: ToolbarContent {
    @Environment(\.dismiss) private var dismiss
    let close: SheetClose
    var body: some ToolbarContent {
        ToolbarItem(placement: close == .cancel ? .cancellationAction : .confirmationAction) {
            Button(close == .cancel ? "Cancel" : "Done") { dismiss() }.font(close == .doneBold ? .body.weight(.semibold) : .body)
        }
    }
}

// MARK: - Large text (Dynamic Type accessibility sizes)

/// At the accessibility text sizes a one-line label in a list row would show only a few letters ("Alice A…"), so it may wrap instead.
private struct AXLineLimit: ViewModifier {
    @Environment(\.sizeCategory) private var size
    let normal: Int
    func body(content: Content) -> some View { content.lineLimit(size.isAccessibilityCategory ? max(normal, 4) : normal) }
}

/// Hidden at the accessibility text sizes: decoration in a list row (an avatar) that takes width the text needs.
private struct AXHidden: ViewModifier {
    @Environment(\.sizeCategory) private var size
    func body(content: Content) -> some View { if size.isAccessibilityCategory { EmptyView() } else { content } }
}

/// Shown only at the accessibility text sizes (for example a presence dot next to the name, when the avatar that carries it is hidden).
private struct AXOnly: ViewModifier {
    @Environment(\.sizeCategory) private var size
    func body(content: Content) -> some View { if size.isAccessibilityCategory { content } else { EmptyView() } }
}

extension View {
    func axLineLimit(_ normal: Int) -> some View { modifier(AXLineLimit(normal: normal)) }
    func axHidden() -> some View { modifier(AXHidden()) }
    func axOnly() -> some View { modifier(AXOnly()) }
}

/// Side by side normally; one under the other at the accessibility text sizes (a name and a time, a title and a value).
struct AXStack<Content: View>: View {
    @Environment(\.sizeCategory) private var size
    var spacing: CGFloat? = nil
    @ViewBuilder let content: () -> Content
    var body: some View {
        if size.isAccessibilityCategory { VStack(alignment: .leading, spacing: spacing ?? 2) { content() } }
        else { HStack(spacing: spacing) { content() } }
    }
}
