# Block 04 — Vehicle selection and booking review

Version 0.4.0 (build 4), cumulative from blocks 01–03.

## Experience
The existing native map and system bottom sheet stay mounted. The booking surface remains opaque across the supported system versions; Apple Liquid Glass stays on the existing map navigation controls on supported versions. The palette is white/black with adaptive system backgrounds, native SF Symbols and semantic typography. No tab bar is added.

- Route editor: pickup, destination, up to 3 intermediate stops; reverse and remove; native address search, map pin selection, recent session places and saved places.
- Horizontal class carousel: Standard / Comfort / Business, price and pickup estimate per card, clear selection indication, adaptive sizing, native scrolling and haptic selection. Original Comfort/Business art is retained; Standard is an original generated concept. The 960×440 JPEG variants use consistent proportions; the supplied Business source already crops a small portion of the rear. Images illustrate classes and do not guarantee specific models, trim or colours.
- Native class details, payment and ride preferences sheets. The primary button opens a separate review, not a direct order.
- Review: exact selected vehicle/offer, route points, options, total, offer validity; the dark/light CTA is solid. Short countdown changes only the footer, not map/camera state.
- Confirmation: explicit order action, single-flight handling, exact reviewed payload and reuse of a previous request identifier on an identical retry. Changed or expired offers require reviewing the replacement. Server-side production idempotency and reconciliation still need to be integrated.

The original demo quote provider is still in place. Amounts, vehicle ETAs and equipment classes are examples; no real dispatch or payment occurs. Actual MapKit routes/search are used where available. MapKit failure does not invent a road polyline or trip-time estimate. Recent places and trip history remain in memory.

## QA

Locally performed: structural validation, asset catalog and JPEG dimensions, visual inspection of class images, localization parity, shared scheme and reference integrity, archive overlay. Neither Xcode, the Swift compiler nor an iOS Simulator was available in the construction environment. No native screenshot, compilation, runtime test or measured smoothness is claimed.

### Native testing on macOS

```sh
python3 scripts/validate_project.py
xcodebuild test -project Spector.xcodeproj -scheme Spector \
  -destination 'platform=iOS Simulator,name=iPhone 17' CODE_SIGNING_ALLOWED=NO

# Optional separate native interaction and screenshot QA
xcodebuild test -project Spector.xcodeproj -scheme SpectorVisualQA \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO CODE_SIGNING_ALLOWED=NO \
  -resultBundlePath /tmp/SpectorVisualQA.xcresult
```

Use a simulator name installed on the Mac. Inspect the xcresult attachment screenshots in Xcode after running. The UI suite is separate from default unit tests to avoid making routine CI dependent on simulator interaction. The debug previews in BookingPreviews.swift cover light/dark panel, narrow Russian panel, dark review and Arabic RTL review without network calls. See ACCEPTANCE.md for actual-device gates including accessibility, scrolling and frame pacing.
