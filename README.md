# SPECTOR Passenger — native iOS
## Optimized iOS build · map first

For the current main at `98b356b5`, apply only `spector-ios-update-product-01-10-apple-maps.zip`. The production map opens without server setup. Taxi access uses the configured service and the operator's passenger credential. The API currently supports a sandbox. Spector Maps opens by default. After confirmation, Apple Maps is available in a read-only MapKit sheet or through the Maps app. Apple directions never replace a Spector quote, pin confirmation or active route. See [the current checklist, packaging measurements and server requirements](docs/OPTIMIZATION.md). The build phase uses the Python scripts in this repository and keeps the Saudi maps immediately available.

## Product blocks 01–10 · Previous acceptance

The previous package targeted `1105587e`. Its changes are included above. Version 0.9.0 includes Spector Maps, driving without a taxi account, and a separate Saudi passenger sandbox. See [the device checklist, measurements and Maps integration request](docs/PRODUCT_10.md). On macOS, run `bash scripts/verify_ios10.sh --out ../ios10-results` with Xcode 26+ for a local unsigned build, simulator tests and a report. This command does not publish a build. Device acceptance, the App Store size budget, deployed online sources and real operator coverage are still open.

## Earlier engineering stages

- [Stage 01 — design system and localization](docs/SPECTOR_REBUILD_STAGE_01.md)
- [Stage 02 — passenger experience](docs/SPECTOR_REBUILD_STAGE_02.md)
- [Stage 03 — Spector Maps](docs/UPDATE_03_SPECTOR_MAPS.md)
- [Stage 04 — Rust passenger integration](docs/UPDATE_04_BACKEND_INTEGRATION.md)
- [Stage 05 — booking and active ride](docs/UPDATE_05_BOOKING_ACTIVE_RIDE.md)
- [Stage 06 — profile, history, accessibility](docs/UPDATE_06_PROFILE_HISTORY_ACCESSIBILITY.md)
- [Stage 07 — final source audit and release readiness](docs/UPDATE_07_RELEASE_READINESS.md)
- [Stage 08 — MacBook acceptance matrix](docs/STAGE_08_ACCEPTANCE_MATRIX.md)

## Product block 09 · Offline maps and navigation (historical)

The cumulative update for iOS main at `1105587e` includes blocks 01–09. Apply only the latest cumulative ZIP at the repository root when ready. In the region menu, open **Offline maps** for coverage, sources and local availability. The main app keeps its three bundled maps. The separate lightweight Debug project supports verified downloads and Files import, pause, recovery and removal. The two city packages support local driving and rerouting. Taxi dispatch and fresh traffic require connectivity. [Product 09](docs/PRODUCT_09.md) covers offline iPhone tests, the Maps HTTP contract, coverage and measured data sizes. Run `bash scripts/test_offline_regions.sh` for the integration suite or `bash scripts/test_product09.sh` for the cumulative checks.

## Product block 08 · Arrival times and road conditions (historical)

The cumulative update for iOS main at `1105587e` includes blocks 01–08. Apply just the latest cumulative ZIP at the repository root when ready. The car preview and guidance use the destination clock. Passenger and lock-screen estimates share a freshness policy. The optional regional road report requires a configured Debug build and explicit consent. Release retains the local road graphs and shows baseline travel time. [Product 08](docs/PRODUCT_08.md) includes both proposed server responses, the four control locations, tests, resource sizes and iPhone acceptance steps. Run `bash scripts/test_product08.sh` for the cumulative checks.

## Product block 07 · Taxi pickup, ride and arrival (historical)

This checkpoint on `1105587e` covered blocks 01–07 and preserved the updated Spector Drive assets and native targets. The atlas now hands both pins to a separate passenger review. The passenger sandbox checks the stops before showing a fare. Support for directed curb choices and vehicle paths depends on the operator's API. [Product 07](docs/PRODUCT_07.md) includes the exact Maps request, four reference locations, local checks, size measurements and device steps. Run `bash scripts/test_product07.sh` for the cumulative checks.

