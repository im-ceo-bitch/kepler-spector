# Stage 07 — source-level integration hardening and release readiness

This is the penultimate cumulative overlay for the original iOS 0.6.0 project. It includes stages 01–06. Stage 08 is the first Mac build, real sandbox integration and device acceptance stage. No backend source, deployment, signing or GitHub Actions changes are included.

## What changed

- **Spector Maps:** stricter published manifest bounds and zoom, explicit loading/failure, stale renderer callback isolation, no confirmation while the camera moves, current inspection and coordinate checks, bounded/deduplicated search and pickup results. Connected mode never substitutes Apple Maps. The unpaired local demo still intentionally uses Apple Maps and synthetic rides.
- **Location:** only authorized, valid and recent GPS fixes (60 seconds), bounded one-shot location request, explicit confirmation of the selected resolved location. Connected pickup must be in published coverage. Recentering does not edit a route.
- **Rust passenger session:** local expiry gate for authenticated calls and booking/quote mutations, cancelled obsolete estimates, explicit renewal path, retained last confirmed trip without representing it as fresh. Remote recovery and rotation remain gated; no nonexistent production endpoints were added.
- **Booking and recovery:** terminal booking identity remains in its scoped journal until the local archive write or deliberate history clear succeeds; acknowledgement only clears the matching terminal booking. Incoming quote/revision/telemetry values are filtered for invalid or implausible values. History is a bounded local cache, not a server account history. A single journal does not guarantee restoration of every historical order if disk writes fail or later bookings replace its identity.
- **Live Activity:** uncertain or expired remote status suppresses ETA, marks existing activity stale, and cannot start a new apparently-live activity. Optional state field preserves decoding compatibility.
- **Design and localization:** retained shared radius/capsule/card tokens and existing Liquid Glass compiler/runtime guards; new recovery / GPS confirmation copy in English, Russian and Arabic. No proprietary reference assets added.
- **Acceptance tooling:** offline source invariants, Python probe fixtures, read-only macOS preflight, explicit stage 08 build/test entry point and optional read-only HTTPS probe. Unit tests added to existing Xcode target; they require actual Swift execution.

## Evidence and limits

The project, mobile-contract, profile and release-readiness checks ran offline against the supplied iOS/Rust sources. Python synthetic acceptance and rejection fixtures ran. Swift compilation, actual MapLibre package resolution, rendering, location/ActivityKit permissions, network integration, signing, iPhone and TestFlight have **not** been tested in this workspace. No backend connection or public origin is presumed healthy. See [stage 08 acceptance matrix](STAGE_08_ACCEPTANCE_MATRIX.md).

The Rust passenger API is an authenticated Saudi sandbox, not a released transport service. Production passenger identity, remote profile/history, payment, dispatch and APNs capabilities cannot be inferred from the supplied endpoints. Do not replace missing production features with mock data in connected mode.
