# SPECTOR iOS — block 03 / Native Interaction & Settings

## Motion architecture

The RideHomeView owns exactly one map outside the presentation. SpectorRootView finishes the existing splash sequence before enabling the persistent ride presentation. NativeRidePresentation uses the public SwiftUI system-sheet APIs, with three detents (214pt, 61%, and large), visible drag indicator, resizes-first scroll behavior, background interaction through expanded, and interactive dismissal disabled. As a result the native system—not a custom SwiftUI drag simulation—owns drag tracking and settling. At large, the system blocks the map; collapse to interact with the map again.

The ride and active ride panels share the same presentation and keep scroll content mounted while changing detent. Their main surface and primary CTA are explicitly opaque. The horizontal fare picker uses view-aligned SwiftUI scrolling with fare identity. Modal navigation is routed by the persistent sheet, including address search, payment, wishes, settings, fare information and safety. Opening/closing settings does not deliberately change detent or camera. A new trip/destination may expand the panel automatically to expose options.

A debounced measurement reserves the settled panel height in MapKit after dragging. The map is not rebuilt per drag frame. Route requests and price refreshes are distinct: a quote refresh retains the map/route, displays the previous quote only while disabled and loading, then applies the new quotes; a failed refresh clears the unusable quotes. A late route result does not recenter a camera marked positionedByUser. Actual presentation geometry and attribution need on-device acceptance.

## Liquid Glass policy

On iOS 26+ compiled with Xcode 26+ (Swift compiler >= 6.2), top floating navigation buttons use Apple's public glassEffect(.regular.interactive(), in: Circle()) and a GlassEffectContainer for neighboring controls. Standard system toolbars, search and navigation adopt the platform-native look. On earlier iOS or an older compiler, the floating buttons use regularMaterial. Reduce Transparency uses solid circles. Top progressive backdrop retains the layered gradient material from block 02. No private API or imitation Liquid Glass.

Do not use glassEffect on the main lower sheet, its fare cards, selection controls, or SpectorPrimaryButton. presentationBackground is explicitly systemBackground; button surfaces and CTA remain adaptive opaque monochrome. Sheet corner radius is 30 and follows system presentation mechanics.

## Settings information architecture

Avatar (right) → Settings root (native NavigationStack, insetGrouped List, native search).
- Account (first row): local display name, initials/photo, local-only status; privacy/security destinations. PhotosPicker gives user-directed selection; full photo is not retained, only JPEG thumbnail up to 256px and 200 KB. Removal deletes the local avatar. The existing supplied brand imagery remains unchanged.
- Important information (second row): red count derived from actual iOS notification and location permission states; no synthetic alert count. Trip alerts preference is opt-in. Permission is requested only after explicit action, never at startup. Opening iOS Settings is a system URL. Push delivery is deferred.
- Mobility: history and route repeat, payment methods (demo only), saved places (session-only), ride preferences.
- Notifications, safety and support: permission statuses, real local switches, demo safety/support information.
- General (map mode, location, appearance, language), appearance, language and accessibility. Local settings persist; app haptic switch governs selectionHaptic; Reduce Motion/Transparency follow iOS. Normal content respects EN/RU/AR, Dynamic Type and RTL. Brand and avatar anchors remain physically left/right as specified.
- Privacy and About; existing read-only Rust health diagnostics nested under About.

Unimplemented future modules (server registration, actual payment cards and receipts, reservations, Family, promotions, live push/dispatch/support) are intentionally not presented as working operations. No new credentials or permissions/capabilities are needed for this source update. Requesting notification permission does not create APNs delivery, and the selected local avatar is not a server account.

## Verification

Version 0.3.0 / build 3; same deployment target iOS 17 and bundle ID. All previous ZIP paths retained; no code or workflow secret requirements added. Xcode project file is regenerated deterministically.

Five new XCTest cases cover detent identity, real permission notice rules, authorization mapping, persistence of local preferences and safe avatar thumbnail/removal. They are included but have not been executed in the Linux environment. Run structural validation with python3 scripts/validate_project.py, then the shared Spector scheme on macOS using Xcode 26+ for Liquid Glass. See ACCEPTANCE.md for simulator/device and motion tests.

Official references:
- https://developer.apple.com/documentation/swiftui/applying-liquid-glass-to-custom-views
- https://developer.apple.com/documentation/swiftui/presentationdetents(_:)
- https://developer.apple.com/documentation/swiftui/presentationcontentinteraction/resizes
- https://developer.apple.com/documentation/swiftui/view/presentationbackgroundinteraction(_:)
