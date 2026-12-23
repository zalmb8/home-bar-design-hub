---
id: EPC-003
type: epc
title: "Gated Media Pipeline, Streaming, and Portable Export"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-003]
  informed_by: [RFC-001]
---

# EPC-003: Gated Media Pipeline, Streaming, and Portable Export

## Goal

Deliver the complete, production-ready media processing, private delivery, lifecycle cleanup, and open-format portable backup subsystem (`CMP-005` / `CTR-007`) inside `home-bar-app`: bounded-concurrency `sharp` (`libheif`) Cocktail Photo transcoding, SSRF-safe out-of-transaction Google avatar ingestion, transactional `media_deletion_outbox` draining with `24-hour` orphan reconciliation, same-origin gated WebP streaming routes with auth-before-`ETag` `304` and `DISPLAY_SESSION` scope-before-`404` isolation, and the `COHOST_BROWSER`-only single-pass streaming `.tar.gz` backup export endpoint and Co-Host Export UI.

## Scope

**In Scope:**

- Bounded-concurrency Cocktail Photo validation, `libheif` HEIC/HEIF decoding, decompression-bomb protection (`<= 10 MB`, `<= 10,000 px`, `<= 40 MP`), EXIF upright rotation, sRGB conversion, 100% metadata stripping, adaptive WebP derivative encoding (`thumb`, `detail`, `display`), private `MediaBlobStore` upload, and partial-upload rollback (`STR-013`).
- SSRF-safe, non-throwing, out-of-transaction Google reviewer avatar ingestion (`^lh[3-6]\.googleusercontent\.com$`, pinned public IP validation, `128×128` WebP `<= 25 KB`, SHA-256 `avatarHash16` deduplication) preserving `CMP-001` as sole writer of `user_profiles` (`STR-014`).
- Transactional `media_deletion_outbox` enqueue helper (`enqueueMediaDeletions`), post-commit non-blocking `triggerOutboxDrain()`, periodic exponential-backoff retry sweeper, and `24-hour`-grace bucket orphan reconciliation sweeper (`STR-015`).
- Same-origin gated media streaming routes (`GET /api/v1/media/cocktails/{photoId}/{variant}` and `GET /api/v1/media/avatars/{userId}/{avatarHash16}`) with zero-buffer R2 streaming, `Cache-Control: private, max-age=900, must-revalidate`, immutable `ETag` `304` short-circuiting strictly after auth, route-aware multi-cookie precedence (including stale-cookie and `BAR_GUEST_AUTH_LOCKED` fall-through to `hb_display`), and `DISPLAY_SESSION` scope-before-`404` enforcement (`STR-016`).
- `COHOST_BROWSER`-only single-pass streaming `.tar.gz` portable backup export (`POST /api/v1/admin/export`) with `max 1` concurrency lock, `<= 2 exports / 15 min` in-process bucket, allowlisted `data.json` projections (preserving `googleSub` and `reviewHides[]` with `0` emails/secrets), final-entry `manifest.json` (`home-bar-export/v1`) SHA-256 checksums, clean mid-stream abort, and mobile-first (`360px`+) Co-Host Export UI (`STR-017`).
- Deterministic Vitest and Playwright verification harness covering every `REV-009 [D5]` media and portable export requirement (`VER-003`).

**Out of Scope:**

- `MediaBlobStore` adapter implementations (`R2` / `LocalFs`), `media_deletion_outbox` Drizzle table migration, `Dockerfile` (`libvips` + `libheif`), `ADR-004` HTTP error helpers, OpenAPI registry scaffold, and operator CLI `scripts/backup-raw.sh` (owned by `EPC-001` / `STR-001`–`STR-005`).
- `authenticateRequest` middleware, Google OIDC PKCE callback, `user_profiles` persistence, and `CTR-002` projections (owned by `EPC-002` / `STR-006`–`STR-012`).
- External `/api/v1/cocktails/{cocktailId}/photos*` HTTP & OpenAPI 3.1 routes and `DOM-003` gallery mutations (owned exclusively by `CMP-002` / `CTR-004` in `EPC-004`).
- `DOM-005` Review/moderation persistence and `CTR-005` projections (owned by `CMP-003` in `EPC-005`), and `DOM-006` Promotion Mode settings/deck/client cache and `CTR-006` projections (owned by `CMP-004` in `EPC-006`).

## Execution Order & Dependencies

**Upstream Epic Dependencies (Must Land Before Full Integration):**

