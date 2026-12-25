# Stage 8 SPECTOR Sandbox acceptance

The installed mode is a connected passenger sandbox. The local demo is an explicitly selected mode. It cannot take over a failed connected passenger session.

| Gate | Evidence required |
| --- | --- |
| Source and build | Record both commit SHAs, Xcode and SDK, MapLibre 6.31.0, Release bundle IDs, signing team, app version and App Store Connect build number. |
| MacBook origin | Rust and PostgreSQL 17 run as dedicated LaunchAgents. Verify loopback listeners, readiness after restart, and a validated private dump created before migrations. |
| Cloudflare | Check the existing named Tunnel routes only the dedicated hostname to port 8081. Confirm trusted HTTPS, Cloudflare response headers, private routes absent, and passenger responses always uncached. |
| Map release | Compare the session manifest, `/maps/current.json`, TileJSON and both styles. Render a nonempty tile in MapLibre and verify route, map and gazetteer fingerprints. |
| Passenger API | Authenticate a QA pairing and check address search, reverse lookup, pickup candidates, route geometry, ETA, SAR fare, idempotent booking, current status, recovery and cancellation. Exercise simulated driver transitions with the dedicated backend fixtures. |
| Native passenger journey | Verify device location permission, map pin confirmation, journey review, booking and cancellation on the native client. Relaunch with an active ride and inspect local history and Live Activity. |
| UI and accessibility | Run English, Russian and Arabic with RTL, light and dark appearances, and large Dynamic Type. Review the search and booking sheet, alerts and retries. |
| TestFlight | Confirm the uploaded build completed processing and is available to the selected internal testing group in App Store Connect. |

Run `bash scripts/stage08_verify.sh HTTPS_ORIGIN --code-file PRIVATE_QA_FILE --pickup LAT LON --dropoff LAT LON --query MAPPED_NAME`. Add `--book-and-cancel` for a dedicated QA session. Independent checks are available in `scripts/preflight_macos.sh`, `scripts/test_ios.sh` and `scripts/verify_passenger_origin.py`. Keep code files on the Mac outside Git.

Sandbox tariffs and driver transitions are synthetic. Coverage is restricted to the installed map release. Available vehicle information depends on fresh server telemetry. Real payments, receipts, passenger ratings, remote ActivityKit updates and commercial rides are outside this pilot.
