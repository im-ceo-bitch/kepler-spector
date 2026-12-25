# Cumulative block 03 — Spector Maps
This includes blocks 01 and 02. Apply the ZIP at repository root using the existing unpack workflow.
- Native MapLibre product, exact SwiftPM version 6.31.0 (backend contract), app target only.
- Profile → About → Backend diagnostics: enter the dedicated HTTPS passenger origin, then Spector Maps preview. No token is needed for public map data.
- Client checks immutable map version and graph/gazetteer SHA, schema, geographic bounds, attribution and exact same-origin style/TileJSON URLs. Renderer uses the server's English or Arabic style and native annotations/route overlays.
- A missing map or failed render is explicit, retryable, never substituted with Apple Maps. No map data is included in this ZIP. Missing font glyphs are labeled.
- Main ride experience still uses the explicitly local demo in this block; the authenticated primary map switch, server routing, quotes and bookings are in block 04.
- No workflow, signing, backend, or infrastructure changes. No Xcode build performed here. Resolve SwiftPM, build and exercise actual tiles/labels/route/pin on MacBook at stage 08.
- Map package: https://github.com/maplibre/maplibre-gl-native-distribution
- Backend contract: docs/MOBILE_INTEGRATION.md (backend snapshot supplied by owner).
