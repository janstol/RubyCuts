@testable import RubyCuts
import Testing

/// When the editor may replace its buffer with a file that changed elsewhere.
struct EditorReloadTests {
    @Test func showsAnExternalChangeWhenNothingWasEdited() {
        #expect(
            EditorReload.shouldShow(
                "new", buffer: "old", saved: "old", savedBeforeReading: "old"))
    }

    @Test func keepsEditsTypedWhileTheFileWasRead() {
        #expect(
            !EditorReload.shouldShow(
                "new", buffer: "old, edited", saved: "old", savedBeforeReading: "old"))
    }

    @Test func ignoresAReadThatStartedBeforeASave() {
        #expect(
            !EditorReload.shouldShow(
                "old", buffer: "mine", saved: "mine", savedBeforeReading: "old"))
    }

    @Test func doesNothingWhenTheFileMatches() {
        #expect(
            !EditorReload.shouldShow(
                "same", buffer: "same", saved: "same", savedBeforeReading: "same"))
    }

    @Test func noticesAChangeInUnicodeNormalizationOnly() {
        #expect(
            EditorReload.shouldShow(
                "e\u{301}", buffer: "\u{E9}", saved: "\u{E9}", savedBeforeReading: "\u{E9}"))
    }
}
