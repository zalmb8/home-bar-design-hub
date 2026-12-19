---
id: ADR-001
type: adr
title: "Tech Stack, Hosting Topology, and Data Portability Strategy"
altitude: logical
status: accepted
owner: "@zalmb8"
updated: 2026-12-18
links:
  informed_by: [RFC-001]
---

# ADR-001: Tech Stack, Hosting Topology, and Data Portability Strategy

## Context

**Home Bar** (`SYS-001`) is a private, single-household web application serving **Household Co-Hosts** (`ACT-001`), invited **Bar Guests** (`ACT-002`), unattended **Promotion Mode** displays (`FLW-003`), and programmatic **API Clients** (`ACT-003`, `FLW-005`). Its implementation will live in a **separate code repository** (independent of this design hub repository) that is registered in `.hub/project.yaml` before Wave 2 logical component authoring begins.

To keep logical design streams (`CMP-001`–`CMP-005`) cohesive without introducing a separate frontend-only component or premature microservices, Wave 1 must lock a concrete technology stack, personal-tier hosting topology, and open-format data portability strategy that satisfies `NFR-001` through `NFR-004` simultaneously. In particular, the hosting topology must reconcile two constraints that often conflict on free/hobby cloud tiers:

1. **In-process media upload & transformation (`NFR-002`):** Household uploads up to `10 MB` (JPEG, PNG, WebP, and HEIC/HEIF) must be validated, stripped of metadata, resized into web-optimized derivatives (`<= 150 KB` mobile thumbnails, `<= 600 KB` Promotion Mode display variants), and delivered strictly behind **Guest Access** (`NFR-001`, `ADR-003`).
2. **Always-on Promotion Mode check-ins (`NFR-003`):** Paired TVs and tablets poll at least every `60 seconds` across multi-hour gatherings—or continuously—without tripping serverless database compute-hour cliffs, cold-start stalls, or monthly cost overruns (`NFR-004`).

## Decision Drivers

- **Single-Household Scale:** `< 500` Cocktails, `< 50` concurrent party guests, a handful of Household Co-Hosts, 1–3 paired Promotion Mode displays, and low-volume household **API Client** automation (`NFR-004`).
- **Hard Budget Ceiling (`NFR-004`):** Steady-state hosting cost must stay within **`$0–$15/month`** on standard personal/hobby cloud tiers (excluding optional custom domain registration).
- **Minimal Operational Upkeep (`NFR-004`):** Managed or single-command deployment with automatic HTTPS/TLS and **zero routine server patching** (no self-managed VPS OS updates, reverse-proxy tuning, or manual certificate renewals).
- **Mobile-First Performance (`NFR-002`):** `< 2.0s` Largest Contentful Paint (LCP) on 4G mobile and clean usability at `360px` viewport width, with gated media derivatives (`Cache-Control: private`) and `10 MB` upload support.
- **Unattended Display Stability (`NFR-003`):** Continuous `>= 8 hour` Promotion Mode operation with `<= 60s` freshness lag, zero unbounded browser memory growth, and resilient background **Check-Ins**.
- **First-Class Programmatic JSON API (`ACT-003`, `RFC-001`):** Unified, schema-validated HTTP JSON API (`/api/v1/*`) alongside browser views so Co-Host UI, Catalog Viewer, Promotion Mode, and `API Client`s share one domain model, validation layer, and authorization boundary (`NFR-001`).
- **Open-Format Data Portability (`NFR-004`):** Complete structured export (Cocktails, Recipe Items, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Promotion Mode Settings, Reviews + retained moderation state) and photo/avatar assets in standard open formats without vendor lock-in, explicitly excluding ephemeral secrets and credentials, and handled as private backups.

## Options Considered

