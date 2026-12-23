---
id: STR-012
type: str
title: "Build Locked House Code Gate, Guest Access, Paired Displays, and API Token Management UI"
altitude: execution
status: done
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, CTR-002]
  governed_by: [NFR-001, NFR-002, NFR-003, ADR-001, ADR-002, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-012: Build Locked House Code Gate, Guest Access, Paired Displays, and API Token Management UI

## Goal
Build the four folded, `360px`+ mobile-first React Server Component + interactive client UI surfaces owned by `CMP-001`—the zero-data locked House Code Gate (`/gate`), Guest Access Administration (`/admin/access`), Paired Displays & Pairing Code Approval (`/admin/displays` and `/admin/displays/pair`), and Co-Host-only API Token Management (`/admin/tokens`)—with zero horizontal overflow and zero PII or secret leakage, plus the shared `AppHeader` with Co-Host logout. Prerequisites: `STR-008`, `STR-009`, `STR-010`, `STR-011`.

## Scope
**In Scope:**

- Locked House Code Gate page (`home-bar-app:src/app/(gate)/gate/page.tsx`) rendering zero Cocktail, Cocktail Photo, or Review data, with manual House Code unlock form, paired-display unpair notice, non-revealing error & `429 Retry-After` feedback, expired-link / auth-error notices, locked-Google-guest (`BAR_GUEST_AUTH_LOCKED`) status + Sign Out button, and secondary Co-Host Google Sign-In action.
- Guest Access Admin page (`home-bar-app:src/app/(admin)/admin/access/page.tsx`) restricted to `COHOST_BROWSER`, providing on-demand House Code reveal/copy, House Code rotation with explicit confirmation dialog (`confirmEpochRotation: true`), and Invite Link TTL builder (`[1h, 7d]`, default `24h`) with copyable link output.
- Paired Displays Admin page (`home-bar-app:src/app/(admin)/admin/displays/page.tsx`) and QR deep-link handler (`home-bar-app:src/app/(admin)/admin/displays/pair/page.tsx` handling `CTR-002`'s `/admin/displays/pair?code=K7M2-P9QX`) restricted to `COHOST_BROWSER`, providing Pairing Code approval with optional device label, paginated paired displays list (`label`, `status`, `lastCheckInAt`, `pairedByLabel`), individual revoke, revoke-all confirmation, local browser unpair control when `hb_display` is present, and Full Household Lockdown guidance.
- API Token Management page (`home-bar-app:src/app/(admin)/admin/tokens/page.tsx`) restricted to `COHOST_BROWSER`, providing token creation (`label`, `scope`, presets `7d`/`30d`/`90d` default/`180d`/`365d` + custom `[1h, 365d]`), show-once secret copy modal with clear warning, paginated audit list (`maskedToken`, `scope`, `status`, `createdByDisplayName` + non-sensitive `"Former Co-Host"` badge when `creatorIsFormerCoHost === true`, `expiresAt`, `lastUsedAt`), individual revoke, and revoke-all confirmation.
- `home-bar-app:src/components/shell/AppHeader.tsx`: shared navigation bar with the Co-Host logout action and the client draft-cleanup registry.
- Co-located client components under `home-bar-app:src/components/access/` for interactive forms, confirmation dialogs, and show-once secret modal.

**Out of Scope:**

- Root app shell and global navigation layout (`src/app/layout.tsx`, owned by `EPC-001`).
- Catalog Viewer (`/(catalog)/*`), Co-Host Cocktail/Inventory/Moderation/Promotion/Export admin pages, and Promotion Mode slideshow (`/promotion`) (owned by `EPC-003`–`EPC-006`).
- Any UI control to view or edit `COHOST_ALLOWLIST` or guest email addresses (`NFR-001`).

## Target Files / Modules
- `home-bar-app:src/app/(gate)/gate/page.tsx` — Zero-data locked House Code gate screen + secondary Co-Host Google Sign-In.
- `home-bar-app:src/app/(admin)/admin/access/page.tsx` — Co-Host Guest Access admin (House Code reveal/rotate + Invite Link builder).
- `home-bar-app:src/app/(admin)/admin/displays/page.tsx` — Co-Host Paired Displays & Pairing Code approval UI.
- `home-bar-app:src/app/(admin)/admin/displays/pair/page.tsx` — Lightweight Co-Host QR deep-link entry (`/admin/displays/pair?code=XXXX-XXXX`) forwarding authenticated Co-Hosts to `/admin/displays?code=...` (or preserving `returnTo` through `/auth/google/start`).
- `home-bar-app:src/app/(admin)/admin/tokens/page.tsx` — Co-Host-only API Token creation, show-once copy modal, audit table with `"Former Co-Host"` badge, and individual/revoke-all UI.
- `home-bar-app:src/components/shell/AppHeader.tsx` — navigation, Co-Host logout, draft-cleanup registry.
- `home-bar-app:tests/support/sessions.ts` — test-only seeding of Co-Host, Guest, and paired-display sessions for Playwright.
- `home-bar-app:src/components/access/` — Selective client interactive forms/modals (`GateUnlockForm.tsx`, `GuestAccessManager.tsx`, `DisplaysManager.tsx`, `ApiTokensManager.tsx`).

## Implementation Details
1. **Mobile-First `360px`+ & Privacy Baseline (`NFR-001`, `NFR-002`, `ADR-001`):**
   - Style all views with Tailwind CSS responsive layouts targeting `360px` minimum viewport width (`>= 44px` touch targets, stacked card layouts on mobile transitioning to clean tables on `md:`+ viewports, `break-all` / horizontal-overflow-free code & URL copy boxes, **`document.documentElement.scrollWidth <= 360`** at `360px` width).
   - Server Components call `authenticatePage(policy)` (`STR-009`; `page-auth.ts`), never `authenticateRequest`, with policies written `satisfies RoutePolicy` and `isPromotionRoute: false`. They never emit `Set-Cookie`.
     - `/gate`: `allowedPrincipals: ["ANONYMOUS", "GUEST_PASS", "BAR_GUEST_AUTH_LOCKED", "BAR_GUEST_AUTH_UNLOCKED", "COHOST_BROWSER"]`, `failureMode: "api_json"` (so `/gate` never redirects to itself). `ANONYMOUS` and `BAR_GUEST_AUTH_LOCKED` see the gate; the other three are redirected to `/`. **NEVER** query or serialize Cocktails, Cocktail Photos, Reviews, `accessEpoch`, or emails into the `/gate` HTML or RSC payload (`NFR-001`).
     - `/gate` for a browser holding only `hb_display`: an active display yields `ok: false` with `FORBIDDEN_SCOPE`; render the zero-data notice "This browser is a paired display." with a "Return to Promotion" link (`/promotion`) and an "Unpair This Browser" button (`POST /api/v1/promotion/displays/local-unpair`). A `DISPLAY_SESSION_*` code renders the normal gate.
     - `/admin/access`, `/admin/displays`, `/admin/tokens`: `allowedPrincipals: ["COHOST_BROWSER"]`, `isCoHostOnly: true`, `failureMode: "html_gate_redirect"`. A `FORBIDDEN_COHOST_REQUIRED` or `COHOST_SESSION_EXPIRED` result redirects to `/` with zero admin data. Never render `verifiedEmail`.
     - `/admin/displays/pair`: same principals with `failureMode: "api_json"`; on a `401`, redirect to `` `/auth/google/start?returnTo=${encodeURIComponent(`/admin/displays/pair?code=${code}`)}` `` (the nested `returnTo` must be encoded); for a Co-Host, redirect to `/admin/displays?code=${encodeURIComponent(code)}`, so scanning a TV pairing QR lands in the pre-filled approval form (`CTR-002`).
   - **`AppHeader` (`src/components/shell/AppHeader.tsx`):** a client component rendered by each Co-Host page (the three admin pages here; later admin stories render the same component). Its "Sign out" action posts `{}` to `POST /api/v1/auth/logout`, runs every registered draft cleanup, removes all `sessionStorage` keys prefixed `hb_draft:` (so drafts clear even when the owning module is not loaded), and navigates to `/gate`. It exports `registerDraftCleanup(fn: () => void): () => void` (returns an unregister function); `STR-024` registers `clearAllCatalogDrafts`.
2. **Locked House Code Gate (`src/app/(gate)/gate/page.tsx` + `GateUnlockForm.tsx`):**
   - Renders minimal household branding ("Home Bar — Private Access"), House Code text input (`autoCapitalize="characters"`, `autoComplete="off"`, `spellCheck={false}`), and primary `"Unlock"` submit button posting JSON `{ houseCode }` to `POST /api/v1/auth/house-code`.
   - On `200 OK`: navigate to `/` (`router.replace("/")`).
   - On `401 HOUSE_CODE_INVALID`: show non-revealing error `"Incorrect House Code. Please try again."`.
   - On `429 RATE_LIMITED`: disable submit button and display countdown using `error.details.retryAfterSeconds` (`Retry-After`).
   - Surface non-blocking query notices for `?error=entry_invalid` (`"That link or QR code has expired or is no longer valid. Enter the House Code or ask a host for a fresh invite."`) and `?authError=cancelled | expired | failed | unavailable` (`failed`: "Sign-in failed. Please try again.").
   - If caller is `BAR_GUEST_AUTH_LOCKED` (signed in with Google as non-allowlisted guest without active `hb_guest_pass`): display non-sensitive notice `"Signed in as <displayName> (initials badge — no gated avatar fetch). Enter the House Code to browse or review."` alongside a `"Sign out"` button (`POST /api/v1/auth/logout`).
   - Secondary section below divider: `"Household Co-Host?"` with `"Sign in with Google"` link to `/auth/google/start?returnTo=/`.
3. **Guest Access Admin (`src/app/(admin)/admin/access/page.tsx` + `GuestAccessManager.tsx`):**
   - **Active House Code Card:** Masked by default (`••••-••••`) with `"Reveal"` toggle calling `GET /api/v1/access/house-code` on demand (preventing shoulder-surfing and avoiding baking plaintext codes into initial SSR HTML), `"Copy"` button, `accessEpoch`, and `rotatedAt` display.
   - **Rotate House Code Flow:** Optional input for custom House Code (`6..64` chars, or leave blank to auto-generate an unambiguous `XXXX-XXXX` code). Clicking `"Rotate House Code"` opens an explicit confirmation modal summarizing impact: *"Immediately invalidates all active Guest Passes, Invite Links, and Rolling QR Tokens. Household Co-Hosts, Paired Displays, and API Tokens remain active."* Submitting sends `POST /api/v1/access/house-code` with `{ houseCode: customOrNull, confirmEpochRotation: true }` and displays the newly rotated House Code with `"Copy"` action.
   - **Invite Link Builder:** TTL quick presets (`1h`, `6h`, `24h` default, `3d`, `7d`) plus custom numeric input bounded strictly `[1h, 7d]` (`[3600, 604800]` seconds). Submitting calls `POST /api/v1/access/invite-links` (`{ ttlSeconds }`) and displays the generated `inviteUrl`, `expiresAt`, `"Copy Link"` button, and note that individual Invite Links cannot be revoked (rotating the House Code revokes all).
4. **Paired Displays Admin (`src/app/(admin)/admin/displays/page.tsx` + `DisplaysManager.tsx`):**
   - **Approve Pairing Code Form:** Pre-fills `pairingCode` from `?code=` query param (uppercase formatted `XXXX-XXXX`), optional device `label` (`<= 80` chars, e.g., `"Living Room TV"`), submits `POST /api/v1/promotion/pairings/approve`, surfaces `401 PAIRING_CODE_INVALID` and `429 RATE_LIMITED` cleanly, and refreshes the displays list on `201 Created`.
   - **Paired Displays List:** Calls `GET /api/v1/promotion/displays` with status tabs (`Active`, `Idle Expired`, `Revoked`, `All`) and pagination. Displays `label` (or `"Unnamed Display"`), `status` badge, `pairedByLabel`, `createdAt`, `lastCheckInAt` (`"Awaiting first check-in"` when `null`), and individual `"Revoke"` button (`DELETE /api/v1/promotion/displays/{id}`).
   - **Bulk Actions & Lockdown Guidance:** `"Revoke All Displays"` button with confirmation dialog (`DELETE /api/v1/promotion/displays`), optional `"Unpair This Browser"` button (`POST /api/v1/promotion/displays/local-unpair`) if current browser carries `hb_display`, and a concise Full Household Lockdown checklist linking to `/admin/access` and `/admin/tokens`.
5. **API Token Management (`src/app/(admin)/admin/tokens/page.tsx` + `ApiTokensManager.tsx`):**
   - **Create API Token Form:** `label` (`1..80` chars), `scope` radio cards (`read`, `write`, `admin` — explicitly noting the three hard bans: no API Token management, no Promotion Mode / Rolling QR, no Review authorship), expiry selector with presets (`7d`, `30d`, `90d` default, `180d`, `365d`) and custom duration/date validated within `[1h, 365d]`, submitting `POST /api/v1/tokens`.
   - **Show-Once Secret Modal:** On `201 Created`, renders a high-contrast modal containing the full `hb_tok_...` secret, one-tap `"Copy Token"` button, and prominent warning: *"Copy this token now — it will never be shown again."* Closing the modal clears the raw token string from React component state immediately and reloads the audit list.
   - **Token Audit List:** Calls `GET /api/v1/tokens` with status filter (`Active`, `Expired`, `Revoked`, `All`) and pagination. Renders `label`, monospace `maskedToken` (`hb_tok_<prefix>…`), `scope` badge, `status` badge, `createdByDisplayName` + non-sensitive amber **`"Former Co-Host"`** badge whenever `creatorIsFormerCoHost === true` (zero email addresses), `expiresAt`, `lastUsedAt` (`"Never used"` when `null`), individual `"Revoke"` button (`DELETE /api/v1/tokens/{id}`), and `"Revoke All API Tokens"` confirmation dialog (`DELETE /api/v1/tokens`).

## Acceptance Criteria
- [ ] All four pages (`/gate`, `/admin/access`, `/admin/displays`, `/admin/tokens`) render cleanly at `360px` mobile viewport width with zero horizontal overflow (`scrollWidth <= clientWidth`) and `>= 44px` interactive controls.
- [ ] `/gate` HTML response and RSC flight payload contain zero Cocktail names, photo URLs, Review text, `accessEpoch` integers, or email addresses, and a `BAR_GUEST_AUTH_LOCKED` user renders an initials fallback with zero requests to `/api/v1/media/avatars/*`.
- [ ] `/admin/access` requires explicit modal confirmation sending `confirmEpochRotation: true` before rotating the House Code, never embeds the plaintext House Code in initial SSR HTML, and enforces `[1h, 7d]` Invite Link TTL bounds.
- [ ] Scanning `/admin/displays/pair?code=K7M2-P9QX` routes an authenticated Co-Host directly to `/admin/displays` with `K7M2-P9QX` pre-filled (and preserves `returnTo` through Google OIDC if unauthenticated).
- [ ] `/admin/tokens` defaults new token expiry to `90d`, offers presets `7d`/`30d`/`90d`/`180d`/`365d` + custom `[1h, 365d]`, shows the raw `hb_tok_*` secret strictly once in a copyable modal and clears it on close, and renders the `"Former Co-Host"` badge when `creatorIsFormerCoHost === true` with zero email exposure.
- [ ] Non-Co-Host browsers navigating to `/admin/access`, `/admin/displays`, or `/admin/tokens` are blocked server-side and receive zero admin data.
- [ ] `/gate` handles `authError=failed`, renders for `BAR_GUEST_AUTH_LOCKED` without a redirect loop, and shows the unpair notice to a sole active paired display.
- [ ] `AppHeader` sign-out revokes the session, clears every `hb_draft:*` key, and lands on `/gate`.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Guest submits House Code while rate-limited (`429 RATE_LIMITED`) | Form stays disabled for `retryAfterSeconds` and displays a clear non-blocking wait timer; zero unhandled JS errors. |
| Co-Host clicks `"Rotate House Code"` with whitespace-only custom input | Client validates and disables or surfaces `422 VALIDATION_ERROR` inline (`"Leave blank to auto-generate, or enter 6–64 characters"`). |
| Clipboard API (`navigator.clipboard.writeText`) unavailable or denied in mobile browser | Falls back to selectable read-only `<input>` / `<textarea>` with `"Select & copy"` hint so House Codes, Invite Links, and show-once API Tokens remain copyable. |
| Co-Host session expires mid-interaction on `/admin/*` (`401 COHOST_SESSION_EXPIRED`) | Surfaces `"Session expired — please sign in again"` banner with direct link to `/auth/google/start?returnTo=${encodeURIComponent(currentPath)}`. |
| `GET /api/v1/tokens` or `GET /api/v1/promotion/displays` returns `0` items | Renders clean empty-state card with direct call-to-action ("Create API Token" / "Approve a Pairing Code"). |
| Unclaimed displays, `?code=` phishing guard, and `/gate` destination *(routed from `STR-010` review `DI-N2`, `SEC-N2`, `COR-N4`)* | Show `"Awaiting first check-in"` + Revoke for approved-but-unclaimed displays; NEVER auto-submit `/admin/displays/pair?code=` (require explicit Co-Host click with clear text stating it authorizes a new display screen); ensure `/gate` renders all `?error=entry_invalid` and `?authError=*` states cleanly. |
| Stale `authError` in Google sign-in retry `returnTo` *(routed from `STR-008` review `COR-N3`)* | Strip any existing `authError` query parameter when constructing `returnTo` for Google sign-in / retry links so a successful retry does not re-display the old notice. |
| Ended Co-Host session redirect & sign-out with active Guest Pass *(routed from `STR-012` review `COR-N1`, `COR-N2`)* | Per `STR-009` and `VER-002` `T35`, `authenticatePage` with `html_gate_redirect` sends `401 COHOST_SESSION_EXPIRED` to `/gate` (not `/`) with zero admin data; `AppHeader` sign-out posts `{}` so a Co-Host also holding an active `hb_guest_pass` clears drafts and session then lands on `/` (unless `clearGuestPass: true` is later required). |

## Verification
- Verified by `VER-002` Playwright cases `T25` (`/gate` zero-data SSR check, `360px` no horizontal scroll, House Code unlock + `429` countdown + `BAR_GUEST_AUTH_LOCKED` state) and `T26` (Co-Host `/admin/access`, `/admin/displays` + `/admin/displays/pair?code=`, and `/admin/tokens` show-once modal + `"Former Co-Host"` badge + `360px` zero horizontal scroll).