- `EPC-001` (`STR-001`–`STR-004`): `node:22-trixie-slim` + `libvips`/`libheif` runtime, Drizzle pool (`src/db/index.ts`), startup hooks (`src/instrumentation.ts`), `media_deletion_outbox` schema (`src/db/schema/media-outbox.ts`), `MediaBlobStore` (`src/lib/media/blob-store.ts`), shared `ADR-004` HTTP error/header helpers and OpenAPI registry/manifest (`src/lib/http/*`, `src/lib/openapi/{registry,manifest}.ts`).
- `EPC-002` (`STR-006`, `STR-007`, `STR-009`): access schema, `CTR-002` projections (`src/modules/access/projections.ts`), `authenticateRequest` / `authenticatePage` and the `admin_export` quota helpers.
- Cross-component projections that `STR-015`–`STR-017` import, so they must land **first**: `STR-019` (`CTR-003`, `src/modules/catalog/projections.ts`), `STR-026` (`CTR-005`, `src/modules/reviews/projections.ts`), and `STR-030` (`CTR-006`, `src/modules/promotion/projections.ts`). Only `STR-013` and `STR-014` can be built before Wave 2. Injectable adapters are for tests and do not remove the compile-time imports.

**Child Story & Verification Sequence:**

1. **`STR-013`** — Implement bounded-concurrency Cocktail Photo pipeline (`home-bar-app:src/modules/media/photo-pipeline.ts`) with `libheif`, decompression-bomb guard, the shared `max 2` `sharp` semaphore (`semaphore.ts`), 3 WebP derivatives, and partial-upload rollback. *(Depends on `STR-001`, `STR-003`, `STR-004`.)*
2. **`STR-014`** — Implement SSRF-safe, non-throwing, out-of-transaction Google avatar ingestion service (`home-bar-app:src/modules/media/avatar-ingest.ts`). *(Depends on `STR-003`, `STR-004`, `STR-013`.)*
3. **`STR-015`** — Implement transactional `media_deletion_outbox` enqueue/drain, exponential-backoff retry loop, `24-hour`-grace orphan blob sweeper, and startup registration of both (`home-bar-app:src/modules/media/outbox.ts`, `src/instrumentation.ts`). *(Depends on `STR-002`, `STR-004`, `STR-006`, `STR-007`, `STR-019`.)*
4. **`STR-016`** — Implement same-origin gated media streaming service and route handlers (`home-bar-app:src/modules/media/media-streaming.ts`, `src/app/api/v1/media/cocktails/[photoId]/[variant]/route.ts`, `src/app/api/v1/media/avatars/[userId]/[avatarHash16]/route.ts`) with auth-before-`ETag` `304` and `DISPLAY_SESSION` scope-before-`404`. *(Depends on `STR-003`, `STR-004`, `STR-007`, `STR-009`, `STR-013`, `STR-014`, `STR-019`, `STR-026`, `STR-030`.)*
5. **`STR-017`** — Implement single-pass streaming `.tar.gz` portable backup export service, `POST /api/v1/admin/export` route handler, and `360px`+ Co-Host Export UI (`home-bar-app:src/modules/media/export-service.ts`, `src/app/api/v1/admin/export/route.ts`, `src/app/(admin)/admin/export/page.tsx`). *(Depends on `STR-003`, `STR-004`, `STR-007`, `STR-009`, `STR-013`, `STR-014`, `STR-019`, `STR-026`, `STR-030`.)*
6. **`VER-003`** — Execute full Vitest and Playwright verification suite (`home-bar-app:tests/media/*`) proving all `STR-013`–`STR-017` acceptance criteria and `REV-009 [D5]` media/export invariants pass with zero failures.

## Exit Criteria

- [ ] All child stories (`STR-013`, `STR-014`, `STR-015`, `STR-016`, `STR-017`) implemented in `home-bar-app` and marked `done`.
- [ ] All `VER-003` automated Vitest (`tests/media/*.test.ts`, including `*.integration.test.ts`) and Playwright (`tests/media/export-ui.e2e.spec.ts`) verification tests pass against PostgreSQL 16 `postgres_test` and local `MediaBlobStore` with `0` errors and `0` skipped cases.
- [ ] `GET /api/v1/openapi.json` publishes strictly the three `CTR-007` external HTTP routes (`GET /api/v1/media/cocktails/{photoId}/{variant}`, `GET /api/v1/media/avatars/{userId}/{avatarHash16}`, `POST /api/v1/admin/export`) with zero duplication of `CTR-004`'s `/api/v1/cocktails/{cocktailId}/photos*` routes.
- [ ] Exported `.tar.gz` archives pass independent `tar -tzf` and SHA-256 checksum verification against final-member `manifest.json` (`home-bar-export/v1`) with `0` email addresses, secrets, or session/token credentials present.
