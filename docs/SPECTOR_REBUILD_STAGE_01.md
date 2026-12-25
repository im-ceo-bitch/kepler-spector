# Spector Passenger — quality rebuild · stage 01 of 08
Date: 2026-12-25
Cumulative baseline: kepler-spector main `e729280993ca3851f61ba98f8f6d7d2bb74560a8`; backend `0102afa26a580133f509883adf8d80b94ce88ea0` (reference only, unchanged).

## This update
- Introduces `SpectorDesign`: semantic compact 28 pt, card 36 pt, hero 42 pt, sheet 36 pt; separate small map glyph/artwork radii; capsule primary action of at least 56 pt. Screen radius and spacing can now be revised centrally. It does not copy Lattice branding, assets or business views.
- Converts home search to a capsule, card shapes to centralized continuous geometry, and adds an explicitly styled destructive capsule for order cancellation. The existing confirmation dialog, cancel permission, busy state, accessibility IDs and demo service are retained. No order is canceled until the rider confirms.
- Generates the explicit `SpectorCopy` catalog alongside the native strings from the original 266 translation rows (EN/RU/AR). The app-selected locale drives home, active ride, safety, common CTA/row and map-control labels independent of resource-bundle lookup. An unsupported language uses English; a missing lookup displays a generic localized error instead of a raw key. Existing resource-based screens are not all migrated in this stage. Keep the app and widget localization resource membership intact.
- Adds structural catalog equality, design token assertions and regression XCTest cases for app-language lookup and a Russian cancel label even with system language English. Existing local demo, GPS, Apple MapKit, application identifiers, widget, workflows and signing are preserved.

## Development sequence
1. Foundations — current archive: shared visual geometry, explicit localization for critical screens.
2. Home, address search and complete passenger copy — finish localization migration and visual consistency; maintain native sheets and accessible controls.
3. Spector Maps — rendering, style and map data contracts; explicit offline/error states. Apple MapKit, if retained, only in an explicitly isolated local demo, not the Spector connected mode.
4. Mobile API and pairing — secure passenger session, real quote/route, booking/status/cancel/recovery, contract tests against the actual Rust API; keep sandbox limitations visible.
5. Passenger booking and active journey — redesign vehicle selection, confirmation, statuses, ETA, errors, cancellations and map overlays using server truth.
6. Profile, history, accessibility and platform polish — accurate supported features, EN/RU/AR and RTL, dynamic type, light/dark, iPhone sizes, Live Activities limitations.
7. Release candidate — integration and regression tests, dependency/build configuration, reproducible cumulative overlays, documented setup and acceptance gates. No real payments or production service implied.
8. MacBook deployment and live validation — configure dedicated sandbox data and HTTPS/passenger origin, deploy and verify Rust services, build native iOS, execute tests on Mac/iPhone, check Spector map coverage and complete passenger workflow; TestFlight only after passing required gates.

## Installation
Upload the cumulative `spector-ios-update-*.zip` to the **root** of kepler-spector. Existing Unpack Spector iOS ZIP workflow applies only changed/new files and removes the archive. Do not upload the full GitHub repository archive. No backend update in stage 01. No manual TestFlight or Mac deployment until planned.

## Verification
Python structural verification and generator checks passed; packet replay over the exact baseline verified. No Swift compiler or iOS SDK is available in this workspace. XCTest, device visual QA and Xcode compilation are not executed here; stage 08 must validate the installed result. This is the foundation, not a complete redesign or live backend connection.