1. **Option A — Containerized Full-Stack TypeScript Monolith (Next.js App Router + Drizzle ORM + Managed PostgreSQL on Railway Hobby + Private Cloudflare R2)**
   - **Summary:** Single TypeScript repository deploying one Dockerized Next.js (Node.js 22 LTS, `output: "standalone"`) monolith on Railway Hobby alongside Railway Managed PostgreSQL (over private internal networking) and a private Cloudflare R2 bucket (S3-compatible API).
   - **Pros:**
     - One language, one codebase, one single-command/Git-push deploy serves SSR Catalog Viewer, Co-Host admin UI, Promotion Mode display route, `/api/v1/*` JSON API, and gated media routes on a single origin (simplifying `HttpOnly`, `Secure`, `SameSite=Lax` cookies per `NFR-001`).
     - Standard Node.js container natively handles `10 MB` uploads and fast in-process `sharp` (`libvips`) image transcoding (WebP/AVIF/JPEG, HEIC/HEIF) without serverless payload caps or extra worker queues (`NFR-002`).
     - Always-on lightweight container + co-located PostgreSQL avoids cold starts and scale-to-zero CU-hour cliffs when Promotion Mode polls every `<= 60s` (`NFR-003`).
     - Zero lock-in: standard OCI container + PostgreSQL (`DATABASE_URL`) + S3 API (`S3_*`) migrates directly to Fly.io, Render, or local Docker Compose with no application rewrites (`NFR-004`).
   - **Cons:**
     - Not `$0/month` free—requires the `$5/month` Railway Hobby subscription (which includes `$5` of usage credit).
     - Vertical scaling of a single container is bounded, though vastly exceeds single-household concurrency (`< 50` guests).
   - **Estimated Monthly Cost:** **`$5.00–$8.50/month`**.

2. **Option B — Serverless / Edge Stack (Vercel Hobby + Neon Serverless PostgreSQL + Cloudflare R2)**
   - **Summary:** Deploy Next.js on Vercel Hobby serverless functions with Neon Free Tier PostgreSQL and private Cloudflare R2 storage.
   - **Pros:**
     - `$0/month` baseline when completely idle; zero container configuration; built-in preview deployments and global edge network.
   - **Cons:**
     - **Conflicts with `NFR-002` uploads:** Vercel Serverless Functions impose a `4.5 MB` request body limit, breaking direct `10 MB` photo uploads unless uploads are split into multi-step presigned uploads plus an external async resizing worker; Edge runtimes cannot run native `libvips`/`sharp`.
     - **Conflicts with `NFR-003` check-in cadence:** Continuous `<= 60s` Promotion Mode polling prevents scale-to-zero databases (Neon Free: 100 CU-hours/month) from sleeping, exhausting free compute hours mid-month and pushing PostgreSQL onto a paid tier (`~$19/mo`), breaching `NFR-004`'s `$15/mo` cap.
     - Ephemeral serverless instances require an external store (e.g., Upstash Redis) for reliable IP/token rate limiting (`NFR-001`) and introduce cold-start jitter.
   - **Estimated Monthly Cost:** `$0/month` only if Promotion Mode is rarely used; **`$19–$25/month`** under steady household Promotion Mode use.

3. **Option C — Decoupled Backend + SPA (Python/FastAPI or Go API Container + Separate React/Vite SPA + Managed PostgreSQL + Cloudflare R2)**
   - **Summary:** Run a standalone FastAPI (Python) or Go REST API container on Fly.io or Render paired with a separately built/hosted React SPA frontend, managed PostgreSQL, and Cloudflare R2.
   - **Pros:**
     - Strong API ergonomics (FastAPI auto-generates OpenAPI; Go yields a tiny memory footprint); native container image libraries (`Pillow`/`pillow-heif` or `bimg`) handle `10 MB` uploads easily; clear API/UI decoupling.
   - **Cons:**
     - Two-language toolchain, two build/test pipelines, duplicated validation/DTO types (or extra OpenAPI codegen plumbing), and cross-origin cookie/CORS complexity if hosted on separate origins.
     - A pure client-rendered SPA adds a JS download + API waterfall round-trip before rendering Catalog cards on 4G mobile, making `< 2.0s` LCP (`NFR-002`) harder than SSR unless a second SSR tier is added.
     - Cuts against folding UI and backend into unified vertical component streams (`CMP-001`–`CMP-005`).
   - **Estimated Monthly Cost:** **`$7.00–$14.00/month`** (compute `$5–$7` + managed Postgres `$2–$7` + R2 `$0`).

## Decision

Home Bar adopts **Option A**: a **containerized full-stack TypeScript web monolith** deployed on **Railway Hobby**, backed by **Railway Managed PostgreSQL 16+** and **private Cloudflare R2** object storage.

### 1. Application Runtime & Full-Stack Web/UI Framework

