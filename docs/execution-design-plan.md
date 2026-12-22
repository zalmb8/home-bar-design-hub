# Execution Design Plan (`03-execution/`)

> **Status:** Complete and `status: ready` on branch `execution-design` (all 6 Epics, 6 Verification Harnesses, and 34 Stories verified by resolved `REV-010`–`REV-013`, with `REV-013` `verdict: approved` and `REV-009 D1`–`D5` answered).

## Confirmed Decisions

1. **Greenfield `home-bar-app` repository (`https://github.com/zalmb8/home-bar`):** Does not exist yet; `EPC-001` establishes the canonical directory, module, migration, and Docker layout from scratch. Every `EPC`, `STR`, and `VER` declares `repos: [home-bar-app]` and qualifies target paths as `home-bar-app:<path>`.
2. **Verification Stack (`VER-001`–`VER-006`):** **Vitest** for unit + PostgreSQL 16 / local-`MediaBlobStore` integration tests (against `docker-compose.yml`), paired with **Playwright** for mobile `360px` viewport, 4G LCP (`< 2.0s`), and Promotion Mode offline/clock/soak end-to-end verification.
3. **Parallel Wave Structure:** 6 Epics (`EPC-001`–`EPC-006`), 6 Verification Harnesses (`VER-001`–`VER-006`), and 34 atomic Stories (`STR-001`–`STR-034`) authored in 2 waves of 3 parallel Orca worktrees, followed by two independent Ground-Level Advisory Review passes (`REV-010`–`REV-013`).

---

## Canonical `home-bar-app:` Directory & Module Blueprint

All Wave 1 and Wave 2 Story (`STR`) and Verification (`VER`) specs **must** reference these exact `home-bar-app:<path>` locations so stories across Epics compose with zero path contradictions:

