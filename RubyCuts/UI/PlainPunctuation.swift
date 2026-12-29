#if os(iOS)
    import SwiftUI
    import UIKit

    /// Keeps quotes and dashes as typed. The system otherwise turns `"` into `“` and `--` into `—`, which Ruby can't read, also for text the key row inserts.
    ///
    /// SwiftUI has no modifier for this and `autocorrectionDisabled()` doesn't cover it, so it's set on the `TextEditor`'s text view when editing starts.
    struct PlainPunctuation: ViewModifier {
        func body(content: Content) -> some View {
            content
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: UITextView.textDidBeginEditingNotification)
                ) { notification in
                    guard let textView = notification.object as? UITextView,
                        textView.smartQuotesType != .no || textView.smartDashesType != .no
                    else { return }
                    textView.smartQuotesType = .no
                    textView.smartDashesType = .no
                    // The keyboard is already up and only reads these again when told to.
                    textView.reloadInputViews()
                }
        }
    }
#endif
