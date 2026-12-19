---
id: EPC-002
type: epc
title: "Access, Identity, Device Pairing, and API Tokens"
altitude: execution
status: draft
owner: "@zalmb8"
updated: 2026-12-19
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

- Drizzle ORM schema and PostgreSQL 16 migration for all 8 `DOM-001` and `DOM-002` tables (`user_profiles`, `user_sessions`, `guest_access_policy`, `promotion_display_sessions`, `display_pairing_codes`, `api_tokens`, `rate_limit_buckets`, `idempotency_keys`), plus idempotent startup/post-restore `GuestAccessPolicy` CSPRNG `XXXX-XXXX` bootstrap and `API_TOKEN_GENERATION` startup reconciliation (`STR-006`).
- Purpose-separated HKDF-SHA256 key derivation (`oidc-tx`, `guest-pass`, `invite-link`, `rolling-qr`, `house-code-aead`, `pairing-handoff`), Argon2id/`scrypt` House Code hashing, AES-256-GCM AEAD encryption, SHA-256 opaque token hashing, `hb_tok_<8-b62>_<43-b64url>` generation, stateless compact tokens (`gp1.*`, `inv1.*`, `qr1.*`, `otx1.*`), deterministic `1350s` bucket-quantized `mintRollingQrToken` / `mintRollingQrTokensForDeck`, and allowlisted `UserProfile` / `isAllowlistedCoHost` projections (`STR-007`).
- Google OIDC 1.0 Discovery, JWKS caching, PKCE (`S256`) + `state`/`nonce` sign-in (`GET /auth/google/start`, `GET /auth/google/callback`), zero raw OAuth token persistence, `email_verified === true` allowlist email capture, out-of-transaction `CMP-005` `ingestGoogleAvatar(userId, pictureUrl)` handoff with single-writer `user_profiles.avatar_hash16` commit and `enqueueMediaDeletions(tx, ...)` / `triggerOutboxDrain()`, and `hb_identity` cookie issuance (`STR-008`).
- Centralized `authenticateRequest(request, routePolicy)` middleware enforcing zero credential mixing, route-aware multi-cookie browser precedence (including stale-cookie and `BAR_GUEST_AUTH_LOCKED` fall-through to `hb_display` on `/api/v1/media/*`), auth-before-scope `401 DISPLAY_SESSION_*` vs. `403 FORBIDDEN_SCOPE` ordering against `COALESCE(last_check_in_at, created_at) > 30d`, `400 BAD_REQUEST` (`csrf_origin_mismatch`) cookie CSRF protection, all 3 API Token hard bans, per-request `COHOST_ALLOWLIST` and `*_GENERATION` checks, hybrid PG + LRU (`<= 10,000` keys) rate limiting, `5m`/`15m` throttled timestamp writes, and `24h` `Idempotency-Key` replay (`STR-009`).
- Entry redirect routes (`GET /enter/qr`, `GET /enter/invite` with `CTR-003` `cocktailExists(cid)` check), browser session/logout/House Code routes (`/api/v1/auth/{session,logout,house-code}`), House Code view/rotate & Invite Link routes (`/api/v1/access/{house-code,invite-links}`), and Display Pairing/Revocation/Local-Unpair routes (`/api/v1/promotion/{pairings,pairings/claim,pairings/approve,displays,displays/[id],displays/local-unpair}`) (`STR-010`).
- `COHOST_BROWSER`-only API Token CRUD/revocation routes (`/api/v1/tokens`, `/api/v1/tokens/[id]`), Step-2 explicit two-step guest `UserProfile` purge (`DELETE /api/v1/users/[userId]?confirm=true` with `SELECT ... FOR UPDATE` + `CTR-005` `getUserReviewAndHideCounts(tx, userId)` + `CMP-005` `enqueueMediaDeletions`), and gated OpenAPI 3.1.0 discovery (`GET /api/v1/openapi.json`) (`STR-011`).
- Folded `360px`+ mobile-first React Server Component + interactive client UIs for the zero-data locked House Code Gate (`/gate`), Guest Access management (`/admin/access`), Paired Displays & Pairing Code approval (`/admin/displays`, `/admin/displays/pair`), and Co-Host API Token management (`/admin/tokens`) (`STR-012`).
- Deterministic Vitest + PostgreSQL 16 + Playwright security verification suite (`VER-002`) under `home-bar-app:tests/access/`.

**Out of Scope:**

