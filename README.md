# zydock

A notch widget for macOS 26 or later that tracks Claude Code, Codex CLI, Grok CLI, and Antigravity sessions via hooks received by the app.

## Build

```bash
make build
```

Install Xcode with the macOS 26 SDK or later and XcodeGen. The build generates the Xcode project and produces `app/build/Build/Products/Debug/zydock.app`.

## Architecture

- **App**: Swift/SwiftUI macOS notch widget
- **Hook server**: Receives lifecycle events from CLI tools over local HTTP inside the app
