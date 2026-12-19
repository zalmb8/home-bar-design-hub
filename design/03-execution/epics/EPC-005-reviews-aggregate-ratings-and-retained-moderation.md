---
id: EPC-005
type: epc
title: "Reviews, Aggregate Ratings, and Retained Moderation"
altitude: execution
status: draft
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  implements: [CMP-003, CTR-005, DOM-005]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-005]
  informed_by: [RFC-001]
---

# EPC-005: Reviews, Aggregate Ratings, and Retained Moderation

## Goal

Deliver the complete, production-ready **Reviews** and **Moderated Review** vertical slice (`CMP-003`) inside `home-bar-app`, implementing `DOM-005` in PostgreSQL 16 via Drizzle ORM (with `ON DELETE RESTRICT` guest-purge protection and retained `review_hides` tombstones), all seven typed `CTR-005` in-process read and export projections consumed by `CMP-001`, `CMP-002`, `CMP-004`, and `CMP-005`, all ten `/api/v1/` Review and Moderation HTTP Route Handlers, the folded `360px`+ mobile-first Cocktail Review Form and Co-Host Moderation Dashboard UIs, and the deterministic verification harness (`VER-005`, answering `REV-009 [D1]` and the Reviews & Moderation clauses of `REV-009 [D4]`).

## Scope

**In Scope:**

- Drizzle ORM PostgreSQL 16 schema and SQL migration for `reviews` and `review_hides` (`home-bar-app:src/db/schema/reviews.ts`, exported in `src/db/schema/index.ts`) enforcing `rating_half_stars INT2 CHECK (BETWEEN 2 AND 10)`, `UNIQUE (cocktail_id, author_user_id)`, `cocktail_id ON DELETE CASCADE`, **`author_user_id ON DELETE RESTRICT`**, comment/reason length `CHECK` constraints, moderator attribution `CHECK`, and partial/moderation indexes (`STR-025`).
- All seven typed `CTR-005` in-process projections (`home-bar-app:src/modules/reviews/projections.ts`): `getAggregateRatings`, `listVisibleReviews`, `getCocktailTotalReviewCount`, `getUserReviewAndHideCounts`, `getEligibleHighRaterComments`, `getAvatarReviewVisibility`, and `getReviewsExportProjection` (`STR-026`).
- Guest & Co-Host Review domain service and HTTP routes (`src/modules/reviews/review-service.ts`, `GET /api/v1/cocktails/[cocktailId]/reviews`, `PUT`/`DELETE /api/v1/cocktails/[cocktailId]/reviews/me`) with `\r\n`/`\r` → `\n` normalization before `1000`-code-point cap, NFC + control-char stripping, exact `0.5`-star validation, transactional `(cocktail_id, author_user_id)` locking preserving retained `review_hides` across edits and self-deletes (`DeletedWithRetainedHide`), Hard Ban 3 (`403 API_TOKEN_ACTION_FORBIDDEN`), stale `hb_identity` + valid `hb_guest_pass` precedence, Makeable/un-Makeable independence, `400 BAD_REQUEST` cookie CSRF protection, and OpenAPI 3.1 registration (`STR-027`).
- Co-Host & `admin` `API Token` Moderation domain service and HTTP routes (`src/modules/reviews/moderation-service.ts`, `GET /api/v1/moderation/reviews`, `GET /api/v1/moderation/hides`, `DELETE /api/v1/moderation/hides/[hideId]`, `POST /api/v1/reviews/[reviewId]/hide`, `POST /api/v1/reviews/[reviewId]/unhide`, `DELETE /api/v1/reviews/[reviewId]`, `DELETE /api/v1/moderation/users/[userId]/reviews?confirm=true`) enforcing uniform middleware `403 FORBIDDEN_COHOST_REQUIRED` non-oracle protection, re-hide `reason` omit/clear/replace semantics, single-Cocktail `DeletedWithRetainedHide` clearance, idempotent Step-1 guest Review/hide removal returning `profilePurgeEligible`, and OpenAPI 3.1 registration (`STR-028`).
- Folded `360px`+ mobile-first React Server Component + interactive client UIs: Cocktail Review list, half-star Review Form (with live `1000`-code-point counter, visible Promotion Mode featuring notice, Google Sign-In CTA, prefilled edit/self-delete, and initials avatar fallback) integrated into `src/app/(catalog)/cocktails/[cocktailId]/page.tsx`, plus the Co-Host Moderation Dashboard `src/app/(admin)/admin/moderation/page.tsx` with Reviews Queue, Retained Hides (`DeletedWithRetainedHide`) tab, and explicit two-step Guest Removal workflow (`STR-029`).
- Deterministic Vitest + PostgreSQL 16 + Playwright verification suite (`VER-005`) under `home-bar-app:tests/reviews/`.

**Out of Scope:**

