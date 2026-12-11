import SwiftUI

// MARK: - iOS 15 compatibility helpers
//
// DiscForge runs on iOS 15 and newer. SwiftUI added several APIs in iOS 16 and 17 (NavigationStack, sheet
// detents, text fields inside alerts, drop destinations, the two-parameter `onChange`, ...). The helpers in
// this file use the newer API when the device has it and fall back to an iOS 15 equivalent otherwise, so the
// screens themselves stay free of availability checks.

// MARK: Navigation

/// `NavigationStack` on iOS 16 and newer, a stacked `NavigationView` on iOS 15. Used for sheets.
struct DFNavigationContainer<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { content }
        } else {
            NavigationView { content }
                .navigationViewStyle(.stack)
        }
    }
}

/// A navigation stack driven by an array of destinations.
///
/// iOS 16 and newer use `NavigationStack(path:)`. On iOS 15 the same array drives a chain of hidden,
/// programmatic `NavigationLink`s, one per pushed screen, so `path.append(...)`, `path.removeLast()` and
/// `path = []` behave the same on both.
struct DFPathNavigation<Destination: Hashable, Root: View, Pushed: View>: View {
    @Binding private var path: [Destination]
    private let root: Root
    private let pushed: (Destination) -> Pushed

    init(
        path: Binding<[Destination]>,
        @ViewBuilder root: () -> Root,
        @ViewBuilder destination: @escaping (Destination) -> Pushed
    ) {
        self._path = path
        self.root = root()
        self.pushed = destination
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(path: $path) {
                root.navigationDestination(for: Destination.self) { value in
                    pushed(value)
                }
            }
        } else {
            NavigationView {
                root.background(DFLegacyPathLink(path: $path, index: 0, destination: pushed))
            }
            .navigationViewStyle(.stack)
        }
    }
}

/// One level of the iOS 15 navigation chain: pushes `path[index]` and hosts the link for `path[index + 1]`.
private struct DFLegacyPathLink<Destination: Hashable, Pushed: View>: View {
    @Binding var path: [Destination]
    let index: Int
    let destination: (Destination) -> Pushed

    /// Keeps the last pushed value so the screen does not go blank while it is being popped.
    @State private var lastShown: Destination?

    private var current: Destination? {
        index < path.count ? path[index] : lastShown
    }

    var body: some View {
        NavigationLink(
            destination: pushedView,
            isActive: Binding(
                get: { index < path.count },
                set: { isActive in
                    if !isActive && index < path.count {
                        path.removeSubrange(index...)
                    }
                }
            ),
            label: { EmptyView() }
        )
        .hidden()
        .onChange(of: path) { newPath in
            if index < newPath.count { lastShown = newPath[index] }
        }
    }

    @ViewBuilder
    private var pushedView: some View {
        if let value = current {
            destination(value)
                .background(DFLegacyPathLink(path: $path, index: index + 1, destination: destination))
        }
    }
}

// MARK: Sheets

/// Sheet heights. iOS 16 and newer honour them; iOS 15 always shows a full-height sheet.
enum DFSheetDetents {
    case medium
    case large
    case mediumAndLarge

    @available(iOS 16.0, *)
    var resolved: Set<PresentationDetent> {
        switch self {
        case .medium: return [.medium]
        case .large: return [.large]
        case .mediumAndLarge: return [.medium, .large]
        }
    }
}

extension View {
    @ViewBuilder
    func dfPresentationDetents(_ detents: DFSheetDetents) -> some View {
        if #available(iOS 16.0, *) {
            self.presentationDetents(detents.resolved)
        } else {
            self
        }
    }
}

// MARK: Text input

extension View {
    /// `autocorrectionDisabled()` on iOS 16 and newer, `disableAutocorrection(true)` on iOS 15.
    @ViewBuilder
    func dfAutocorrectionDisabled() -> some View {
        if #available(iOS 16.0, *) {
            self.autocorrectionDisabled()
        } else {
            self.disableAutocorrection(true)
        }
    }

    /// Hides the default background of a `TextEditor`, `List` or `Form` (iOS 16 and newer; no effect on iOS 15).
    @ViewBuilder
    func dfHideScrollContentBackground() -> some View {
        if #available(iOS 16.0, *) {
            self.scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

/// Asks for one line of text. iOS 16 and newer show an alert with a text field, iOS 15 (whose alerts cannot
/// hold a text field) shows a small form in a sheet.
private struct DFTextPromptModifier: ViewModifier {
    let title: LocalizedStringKey
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: LocalizedStringKey
    let confirmTitle: LocalizedStringKey
    let onConfirm: () -> Void
    let onCancel: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.alert(title, isPresented: $isPresented) {
                TextField(placeholder, text: $text)
                Button(confirmTitle) { onConfirm() }
                Button("Cancel", role: .cancel) { onCancel() }
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                DFTextPromptSheet(
                    title: title,
                    text: $text,
                    placeholder: placeholder,
                    confirmTitle: confirmTitle,
                    onConfirm: {
                        isPresented = false
                        onConfirm()
                    },
                    onCancel: {
                        isPresented = false
                        onCancel()
                    }
                )
            }
        }
    }
}

private struct DFTextPromptSheet: View {
    let title: LocalizedStringKey
    @Binding var text: String
    let placeholder: LocalizedStringKey
    let confirmTitle: LocalizedStringKey
    let onConfirm: () -> Void
    let onCancel: () -> Void

    @FocusState private var focused: Bool

    var body: some View {
        NavigationView {
            Form {
                TextField(placeholder, text: $text)
                    .focused($focused)
                    .submitLabel(.done)
                    .onSubmit { onConfirm() }
                    .disableAutocorrection(true)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { onCancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(confirmTitle) { onConfirm() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(true)
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            focused = true
        }
    }
}

extension View {
    func dfTextPrompt(
        _ title: LocalizedStringKey,
        isPresented: Binding<Bool>,
        text: Binding<String>,
        placeholder: LocalizedStringKey,
        confirmTitle: LocalizedStringKey,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void = {}
    ) -> some View {
        modifier(
            DFTextPromptModifier(
                title: title,
                isPresented: isPresented,
                text: text,
                placeholder: placeholder,
                confirmTitle: confirmTitle,
                onConfirm: onConfirm,
                onCancel: onCancel
            )
        )
    }
}

// MARK: Drag and drop

private struct DFFileDropModifier: ViewModifier {
    @Binding var isTargeted: Bool
    let action: ([URL]) -> Bool

    func body(content: Content) -> some View {
        if #available(iOS 16.0, *) {
            content.dropDestination(for: URL.self) { urls, _ in
                action(urls)
            } isTargeted: { targeted in
                isTargeted = targeted
            }
        } else {
            content
        }
    }
}

extension View {
    /// Accepts files dropped onto the view (iOS 16 and newer; iOS 15 has no drop target, use the file picker).
    func dfFileDrop(isTargeted: Binding<Bool>, perform action: @escaping ([URL]) -> Bool) -> some View {
        modifier(DFFileDropModifier(isTargeted: isTargeted, action: action))
    }
}

// MARK: onChange

extension View {
    /// Calls `action` once when the view appears and again whenever `value` changes
    /// (what `onChange(of:initial: true)` does on iOS 17).
    func dfOnChangeInitial<Value: Equatable>(of value: Value, perform action: @escaping (Value) -> Void) -> some View {
        self
            .onAppear { action(value) }
            .onChange(of: value) { newValue in action(newValue) }
    }
}
