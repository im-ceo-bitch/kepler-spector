# Rebuild stage 06 — profile, history, settings and accessibility

Cumulative source overlay for the owner-supplied iOS repository; includes stages 01–05. No backend source, workflow, signing or deployment changes.

## UI
- Native settings use the same TripCard continuous radii, opaque surfaces, capsules, icon circles and press feedback as booking. Search and back-navigation remain native. Main profile, history, payment, saved addresses, language, appearance, privacy, accessibility and backend diagnostics share SettingsCanvas and SettingsGroup.
- Device-local name/avatar are explicitly a local profile, not a verified Spector ID. Pairing/expiry/recovery state is surfaced on the settings root.
- History shows completed/cancelled orders, filter, route, class, quoted price and timestamp. Price is not a receipt. Repeat only creates a draft; connected mode requires pickup reconfirmation and fresh server quote. Clear local history via confirmation; never call a server mutation for that action.
- Saved places are real persisted local entries (no fabricated saved address); add, use as pickup/destination, remove with confirmation.
- Responsive settings rows, larger hit targets, system Dynamic Type, logical leading/forward for Arabic RTL, selection traits, accessibility labels, system reduced motion/transparency, haptics preference and native permission state. No satellite toggle in paired mode (current release is vector-only); no misleading server push opt-in or prompts (push not implemented). Local Live Activity preference remains.
- Explicit localized English/Russian/Arabic copies, 343 keys per language.

## Authority and privacy
The supplied Rust routes expose session, active booking, status by ID, quote, booking, cancellation and other sandbox actions. No passenger account/name/photo or full passenger history listing endpoint exists in this API version. UI does not fabricate a server account, full history, real receipt, customer support or push delivery. This is still an authenticated passenger sandbox.

Local ordered history is capped at 50 terminal observations, saved addresses at 40. History strips driver/telemetry details. Data is bounded, atomic, device-protected and excluded from backups. Separate storage scope is derived from canonical HTTPS origin + session UUID (stable across code rotation), with a separate demo folder. Home/Work shortcuts and the booking journal use the same connected scope. The profile and general appearance settings remain device-local/global. Old unscoped journal is not migrated or read across identities: active restoration still uses the server's coordinates; older closed orders may not be represented. Disconnected session records are not shown in demo; they are not deleted on disconnect.

When the active-booking endpoint returns nil, recovery may query the known previous order ID via the existing authenticated GET status endpoint, validate booking identity, and capture a terminal result in local history without creating an active trip. A lost booking response with no server order ID can only be reconciled via active recovery. History is therefore a partial local record, not an exhaustive server audit. On storage failure unread records are not overwritten; the last observed result stays in memory, with a retry notice. Clearing local history does not delete backend data.

## Validation
    python3 scripts/validate_project.py
    python3 scripts/validate_mobile_contract.py /path/to/spector-backend-main
    python3 scripts/validate_local_profile.py /path/to/spector-backend-main

Stage 08 MacBook checks: run the existing core and iOS test scripts, including PassengerLocalArchiveTests and extended ActiveRideVisualTests. Verify local history/places survive restart, paired/demo/session isolation, clear/remove behavior, locked device/corrupt archive, repeated route, recovered closed order, expiry and settings state. Inspect Russian, English and Arabic interfaces, accessibility sizes and VoiceOver, dark and light mode, iPhone 11 and larger displays. The workspace has no Swift compiler or Xcode; tests are written but not executed here. Static checks do not establish compile, runtime, visual or server acceptance.

Next: stage 07 final source audit / release readiness; stage 08 MacBook builds and device/server validation.
