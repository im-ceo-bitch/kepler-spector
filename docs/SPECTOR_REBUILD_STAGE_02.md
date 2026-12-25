# Spector Passenger — quality rebuild · stage 02 of 08
Date: 2026-12-25
Cumulative original baseline: `kepler-spector` main `e729280993ca3851f61ba98f8f6d7d2bb74560a8`. Stage 01 included. Backend reference: `0102afa26a580133f509883adf8d80b94ce88ea0` (unchanged).

## Passenger experience
- Home preserves the map and native system sheet; search and calendar are distinct capsule/circle controls, shortcuts share a compact capsule surface, cards have aligned 18 pt page margins and 10 pt gaps. Recent destinations use the same place-row/card components as search. The original photo assets, category order and native zoom transition are retained; photo artwork no longer mirrors when Arabic is selected. Larger text preserves stacked shortcuts and single-column cards.
- Address search is now an explicit SwiftUI page with a persistent capsule search field and clear action, grouped saved/recent/demo places, map/location actions and status cards for short query, loading, no results and network failures. No automatic search keyboard or location permission request on entry. Enter submits/dismisses the keyboard without creating a ride; a clear action restores suggestions; tapping a result/confirming a pin still uses the original validation and commit flow. Retry, map choice, location error and destination-clearing confirmation remain. User/map place names are presented verbatim.
- Introduces reusable `SpectorSurfaceCard` and `SpectorPlaceRow` using stage 01 geometry, semantic adaptive surfaces, genuine SF Symbols and full-width native buttons. No external artwork, fonts or new dependencies.
- Passenger-facing catalog keys in all app-owned SwiftUI screens and the Live Activity are resolved explicitly with the selected locale, rather than implicit bundle lookup. EN/RU/AR, now 269 keys each; the native localization files remain in both targets. Class names are consistent with the existing Arabic class labels. Map/OS-provided text, address data and identifiers remain as supplied; the system-owned navigation/permission UI is not replaced.
- No changes to backend, map provider, quote/booking/cancellation rules, business storage, workflows or signing. Apple MapKit remains isolated as the existing demo map until stage 03. Production backend integration follows stage 04.

## Validation
- Python structural validator passes project reference consistency, exact localization catalog parity, direct key checks, explicit copy route, widget source membership, original assets/entitlements-related project structure, compact grid calculations, and preservation of search cancellation and selection boundaries.
- Added native unit cases for the new translations/class names; UI regression scenarios cover Russian one-character query status, clear and no implicit booking; Arabic addresses with English system language. Previews cover Russian, Arabic dark, and large Dynamic Type. These tests and previews are provided but not executed: the workspace contains neither Swift compiler, Xcode, nor iOS runtime.
- Existing UI tests retain the original accessibility identifiers and explicit booking confirmation. Native UI visual, interaction and type-check acceptance is pending Xcode/device testing. No claim of verified runtime appearance or functioning live service.

## Installation
Upload only the cumulative `spector-ios-update-02-passenger-experience.zip` to the root of the iOS repository, either directly over the original baseline or over stage 01. Unpack workflow remains unchanged. Do not separately reapply older updates or start TestFlight/real Mac deployment now. No backend archive in this stage.

Next: stage 03 Spector Maps (native renderer and versioned map contracts).
