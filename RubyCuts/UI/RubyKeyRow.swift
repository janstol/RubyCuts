#if os(iOS)
    import Combine
    import SwiftUI
    import UIKit

    /// The row above the on-screen keyboard: undo and redo, Ruby's symbols, which otherwise take two or three keyboard layers, and a button that hides the keyboard. On iPad only the symbols, because its keyboard has the other buttons itself.
    ///
    /// The keys scroll between the buttons, which stay in place. Glass like the navigation bar's buttons, so it reads as controls floating between the code and the keyboard.
    struct RubyKeyRow: View {
        let onHideKeyboard: () -> Void

        private let keyboardHasOwnButtons = UIDevice.current.userInterfaceIdiom == .pad

        @State private var canUndo = false
        @State private var canRedo = false

        var body: some View {
            GlassEffectContainer {
                HStack(spacing: 8) {
                    if !keyboardHasOwnButtons {
                        undoButtons
                            .glassEffect(.regular.interactive(), in: .capsule)
                    }
                    keys
                        .glassEffect(.regular.interactive(), in: .capsule)
                    if !keyboardHasOwnButtons {
                        iconButton(
                            "Hide Keyboard", systemImage: "keyboard.chevron.compact.down",
                            action: onHideKeyboard
                        )
                        .glassEffect(.regular.interactive(), in: .capsule)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            // Larger text would leave room for only two or three keys and take space from the code.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            .onAppear(perform: updateUndoState)
            .onReceive(Self.undoChanges) { _ in updateUndoState() }
        }

        private var keys: some View {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(RubyKey.all) { key in
                        button(for: key)
                    }
                }
                .padding(.horizontal, 4)
            }
            .clipShape(.capsule)
        }

        /// Redo only takes up space when there's something to redo. It's after Undo, so Undo stays under the finger when it appears.
        private var undoButtons: some View {
            HStack(spacing: 0) {
                iconButton("Undo", systemImage: "arrow.uturn.backward") {
                    Self.focusedUndoManager?.undo()
                }
                .disabled(!canUndo)
                .opacity(canUndo ? 1 : 0.35)
                if canRedo {
                    iconButton("Redo", systemImage: "arrow.uturn.forward") {
                        Self.focusedUndoManager?.redo()
                    }
                }
            }
        }

        private func iconButton(
            _ title: String, systemImage: String, action: @escaping () -> Void
        ) -> some View {
            Button(action: action) {
                Image(systemName: systemImage)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(title)
        }

        private func updateUndoState() {
            let undoManager = Self.focusedUndoManager
            canUndo = undoManager?.canUndo ?? false
            canRedo = undoManager?.canRedo ?? false
        }

        /// Everything that can change what Undo and Redo do. Not `NSUndoManagerCheckpoint`, because asking for `canRedo` posts that one.
        private static let undoChanges = Publishers.MergeMany(
            [
                .NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange,
                .NSUndoManagerDidRedoChange, UITextView.textDidChangeNotification,
            ].map { NotificationCenter.default.publisher(for: $0) }
        )
        .receive(on: RunLoop.main)

        private func button(for key: RubyKey) -> some View {
            Button {
                Self.type(key)
            } label: {
                face(of: key)
                    .padding(.horizontal, 6)
                    // Slightly over the 44pt minimum, so on common iPhone widths the last visible key is cut off and shows that the row scrolls.
                    .frame(minWidth: 48, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(key.accessibilityLabel)
        }

        @ViewBuilder
        private func face(of key: RubyKey) -> some View {
            if let systemImage = key.systemImage {
                Image(systemName: systemImage)
            } else {
                Text(verbatim: key.label)
                    .font(.system(.body, design: .monospaced))
                    .fixedSize()
            }
        }
    }

    extension RubyKeyRow {
        /// Types the key into the text view that has the keyboard, the way the keyboard itself does.
        ///
        /// Goes through UIKit because writing to the `TextEditor`'s text binding clears the undo history, and tracking its selection from SwiftUI makes the cursor jump to the end whenever the highlighting changes.
        fileprivate static func type(_ key: RubyKey) {
            guard let input = focusedTextInput, let selected = input.selectedTextRange,
                let textBefore = input.textRange(
                    from: input.beginningOfDocument, to: selected.start)
            else { return }
            let edit = key.edit(
                selected: input.text(in: selected) ?? "", before: input.text(in: textBefore) ?? "")

            let start = input.offset(from: input.beginningOfDocument, to: selected.start)
            input.replace(selected, withText: edit.replacement)

            // Positions from before the change aren't valid anymore, so these are counted again.
            if let lower = input.position(
                from: input.beginningOfDocument, offset: start + edit.selection.lowerBound),
                let upper = input.position(from: lower, offset: edit.selection.count)
            {
                input.selectedTextRange = input.textRange(from: lower, to: upper)
            }
        }

        /// The text view's own undo history, which the keyboard and ``type(_:)`` write to.
        fileprivate static var focusedUndoManager: UndoManager? {
            (focusedTextInput as? UIResponder)?.undoManager
        }

        private static var focusedTextInput: UITextInput? {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .lazy.compactMap(firstResponder(in:))
                .first as? UITextInput
        }

        private static func firstResponder(in view: UIView) -> UIView? {
            if view.isFirstResponder { return view }
            return view.subviews.lazy.compactMap(firstResponder(in:)).first
        }
    }

    /// Reports whether the on-screen keyboard is up. With a hardware keyboard the system shows at most a shortcut bar, which doesn't count.
    struct OnScreenKeyboardReader: ViewModifier {
        @Binding var isVisible: Bool

        /// Taller than the shortcut bar, shorter than any keyboard.
        private static let minimumKeyboardHeight: CGFloat = 120

        func body(content: Content) -> some View {
            content
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: UIResponder.keyboardWillShowNotification)
                ) { notification in
                    let frame =
                        notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                    isVisible = (frame?.height ?? 0) > Self.minimumKeyboardHeight
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: UIResponder.keyboardWillHideNotification)
                ) { _ in
                    isVisible = false
                }
        }
    }

    #Preview {
        RubyKeyRow(onHideKeyboard: {})
    }
#endif