- Google OIDC authentication, `hb_identity`/`hb_guest_pass`/`hb_display`/`API Token` issuance, `authenticateRequest` middleware, `user_profiles` persistence, and Step-2 `DELETE /api/v1/users/{userId}?confirm=true` `UserProfile` purge — owned by `EPC-002` (`CMP-001` / `CTR-002`).
- Cocktail, Recipe Item, Canonical Ingredient, Stocked Bottle, Photo Gallery persistence, Makeable computation, Cocktail deletion `?confirmDeleteReviews=true` route, and base Cocktail detail layout — owned by `EPC-004` (`CMP-002` / `CTR-003`, `CTR-004`).
- Gated `/api/v1/media/avatars/*` binary streaming, Google avatar ingestion, `media_deletion_outbox` draining, and `.tar.gz` archive streaming (`POST /api/v1/admin/export`) — owned by `EPC-003` (`CMP-005` / `CTR-007`).
- Promotion Deck assembly, strong `ETag` hashing, display check-in polling, and unattended TV slideshow rendering — owned by `EPC-006` (`CMP-004` / `CTR-006`).
- Reviewer blocking or banning (explicitly out of scope per `SYS-001`).

## Execution Order & Dependencies

**Upstream Prerequisites:**

- `EPC-001` (`STR-001`–`STR-003`): Drizzle `pg.Pool` and `DbExecutor` (`src/db/index.ts`), schema barrel (`src/db/schema/index.ts`), shared `ADR-004` error/pagination/header/cookie helpers (`src/lib/http/*`), and OpenAPI 3.1 registry (`src/lib/openapi/registry.ts`).
- `EPC-002` (`STR-006`, `STR-007`, `STR-009`, `STR-011`): `user_profiles` and `api_tokens` tables (`src/db/schema/access.ts`), `CTR-002` in-process projections (`getUserProfilePublic`, `getUserProfilesPublic`, `isAllowlistedCoHost` in `src/modules/access/projections.ts`), centralized `authenticateRequest(req, routePolicy)` (`src/modules/access/auth-middleware.ts`), and Step-2 `DELETE /api/v1/users/{userId}?confirm=true`.
- `EPC-004` (`STR-018`, `STR-019`, `STR-023`): `cocktails` table (`src/db/schema/catalog.ts`), `CTR-003` `getCocktailSummary(cocktailId)` (`src/modules/catalog/projections.ts`), and base Cocktail detail page shell (`src/app/(catalog)/cocktails/[cocktailId]/page.tsx`).

**Child Story & Verification Sequence:**

1. **`STR-025`** — Define `reviews` and `review_hides` Drizzle schema (`home-bar-app:src/db/schema/reviews.ts`), PostgreSQL 16 migration, and `src/db/schema/index.ts` export with `ON DELETE RESTRICT` on `author_user_id`. *Must land first; all subsequent stories depend on these 2 tables.*
2. **`STR-026`** — Implement all seven typed `CTR-005` in-process projections (`home-bar-app:src/modules/reviews/projections.ts`). *Depends on `STR-025` (and `CTR-002` `getUserProfilesPublic`); unblocks end-to-end integration with `EPC-002`, `EPC-003`, `EPC-004`, and `EPC-006`.*
3. **`STR-027`** and **`STR-028`** *(may execute in parallel once `STR-026` is complete)*:
   - **`STR-027`** — Implement `src/modules/reviews/review-service.ts` and Review read/upsert/self-delete routes (`GET /api/v1/cocktails/[cocktailId]/reviews`, `PUT`/`DELETE /api/v1/cocktails/[cocktailId]/reviews/me`) plus OpenAPI registration.
   - **`STR-028`** — Implement `src/modules/reviews/moderation-service.ts` and all seven Co-Host/`admin` moderation, retained-hide inspection/clearance, hard-delete, and Step-1 guest bulk purge routes plus OpenAPI registration.
4. **`STR-029`** — Build folded `360px`+ Cocktail Review Section/Form (integrated into `src/app/(catalog)/cocktails/[cocktailId]/page.tsx`) and Co-Host Moderation Dashboard (`src/app/(admin)/admin/moderation/page.tsx`). *Depends on `STR-026`, `STR-027`, `STR-028`, and `EPC-004` (`STR-023`) base detail page.*
5. **`VER-005`** — Execute and pass the complete Vitest + PostgreSQL 16 + Playwright verification harness (`home-bar-app:tests/reviews/*`) covering every `DOM-005` invariant, `CTR-005` endpoint/projection, and `REV-009 [D4]` Reviews & Moderation requirement.

## Exit Criteria

- [ ] All 5 child stories (`STR-025`, `STR-026`, `STR-027`, `STR-028`, `STR-029`) implemented in `home-bar-app` and marked `done`.
- [ ] `VER-005` Vitest unit/PostgreSQL 16 integration suite (`tests/reviews/*.integration.test.ts`) and Playwright `360px` mobile UI suite (`tests/reviews/reviews-ui.spec.ts`) passing with `0` failures and `0` skipped assertions.
- [ ] `npm run typecheck`, `npm run lint`, and `npm run build` succeed cleanly in `home-bar-app`.
- [ ] `GET /api/v1/openapi.json` publishes all ten `CTR-005` HTTP operations with exact `ADR-004` error envelopes, `admin`-scope annotations, and Hard Ban 3 documentation, and zero emails, raw Google avatar URLs, or `hidden_by_api_token_id` values leak through any response, projection, or UI render.