- **Runtime:** **Node.js 22 LTS** running **TypeScript** (`strict` mode) inside a minimal multi-stage OCI container (`node:22-slim` with `libvips` + `libheif` runtime libs for `sharp` HEIC/HEIF decoding per `ADR-003`, allocated `>= 512 MB` RAM).
- **Full-Stack Framework:** **Next.js (App Router, `output: "standalone"`)** with **React 19** and **Tailwind CSS** (mobile-first utility styling targeting `360px`+ viewports with zero horizontal scroll per `NFR-002`).
  - **Catalog Viewer (`CMP-002`) & Co-Host Admin UI (`CMP-001`–`CMP-005`):** Server-rendered via React Server Components (RSC) for minimal client JS bundles and `< 2.0s` 4G mobile LCP (`NFR-002`), hydrated selectively for interactive filters, inventory toggles, photo uploaders, and Review forms.
  - **Promotion Mode Display Client (`CMP-004`):** Dedicated minimal client route inside the same monolith, guarded strictly for **Promotion Display Sessions**, using bounded timer management and explicit image preload/release to maintain flat browser memory over `>= 8 hours` (`NFR-003`). Exact check-in polling and 12-hour offline cache mechanics are governed by `ADR-004`.
  - **Programmatic HTTP JSON API (`/api/v1/*`):** First-class Next.js Route Handlers backed by shared **Zod** request/response schemas and generated OpenAPI 3.1 documentation (`ADR-004`), sharing the exact same service layer, database transactions, and server-side auth/scope middleware as browser routes (`NFR-001`, `ADR-002`).
  - **Global Privacy Controls (`NFR-001`):** Middleware attaches `X-Robots-Tag: noindex, nofollow` to every route and serves a static `robots.txt` disallowing all crawlers.
  - **In-Process Media Processing (`NFR-002`, `ADR-003`):** **`sharp`** (`libvips`) validates and transforms `<= 10 MB` household photo uploads synchronously within the container into WebP/AVIF/JPEG derivatives, without external queue infrastructure.
  - **Single-Origin Cookie & Auth Alignment (`ADR-002`):** Serving HTML pages, `/api/v1/*`, and gated media routes from one origin eliminates cross-origin cookie friction for `HttpOnly`, `Secure`, `SameSite=Lax` Guest Pass, Co-Host, and Promotion Display Sessions, and allows zero-cost in-process sliding-window rate limiting (with optional PostgreSQL persistence per `ADR-002`/`ADR-004`).

### 2. Relational Database Engine & Hosting Tier

- **Engine:** **PostgreSQL 16+**, accessed via **Drizzle ORM** (lightweight TypeScript SQL builder with versioned SQL migrations in-repo and zero heavyweight native query-engine binary overhead).
- **Hosting Tier:** **Railway Managed PostgreSQL** attached to the application project over Railway's private internal network (`*.railway.internal`, `$0` internal egress, zero scale-to-zero CU-hour cliff under `<= 60s` Promotion Mode check-ins).
- **Why PostgreSQL fits Home Bar's domain:**
  - Enforces core domain invariants natively in the database: foreign keys (`Stocked Bottle` → `Canonical Ingredient`, `Recipe Item` → `Cocktail`/`Canonical Ingredient`/optional `Stocked Bottle`), partial unique indexes (e.g., at most one `Hero Photo` per Cocktail; at most one active `Review` per user per Cocktail), and `CHECK` constraints (`1.0–5.0` ratings in `0.5` steps).
  - Supports ACID transactions for atomic **House Code** `Access Epoch` increments (`NFR-001`), last-**Stocked Bottle** deletion reverting a **Canonical Ingredient** to `Out of Stock`, and **Cocktail** hard-delete cascades.
  - Provides built-in `pg_trgm` / `ILIKE` / GIN indexing for fast catalog, spirit, flavor, and brand-name search at `< 500` Cocktails without introducing a separate search engine.
  - Guarantees vendor-neutral portability via standard `pg_dump` SQL exports and trivial migration to any PostgreSQL host (Fly Postgres, Render, Neon, Supabase, or local Docker).

### 3. Private Object / Blob Storage Tier

