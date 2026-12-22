# Acceptance and release gates

## Block 06

Follow the [home acceptance matrix](BLOCK_06.md). On a fresh install, verify that the ride panel opens with a blank destination. The two leading rows should be visible on a standard portrait phone. Lift to see the remaining classes. Test each journey through the existing review screen. Cancel search and ensure the fare and draft are unchanged. Confirm previously saved Home and Work survive a cold start. Verify that Open route from the calendar never places an order.

## Block 05

Run the two native schemes with `bash scripts/test_ios.sh`. Check [the full matrix](BLOCK_05.md) for timeouts, real device, permission and interaction tests. Screenshots attached by iOS cover the app window only. Review the Dynamic Island and Lock Screen on supported hardware.

## Block 04: vehicle selection and checkout

- Run the separate `SpectorVisualQA` shared scheme and inspect actual result attachments for the vehicle row, confirmation and active ride in light and dark appearance. The screenshots are created only when the suite is run on Xcode.
- Render BookingPreviews.swift on iPhone size, 320pt width and Arabic RTL; check Dynamic Type, Reduce Motion, tap targets, images and the price footer. Confirm all five classes remain individually identifiable and selection never changes the panel dimensions unnecessarily.
- Verify route editor with missing destination, duplicate point, add/replace/remove up to three stops and reversed stop order. Invalid edits must preserve the prior route.
- Choose Standard, Comfort, Business, XL and Electric. open vehicle class details, select and return; verify card and CTA prices agree. Change cash/test card and preferences, then open review. Verify every route point and exact quote, price and payment.
- Cancel review: no ride exists. Confirm: exactly one demo ride. Double-taps, expiration, new offer with same price, changed route/payment/wishes, and retry must not silently book different details.
- Boarding/active flow, demo mode disclosure, native map and settings remain accessible. Check all negative paths with offline MapKit and failed offer responses.
- No live quote or dispatch authority has been implemented on the client. TestFlight is gated on Xcode build, tests and actual device checks.

## Block 03: native interaction and settings

- Test iOS 26 with Xcode 26+ and iOS 17–18 fallback with the relevant simulator SDK. Confirm the true Glass treatment on map navigation controls on the supported system; the persistent ride sheet, fare cards and primary CTA must be opaque in both themes.
- On cold launch the blur-to-sharp splash plays before the ride sheet presents. On background/foreground it does not replay. No duplicate sheets.
- Pull the native sheet through compact (214pt), expanded (61% detent), and large. Interrupt the settling gesture, flick in both directions, scroll the ride contents vertically, and swipe the tariff row horizontally. Pan and pinch the exposed map in compact and expanded states. The panel should never dismiss entirely.
- Verify route and attribution positioning above the settled sheet, including small iPhone, Dynamic Island and maximum detent. Test quote expiry and retry; automatic quote refresh must not recenter the map, erase the route, or reset the visible tariff cards while refreshing. Route changes may center on the new route; a user-driven camera must not be stolen by late network results.
- Tap the upper-right avatar from compact and expanded detents; verify the original wordmark remains on the left. Settings opens as a nested system sheet, search and NavigationStack back function, and closing preserves the map and previous detent. Verify payment, wishes, address search, fare details and safety presentations independently.
- Open the top account card, edit and save a name, choose or cancel a photo via PhotosPicker, remove the photo, then terminate and relaunch. Verify stored initials/avatar and only a local demo profile. No fake server identity or phone state.
- No important count while all tracked actions are clear. Enable trip alerts preference, test not-determined and denied permission, open iOS Settings and return, and verify the badge updates. Check location denied/restricted. No push delivery promised before live integration.
- Test EN/RU/AR search, native grouped rows, large Dynamic Type, VoiceOver, Reduce Motion, Reduce Transparency, haptics toggle, appearance and locale persistence. Header wordmark and profile placement remain fixed left/right; settings content uses RTL.
- Verify repeat route closes Settings, payment and ride preferences select real local demo options with disabled mutation during an active ride, and demo ride completion, rating/cancellation/history remain accessible.
- Measure representative gestures and frame pacing with Instruments / device recording on a ProMotion iPhone, including fast alternating gestures and navigation. Do not claim a measured 60/120 FPS without device evidence.


## Block 02 brand and motion acceptance (macOS)

- Delete/relaunch on a simulator or phone: check the first supplied black mark on white in the application icon. Verify the launch screen is followed by the native SwiftUI mark and wordmark, each resolving from blur to sharp in sequence; the map becomes interactive after fade-out.
- Test both themes: light splash uses the first mark and fourth wordmark; dark splash uses the second mark and third wordmark. No white box behind either map wordmark.
- App background/foreground and theme switching must not replay the cold-launch sequence.
- Top header masks should fade into the map with no hard material edge or status area gap. Check normal and satellite views with the map moving underneath. The gradient is a composited native material fade, not a private variable-radius blur filter.
- Check iPhone notch / Dynamic Island, smallest supported portrait size, large Dynamic Type and Arabic RTL. Wordmark should not be mirrored. Confirm Apple Maps attribution remains visible.
- Rotate / zoom the map and try the native scoped compass, scale, profile, layer, locate, and fit-route controls. Pan and zoom the rest of the map without an invisible touch blocker.
- With Reduce Motion enabled, the splash is short and static. With Reduce Transparency enabled, the top control surface is solid. Verify accessible header labels and ride handle.
- The block 02 tap/drag handle was superseded in block 03 by the native sheet drag indicator; inspect the lower class and option controls in all three detents.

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
- `xcodebuild test` using the shared scheme (29 unit XCTest cases).
- Xcode Archive and TestFlight after signing, device testing and compliance review.

## Deferred from this milestone

Native live operations, passenger registration, secure auth, payment processing, real driver identity/dispatch telemetry, full production safety, support and remote APNs updates to Live Activities all depend on service integration. No production-ready claim until these are implemented and validated.
