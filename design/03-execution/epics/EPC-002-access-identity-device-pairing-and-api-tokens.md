---
id: EPC-002
type: epc
title: "Access, Identity, Device Pairing, and API Tokens"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  implements: [CMP-001, CTR-001, CTR-002, DOM-001, DOM-002]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# EPC-002: Access, Identity, Device Pairing, and API Tokens

## Goal
Deliver the complete, production-ready security, identity, session, device-pairing, and programmatic API Token boundary (`CMP-001`) inside `home-bar-app`, implementing `DOM-001` and `DOM-002` in PostgreSQL 16 via Drizzle ORM, Google OIDC (`CTR-001`), the centralized default-deny auth/rate-limit/idempotency middleware and all `/api/v1/*` and browser redirect routes of `CTR-002`, the typed in-process projections consumed by `CMP-002`–`CMP-005`, the folded `360px`+ mobile-first gate and Co-Host administration UIs, and the deterministic security verification harness (`VER-002`, answering `REV-009 D1` and `D3`).

## Scope
**In Scope:**

- Drizzle ORM schema and PostgreSQL 16 migration for all 8 `DOM-001` and `DOM-002` tables (`user_profiles`, `user_sessions`, `guest_access_policy`, `promotion_display_sessions`, `display_pairing_codes`, `api_tokens`, `rate_limit_buckets`, `idempotency_keys`), plus the shared `src/modules/access/types.ts` contract (`STR-006`).
- Purpose-separated HKDF-SHA256 key derivation (`oidc-tx`, `guest-pass`, `invite-link`, `rolling-qr`, `house-code-aead`, `pairing-handoff`), Argon2id/`scrypt` House Code hashing, AES-256-GCM AEAD encryption, SHA-256 opaque token hashing, `hb_tok_<8-b62>_<43-b64url>` generation, stateless compact tokens (`gp1.*`, `inv1.*`, `qr1.*`, `otx1.*`), deterministic `1350s` bucket-quantized `mintRollingQrToken` / `mintRollingQrTokensForDeck`, and allowlisted `UserProfile` / `isAllowlistedCoHost` projections, and the idempotent startup/post-restore `GuestAccessPolicy` bootstrap and `API_TOKEN_GENERATION` reconciliation (`STR-007`).
- Google OIDC 1.0 Discovery, JWKS caching, PKCE (`S256`) + `state`/`nonce` sign-in (`GET /auth/google/start`, `GET /auth/google/callback`), zero raw OAuth token persistence, `email_verified === true` allowlist email capture, out-of-transaction `CMP-005` `ingestGoogleAvatar(userId, pictureUrl, { existingAvatarHash16 })` handoff with single-writer `user_profiles.avatar_hash16` commit and `enqueueMediaDeletions(tx, ...)` / `triggerOutboxDrain()`, and `hb_identity` cookie issuance (`STR-008`).
- Centralized `authenticateRequest(request, routePolicy)` middleware enforcing zero credential mixing, route-aware multi-cookie browser precedence (including stale-cookie and `BAR_GUEST_AUTH_LOCKED` fall-through to `hb_display` on routes that allow `DISPLAY_SESSION`), auth-before-scope `401 DISPLAY_SESSION_*` vs. `403 FORBIDDEN_SCOPE` ordering against `COALESCE(last_check_in_at, created_at) > 30d`, `400 BAD_REQUEST` (`csrf_origin_mismatch`) cookie CSRF protection, all 3 API Token hard bans, per-request `COHOST_ALLOWLIST` and `*_GENERATION` checks, hybrid PG + LRU (`<= 10,000` keys) rate limiting, `5m`/`15m` throttled timestamp writes, and advisory-locked `24h` `Idempotency-Key` replay, and the `authenticatePage` Server Component adapter (`STR-009`).
- Entry redirect routes (`GET /enter/qr`, `GET /enter/invite` with `CTR-003` `cocktailExists(cid)` check), browser session/logout/House Code routes (`/api/v1/auth/{session,logout,house-code}`), House Code view/rotate & Invite Link routes (`/api/v1/access/{house-code,invite-links}`), and Display Pairing/Revocation/Local-Unpair routes (`/api/v1/promotion/{pairings,pairings/claim,pairings/approve,displays,displays/[id],displays/local-unpair}`) (`STR-010`).
- `COHOST_BROWSER`-only API Token CRUD/revocation routes (`/api/v1/tokens`, `/api/v1/tokens/[id]`), Step-2 explicit two-step guest `UserProfile` purge (`DELETE /api/v1/users/[userId]?confirm=true` with `SELECT ... FOR UPDATE` + `CTR-005` `getUserReviewAndHideCounts(tx, userId)` + `CMP-005` `enqueueMediaDeletions`), and gated OpenAPI 3.1.0 discovery (`GET /api/v1/openapi.json`) (`STR-011`).
- Folded `360px`+ mobile-first React Server Component + interactive client UIs for the zero-data locked House Code Gate (`/gate`), Guest Access management (`/admin/access`), Paired Displays & Pairing Code approval (`/admin/displays`, `/admin/displays/pair`), and Co-Host API Token management (`/admin/tokens`), plus the shared `AppHeader` with Co-Host logout (`STR-012`).
- Deterministic Vitest + PostgreSQL 16 + Playwright security verification suite (`VER-002`) under `home-bar-app:tests/access/`.

