# FastTask

FastTask is a keyboard-first macOS menu bar app for capturing tasks and quick notes. Press **⌃⌥Space** from any app to open a floating panel with your tasks on the left and a scratchpad on the right. Press **Return** to save and get back to what you were doing.

## Install from source

FastTask runs on macOS 13 or later on Apple silicon and Intel Macs. To build it, install Xcode or the Xcode Command Line Tools with Swift 5.9 or later.

```sh
git clone https://github.com/ShintoTuna/fasttask.git
cd fasttask
./build.sh
open dist/FastTask.app
```

Look for the checklist icon in the menu bar. To keep FastTask in Applications, quit it, move `dist/FastTask.app` to Applications, and open it from there.

## Mouse controls

Click a task circle to complete it. Expand Completed and click a checkmark to reopen it. Drag the icon beside a saved entry to reorder it within its group or move it between Tasks and Dump. The line shows where it will land. Moving to Dump clears completion and adds a capture time. Moving to Tasks creates an open task. Use ⌘Z to undo and ⇧⌘Z to redo.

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

## Development

Run `swift test` with full Xcode selected in a macOS desktop session. GitHub Actions runs the tests and checks that the app builds for Apple silicon and Intel on branch pushes and pull requests.

## License

[MIT](LICENSE)
