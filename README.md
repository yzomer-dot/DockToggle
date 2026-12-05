# DockToggle

Windows-taskbar behaviour for the macOS Dock: clicking the Dock icon of the app that is
already in front hides it (or minimizes its windows). Clicking again brings it back.

## Build & install

```bash
./build.sh --install
```

On first launch macOS asks for **Accessibility** permission
(System Settings → Privacy & Security → Accessibility → enable DockToggle).
The tool starts working as soon as permission is granted; no restart needed.

> The app is ad-hoc signed, so after every rebuild macOS may treat it as a new app.
> If it stops working, remove DockToggle from the Accessibility list and add it again.

## Menu bar options

- **Enabled**: turn the behaviour on or off
- **Second click on Dock icon**: *Hide app* (default, like ⌘H) or *Minimize windows* (like the yellow button)
- **Launch at Login**

Clicks with ⌘ / ⌥ / ⌃ / ⇧ held go through to the Dock unchanged. So does clicking the front app
when it has no open windows (for example Finder), so the Dock can still open a new window.

## How it works

A `CGEventTap` sees each left click before the Dock does. The Accessibility API checks which
Dock item is under the pointer (`AXApplicationDockItem`). If that item is the frontmost app,
the click is swallowed and the app is hidden or minimized. Every other click is passed through.
# DockToggle