- **Service:** **Cloudflare R2** configured as a **strictly private bucket** (public `r2.dev` subdomain disabled; zero anonymous bucket policies), accessed via standard S3-compatible API (`@aws-sdk/client-s3`).
- **Stored Assets:** Household-uploaded **Cocktail Photo** stripped WebP derivatives (`cocktails/{cocktail_id}/{photo_id}/{variant}.webp` for `thumb`/`detail`/`display`, discarding raw EXIF-bearing originals at upload per `ADR-003`) and **Home Bar-held** copies of Google **User Profile** avatars (`avatars/{user_id}/{avatar_hash16}.webp`, `NFR-001`, `NFR-002`).
- **`ADR-003` Compatibility:** Standard S3 private bucket semantics support either app-proxied streaming (with `Cache-Control: private` and server-side auth verification on every fetch) or short-lived presigned S3 GET URLs—allowing `ADR-003` to lock the exact gated delivery and derivative pipeline without changing storage providers.
- **Portability:** Because R2 speaks standard S3, migrating to AWS S3, Backblaze B2, or self-hosted MinIO requires only updating `S3_ENDPOINT`, `S3_BUCKET`, and credentials.

### 4. Hosting Topology & Single-Command Deploy Workflow

```mermaid
flowchart LR
    Browser["Bar Guest / Co-Host Browser\n(Mobile-First 360px+)"] -- "HTTPS (Single Origin)" --> App
    TV["Promotion Mode Display\n(TV / Tablet)"] -- "HTTPS <=60s Check-In" --> App
    Client["ACT-003: API Client\n(AI Agent / CLI / Shortcut)"] -- "HTTPS /api/v1/*\nBearer API Token" --> App

    subgraph Railway["Railway Hobby Project (Managed TLS, Zero OS Patching)"]
        App["Home Bar Monolith\nNext.js App Router + Node.js 22\nUI + /api/v1/* + sharp + Auth"]
        DB[("Managed PostgreSQL 16+\nPrivate Internal Network")]
        App <-- "Private Network ($0 egress)" --> DB
    end

    App <-- "S3 API (Private Bucket)" --> R2[("Cloudflare R2\nCocktail Photos & Avatar Copies")]
    App <-- "OIDC / OAuth 2.0" --> Google["EXT-001: Google Identity Provider"]
```

- **Deployment Workflow (`NFR-004`):**
  - Primary deploy: **GitHub push-to-deploy** on `main` (automated CI tests → Railway builds Dockerfile → runs `drizzle-kit migrate` release command → zero-downtime health-checked swap on `/api/health`).
  - Manual / emergency single-command deploy: **`railway up`** (or `railway variables set ...` for instant configuration rollouts).
  - **Deployment Configuration Controls (`NFR-001`):** Sensitive runtime configuration—`COHOST_ALLOWLIST`, Google OAuth client secrets, `APP_SIGNING_SECRET`, and deployment-level emergency kill-switch variables (`COHOST_SESSION_GENERATION` and `API_TOKEN_GENERATION` per `ADR-002`)—lives in Railway project environment variables (never in Git, never editable in-app). Updating an environment variable triggers an automatic managed redeploy with zero server patching.
  - **Portability Fallback:** Because the implementation repository ships a standard `Dockerfile` and `docker-compose.yml` (local dev parity), the entire topology can be re-hosted on Fly.io, Render, or a household server in minutes.

### 5. Itemized Steady-State Monthly Cost Estimate (`NFR-004`)

Estimated for single-household scale (`< 500` Cocktails, ~1,500 photos / `~1.5 GB` media, `< 50` concurrent party guests, 1–2 Promotion Mode displays polling every `60s`):

| Component | Provider & Tier | Expected Usage | Estimated Monthly Cost |
| :--- | :--- | :--- | :--- |
| Platform Subscription | Railway Hobby Plan | Base plan (includes `$5.00` usage credit) | `$5.00` |
| App Compute (Monolith) | Railway Container (Node.js 22) | `~256–512 MB` avg RAM, `< 0.05` avg vCPU | `$2.50–$4.50` *(credit-eligible)* |
| Relational Database | Railway Managed PostgreSQL 16 | `~256 MB` avg RAM, `< 1 GB` SSD, `$0` private egress | `$1.50–$3.00` *(credit-eligible)* |
| **Net Railway Bill** | *Plan fee + usage above `$5.00` credit* | *Combined compute + DB* | **`$5.00–$8.50`** |
| Private Media Storage | Cloudflare R2 (Free Tier) | `~1.5 GB` stored (10 GB free), `< 100k` ops/mo, `$0` egress | `$0.00` |
| Off-Site Encrypted Backup | Cloudflare R2 (Private Backup Prefix) | `~1.5–2.0 GB` rolling snapshots (within 10 GB free tier) | `$0.00` |
| Identity Provider (`EXT-001`) | Google OAuth 2.0 / OIDC | Household Co-Hosts & party guests | `$0.00` |
| TLS / HTTPS Certificates | Railway Managed TLS | Automatic issuance & renewal | `$0.00` |
| **Total Steady-State Cost** | | **Compliance vs. `$0–$15/month` (`NFR-004`)** | **`$5.00–$8.50 / month`** |

