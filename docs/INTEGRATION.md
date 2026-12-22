# Rust backend integration boundary

The verified backend input for this milestone is `spector-backend-update-01.zip`, specifically its `docs/API.md` and `docs/ROADMAP.md`. Core v1 exposes public `GET /health/live` and `GET /health/ready` and protected integration/journal endpoints. It does **not** yet implement a passenger quote, dispatch or trip lifecycle API.

The current iOS diagnostics call only `/health/live` and `/health/ready` for an explicitly entered HTTPS base URL. No integration token is used by the app or bundled in the archive. Do not use a tenant integration token as an end-user credential. A passing health check does not activate production bookings.

| Client boundary | Production dependency | Current behavior |
|---|---|---|
| Address / pickup | Map data, geocoding and pickup intelligence | Apple MapKit / CoreLocation; real Apple services, permitted on demand |
| Route overview | Geospatial graph / routing / traffic / ETA | Apple MapKit directions, no fake geometry on error |
| `RideService.quotes(for:)` | Pricing/fare + ETA | Explicit fixed fixture quotes in SAR (sandbox) |
| `RideService.book` | Identity, pricing, availability, trip lifecycle and dispatch | Local in-memory actor, idempotency by UUID |
| `RideService.status` | Authenticated trip query / event stream | Local sandbox |
| `RideService.cancel` | Trip lifecycle and cancellation policy | Local sandbox |
| `RideService.rate` | Trip lifecycle / post-trip feedback | Local sandbox |
| Payment selector | Payment provider, authorization, ledger and receipts | Cash/demo card only; no actual financial transaction |
| Share, support, safety | Real authenticated share links, support, regional emergency integration | Demo reference only; clear safety limitations |

## Integration requirements before enabling production

1. Obtain the actual backend versioned contract after the relevant Rust blocks finish. Add wire DTOs and contract tests, rather than guessing endpoint names.
2. Use passenger-scoped expiring authentication, secure token storage, anonymous onboarding policy and account recovery; never use a privileged integration token.
3. Trust prices and ETA only from server-signed/expiring quote responses. Display an explicit price-change confirmation when required.
4. Use a persistent idempotency key through ambiguous timeouts/relaunch; recover authoritative active trip state from the backend before enabling booking.
5. Reconcile lifecycle monotonicity, connectivity and driver location accurately. Show stale/offline status, never invent a driver's position.
6. Integrate real payment authorization and customer-facing cancellation/receipt policies, legal/privacy and required local transport compliance.
7. Add production safety/communications and emergency escalation before real usage. A demo safety sheet is not an emergency service.
8. Add push/Live Activities, backend-driven status updates, background mode only where justified, and customer notification consent.
9. Execute device/simulator UI tests in Arabic RTL, all size categories and light/dark appearance; validate map coverage in Saudi launch markets.
