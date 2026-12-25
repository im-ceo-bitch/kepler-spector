# Rebuild stage 05 — booking & active trip

Cumulative source overlay for the original supplied iOS repository; includes rebuild stages 01–04. The paired service remains the scope-limited authenticated Saudi passenger sandbox described in stage 04. No new Rust endpoints, credentials, paid rides, Apple signing, TestFlight or production deployment.

## Design
- Shared trip cards, route rail, section headings, price rows, warning states and secondary capsule actions. Existing design tokens (28/36/42 pt radii, minimum 56 pt primary actions), native materials, light/dark palette and reduced-motion support remain the foundation.
- Larger responsive fare cards, accessible scroll layouts, explicitly confirmed pickup, fare details and supported payment/preferences. Unsupported paired ride options are not sold as available.
- An immutable review with route, fare, payment, quoted total and dedicated checkout footer. Only a matching, valid, current offer can submit. An expired/replaced price requires a new explicit review.
- Active lifecycle card, verified assignment/details, pickup/trip estimates only when supported, order reference, route, contextual actions, terminal trip summary. Illustration is not proof of assigned vehicle.
- The cancellation action is a red capsule and opens a dedicated rounded native sheet with “Keep ride” and “Cancel order”; confirmation is tied to the original ride ID and cancellable phase. No optimistic server cancellation.

## State and safety
- Checkout and review share Foundation-only decision policies for route/price retry, pickup confirmation, recovery, offer replacement, and submission.
- A failed connected booking response requires active-order reconciliation before another confirmation. GET recovery never automatically places a new order.
- A failed connected cancellation preserves the last known order, suppresses repeat mutation until an authoritative status read, and reports uncertainty.
- Connected status older than 120 seconds, an invalid clock, or failed refresh is stale; status actions and telemetry-derived ETA/driver markers do not masquerade as current. Foreground polling remains authoritative. Local demo is deliberately separate.
- Existing MapLibre integration and server contract from stage 04 remain intact. Refreshed catalog: 326 keys in each of English/Russian/Arabic, explicit lookup used for the new screens.

## Verification
Run static checks:
```sh
python3 scripts/validate_project.py
python3 scripts/validate_mobile_contract.py /path/to/spector-backend-main
```

On macOS at stage 08: resolve MapLibre, run `bash scripts/test_core.sh` and `bash scripts/test_ios.sh`, exercise `TripPresentationTests` and the active-ride UI tests. Test narrow iPhone widths, large Dynamic Type, VoiceOver (including Arabic RTL), light/dark appearance; inspect compact and expanded panels and cancellation sheet. Verify actual paired flows with valid sandbox session, expire a quote, simulate lost response, confirm active recovery, cancellation before arrival/in trip, status refresh and maps. Verify no demo fallback in paired mode. Xcode, simulator, device and live backend were not run in this workspace. Do not interpret static checks as compile, runtime or visual acceptance.

Next: stage 06 profile/history/settings/accessibility; stage 07 release QA; stage 08 MacBook build and runtime evaluation/deployment.
