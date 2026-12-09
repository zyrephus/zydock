# zydock

A notch widget for macOS 26 or later that tracks Claude Code, Codex CLI, Grok CLI, and Antigravity sessions via hooks and a Go daemon.

## Build

```bash
cd app
xcode-project build
```

The app includes a post-build step that compiles the Go daemon automatically.

## Architecture

- **App**: Swift/SwiftUI macOS notch widget
- **Daemon**: Go backend for monitoring and status updates
- **Communication**: Hooks for integration with CLI tools