```text
home-bar-app:
├── Dockerfile                           # Multi-stage node:22-trixie-slim + libvips/libheif + postgresql-client-16 (PG 16), Next.js standalone
├── railway.toml                         # Railway deploy config with releaseCommand: "node dist/scripts/migrate.js"
├── docker-compose.yml                   # Local dev postgres + disposable postgres_test (port 5433) + local media volume
├── package.json                         # Scripts: dev, build, start, typecheck, lint, test, test:integration, test:e2e, db:migrate, cli:signout-all-cohosts, cli:revoke-all-api-tokens
├── next.config.ts                       # output: "standalone", images: { unoptimized: true }
├── postcss.config.mjs                   # Tailwind PostCSS config
├── eslint.config.mjs                    # Next.js + TypeScript ESLint config
├── drizzle.config.ts                    # Drizzle Kit PG migrations config
├── vitest.config.ts                     # Unit (*.test.ts) + serialized PG 16 integration (*.integration.test.ts)
├── playwright.config.ts                 # webServer (standalone on postgres_test), testMatch **/*.e2e.spec.ts, mobile-360 & display-1080p projects
├── public/
│   ├── robots.txt                       # User-agent: * / Disallow: /
│   └── promotion-sw.js                  # Zero-data /promotion offline app-shell Service Worker (homebar-promo-shell-v1)
├── scripts/
│   ├── backup-raw.sh                    # Layer-2 offline backup: single-snapshot pg_dump + column-filtered user_profiles/review_hides COPY + \ir restore.sql + R2 sync
│   ├── migrate.ts                       # Production Drizzle migrator compiled to dist/scripts/migrate.js
│   └── homebar-cli.ts                   # Emergency CLI: `homebar auth signout-all-cohosts`, `homebar auth revoke-all-api-tokens`
├── drizzle/                             # Versioned SQL migrations
├── src/
│   ├── env.ts                           # Fail-fast Zod env validation (APP_SIGNING_SECRET, DATABASE_URL, COHOST_ALLOWLIST, GOOGLE_*, S3_*, *_GENERATION)
│   ├── instrumentation.ts               # Startup checks: HEIC/libheif probe, idempotent GuestAccessPolicy bootstrap, API_TOKEN_GENERATION reconciliation
│   ├── middleware.ts                    # Global headers (X-Robots-Tag, X-Request-Id, HSTS) + route guards
│   ├── db/
│   │   ├── index.ts                     # Drizzle + pg pool (<= 3s query timeout), DbExecutor / DbTransaction types
│   │   └── schema/
│   │       ├── index.ts                 # Barrel exporting all 18 table schemas
│   │       ├── access.ts                # DOM-001 & DOM-002 (8 tables)
│   │       ├── catalog.ts               # DOM-003 & DOM-004 (5 tables)
│   │       ├── reviews.ts               # DOM-005 (2 tables)
│   │       ├── promotion.ts             # DOM-006 (2 tables)
│   │       └── media-outbox.ts          # media_deletion_outbox (1 table)
│   ├── lib/
│   │   ├── http/
│   │   │   ├── errors.ts                # ADR-004 error envelope, AppError subclasses, error code enum
│   │   │   ├── pagination.ts            # Strict limit (1..100) / offset (>=0) parser (422, no clamping)
│   │   │   ├── headers.ts               # Cache-Control, Vary, X-RateLimit-*, Retry-After helpers
│   │   │   └── cookies.ts               # HttpOnly, Secure, SameSite=Lax cookie serializer/clear helpers
│   │   ├── openapi/
│   │   │   ├── registry.ts              # Zod-to-OpenAPI 3.1.0 generator for GET /api/v1/openapi.json
│   │   │   └── manifest.ts              # Explicit route-registration manifest imported by openapi.json/route.ts
│   │   └── media/
│   │       └── blob-store.ts            # MediaBlobStore interface + R2 (@aws-sdk/client-s3) & LocalFs adapters
│   ├── components/
│   │   ├── shell/AppHeader.tsx          # Shared navigation bar + Co-Host logout action + client draft cleanup hook
│   │   ├── reviews/                     # Shared Review list/form components (STR-029)
│   │   └── promotion/                   # Promotion Display & Settings/Preview UI components (STR-033, STR-034)
│   ├── modules/
│   │   ├── access/                      # CMP-001
│   │   │   ├── types.ts                 # Shared PrincipalType, ApiTokenScope, AuthContext, RoutePolicy
│   │   │   ├── crypto.ts                # HKDF-SHA256 subkeys, AES-256-GCM, Argon2id/scrypt, SHA-256, gp1/inv1/qr1/otx1, 1350s QR buckets
│   │   │   ├── bootstrap.ts             # Idempotent GuestAccessPolicy CSPRNG XXXX-XXXX bootstrap & API_TOKEN_GENERATION startup reconciliation
│   │   │   ├── oidc.ts                  # CTR-001 Google OIDC PKCE S256 + JWKS verifier
│   │   │   ├── rate-limit.ts            # PG rate_limit_buckets + in-process LRU (<=10k keys, peek/consume) + conditional 5m/15m timestamp throttle
│   │   │   ├── idempotency.ts           # Advisory-locked 24h idempotency_keys replay service (withIdempotencyKey)
│   │   │   ├── auth-middleware.ts       # authenticateRequest(req, routePolicy) — multi-cookie precedence, auth-before-scope, CSRF (400), hard bans
│   │   │   ├── page-auth.ts             # Server Component authenticatePage(policy) adapter
│   │   │   ├── access-service.ts        # House Code, Invite Links, Pairing, Displays
│   │   │   ├── token-purge-service.ts   # API Tokens & two-step Guest UserProfile Purge
│   │   │   └── projections.ts           # CTR-002 in-process exports: mintRollingQrToken, mintRollingQrTokensForDeck, getUserProfilePublic(s), getUserProfilesForExport, isAllowlistedCoHost
│   │   ├── catalog/                     # CMP-002
│   │   │   ├── makeable.ts              # Live effectiveInStock, itemSatisfied, isMakeable, matchesBottle(C,B) brand-search SQL builders
│   │   │   ├── projections.ts           # CTR-003 in-process exports: cocktailExists, getCocktailSummary, listMakeableCocktailsWithHeroAndKeyIngredients, getMediaEligibility, getCatalogExportProjection
│   │   │   ├── read-service.ts          # CTR-003 list/detail queries for Cocktails, Ingredients, Bottles
│   │   │   ├── write-service.ts         # CTR-004 Cocktail/Ingredient/Bottle mutations + expectedReviewCount delete guard + last-bottle revert
│   │   │   └── photo-service.ts         # CTR-004 Photo Gallery service (out-of-tx processAndUploadCocktailPhoto + FOR UPDATE Hero auto-promotion & displayOrder shift)
│   │   ├── reviews/                     # CMP-003
│   │   │   ├── projections.ts           # CTR-005 in-process exports (7 typed projections)
│   │   │   ├── review-service.ts        # Guest/Co-Host upsert & self-delete preserving retained review_hides
│   │   │   └── moderation-service.ts    # Soft-hide, un-hide, clearRetainedHide, hard-delete, Step-1 bulk user review/hide removal
│   │   ├── promotion/                   # CMP-004
│   │   │   ├── projections.ts           # CTR-006 in-process exports: isCocktailExcludedFromPromotion, getExcludedCocktailIds, getPromotionExportProjection
│   │   │   ├── deck-service.ts          # Settings validation/PUT, deterministic Promotion Deck assembly, strong ETag, zero-token Preview
│   │   │   └── client/
│   │   │       ├── offline-store.ts     # IndexedDB homebar_promo_cache + Cache API homebar-promo-media-v1 + 60s QR & 12h cold-reload clock watchdog
│   │   │       └── polling.ts           # 30s±3s chained setTimeout check-in + 15/30/60/120s backoff + 401/403 state machine
│   │   └── media/                       # CMP-005
│   │       ├── semaphore.ts             # Shared per-process max-2 sharp concurrency semaphore (used by photo-pipeline & avatar-ingest)
│   │       ├── photo-pipeline.ts        # processAndUploadCocktailPhoto (<=10MB, magic-bytes, 40MP, 3 WebP derivatives)
│   │       ├── avatar-ingest.ts         # ingestGoogleAvatar (SSRF allowlist lh[3-6].googleusercontent.com, out-of-tx, 128x128 WebP, injectable transport)
│   │       ├── outbox.ts                # enqueueMediaDeletions(tx, keys), triggerOutboxDrain(), periodic retry & 24h orphan sweeper
│   │       ├── media-streaming.ts       # Gated Cocktail Photo & Avatar streaming (auth-before-ETag 304, display scope-before-404)
│   │       └── export-service.ts        # Streaming .tar.gz single-pass exporter (data.json -> media/ -> final manifest.json, max 1 concurrent, 2/15m)
│   └── app/
│       ├── layout.tsx                   # Mobile-first 360px+ root shell & navigation
│       ├── enter/{qr,invite}/route.ts
│       ├── auth/google/{start,callback}/route.ts
│       ├── api/
│       │   ├── health/route.ts
│       │   └── v1/
│       │       ├── openapi.json/route.ts
│       │       ├── auth/{session,logout,house-code}/route.ts
│       │       ├── access/{house-code,invite-links}/route.ts
│       │       ├── tokens/{route.ts,[id]/route.ts}
│       │       ├── users/[userId]/route.ts
│       │       ├── cocktails/{route.ts,[cocktailId]/route.ts,[cocktailId]/photos/route.ts,[cocktailId]/photos/order/route.ts,[cocktailId]/photos/[photoId]/route.ts,[cocktailId]/reviews/route.ts,[cocktailId]/reviews/me/route.ts}
│       │       ├── ingredients/{route.ts,[ingredientId]/route.ts,[ingredientId]/stock/route.ts,[ingredientId]/bottles/route.ts}
│       │       ├── bottles/{route.ts,[bottleId]/route.ts,[bottleId]/stock/route.ts}
│       │       ├── reviews/[reviewId]/{route.ts,hide/route.ts,unhide/route.ts}
│       │       ├── moderation/{reviews/route.ts,hides/route.ts,hides/[hideId]/route.ts,users/[userId]/reviews/route.ts}
│       │       ├── promotion/{pairings/route.ts,pairings/claim/route.ts,pairings/approve/route.ts,displays/route.ts,displays/[id]/route.ts,displays/local-unpair/route.ts,deck/route.ts,preview/route.ts,settings/route.ts}
│       │       ├── media/{cocktails/[photoId]/[variant]/route.ts,avatars/[userId]/[avatarHash16]/route.ts}
│       │       └── admin/export/route.ts
│       ├── (gate)/gate/page.tsx
│       ├── (catalog)/{page.tsx,cocktails/[cocktailId]/page.tsx}
│       ├── (admin)/admin/{access,displays,tokens,cocktails,inventory,moderation,promotion,export}/page.tsx
│       └── promotion/page.tsx
└── tests/
    ├── foundation/                      # VER-001
    ├── access/                          # VER-002
    ├── media/                           # VER-003
    ├── catalog/                         # VER-004
    ├── reviews/                         # VER-005
    └── promotion/                       # VER-006
```

