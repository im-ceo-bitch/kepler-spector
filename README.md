# SPECTOR Passenger — iOS 0.8.0

The passenger sandbox connects to the Spector Backend in Profile → Backend diagnostics. Enter the verified HTTPS origin and the private code issued for your passenger session. The app validates the pinned Spector Maps release and uses MapLibre 6.31.0 for connected maps. Use the local demo for offline design exploration. The connected sandbox endpoints and acceptance gates are described in [Stage 8 acceptance](docs/STAGE_08_ACCEPTANCE_MATRIX.md).

Native SwiftUI passenger client for Spector's Saudi-first mobility experience. This is the cumulative sixth source milestone, with a **local demo ride service**. It does not place real bookings, collect payment details, send driver dispatch requests, authenticate passengers, or provide live emergency support.

## Block 06

See [Home screen and validation](docs/BLOCK_06.md). Open Spector to choose a destination, pick a class or search for an airport. The home sheet also provides Home and Work shortcuts and a local calendar for trip plans. Plans have no automatic dispatch. The first two rows contain Comfort, Business, XL and Airport. Lift the panel for Standard, Electric and recent places.

The map and avatar stay mounted across route selection. The image atlas is local. The booking flow still uses a separate review and confirmation. Home and Work and local plans persist until removed. The existing session history, server boundary and Live Activity flow are preserved.

## Block 05

See [Active ride, motion and QA](docs/BLOCK_05.md) for the audit and device checks. This single tree contains all six milestones. The standard app and widget use iOS 17 or newer. The extension is embedded by the host target. Live Activity updates use local ActivityKit calls. The local simulation advances with explicitly labeled demo controls. Remote driver events and APNs are separate integrations.

## Open on macOS

1. Extract the ZIP into the repository root, overwriting the previous version 0.5.0 files. The cumulative archive is also suitable for a fresh repository.
2. Open `Spector.xcodeproj` with Xcode 26 or newer recommended for Liquid Glass (iOS 17+ deployment target). Xcode 16 uses the native Material fallback.
3. Select the shared `Spector` scheme and an available iPhone simulator. Then run the project.
4. For a physical device or TestFlight, select your Apple Developer team, confirm the available bundle identifier (`app.spector.passenger` is provisional), and configure signing for **both** the app and its embedded extension (app.spector.passenger.RideActivity). Keep the app identifier as the extension’s prefix if you change it. No signing secrets are included.

```sh
xcodebuild -list -project Spector.xcodeproj
xcodebuild test -project Spector.xcodeproj -scheme Spector -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

Substitute an installed simulator name if needed. The GitHub Actions CI workflow automatically selects one. There is no automatic TestFlight deployment in this archive.

## Product experience

- Full-screen Apple MapKit, real geocoding, route leg computation and map point selection, with failure handling rather than invented road paths.
- Adaptive Spector artwork from the four supplied PNG files, plus the supplied white/black vehicle photography. Block 04 gives each class its own matching card image: a new generated Standard concept, the original supplied white Comfort and black Business photos prepared for cards.
- Native in-app splash with sequential blur-to-sharp logo/wordmark appearance, an opacity transition to the already-mounted map and a reduced-motion alternative.
- A gradient-masked native material at the top of the map, including the status-bar area, adaptive PNG wordmark, profile and compact scoped MapKit controls. Reduced-transparency mode uses solid surfaces. iOS 26+ uses public Liquid Glass APIs for map navigation controls when compiled with Xcode 26+.
- Persistent system sheet with three detents, native scrolling and gestures, opaque Spector surface: origin/destination, up to three intermediate stops, fare cards, ETA, payment choice, preferences and a monochrome capsule CTA. No permanent bottom tab bar.
- Optional location, requested only by the user (no background tracking).
- Demo quotes, idempotent booking, explicit simulation state transitions, cancellation, rating and session history.
- Settings launched by the map avatar: grouped native lists, searchable sections, account, local display name and photo, actual permission-based important notices, payment preferences, session history, saved places, map and accessibility settings, English/Russian/Arabic localization and RTL content, safety/support disclosures.
- Optional read-only connectivity check to the actual Rust Core block 01 public health endpoints.

## Architecture

`App` owns dependency lifetime and language/theme. `Core` owns domain models, the service boundary, asynchronous state, real MapKit routing and location, plus the Rust health client. `Features` owns passenger flow, sheets, map, cards, active ride experience and profile. `Design` owns shared controls and motion. Shared supplies the activity payload to the app and the SpectorRideWidget extension. `Resources` contains the brand assets, localization and initial privacy manifest.

The `RideService` protocol is deliberately independent of Apple MapKit and of Rust wire DTOs. `DemoRideService` is an actor and the only implementation currently selected. `DemoRideControlling.advance` is a sandbox-only method; a future live service must subscribe to authenticated server events instead. The price fixtures are not a pricing engine. No Core integration token ships in the client.

## Validation status

Run `python3 scripts/validate_project.py` for structural checks, `bash scripts/test_core.sh` for the standalone Swift suite, and `bash scripts/test_ios.sh` on macOS for both XCTest schemes. This archive includes 41 unit tests and 13 UI tests. The Linux run covered the standalone core and the Swift parser. There was no iOS SDK, simulator, device or Instruments session. An Xcode build and device review remain outstanding.

See `docs/INTEGRATION.md` and `docs/ACCEPTANCE.md` for scope and next steps.

## Cumulative block 02 — Brand & Motion

See [the brand implementation and asset notes](docs/BRAND_AND_MOTION.md). Existing demo/domain functionality is retained, including the local non-production service boundary.

## Cumulative block 03 — Native Interaction & Settings

See [the implementation notes](docs/NATIVE_INTERACTION.md). The product uses the real SwiftUI system sheet for continuous motion instead of a custom snap drag. The native map stays outside the sheet. Block 05 also stores one recoverable active demo order in protected app storage. Server identity, remote push, payment and dispatch remain disconnected.


## Cumulative block 04 — Vehicle selection and booking review

See [ride booking architecture and QA](docs/RIDE_BOOKING.md). The passenger selects one of five illustrated fare classes, edits their route and optional stops, sets payment and wishes, reviews the exact price and confirms the immutable reviewed request. An expired or changed offer cannot submit without review. Source previews cover light/dark, smaller displays and RTL. The optional shared `SpectorVisualQA` scheme captures native screenshots in its result bundle when executed on macOS.