*Note: Optional custom domain registration (`~$10–$15/year`) is excluded from the hosting runtime target per `NFR-004` Exceptions.*

### 6. Open-Format Data Portability & Backup Strategy (`NFR-004`)

Home Bar implements a **two-layer portability strategy** so household data is always recoverable in open, vendor-neutral formats without exposing secrets.

#### Application-Level Portable Archive (Primary — `CMP-005` / `CTR-007`)

Triggered on demand by an authenticated **Household Co-Host** (or via operator CLI command in the implementation repo) and streamed as a standard `.tar.gz` (or `.zip`) archive with the following open structure:

```text
home-bar-backup-YYYY-MM-DDTHH-MM-SSZ.tar.gz
├── manifest.json          # Schema version ("home-bar-export/v1"), UTC timestamp, counts, SHA-256 checksums
├── data.json              # UTF-8 structured JSON of all portable domain entities
└── media/
    ├── cocktails/         # Stripped WebP Cocktail Photo derivatives (<cocktail-id>/<photo-id>/<variant>.webp)
    └── avatars/           # Home Bar-held reviewer avatar copies (<user-id>/<avatar-hash16>.webp)
```

- **Included in `data.json` (allowlisted explicit projection — never a blind `SELECT *`):**
  - **Cocktails** (names, descriptions, original household steps/notes, attribution, discovery tags, timestamps) and **Cocktail Photo** metadata (ordering, `Hero Photo` flag, derivative dimensions, relative file paths).
  - **Canonical Ingredients**, **Stocked Bottles** (brand names, notes), **On-Hand Inventory** (`In Stock` / `Out of Stock` flags), and **Recipe Items** (quantities, units, prep notes, required/optional flags, optional pinned Stocked Bottle references).
  - **Promotion Mode Settings** (pin overrides, exclude overrides, and rotation defaults: slide duration and in-slide comment rotation).
  - **Reviews** (`1.0–5.0` star ratings, optional comments, timestamps, `visible`/`hidden` visibility flags, reviewer opaque internal ID, Google display name, relative avatar path) plus retained per-(author, Cocktail) moderation hide records so soft-hide invariants survive restore (`NFR-001`).
- **Media Files:** Archives mirror `ADR-003`'s exact stripped WebP object-storage layout (`media/cocktails/...` and `media/avatars/...`, zero raw EXIF/GPS originals and zero external Google URLs).

#### Database & Object-Store Escape Hatch (Secondary — Operator CLI)

- The implementation repo provides a single-command CLI script (`scripts/backup-raw.sh`) that runs `pg_dump` strictly on the allowlisted non-PII domain tables (`--table=...`, omitting all auth/secret tables) alongside a column-filtered SQL `COPY (SELECT id, google_sub, display_name, avatar_hash16, created_at, updated_at FROM user_profiles)` projection (omitting `verified_email` so `reviews`/`review_hides` foreign keys remain restorable with zero email leakage) and an S3/R2 sync of `media/`, ensuring full recoverability even if the web app is offline.

#### Explicitly Excluded Ephemeral Secrets & Credentials (`NFR-001`, `NFR-004`)

Both export paths **strictly exclude**:

- **House Code** values/hashes and **Access Epoch** internal signing keys
- **Google OAuth** access/refresh/ID tokens and **guest or Co-Host email addresses** (`0` emails in exports)
- Active **Guest Pass** and **Household Co-Host** session records/signing secrets
- Active **Promotion Display Session** credentials/tokens and **Pairing Codes**
- **API Token** secrets, non-reversible hashes, and token credential records

#### Private Backup Handling (`NFR-004`)

- Because exports contain reviewer Google display names and Home Bar-held avatar copies, exports are **private backups** that must be stored with the same care as live data: downloaded only over HTTPS, never placed in public buckets or Git repositories, and encrypted client-side or at rest (e.g., `age` or AES-256-GCM with an offline household passphrase) if replicated to cloud backup storage.
- Restoring an archive into a fresh Home Bar deployment repopulates all recipes, stock, settings, Reviews, moderation states, and photo derivatives cleanly, after which a Co-Host configures deployment env vars, sets a fresh **House Code**, re-pairs displays, and mints fresh **API Tokens**.