- Repository scaffolding, `Dockerfile`, `docker-compose.yml`, `src/env.ts`, Drizzle pool setup, shared HTTP helpers (`src/lib/http/*`), OpenAPI registry infrastructure (`src/lib/openapi/registry.ts`), and operator CLI scripts (`scripts/homebar-cli.ts`, `scripts/backup-raw.sh`) — owned by `EPC-001`.
- Image processing, `ingestGoogleAvatar` implementation, `media_deletion_outbox` worker/drain, gated `/api/v1/media/*` streaming handlers, and `POST /api/v1/admin/export` — owned by `EPC-003` (`CMP-005`).
- Cocktail, Canonical Ingredient, Stocked Bottle, and Photo Gallery tables, `cocktailExists` implementation, and Catalog Viewer UI — owned by `EPC-004` (`CMP-002`).
- Review authorship, moderation, `review_hides`, and `getUserReviewAndHideCounts` implementation — owned by `EPC-005` (`CMP-003`).
- Promotion Deck assembly, Promotion Mode Settings, and the unattended TV/tablet slideshow display client — owned by `EPC-006` (`CMP-004`).
- Any in-app UI or API endpoint to mutate `COHOST_ALLOWLIST` (strictly deployment configuration per `NFR-001` and `ADR-002`).

## Execution Order & Dependencies
**Upstream Prerequisites:** `EPC-001` (`STR-001`–`STR-003`) provides `src/env.ts`, `src/db/index.ts`, `src/lib/http/*`, and `src/lib/openapi/registry.ts`. Cross-component runtime calls (`CTR-003` `cocktailExists`, `CTR-005` `getUserReviewAndHideCounts`, `CTR-007` `ingestGoogleAvatar` / `enqueueMediaDeletions` / `triggerOutboxDrain`) bind to typed module interfaces from `EPC-003`, `EPC-004`, and `EPC-005` (testable via typed doubles during Wave 1 and integrated end-to-end once sibling epics land).

1. **`STR-006`** — Define Access and Identity Drizzle schema (`src/db/schema/access.ts`), PostgreSQL 16 migration, and idempotent bootstrap/reconciliation (`src/modules/access/bootstrap.ts`). *Must land first; all subsequent stories depend on these 8 tables.*
2. **`STR-007`** — Implement HKDF-SHA256 cryptography, House Code hashing/AEAD, stateless compact tokens (`gp1`/`inv1`/`qr1`/`otx1`), `1350s` bucketed Rolling QR minting, and allowlisted `UserProfile` / `isAllowlistedCoHost` projections (`src/modules/access/crypto.ts`, `src/modules/access/projections.ts`). *Depends on `STR-006`.*
3. **`STR-008`** and **`STR-009`** *(may execute in parallel once `STR-007` is complete)*:
   - **`STR-008`** — Implement `CTR-001` Google OIDC PKCE/JWKS flow, `UserProfile` upsert, out-of-tx avatar handoff, and `/auth/google/{start,callback}` routes.
   - **`STR-009`** — Implement hybrid rate limiting, `24h` `Idempotency-Key` replay, and centralized `authenticateRequest(req, routePolicy)` middleware.
4. **`STR-010`** and **`STR-011`** *(may execute in parallel once `STR-007` and `STR-009` are complete)*:
   - **`STR-010`** — Implement `src/modules/access/services.ts` (access & pairing domains) and all entry redirect, session/logout/House Code, Invite Link, and Display Pairing/Revocation route handlers.
   - **`STR-011`** — Implement API Token management and Step-2 guest `UserProfile` purge in `src/modules/access/services.ts` plus `/api/v1/tokens*`, `/api/v1/users/[userId]`, and gated `/api/v1/openapi.json` route handlers.
5. **`STR-012`** — Build the folded `360px`+ mobile-first UI pages (`/gate`, `/admin/access`, `/admin/displays`, `/admin/displays/pair`, `/admin/tokens`). *Depends on `STR-008`, `STR-010`, and `STR-011`.*
6. **`VER-002`** — Execute and pass the complete Vitest + PostgreSQL 16 + Playwright security verification suite (`home-bar-app:tests/access/*`) covering every security invariant and golden I/O case (`REV-009 D3`).

## Exit Criteria
- [ ] All 7 child stories (`STR-006`, `STR-007`, `STR-008`, `STR-009`, `STR-010`, `STR-011`, `STR-012`) implemented in `home-bar-app` and marked `done`
- [ ] `VER-002` Vitest unit/PostgreSQL integration suite and Playwright `360px` UI/security suite passing with `0` failures and `0` skipped security assertions
- [ ] `npm run typecheck`, `npm run lint`, and `npm run build` succeed cleanly in `home-bar-app`
- [ ] Zero guest emails, raw OAuth tokens, raw API Token secrets, or plaintext House Codes appear in logs, error payloads, `idempotency_keys`, or `getUserProfilesForExport()` output
