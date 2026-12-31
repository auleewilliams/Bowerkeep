# Bowerkeep

**Every card in its place.**

Bowerkeep is a personal, native iPhone app for rapidly scanning individual English Magic: The Gathering cards, recording exact physical printings, tracking collection and Commander deck locations, and highlighting cards with an indicative value of A$20 or more.

## Status

The MVP is ready for iPhone testing. Start with the [device test guide](docs/testing/device-test-guide.md) to install the app, try 20 cards and measure [real-device acceptance](https://github.com/auleewilliams/Bowerkeep/issues/15). Camera accuracy still needs verification on physical cards.

The approved scope and architecture are documented in the [MVP implementation plan](docs/superpowers/plans/2026-08-30-bowerkeep-mvp.md), and delivery is tracked in the [Bowerkeep MVP milestone](https://github.com/auleewilliams/Bowerkeep/milestone/1).

The native iOS project and its app, unit-test, and UI-test targets live under `apps/ios`.

## MVP principles

- Native SwiftUI application targeting iOS 18+ and iPhone 15 or newer.
- Local-first, app-managed SQLite storage through GRDB.
- Exact physical-copy and printing tracking rather than aggregate card names alone.
- Offline collection and deck access; network access only for identification and price refresh.
- Conservative OCR-assisted recognition that routes ambiguity to review.
- Explicit backup, transactional restore, and CSV export.
- No retained scan photographs, backend, login, binder scanning, or MTG Mate automation in v1.

## Prerequisites

- A Mac with the current stable Xcode installed and selected.
- An iOS 18-or-newer simulator or an iPhone 15-or-newer development device.
- Git and GitHub CLI for the issue-per-branch workflow.

After installing Xcode, launch it once to complete first-run setup, then inspect the selected developer directory and Xcode version:

```sh
xcode-select -p
xcodebuild -version
```

If the selected path still points to Command Line Tools or another unintended toolchain, locate the installed Xcode application and switch explicitly. For the standard App Store location, the command is:

```sh
sudo xcode-select --switch /Applications/Xcode.app/Contents/Developer
```

## Repository layout

The repository will grow into this structure as the MVP issues are implemented:

```text
.
├── apps/ios/                       # Xcode project, app, and test targets
├── docs/architecture/              # Architecture index and decision records
├── docs/superpowers/plans/         # Approved implementation plans
├── AGENTS.md                       # Mandatory agent and contributor workflow
├── README.md
└── .gitignore
```

## Development workflow

1. Choose an unblocked implementation issue from the MVP milestone.
2. Read its parent issue, blockers, acceptance criteria, and linked plan section.
3. Create a dedicated `codex/issue-<number>-<short-slug>` branch or worktree.
4. Implement only that issue, using test-driven development for behavior changes.
5. Run and record every required verification command.
6. Open a focused pull request containing `Closes #<number>`.

The complete rules are in [AGENTS.md](AGENTS.md). Do not implement directly on `main`.

## Build and test

[iOS CI](.github/workflows/ios.yml) runs for pull requests, pushes to `main` and manual dispatch.
The standard `xcode-27` runner logs its selected Xcode, SDK and installed iPhone simulator.
CI prefers the installed Xcode 27.2 to use the iOS 27.2 simulator while [the runner image has problems with iOS 27.0](https://github.com/actions/runner-images/issues/15553). If that Xcode is unavailable, CI uses the image’s selected Xcode.
CI compiles the app and test bundles before booting the simulator. It runs every test in the unit and UI targets from that build, with a separate timeout and result bundle for each. Both suites must report passes with zero failures and zero skips.
CI uploads the logs and raw result bundles before shutting down the simulator, then summarizes the UI results and exports the screenshots. If the test build succeeded, it also compiles an unsigned Release app for a generic iOS device, even when a test fails.
Use only synthetic data in tests. Never attach scan photos or private fixtures.

List the shared project schemes with:

```sh
xcodebuild -project apps/ios/Bowerkeep.xcodeproj -list
```

Use an installed iPhone 15-or-newer simulator for builds and tests. Replace the example destination with an installed device and OS shown by `xcrun simctl list devices available`:

```sh
xcodebuild \
  -project apps/ios/Bowerkeep.xcodeproj \
  -scheme Bowerkeep \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro,OS=18.0' \
  build

xcodebuild \
  -project apps/ios/Bowerkeep.xcodeproj \
  -scheme Bowerkeep \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro,OS=18.0' \
  test
```

To check compilation for a physical iPhone without signing, run

```sh
xcodebuild -project apps/ios/Bowerkeep.xcodeproj -scheme Bowerkeep -configuration Release \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

Record the exact commands and destination in each pull request.

## Data and privacy

Bowerkeep's collection database is local and user-controlled. Scan photographs are never retained after recognition or cancellation. Personal databases, backups, credentials, and the private real-device fixture set must never be committed.

## License

This project is available under the terms in [LICENSE](LICENSE).