## Product block 06 · Drive and reroute (historical)

Use only the latest cumulative ZIP. This checkpoint combines product blocks 01–06 for main at `98c7b7c6`. The explorer now plans for an ordinary car with the [local access rules](docs/MOTORCAR_06.md) and supports foreground GPS guidance, spoken directions and rerouting. The passenger session and stored simulations remain separate. See [Product 06](docs/PRODUCT_06.md) for actual coverage, measurements, iPhone checks, Xcode GPX export and the Maps request. Run `bash scripts/test_product06.sh` for the cumulative checks.

## Product block 05 · Road routes (historical)

This checkpoint includes product blocks 01–05 on iOS main at `98c7b7c6`. Apply only the latest cumulative archive at the repository root. Earlier archives are unnecessary. See [Product 05](docs/PRODUCT_05.md) for coverage, the four Labs locations, iPhone checks and the private-car request for Maps. Run `bash scripts/test_product05.sh` for cumulative checks.

The explorer works without pairing. In block 05 regional estimates used taxi access rules and excluded traffic. Block 06 added the local private-car filter. The national overview does not supply a routable network. A separate, opt-in Debug client can test a future private-car graph.

## Product block 04 · Nearby places, spelling and favorites

[Product 04](docs/PRODUCT_04.md) covers local coverage, the four Labs scenes, iPhone acceptance, resource measurements and the requested server additions. Run `bash scripts/test_product04.sh` for cumulative checks. Nearby results and saved entrances open cards. A passenger stop still requires the connected operator's checks.

## Product block 03 · Buildings, venues, hotels and entrances

[Product 03](docs/PRODUCT_03.md) covers the two map configurations, iPhone checks and the place details request for Maps. The authenticated server card experiment requires a separate Debug launch flag. Normal builds continue to use bundled details and the carrier's stop checks.

## Product block 02 · Cities, areas, streets and buildings

[Product 02, coverage, iPhone checks and the request for Maps](docs/PRODUCT_02.md) documents the cumulative 01–02 overlay. Open search on the map to browse the local address index. The connected taxi form uses the passenger service and keeps the operator's stop checks. Run `bash scripts/test_product02.sh` to include address fixtures and all Product 01 checks.

## Product block 01 · Spector Maps

See [Product 01, setup, QA and measurements](docs/PRODUCT_01.md). A clean launch opens the Riyadh explorer without pairing. Both the explorer and taxi use MapLibre. The separate Debug project can stream the map and download the game on request. The default project keeps all bundled assets until the server is ready. The passenger service remains an authenticated sandbox. The rebuild notes below are historical.

## Apply and validate
This ZIP is a cumulative overlay, not a standalone project. Upload to the original iOS repository root and use the existing unpack workflow. No GitHub Actions, signing or backend deployment configuration is modified.

    python3 scripts/validate_project.py
    python3 scripts/validate_mobile_contract.py /path/to/spector-backend-main
    python3 scripts/validate_local_profile.py /path/to/spector-backend-main
    python3 scripts/validate_release_readiness.py /path/to/spector-backend-main

At rebuild stage 08 only: run `bash scripts/preflight_macos.sh` and `bash scripts/stage08_verify.sh /absolute/path/to/spector-backend-main` on macOS. This resolves exact MapLibre 6.31.0 and runs the local Swift and iOS tests. iOS 17+ deployment; iOS 18+ SDK; Xcode 26 recommended, earlier compiler Material fallback retained. Follow the device and Rust sandbox acceptance matrix; signing and TestFlight remain separate. The Product 06 checks compiled the portable Swift core on Linux. Running iOS tests and checking a live backend require separate validation.

Historic milestones: [home](docs/BLOCK_06.md), [active ride](docs/BLOCK_05.md), [brand](docs/BRAND_AND_MOTION.md), [native interaction](docs/NATIVE_INTERACTION.md), [booking](docs/RIDE_BOOKING.md). Earlier docs describe historical demo behavior and are superseded by current rebuild notes where behavior differs.