---

## Phased Parallel Authoring & Review Plan

### Wave 1 — Platform, Auth & Media Foundation *(3 Parallel Orca Worktrees)*

| Worktree (`--name`) | Epic & VER | Stories | Scope |
| :--- | :--- | :--- | :--- |
| `exec-foundation` | `EPC-001`, `VER-001` | `STR-001`–`STR-005` | Repo/Next.js/Dockerfile (`libheif`) + `docker-compose.yml`, Drizzle PG pool + env/startup instrumentation, shared `ADR-004` HTTP/pagination/headers/OpenAPI registry, `MediaBlobStore` R2/local adapter + `media_deletion_outbox` schema, emergency revocation CLIs (`homebar-cli.ts`) & `scripts/backup-raw.sh` (`REV-009 D2`). |
| `exec-access` | `EPC-002`, `VER-002` | `STR-006`–`STR-012` | `DOM-001`/`DOM-002` schema + bootstrap, HKDF crypto & `1350s` QR buckets, Google OIDC (`CTR-001`) + out-of-tx avatar handoff, `authenticateRequest` + hybrid rate limits + `Idempotency-Key` + `/openapi.json`, Guest Access & Pairing routes, API Token & two-step User Purge routes, folded Gate/Admin/Displays/Token UIs (`REV-009 D3`). |
| `exec-media` | `EPC-003`, `VER-003` | `STR-013`–`STR-017` | `sharp` (`libheif`) photo pipeline + `max 2` semaphore (`processAndUploadCocktailPhoto`), SSRF-safe `ingestGoogleAvatar`, `media_deletion_outbox` drain + 24h orphan sweeper, gated `/api/v1/media/*` streaming (auth-before-`ETag` 304, display scope-before-404), streaming `.tar.gz` `POST /api/v1/admin/export` + Co-Host Export UI (`REV-009 D5` media/export). |