**Out of Scope:**

- Repository scaffolding, `Dockerfile`, `docker-compose.yml`, `src/env.ts`, Drizzle pool setup, shared HTTP helpers (`src/lib/http/*`), OpenAPI registry infrastructure (`src/lib/openapi/registry.ts`), and operator CLI scripts (`scripts/homebar-cli.ts`, `scripts/backup-raw.sh`) — owned by `EPC-001`.
- Image processing, `ingestGoogleAvatar` implementation, `media_deletion_outbox` worker/drain, gated `/api/v1/media/*` streaming handlers, and `POST /api/v1/admin/export` — owned by `EPC-003` (`CMP-005`).
- Cocktail, Canonical Ingredient, Stocked Bottle, and Photo Gallery tables, `cocktailExists` implementation, and Catalog Viewer UI — owned by `EPC-004` (`CMP-002`).
- Review authorship, moderation, `review_hides`, and `getUserReviewAndHideCounts` implementation — owned by `EPC-005` (`CMP-003`).
- Promotion Deck assembly, Promotion Mode Settings, and the unattended TV/tablet slideshow display client — owned by `EPC-006` (`CMP-004`).
- Any in-app UI or API endpoint to mutate `COHOST_ALLOWLIST` (strictly deployment configuration per `NFR-001` and `ADR-002`).

## Execution Order & Dependencies
Prerequisites are listed per story, so `npm run typecheck && npm run build` passes after each one. No typed doubles or stub modules stand in for sibling code.

| Story | Delivers (files owned) | Prerequisite stories |
| :--- | :--- | :--- |
| `STR-006` | `src/db/schema/access.ts` + barrel export + migration, `src/modules/access/types.ts` | `STR-002`, `STR-003` |
| `STR-007` | `crypto.ts`, `projections.ts`, `bootstrap.ts` + startup hook registration | `STR-002`, `STR-003`, `STR-006` |
| `STR-008` | `oidc.ts`, `/auth/google/*` | `STR-003`, `STR-007`, `STR-014`, `STR-015` |
| `STR-009` | `rate-limit.ts`, `idempotency.ts`, `auth-middleware.ts`, `page-auth.ts` | `STR-002`, `STR-003`, `STR-006`, `STR-007` |
| `STR-010` | `access-service.ts`, entry, auth, access, and pairing routes | `STR-007`, `STR-009`, `STR-019` |
| `STR-011` | `token-purge-service.ts`, token, purge, and OpenAPI routes | `STR-007`, `STR-009`, `STR-015`, `STR-026` |
| `STR-012` | Gate and admin pages, `AppHeader.tsx` | `STR-008`, `STR-009`, `STR-010`, `STR-011` |

`STR-014`, `STR-015`, `STR-019`, and `STR-026` belong to `EPC-003`–`EPC-005`; `STR-004` (the `media_deletion_outbox` table used by `VER-002` `T9` and `T23`) is a prerequisite through `STR-014` and `STR-015`. `STR-006`, `STR-007`, and `STR-009` need no sibling epic. `STR-010` and `STR-011` edit different files and may run in parallel.

`VER-002` runs after `STR-012`. Its middleware cases (`T12`–`T16`) use test-only routes; checks against real Catalog, Media, Review, and Promotion routes belong to the final cross-epic integration run.

## Exit Criteria
- [ ] All 7 child stories (`STR-006`–`STR-012`) implemented in `home-bar-app` and marked `done`
- [ ] `VER-002` Vitest unit/PostgreSQL integration suite and Playwright `360px` UI/security suite passing with `0` failures and `0` skipped security assertions
- [ ] `npm run typecheck`, `npm run lint`, and `npm run build` succeed cleanly in `home-bar-app`
- [ ] Zero guest emails, raw OAuth tokens, raw API Token secrets, or plaintext House Codes appear in logs, error payloads, `idempotency_keys`, or `getUserProfilesForExport()` output
