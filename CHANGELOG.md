# RubyCuts changelog

## Unreleased

### Added

- Store secrets in Keychain through Settings → Secrets or `Device::Secrets`. Saved scripts can read and replace values by name. Widgets can only read them. Secrets sync across devices when iCloud Keychain is enabled.

### Changed

- The Run Inline Ruby action now asks for confirmation every time. After you run inline code, scripts in the app lose access to secrets until you fully quit and reopen RubyCuts.

### Fixed

- Fixed a crash on macOS 26 when running the first script after launching RubyCuts.
- Creating multiple scripts with the same name at once now gives each one a unique filename.
- If you edit a script in RubyCuts and another editor, saving or autosaving now keeps the external version in place and saves your edits in a separate `(conflict)` script.
- Calling `Kernel.exit!` or `Process.exit!` now stops the script without quitting RubyCuts.
- When you preview unsaved widget edits, RubyCuts now requests a widget refresh only after you save the previewed version.
- Gem requirements that mention prereleases now follow RubyGems ordering. For example, `2.0.0` satisfies `>= 2.0.0.rc1`.
- Reinstalling a gem to restore a missing dependency now keeps that dependency eligible for cleanup when you remove the parent gem.

## 1.1.0 (build 100) · 2026-12-05

### Added

- Put a Ruby Script widget on your Home Screen or Mac desktop. Build layouts with `WidgetUI`, adapt them to the widget size, and request a refresh interval. Tap the widget to open its script.
- Try the Widget sample script and preview small, medium, and large layouts in the editor.

### Changed

- The Mac sidebar opens wider by default.

### Fixed

- Running a script repeatedly no longer produces duplicate constant warnings for top-level values like strings and numbers. Those warnings could cause Shortcuts to report a failed run.

## 1.0 · 2026-11-21

RubyCuts launched on iPhone and iPad on November 21 (build 87) and was available on Mac by November 22 (build 89).

### Added

- Write and run Ruby scripts on iPhone, iPad, and Mac with embedded CRuby 3.4.9, syntax highlighting, sample scripts, and a console for output and errors.
- Run saved scripts or inline Ruby from Shortcuts. Pass arguments, standard input, and environment variables, then send the output to the next action.
- Sync scripts through iCloud Drive or keep them on the device when iCloud is unavailable.
- Install pure Ruby gems and their dependencies from RubyGems.org. RubyCuts includes `sqlite3`.
- Access the clipboard and post notifications from scripts with `Device::Clipboard` and `Device::Notification`.
