---
id: EPC-001
type: epc
title: "Repo Foundation, Shared Runtime, and Operational Tooling"
altitude: execution
status: draft
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  implements: [CMP-001, CMP-005, CTR-002, CTR-007]
  governed_by: [NFR-001, NFR-002, NFR-003, NFR-004, ADR-001, ADR-002, ADR-003, ADR-004]
  verified_by: [VER-001]
  informed_by: [RFC-001]
---

# EPC-001: Repo Foundation, Shared Runtime, and Operational Tooling

## Goal
Establish the greenfield `home-bar-app` repository (`https://github.com/zalmb8/home-bar`), its containerized Node.js 22 LTS / Next.js App Router standalone runtime with `libvips` + `libheif` HEIC/HEIF support, fail-fast environment validation and Drizzle/PostgreSQL 16 connection pool, shared `ADR-004` HTTP/pagination/header/cookie/OpenAPI 3.1.0 primitives, provider-agnostic `MediaBlobStore` adapters + `media_deletion_outbox` schema, and operational emergency revocation CLIs + Layer-2 offline raw backup tooling so all downstream product epics (`EPC-002`–`EPC-006`) compose cleanly on one verified baseline.

## Scope
**In Scope:**

- Greenfield monolith repository layout, TypeScript `strict` configuration, Next.js App Router (`output: "standalone"`), React 19, Tailwind CSS, `360px`+ mobile-first root shell, `public/robots.txt` (`Disallow: /`), Vitest + Playwright test harnesses, multi-stage `Dockerfile` (`node:22-slim` + `libvips` + `libheif`), and local PostgreSQL 16 `docker-compose.yml` (`STR-001`, answering the foundation slice of `REV-009 [D1]`).
- Fail-fast Zod environment validation (`src/env.ts` with fail-closed `COHOST_ALLOWLIST` default), Drizzle + `pg` connection pool (`<= 3s` statement timeout) and `src/db/schema/index.ts` barrel, global privacy/correlation `src/middleware.ts` (`X-Robots-Tag: noindex, nofollow`, `X-Request-Id`, HSTS), startup `src/instrumentation.ts` (`libheif` HEIC decode self-check + `EPC-002` bootstrap/reconciliation hook points), and `GET /api/health` (`STR-002`).
- Shared `ADR-004` HTTP error envelope and full 31-code error taxonomy (including `400 BAD_REQUEST` `csrf_origin_mismatch` per `REV-009 [G3]`, `401 DISPLAY_SESSION_*` vs. `403 FORBIDDEN_SCOPE` / `403 PROMOTION_DISPLAY_REQUIRED` per `REV-002 [D5]`, `403 API_TOKEN_*`, and `409 CONFIRMATION_REQUIRED` / `CONFLICT`), strict `limit` (`1..100`) / `offset` (`>= 0`) pagination (`422`, never clamped), caching/rate-limit header helpers, secure cookie serializer/clear helpers, and shared Zod-to-OpenAPI 3.1.0 registry (`STR-003`).
- Provider-agnostic `MediaBlobStore` interface (`put`, `getStream`, `delete`, `listPrefix`), private Cloudflare R2 (`@aws-sdk/client-s3`) and LocalFs adapters, and the `media_deletion_outbox` Drizzle schema + initial SQL migration (`STR-004`).
- Container-packaged emergency revocation CLI entrypoints (`homebar auth signout-all-cohosts`, `homebar auth revoke-all-api-tokens` — explicitly zero CLI token minting helpers per `ADR-002` §5.2) and Layer-2 offline raw backup script (`scripts/backup-raw.sh` omitting `verified_email`, `hidden_by_api_token_id`, and all ephemeral secret tables alongside S3/R2 `media/` sync) (`STR-005`, answering `REV-009 [D2]`).
- Deterministic Vitest + shell + container foundation verification harness (`VER-001`).

**Out of Scope:**

- Access, identity, OIDC, HKDF crypto, rate-limiting, `Idempotency-Key`, pairing, and `API Token` tables/routes/UIs (`EPC-002`, `STR-006`–`STR-012`); `STR-002` defines startup hook wiring consumed by `EPC-002`'s `src/modules/access/bootstrap.ts`.
- `sharp` Cocktail Photo upload pipeline, SSRF-safe Google avatar ingestion, `media_deletion_outbox` drain/orphan sweeper, gated `/api/v1/media/*` streaming, and `POST /api/v1/admin/export` (`EPC-003`, `STR-013`–`STR-017`).
- Catalog, inventory, `isMakeable`, and photo gallery routes/UIs (`EPC-004`).
- Reviews, retained `review_hides`, and moderation routes/UIs (`EPC-005`).
- Promotion Mode settings, deck, offline IndexedDB/Cache API client, and slideshow UI (`EPC-006`).
- Any modification to approved `02-logical/` specifications (`CMP-001`–`CMP-005`, `CTR-001`–`CTR-007`, `DOM-001`–`DOM-006`).

## Execution Order & Dependencies
1. `STR-001` — Scaffold Next.js standalone monolith, `Dockerfile` with `libvips` + `libheif`, `docker-compose.yml` (PostgreSQL 16 + local media volume), Vitest/Playwright configs, `public/robots.txt`, and `360px`+ root layout. *(Prerequisite for all subsequent stories.)*
2. `STR-002` — Implement fail-fast `src/env.ts`, Drizzle + `pg` pool (`src/db/index.ts`, `src/db/schema/index.ts`), global `src/middleware.ts`, startup `src/instrumentation.ts`, and `GET /api/health`. *(Depends on `STR-001`.)*
3. `STR-003` — Implement shared `ADR-004` HTTP error envelope, strict pagination, caching/rate-limit headers, secure cookie helpers, and Zod-to-OpenAPI 3.1.0 registry. *(Depends on `STR-001`, `STR-002`; parallelizable with `STR-004`.)*
4. `STR-004` — Implement provider-agnostic `MediaBlobStore` (`R2MediaBlobStore` & `LocalFsMediaBlobStore`) and `media_deletion_outbox` Drizzle schema + initial SQL migration. *(Depends on `STR-001`, `STR-002`; parallelizable with `STR-003`.)*
5. `STR-005` — Implement container-packaged `scripts/homebar-cli.ts` emergency revocation commands and `scripts/backup-raw.sh` offline raw backup script. *(Depends on `STR-001`, `STR-002`, `STR-004`.)*
6. `VER-001` — Execute complete foundation verification suite (`tests/foundation/*`, container `libheif` HEIC decode & fail-fast env probes, CLI revocation tests, and `scripts/backup-raw.sh` end-to-end backup + fresh-DB restore round-trip). *(Depends on `STR-001`–`STR-005`.)*

## Exit Criteria
- [ ] All child stories (`STR-001`, `STR-002`, `STR-003`, `STR-004`, `STR-005`) are implemented in `home-bar-app` and marked `done`.
- [ ] Linked verification harness `VER-001` passes `100%` of unit, PostgreSQL 16 integration, container `libheif` HEIC decode, CLI revocation, and raw backup/restore round-trip assertions with zero failures.
- [ ] `home-bar-app` builds cleanly inside a `<= 512 MB` Node.js 22 OCI container (`next build` standalone + compiled `homebar` CLI) with `npm run typecheck`, `npm run lint`, and `GET /api/health` green.
- [ ] All foundation targets match the canonical `home-bar-app:<path>` blueprint with zero contradictions across `EPC-002`–`EPC-006`, closing `REV-009 [D1]` (foundation slice) and `REV-009 [D2]`.