### 7. Separate Implementation Repository & `.hub/project.yaml`

- All application source code, `Dockerfile`, `railway.toml`, Drizzle migrations, OpenAPI specs, backup/restore CLI scripts, and automated tests live in a **separate implementation repository** outside this design hub.
- **Pre-Wave-2 Requirement:** Before Phase 1.5 / Wave 2 scaffolding begins, the coordinator registers that implementation repository in `.hub/project.yaml` (mapping a short repo alias such as `home-bar-app` to its Git URL and default branch). Every Wave 2 `CMP` (`CMP-001`–`CMP-005`) and downstream execution entity (`EPC`/`STR`/`VER`) will declare `repos: [<alias>]` per `AGENTS.md`.

## Consequences

- **Positive:**
  - Single-language TypeScript monolith eliminates frontend/backend schema drift, simplifies single-origin `HttpOnly` cookie security (`NFR-001`), and maps cleanly onto vertical Wave 2 streams (`CMP-001`–`CMP-005`).
  - Predictable **`$5.00–$8.50/month`** steady-state hosting cost fits comfortably inside `NFR-004`'s `$0–$15/month` budget with zero serverless payload-limit or scale-to-zero DB surprises from `NFR-002` uploads or `NFR-003` check-ins.
  - Zero routine OS patching via managed Railway deployments, with full container + PostgreSQL + S3 portability if hosting preferences ever change.
  - Two-layer open-format export (`data.json` + media archive and allowlisted SQL dump) guarantees long-term recipe/photo/review ownership while keeping all ephemeral secrets and guest emails out of backups.
- **Negative / Trade-offs:**
  - Incurs a small baseline cost (`~$5/month` minimum) rather than attempting a `$0` free-tier serverless stack, trading free idle hosting for reliable 24/7 Promotion Mode check-ins and `10 MB` native image processing.
  - Single-instance container deployment relies on Railway's rolling-deploy swap (brief sub-second transition during deploys) and is intentionally sized for single-household concurrency (`< 50` guests), not horizontal multi-region scaling.
  - In-process `sharp` resizing during photo uploads transiently spikes container RAM; `CMP-005` and `ADR-003` must bound concurrency (e.g., serialize or cap concurrent upload transforms) within the `512 MB` container budget.
- **Follow-up Actions:**
  - Register the separate implementation repository in `.hub/project.yaml` before Phase 1.5 scaffolding so Wave 2 `CMP`s can declare `repos: [...]`.
  - Add `governed_by: [ADR-001]` to all five Wave 2 logical components:
    - **`CMP-001`** (*Access, Identity & Pairing*) — single-origin auth middleware, PostgreSQL epoch/session/token-hash persistence, and Railway deployment env-var configuration (`COHOST_ALLOWLIST`, `COHOST_SESSION_GENERATION`, `API_TOKEN_GENERATION`).
    - **`CMP-002`** (*Catalog & Inventory*) — Next.js App Router mobile-first SSR Catalog Viewer (`360px`+, `< 2.0s` LCP), Co-Host curation UI, PostgreSQL relational/search queries, and `/api/v1/*` Route Handlers.
    - **`CMP-003`** (*Reviews & Moderation*) — guest Review UI, Co-Host moderation UI, PostgreSQL transactional Review + retained-hide persistence, and `/api/v1/*` Route Handlers.
    - **`CMP-004`** (*Promotion Mode Engine & Display Client*) — unattended display client route inside the monolith backed by always-on compute/PostgreSQL for `<= 60s` check-ins (`NFR-003`).
    - **`CMP-005`** (*Gated Media & Portable Export*) — bounded-concurrency `sharp` image pipeline on Node.js 22, private Cloudflare R2 S3 integration (`ADR-003`), and the versioned open-format portable export bundle (`CTR-007`) + raw SQL backup script.
  - Coordinate cross-ADR boundaries during Wave 1 reconciliation: `ADR-002` (single-origin cookies, Postgres session/token tables, env-var kill switches), `ADR-003` (Node.js `sharp` + private R2 S3 integration), and `ADR-004` (Next.js `/api/v1/*` Route Handlers, Zod/OpenAPI conventions, Promotion Mode check-in polling).
