# Stage 08 — MacBook, sandbox and final acceptance

Only execute this stage after applying the cumulative update and explicitly starting device/deployment work. Keep a clean repository checkpoint. Use the actual supplied Rust backend checkout. No production secrets in code, commands, logs, screenshots or ZIP.

## 1. Environment and build

From the updated iOS repository on the Mac:

    bash scripts/preflight_macos.sh
    bash scripts/stage08_verify.sh /absolute/path/to/spector-backend-main

The preflight inventories Xcode, first-launch state, Swift, SDK, disk and available simulators; it does not build or install anything. iOS 17+ deployment target; iOS 18+ device/simulator SDK for guarded newer APIs; Xcode 26 recommended for Liquid Glass. On Intel, confirm the installed macOS/Xcode pairing, simulator and exact MapLibre 6.31.0 distribution actually work; do not change package version silently. The second script resolves the dependency and builds/tests locally. Set SIM_ID to an available iPhone simulator UDID if needed. Resolve all compiler/test failures before signing. Build the app and widget targets and check their embedding and runtime.

## 2. Real Rust sandbox

Use the actual dedicated HTTPS passenger origin that routes to the running backend with published map bundle and sandbox passenger pairing. This probe only performs GET requests; it does not provision, pair or mutate any order:

    python3 scripts/verify_passenger_origin.py https://YOUR-PASSENGER-ORIGIN
    python3 scripts/verify_passenger_origin.py https://YOUR-PASSENGER-ORIGIN --paired

Enter the private sandbox code only at the hidden prompt. Do not use a production code. Confirm health, map release version, graph/gazetteer hashes, style/TileJSON and session consistency. This is metadata validation, not a visual tile or glyph test. Check Rust logs and actual map requests separately for errors without exposing secrets.

## 3. Device / simulator verification

| Gate | Required observed behavior |
|---|---|
| Unpaired demo | Clearly marked demo; Apple Maps and synthetic trips only in this mode. |
| Connected map | Native MapLibre displays published Spector tiles, labels (or explicit absence), attribution, selected language; no Apple Maps fallback. Slow, invalid, failed and retried releases never display old pins as current. |
| Address selection | Search, selection, coverage rejection, route, drag pin while inspection pending, rapid successive selections, confirm correct pickup, no silent snap; stale/denied GPS and expired location requests cannot commit a pickup. |
| Booking | Backend route and quote amounts match UI; expiry blocks outdated quote; cancellation and retry use server identity; recover active order on relaunch; lost response does not create an extra booking; no demo payment or multi-stop substitution. |
| Session | Expiry during idle, quote, review and active order; explicit renewal; expired code cannot create new orders or issue new authenticated requests; stale state remains labelled. Test connection replacement and disconnect only where allowed. |
| Active ride | Server-backed status, cancellation and terminal history; old/out-of-order revisions ignored; stale status/ETA and connection loss are honest, Live Activity handles background/foreground, disabled permission and remote uncertainty. |
| Local archive | Saved routes/history scoped to demo and passenger; retry protected writes and exercise relaunch before terminal history acknowledgement; no invented server history or profile; explicit history clear. |
| UI/accessibility | iPhone 11-size screen and other available sizes, EN/RU/AR with RTL, dark/light, Dynamic Type, Reduce Motion/Transparency, VoiceOver, keyboard and sheets; uniform native capsules, card radii and cancel confirmation. No raw translation keys. |
| Release | Test app + widget on physical iPhone with available supported iOS and authorized signing; confirm privacy, entitlements, bundle/version, crash-free foreground paths; no secrets exposed. |

## 4. Release decision

Pass gates before marking the sandbox MVP device-ready. Signing/archive/TestFlight are separate, authorized Mac actions after local validation. This checklist does not auto-upload or deploy anything. Real passenger payments, production backend identity/history, dispatch and remote notification infrastructure remain separate from the supplied sandbox. Record failures with sanitized logs and a new corrective overlay rather than silently claiming success.
