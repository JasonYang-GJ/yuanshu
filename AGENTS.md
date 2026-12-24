# 元枢 Yuanshu (macOS Edition) — Coding Assistant Guide

## Product Direction (Updated 2026-12-24)

The owner has pivoted **Yuanshu** from Windows (.NET/WPF) to a **native macOS (Apple Silicon) Skydive-style AI desktop super-assistant** built with **Swift 6 + AppKit/SwiftUI + ScreenCaptureKit + CGEvent + AXUIElement**.

The historical Windows V0.8.0 codebase remains preserved on Git branch `main`; active macOS development happens on `macos/yuanshu-v2`.

## Core Principles

1. **Speed & Native macOS Feel First**:
   - Native Swift 6 macOS app (`YuanshuApp` + `YuanshuCore`) — no Electron, no Windows legacy code, minimal latency.
   - Floating non-activating Dynamic Island (`NSPanel`) + full-screen click-through transparent Overlay (`ignoresMouseEvents = true`) for Guide (highlight/annotate) and Execute (live visual cursor & intent bubble) modes.
2. **Risk-Tiered Guardrails & Instant Human-in-the-Loop Takeover**:
   - **Low-risk actions** (`click`, `doubleClick`, `rightClick`, `type` into normal fields, `key` for standard navigation/copy/paste/enter, `scroll`, `openApp`, `highlightOnly`) run automatically in a smooth continuous loop with visible overlay feedback.
   - **High-risk actions** (sending messages/emails, deleting files, payments/checkout, password/2FA entry, changing security settings, destructive terminal commands) MUST pause and require explicit visible user confirmation.
   - **Instant Takeover**: Pressing `Esc` or physically moving the mouse beyond the takeover threshold MUST immediately cancel/pause execution and return control to the user.
3. **Privacy & Security**:
   - Store all API keys strictly in macOS Keychain (`KeychainStore`), never in Git, UserDefaults, or logs.
   - Keep screenshots in memory only; never persist screen frames to disk in production.
4. **Verification & Toolchain Note (IMPORTANT on this Mac)**:
   - This Mac uses Apple CommandLineTools (Swift 6.4.2, without full Xcode.app). `swift build` / `swift test` via SwiftPM currently fails due to CLT's `libPackageDescription` symbol mismatch, and SwiftUI `@State`/`@Observable` macros require Xcode's `SwiftUIMacros` plugin.
   - Therefore, ALWAYS build with `./scripts/build-mac.sh` and run tests with `./scripts/test-mac.sh` (which compile directly via `swiftc -swift-version 6` and package `build/Yuanshu.app`).
   - Use `ObservableObject` / `@Published` / `@ObservedObject` instead of `@Observable` / `@State` macros in SwiftUI views so compilation works cleanly with CommandLineTools alone.
   - Keep `YuanshuCore` decoupled from SwiftUI views so coordinate math, guardrails, and provider parsing remain fast and unit-testable.