### Wave 2 — Product Verticals *(3 Parallel Orca Worktrees)*

| Worktree (`--name`) | Epic & VER | Stories | Scope |
| :--- | :--- | :--- | :--- |
| `exec-catalog` | `EPC-004`, `VER-004` | `STR-018`–`STR-024` | `DOM-003`/`DOM-004` schema + `pg_trgm` indexes, live `isMakeable` & brand-search + `CTR-003` in-process projections, `CTR-003` read routes, `CTR-004` Cocktail/Ingredient/Bottle mutation routes + `expectedReviewCount` delete guard, `CTR-004` Photo Gallery routes (out-of-tx upload + `FOR UPDATE` Hero auto-promotion), mobile-first Catalog Viewer (`360px`+), Co-Host Recipe/Photo/Inventory UI (`REV-009 D4` catalog). |
| `exec-reviews` | `EPC-005`, `VER-005` | `STR-025`–`STR-029` | `DOM-005` schema (`ON DELETE RESTRICT` + `review_hides`), 7 typed `CTR-005` in-process projections, Review read/upsert/self-delete routes, Moderation + Retained-Hides + Step-1 guest bulk purge routes, folded Review Form + Moderation Dashboard UI (`REV-009 D4` reviews). |
| `exec-promotion` | `EPC-006`, `VER-006` | `STR-030`–`STR-034` | `DOM-006` schema + `CTR-006` in-process projections for `CMP-005`, Settings/Deck/Zero-Token Preview routes, Display Client offline storage + clock watchdog (`IndexedDB` + Cache API + `60s` QR / `12h` wipe), Display Client slideshow UI (recycled 2-slot DOM, bounded `ObjectURL`s, Pairing screen), Co-Host Promotion Settings & Preview UI (`REV-009 D5` promotion). |

### Wave 3 — Two-Pass Independent Ground-Level Advisory Review

1. **Pass 1 (3 parallel independent review worktrees):**
   - `rev-exec-platform`: `EPC-001`, `EPC-002`, `VER-001`–`VER-002`, `STR-001`–`STR-012` (`REV-010`)
   - `rev-exec-media-promo`: `EPC-003`, `EPC-006`, `VER-003`, `VER-006`, `STR-013`–`STR-017`, `STR-030`–`STR-034` (`REV-011`)
   - `rev-exec-catalog-reviews`: `EPC-004`, `EPC-005`, `VER-004`–`VER-005`, `STR-018`–`STR-029` (`REV-012`)
2. **Parallel Fix Wave** → **Pass 2 Consolidated Ground-Level Review (`REV-013`)** (verifying all `REV-009 D1`–`D5` answered, zero path/signature contradictions across `home-bar-app:`, and zero edits to approved `02-logical/` docs) → promote all 46 `EPC`/`STR`/`VER` entities to `status: ready` → `make validate-strict && make check && make check-diff BASE=main` → PR to `main`.
