# SPECTOR Passenger — native iOS
Cumulative rebuild stage 07, based on the supplied iOS 0.6.0 repository. This is a scope-limited authenticated Saudi passenger sandbox, not a production passenger service.

- [Stage 01 — design system and localization](docs/SPECTOR_REBUILD_STAGE_01.md)
- [Stage 02 — passenger experience](docs/SPECTOR_REBUILD_STAGE_02.md)
- [Stage 03 — Spector Maps](docs/UPDATE_03_SPECTOR_MAPS.md)
- [Stage 04 — Rust passenger integration](docs/UPDATE_04_BACKEND_INTEGRATION.md)
- [Stage 05 — booking and active ride](docs/UPDATE_05_BOOKING_ACTIVE_RIDE.md)
- [Stage 06 — profile, history, accessibility](docs/UPDATE_06_PROFILE_HISTORY_ACCESSIBILITY.md)
- [Stage 07 — final source audit and release readiness](docs/UPDATE_07_RELEASE_READINESS.md)
- [Stage 08 — MacBook acceptance matrix](docs/STAGE_08_ACCEPTANCE_MATRIX.md)

Without a pairing, the explicitly local demo uses Apple Maps and synthetic ride fixtures. Paired mode uses Spector vector maps through native MapLibre and the dedicated Rust HTTPS API for search, route, quote, booking, cancellation, recovery and foreground tracking. No real payment or transport. Read the integration notes for sandbox limits.

## Apply and validate
This ZIP is a cumulative overlay, not a standalone project. Upload to the original iOS repository root and use the existing unpack workflow. No GitHub Actions, signing or backend deployment configuration is modified.

    python3 scripts/validate_project.py
    python3 scripts/validate_mobile_contract.py /path/to/spector-backend-main
    python3 scripts/validate_local_profile.py /path/to/spector-backend-main
    python3 scripts/validate_release_readiness.py /path/to/spector-backend-main

At rebuild stage 08 only: run `bash scripts/preflight_macos.sh` and `bash scripts/stage08_verify.sh /absolute/path/to/spector-backend-main` on macOS. This resolves exact MapLibre 6.31.0 and runs the local Swift and iOS tests. iOS 17+ deployment; iOS 18+ SDK; Xcode 26 recommended, earlier compiler Material fallback retained. Follow the device and Rust sandbox acceptance matrix; signing and TestFlight remain separate. This workspace did not compile Swift, execute iOS tests, or contact the backend.

Historic milestones: [home](docs/BLOCK_06.md), [active ride](docs/BLOCK_05.md), [brand](docs/BRAND_AND_MOTION.md), [native interaction](docs/NATIVE_INTERACTION.md), [booking](docs/RIDE_BOOKING.md). Earlier docs describe historical demo behavior and are superseded by current rebuild notes where behavior differs.
