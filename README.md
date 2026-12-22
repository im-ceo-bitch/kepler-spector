# SPECTOR Passenger — iOS 0.2.0

Native SwiftUI passenger client for Spector's Saudi-first mobility experience. This is the cumulative second source milestone, with a **local demo ride service**. It does not place real bookings, collect payment details, send driver dispatch requests, authenticate passengers, or provide live emergency support.

## Open on macOS

1. Extract the ZIP into the repository root, overwriting the previous version 0.1.0 files. The cumulative archive is also suitable for a fresh repository.
2. Open `Spector.xcodeproj` with Xcode 16 or newer (iOS 17+ deployment target).
3. Select the shared `Spector` scheme and an available iPhone simulator; Run.
4. For a physical device or TestFlight, select your Apple Developer team, confirm the available bundle identifier (`app.spector.passenger` is provisional), and configure signing. No signing secrets are included.

```sh
xcodebuild -list -project Spector.xcodeproj
xcodebuild test -project Spector.xcodeproj -scheme Spector -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO
```

Choose an installed simulator name rather than assuming iPhone 16 is available. The GitHub Actions CI workflow automatically selects one. There is no automatic TestFlight deployment in this archive.

## Product experience

- Full-screen Apple MapKit, real geocoding, route leg computation and map point selection, with failure handling rather than invented road paths.
- Adaptive Spector artwork from the four supplied PNG files, plus the supplied white/black vehicle photography. Standard and Comfort share the white concept artwork until individual assets exist.
- Native in-app splash with sequential blur-to-sharp logo/wordmark appearance, an opacity transition to the already-mounted map and a reduced-motion alternative.
- Gradient-masked native materials at the top of the map, including the status-bar area; adaptive PNG wordmark, profile and compact scoped MapKit controls. Reduced-transparency mode uses solid surfaces.
- Floating expandable ride panel: origin/destination, up to three intermediate stops, fare cards, ETA, payment choice, preferences and a monochrome capsule CTA. No permanent bottom tab bar.
- Optional location, requested only by the user (no background tracking).
- Demo quotes, idempotent booking, explicit simulation state transitions, cancellation, rating and session history.
- Profile, saved places, appearance, English/Russian/Arabic localization and RTL layout, safety/support disclosures.
- Optional read-only connectivity check to the actual Rust Core block 01 public health endpoints.

## Architecture

`App` owns dependency lifetime and language/theme. `Core` owns domain models, the service boundary, asynchronous state, real MapKit routing and location, plus the Rust health client. `Features` owns passenger flow, sheets, map, cards, active ride experience and profile. `Design` owns shared controls. `Resources` contains the brand assets, localization and initial privacy manifest.

The `RideService` protocol is deliberately independent of Apple MapKit and of Rust wire DTOs. `DemoRideService` is an actor and the only implementation currently selected. `DemoRideControlling.advance` is a sandbox-only method; a future live service must subscribe to authenticated server events instead. The price fixtures are not a pricing engine. No Core integration token ships in the client.

## Validation status

The project, assets, localization, schema references, archive integrity and structural checks are validated by `scripts/validate_project.py`. Nine XCTest cases are included for mock domain behavior and lifecycle. The construction environment has neither an Apple SDK nor an Xcode simulator, so **the iOS build, XCTest execution and visual verification are not yet performed**. Run CI on macOS before installing/distributing. Do not treat source completion as a verified TestFlight release.

See `docs/INTEGRATION.md` and `docs/ACCEPTANCE.md` for scope and next steps.

## Cumulative block 02 — Brand & Motion

See [the brand implementation and asset notes](docs/BRAND_AND_MOTION.md). Existing demo/domain functionality is retained, including the local non-production service boundary.
