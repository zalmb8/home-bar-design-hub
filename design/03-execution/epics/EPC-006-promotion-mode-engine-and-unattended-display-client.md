---
id: EPC-006
type: epc
title: "Promotion Mode Engine and Unattended Display Client"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  implements: [CMP-004, CTR-006, DOM-006]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-006]
  informed_by: [RFC-001]
---

# EPC-006: Promotion Mode Engine and Unattended Display Client

## Goal

Deliver Home Bar's complete Promotion Mode vertical slice (`CMP-004`, `CTR-006`, `DOM-006`) inside `home-bar-app`: persisted single-household rotation defaults and mutually exclusive pin/exclude overrides with `CTR-006` in-process projections for `CMP-005`, the server-side Promotion Deck check-in (`1350s`-bucketed Rolling QR Tokens + strong `ETag`/`304`), zero-token Co-Host Preview, and Settings HTTP endpoints, the unattended TV/tablet offline cache + dual-clock watchdog + polling engine, the memory-safe recycled 2-slot Display Client slideshow & pairing UI, and the mobile-first (`360px`+) Co-Host Settings & Preview UI.

## Scope

**In Scope:**

- Drizzle PostgreSQL 16 schema and versioned migration for `promotion_mode_settings` (singleton `id = 1`, defaults `15` `[5, 60]`, `true`, `5` `[3, 20]`, idempotent seed) and `promotion_cocktail_overrides` (PK `cocktail_id` `ON DELETE CASCADE`, mutually exclusive `override_type: 'pinned' | 'excluded'`, `pin_order` `CHECK` constraint), schema barrel export (`src/db/schema/index.ts`), and all three typed `CTR-006` in-process projections consumed by `CMP-005` (`STR-030`).
- Server-side Promotion Deck assembly (`CTR-003` + `CTR-005` + display-only `CTR-002` `1350s`-bucketed Rolling QR Token minting), strong `ETag` (`deckVersion`) / `304 Not Modified` conditional check-in (`GET /api/v1/promotion/deck`), `COHOST_BROWSER`-only zero-token preview (`GET /api/v1/promotion/preview`), atomic mutually exclusive settings endpoints (`GET` / `PUT /api/v1/promotion/settings` with `<= 500` caps, `422` validation, optional `If-Match`/`expectedUpdatedAt` `409 CONFLICT`, and `400 BAD_REQUEST` cookie CSRF), and OpenAPI 3.1 registration (`STR-031`).
- Browser Display Client resilience engine (`IndexedDB` `homebar_promo_cache`, Cache API `homebar-promo-media-v1` pruned on `200 OK` diffs with separate `<= 100` Hero Photo and `<= 100` avatar ceilings, strictly in-memory `performance.now()` + persisted `lastCheckInClientEpochMs` cold-reload clock anchor, `5s` watchdog enforcing `60s` QR buffer & `12-hour` offline cache wipe, chained `30s ± 3s` polling with `10s` timeout and `15s → 30s → 60s → 120s` backoff, and `401 DISPLAY_SESSION_*` / `403 PROMOTION_DISPLAY_REQUIRED` wipe vs. `403 FORBIDDEN_SCOPE` non-wipe) (`STR-032`).
- Zero-data offline app-shell Service Worker (`public/promotion-sw.js`, cache `homebar-promo-shell-v1`) so `/promotion` cold reloads with no network (`STR-032`, registered by `STR-033`).
- Unattended Promotion Mode Display Client UI (`/promotion`): zero-data unpaired Pairing Code/QR screen with silent `10m` regeneration, recycled 2-slot DOM slideshow with `ObjectURL` preload + `img.decode()` and immediate exit revocation (`<= 2` Hero Photos + active slide's avatars), conditional in-slide comment rotation, immediate advance on stock/moderation freshness changes (`<= 60s`), 0-slide standby screen (`standbyQrUrl`), `"Ask a host for the House Code"` QR expiry fallback, and deterministic initials avatars (`STR-033`).
- Mobile-first (`360px`+) Co-Host Promotion Mode Settings & Zero-Token Deck Preview UI (`/admin/promotion`): rotation defaults form, mutually exclusive pin/exclude toggles, drag + Move Up/Down `pinOrder` reordering, `409 CONFLICT` optimistic concurrency UX, and live zero-token Deck Preview with non-scannable QR placeholder and `NOT_MAKEABLE` / `NO_HERO_PHOTO` warning badges (`STR-034`).
- Deterministic Vitest and Playwright verification harness covering every `REV-009 [D5]` Promotion Mode freshness, QR watchdog, offline cold-reload wipe, revocation, and `>= 8 hour` display soak invariant (`VER-006`).

**Out of Scope:**

- Promotion Display Session pairing/approval/revocation/local-unpair APIs, `authenticateRequest` middleware, `promotion_checkin` rate-limit bucket, `Access Epoch` management, and `mintRollingQrTokensForDeck` implementation (owned by `CMP-001` in `EPC-002`).
- Cocktail, Hero Photo, and live `Makeable` inventory schema/APIs and `CTR-003` projections (owned by `CMP-002` in `EPC-004`).
- Reviews, moderation, Aggregate Ratings, and `CTR-005` projections (owned by `CMP-003` in `EPC-005`).
- Gated `/api/v1/media/*` streaming routes and streaming `.tar.gz` backup export (owned by `CMP-005` in `EPC-003`).

## Execution Order & Dependencies

**Upstream Epic Dependencies (Must Land Before Full Integration):**

- `EPC-001` (`STR-001`–`STR-003`): Next.js standalone runtime, Drizzle PostgreSQL 16 pool (`src/db/index.ts`, `DbExecutor`), schema barrel (`src/db/schema/index.ts`), `ADR-004` HTTP error/header/OpenAPI helpers (`src/lib/http/*`, `src/lib/openapi/{registry,manifest}.ts`), and `vitest.config.ts` / `playwright.config.ts`.
- `EPC-002` (`STR-007`, `STR-009`, `STR-010`, `STR-012`): `mintRollingQrTokensForDeck` (`src/modules/access/projections.ts`), `authenticateRequest` with `promotion_checkin` rate-limit bucket and route-aware multi-cookie precedence (`src/modules/access/auth-middleware.ts`), and pairing challenge/claim/approve/revoke routes (`/api/v1/promotion/pairings*`, `/displays*`).
- `EPC-003` (`STR-016`, `STR-017`): Gated `/api/v1/media/cocktails/{photoId}/display` and `/api/v1/media/avatars/{userId}/{avatarHash16}` delivery for `DISPLAY_SESSION` and `COHOST_BROWSER` (consuming `STR-030`'s `CTR-006` projections).
- `EPC-004` (`STR-018`, `STR-019`, `STR-020`): `cocktails` schema table (`src/db/schema/catalog.ts`, FK target of `promotion_cocktail_overrides`), `listMakeableCocktailsWithHeroAndKeyIngredients` (`src/modules/catalog/projections.ts`), and `GET /api/v1/cocktails?makeableOnly=false`.
- `EPC-005` (`STR-026`): `getAggregateRatings` and `getEligibleHighRaterComments` (`src/modules/reviews/projections.ts`). `STR-031` imports these modules, so it lands after them; its injectable adapters are for tests only.

**Child Story & Verification Sequence:**

1. **`STR-030`** — Define `promotion_mode_settings` and `promotion_cocktail_overrides` Drizzle schema, versioned migration with idempotent singleton seed, `src/db/schema/index.ts` export, and strictly read-only `CTR-006` in-process projections (`home-bar-app:src/db/schema/promotion.ts`, `src/modules/promotion/projections.ts`). *(Depends on `STR-002`, `STR-003`, `STR-018`.)*
2. **`STR-031`** — Implement Promotion Deck assembly, strong `ETag`/`304` check-in, zero-token Preview, and atomic Settings routes + OpenAPI 3.1 registration (`home-bar-app:src/modules/promotion/deck-service.ts`, `src/app/api/v1/promotion/{deck,preview,settings}/route.ts`). *(Depends on `STR-003`, `STR-007`, `STR-009`, `STR-019`, `STR-026`, `STR-030`.)*
3. **`STR-032`** — Implement browser Display Client offline storage (`IndexedDB` + bounded Cache API), dual-clock `60s` QR / `12h` wipe watchdog, and chained `30s ± 3s` polling & backoff state machine (`home-bar-app:src/modules/promotion/client/{offline-store,polling}.ts`). *(Can execute in parallel with `STR-031`; depends on `STR-001` and the `CTR-006` wire contract only.)*
4. **`STR-033`** — Build unattended `/promotion` Display Client UI with zero-data Pairing Screen, recycled 2-slot DOM container, `ObjectURL` preload + `img.decode()`, conditional comment rotation, immediate freshness advance, standby screen, and QR fallback (`home-bar-app:src/app/promotion/page.tsx`, `src/components/promotion/{PromotionDisplayShell,PairingScreen,QrCodeSvg}.tsx`). *(Depends on `STR-009`, `STR-010`, `STR-016`, `STR-031`, `STR-032`.)*
5. **`STR-034`** — Build mobile-first (`360px`+) Co-Host `/admin/promotion` Settings & Zero-Token Deck Preview UI (`home-bar-app:src/app/(admin)/admin/promotion/page.tsx`, `src/components/promotion/{PromotionSettingsManager,PromotionDeckPreview}.tsx`). *(Can execute in parallel with `STR-032`/`STR-033`; depends on `STR-009`, `STR-016`, `STR-020`, `STR-031`.)*
6. **`VER-006`** — Execute full Vitest unit/PostgreSQL 16 integration suite and Playwright `1080p` display (including accelerated `>= 8 hour` soak) + `360px` admin UI verification suite (`home-bar-app:tests/promotion/*`).

## Exit Criteria

- [ ] All child stories (`STR-030`, `STR-031`, `STR-032`, `STR-033`, `STR-034`) implemented in `home-bar-app` and marked `done`.
- [ ] All `VER-006` Vitest unit/integration tests and Playwright E2E/soak tests (`T1`–`T25`) pass with `0` failures and `0` skipped cases.
- [ ] `GET /api/v1/openapi.json` publishes all four `CTR-006` endpoints (`GET /api/v1/promotion/deck`, `GET /api/v1/promotion/preview`, `GET` / `PUT /api/v1/promotion/settings`) with accurate schemas, security schemes, and Hard Ban 2 annotations.
- [ ] Unattended `>= 8 hour` equivalent Playwright soak confirms flat recycled 2-slot DOM node count, bounded active `ObjectURL`s (`<= 2` Hero Photos + active slide's avatars), bounded Cache API (`<= 100` Hero Photos, `<= 100` avatars), `0` expired QR codes rendered, and strict `12-hour` cold-reload cache wipe with the browser fully offline.
