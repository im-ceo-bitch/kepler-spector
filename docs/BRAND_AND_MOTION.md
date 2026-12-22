# Spector iOS — block 02, Brand & Motion

## Source assets
The original artwork supplied by the owner is preserved:

| Input | Role | Stored original |
|---|---|---|
| First: black S on white | Single universal 1024px opaque AppIcon; light splash | Assets.xcassets/SpectorMark.imageset/mark.png |
| Second: white S on black | Adaptive dark splash and profile mark | Assets.xcassets/SpectorMarkDark.imageset/mark.png |
| Third: white wordmark | Dark header/splash | docs/brand-sources/03-white-wordmark.png |
| Fourth: black wordmark | Light header/splash | docs/brand-sources/04-black-wordmark.png |

The fourth supplied PNG was RGB, not RGBA. Its white background is converted to alpha through a luminance coverage mask for the presentation asset (no redrawn type). The third PNG already had an alpha channel. Both are cropped to matching letter bounds for precise layout. Splash mark versions use a luminance-derived alpha channel and content crop; the originals remain intact. AppIcon is a 1024×1024 sRGB RGB conversion of the first supplied image, without alpha or pre-rounded corners.

## UI architecture
- SpectorRootView: keeps the map root mounted beneath a single cold-start splash. The operating-system launch screen remains static. No external loading or network dependency gates the splash.
- SpectorSplashView: after a short first-frame pause, the mark and wordmark use staggered SwiftUI blur/opacity animations. The combined native view fades to the map; Reduce Motion uses a short static alternative. Structured tasks are cancellable.
- SpectorArtwork, SpectorWordmark: resolve the presentation artwork from the current color scheme; these are actual image assets rather than re-typeset text.
- ProgressiveMapBlur: stacks regularMaterial and ultraThinMaterial with gradient alpha masks and a subtle adaptive surface tint for contrast. This creates a spatially graded backdrop-material fade, not a continuously varying blur-radius kernel. No private API, map snapshots, or duplicated map renderers. The blur does not intercept interaction.
- RideHomeView: brand row + compact map control row, safe-area-aware status area backdrop, explicit scoped MapKit controls. Vehicle-selection bottom panel remains the primary interface rather than a tab bar.
- RidePanel: separate tap and drag recognition, one haptic on an actual snap change, accessible activation and a larger handle target.

## Timing
Normal splash: mark starts at about 60 ms, wordmark at about 200 ms, opening fade begins at about 1180 ms, duration 270 ms. Actual display timing depends on device scheduling. Reduce Motion: static lockup for approximately 180 ms, no animated transition. No artificial wait for route/quote networking.

## Verification and delivery
Version 0.2.0, build 2; same bundle identifier and iOS 17 minimum as block 01. Existing feature and service files are retained. Archive paths are repository-relative. No credentials and no new workflow dependencies. The two brand tests validate appearance mapping and bundled image resolution when executed on macOS.
The Linux-side validator checks source references, image catalog entries, icon format, transparent PNG variants, version and layout wiring, localization and privacy manifest. Runtime animation smoothness, actual MapKit composition, simulator/device rendering and XCTest results must still be validated using Xcode. See ACCEPTANCE.md.
