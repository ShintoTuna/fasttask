# FastTask

FastTask is a keyboard-first macOS menu bar app for capturing tasks and quick notes. Press **⌃⌥Space** from any app to open a floating panel with your tasks on the left and a scratchpad on the right. Press **Return** to save and get back to what you were doing.

## Install

FastTask requires macOS 13 or later and supports Apple silicon and Intel Macs.

1. Download `FastTask-macOS.zip` from [GitHub Releases](https://github.com/ShintoTuna/fasttask/releases).
2. Unzip it, drag `FastTask.app` to Applications, and open it. Look for the checklist icon in the menu bar.

These builds are ad hoc signed and may require first-launch approval in System Settings. If macOS blocks the launch and you trust the download, follow [Apple’s instructions for opening the app](https://support.apple.com/en-us/102445).

Releases marked **Prerelease** are automatic development builds from `main`. Versioned releases appear on the same page.

## Shortcuts

| Shortcut | Action |
| --- | --- |
| ⌃⌥Space | Show or hide the panel. Change this shortcut from the menu bar. |
| ⌘1 / ⌘2 | Focus Tasks or the scratchpad. |
| Return | Save and return to the previous app. |
| ⇧Return | Add a line to the current entry. |
| ⌘P | Pin the panel for the current session. |
| ⌘Return | Complete or reopen a task, or turn a scratchpad entry into a task. |
| ⌥↑ / ⌥↓ | Move an entry up or down. |
| ⌘⌫ twice | Delete the current entry. |
| Esc | Hide the panel and keep drafts. |

FastTask stores your entries in `tasks.md` and `dump.md` in `~/Documents/FastTask` by default. You can edit the files in a text editor or choose a different folder from the menu bar. Drafts and preferences are stored locally in macOS app settings.

## Build from source

Install Xcode or the Command Line Tools with Swift 5.9 or later, then run:

```sh
./build.sh
open dist/FastTask.app
```

Run `swift test` with full Xcode selected in a macOS desktop session. GitHub Actions runs the tests and packages a universal build for branch pushes and pull requests. A successful push to `main` publishes a prerelease for the pushed commit. A version tag such as `v1.0.0` publishes a versioned release.

## License

[MIT](LICENSE)
