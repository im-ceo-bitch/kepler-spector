# Acceptance and release gates

## Block 02 brand and motion acceptance (macOS)

- Delete/relaunch on a simulator or phone: check the first supplied black mark on white in the application icon. Verify the launch screen is followed by the native SwiftUI mark and wordmark, each resolving from blur to sharp in sequence; the map becomes interactive after fade-out.
- Test both themes: light splash uses the first mark and fourth wordmark; dark splash uses the second mark and third wordmark. No white box behind either map wordmark.
- App background/foreground and theme switching must not replay the cold-launch sequence.
- Top header masks should fade into the map with no hard material edge or status area gap. Check normal and satellite views with the map moving underneath. The gradient is a composited native material fade, not a private variable-radius blur filter.
- Check iPhone notch / Dynamic Island, smallest supported portrait size, large Dynamic Type and Arabic RTL. Wordmark should not be mirrored. Confirm Apple Maps attribution remains visible.
- Rotate / zoom the map and try the native scoped compass, scale, profile, layer, locate, and fit-route controls. Pan and zoom the rest of the map without an invisible touch blocker.
- With Reduce Motion enabled, the splash is short and static. With Reduce Transparency enabled, the top control surface is solid. Verify accessible header labels and ride handle.
- Tap and drag the ride handle separately: a single gesture should snap the panel once. Inspect the lower class and option controls in expanded and collapsed states.

## Existing first-block simulator smoke test (macOS)

- Fresh launch enters the sample Riyadh route, shows a full-screen map and ride panel without bottom navigation.
- Map routing success produces actual MapKit geometry; routing failure shows a localized unavailable message (never a fake route).
- Expand/collapse, choose any class, inspect tariff, update pickup/destination, add/edit/remove up to 3 stops, choose map pin or real address.
- Toggle light/dark, satellite/map, Russian/English/Arabic; inspect RTL, minimum tap targets, and large Dynamic Type.
- Allow/deny location; verify location remains optional.
- Select payment and preferences. Verify demo information remains visible and no real payment request occurs.
- Create one demo booking, advance all phases to completion, rate, inspect history, repeat route, and cancel a second booking.
- Background/foreground after quote expiration and verify refresh without duplicate booking.
- In profile, add/delete saved place; verify settings persist and demo ride data remains session-only.
- Confirm application icon, both photos, and no misplaced map attribution or content clipping on small and large iPhones.
- Backend diagnostics to a known HTTPS development host shows exact status codes; no token or passenger data is transmitted.

## Build checks

- `python3 scripts/validate_project.py` — structural checks (not a substitute for Swift compiler).
- `xcodebuild test` using the shared scheme (nine XCTest cases).
- Xcode Archive and TestFlight after signing, device testing and compliance review.

## Deferred from this milestone

Native live operations, passenger registration, secure auth, payment processing, real driver identity/dispatch telemetry, full production safety, support and push/Live Activities all depend on service integration. No production-ready claim until these are implemented and validated.
