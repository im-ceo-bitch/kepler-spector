# Acceptance and release gates

## First simulator smoke test (macOS)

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
- `xcodebuild test` using the shared scheme (seven XCTest cases).
- Xcode Archive and TestFlight after signing, device testing and compliance review.

## Deferred from this milestone

Native live operations, passenger registration, secure auth, payment processing, real driver identity/dispatch telemetry, full production safety, support and push/Live Activities all depend on service integration. No production-ready claim until these are implemented and validated.
