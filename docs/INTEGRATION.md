# Rust backend integration boundary

The inherited client contract describes the Core v1 health endpoints from block 01. This ZIP changes the iOS client only. It makes no assumptions about the state of the separately developed Rust backend.

The current iOS diagnostics call only `/health/live` and `/health/ready` for an explicitly entered HTTPS base URL. No integration token is used by the app or bundled in the archive. Do not use a tenant integration token as an end-user credential. A passing health check does not activate production bookings.

| Client boundary | Production dependency | Current behavior |
|---|---|---|
| Address / pickup | Map data, geocoding and pickup intelligence | Apple MapKit / CoreLocation; real Apple services, permitted on demand |
| Route overview | Geospatial graph / routing / traffic / ETA | Apple MapKit directions, no fake geometry on error |
| `RideService.quotes(for:)` | Pricing/fare + ETA | Explicit fixed fixture quotes in SAR (sandbox) |
| `RideService.book` | Identity, pricing, availability, trip lifecycle and dispatch | Local actor with a protected active order and UUID idempotency |
| `RideService.status` | Authenticated trip query / event stream | Foreground refresh path for a future live provider. Demo uses explicit transitions |
| `RideService.cancel` | Trip lifecycle and cancellation policy | Local sandbox |
| `RideService.rate` | Trip lifecycle / post-trip feedback | Local sandbox |
| Payment selector | Payment provider, authorization, ledger and receipts | Cash/demo card only; no actual financial transaction |
| Share, support, safety | Real authenticated share links, support, regional emergency integration | User-initiated summary without passenger location, explicit safety limitations |

## Integration requirements before enabling production

1. Obtain the actual backend versioned contract after the relevant Rust blocks finish. Add wire DTOs and contract tests, rather than guessing endpoint names.
2. Use passenger-scoped expiring authentication, secure token storage, anonymous onboarding policy and account recovery; never use a privileged integration token.
3. Trust prices and ETA only from server-signed/expiring quote responses. Display an explicit price-change confirmation when required.
4. Use a persistent idempotency key through ambiguous timeouts/relaunch; recover authoritative active trip state from the backend before enabling booking.
5. Reconcile lifecycle monotonicity, connectivity and driver location accurately. Show stale/offline status, never invent a driver's position.
6. Integrate real payment authorization and customer-facing cancellation/receipt policies, legal/privacy and required local transport compliance.
7. Add production safety/communications and emergency escalation before real usage. A demo safety sheet is not an emergency service.
8. Local ActivityKit is included. Connect authenticated server updates and APNs with token rotation, expiration and termination handling before promising background dispatch. Keep remote tokens outside logs and replace the local demo provider only once the live contract is verified.
9. Execute device/simulator UI tests in Arabic RTL, all size categories and light/dark appearance; validate map coverage in Saudi launch markets.
