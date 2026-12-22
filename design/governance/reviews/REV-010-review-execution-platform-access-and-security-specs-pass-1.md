---
id: REV-010
type: rev
title: "Review Execution Platform, Access, and Security Specs Pass 1"
altitude: execution
status: resolved
verdict: changes_requested
owner: "@zalmb8"
updated: 2026-12-21
links:
  affects: [EPC-001, EPC-002, VER-001, VER-002, STR-001, STR-002, STR-003, STR-004, STR-005, STR-006, STR-007, STR-008, STR-009, STR-010, STR-011, STR-012]
---

# REV-010: Review Execution Platform, Access, and Security Specs Pass 1

## Review Summary
Pass 1 audited `EPC-001`, `EPC-002`, `VER-001`, `VER-002`, and `STR-001`–`STR-012` against `ADR-001`–`ADR-004`, `CTR-001`, `CTR-002`, `DOM-001`, `DOM-002`, `docs/execution-design-plan.md`, and the shared imports used by `STR-013`–`STR-034`.

The security rules themselves are faithful to the approved designs: route-aware cookie precedence, `COALESCE(last_check_in_at, created_at) > 30d`, `401 DISPLAY_SESSION_*` before `403 FORBIDDEN_SCOPE`, `400 BAD_REQUEST` `csrf_origin_mismatch`, the three API Token hard bans, zero CLI token minting, `1350s` QR buckets, the two-step purge guard, and Bearer-only `tok401:<ip>` counting. Every `STR` has all seven required sections. `isAllowlistedCoHost` and the `mintRollingQrTokensForDeck` return fields match their consumers.

The specs are not yet executable as written. The container image cannot build, story order requires files that later stories create, shared signatures disagree with sibling consumers, and several verification commands find no tests or pass for the wrong reason.

## Blockers (Must Fix)
- **[B1] The specified container image cannot build `sharp` or run `pg_dump` against PostgreSQL 16 (`STR-001` §5, `STR-005`, `VER-001` `T1`, `T16`):**
  - `node:22-slim` is currently Debian bookworm, which packages `libvips` `8.14.1`. `STR-001` forces a system build with `SHARP_FORCE_GLOBAL_LIBVIPS=1` but does not pin `sharp`. `sharp@0.35.6` (current) requires `libvips >=8.18.8`, and even `0.33.5` requires `>=8.15.3`.
  - Bookworm's `postgresql-client` is version 15. `pg_dump` refuses a server with a newer major version, so `backup-raw.sh` fails inside the container against PostgreSQL 16.
  - **Fix:** Pin the Debian release, the `sharp` version, and a `libvips` that satisfies it (for example, built from source with `libheif` and `libde265`). List the source-build dependencies (`node-addon-api`, `node-gyp`). Install a PostgreSQL client `>= 16` from the PGDG repository, or state that `backup-raw.sh` runs only outside the image and stop packaging it.

- **[B2] Story order is not executable: earlier stories need files that later stories create (`EPC-001`, `EPC-002`, `STR-001`, `STR-002`, `STR-006`–`STR-011`, `VER-001`, `VER-002`):**
  - **`STR-001` needs `STR-004` and `STR-005`:** its `build` script bundles `scripts/homebar-cli.ts`, its acceptance criteria require `dist/scripts/homebar-cli.js`, and its `Dockerfile` copies `scripts/backup-raw.sh` and `drizzle/`.
  - **`STR-002` needs `STR-004`:** `src/db/schema/index.ts` exports `./media-outbox`, but `STR-004` depends on `STR-002`.
  - **`STR-006` and `STR-007` form a cycle:** `bootstrap.ts` generates and encrypts the House Code via `crypto.ts` (`STR-007`), while `STR-007` depends on `STR-006`. `STR-007` also takes an `AuthContext`, which `STR-009` defines.
  - **`EPC-001` exit needs `EPC-002`:** `VER-001` `T18` invokes the `GuestAccessPolicy` bootstrap, but the pre-`EPC-002` note supplies only fixture DDL.
  - **`EPC-002` needs sibling modules it does not list as prerequisites:** `STR-008` imports `ingestGoogleAvatar` (`STR-014`) and `enqueueMediaDeletions` / `triggerOutboxDrain` (`STR-015`); `STR-010` imports `cocktailExists` (`STR-019`); `STR-011` imports `getUserReviewAndHideCounts` (`STR-026`). "Typed doubles" do not make `npm run typecheck` or `npm run build` pass, and no story owns stub modules. `STR-004` (`media_deletion_outbox`, needed by `T9` and `T23`) is also missing from the prerequisites.
  - **`VER-002` calls routes other epics own:** `T12`–`T16` use `/api/v1/media/*`, `/api/v1/promotion/deck`, and `/reviews/me`.
  - **Fix:** Give each file one owning story and list dependencies by story, not epic. Create minimal CLI, backup, and schema-barrel files in the story that first needs them. Move `bootstrap.ts` into or after `STR-007`, and define `AuthContext` in a types module that lands first. Add `STR-004`, `STR-014`, `STR-015`, `STR-019`, and `STR-026` as explicit prerequisites where imported. Run `T18` after the bootstrap story, and use test-only routes for the `VER-002` middleware cases, leaving real cross-epic routes to a final integration run.

- **[B3] `authenticateRequest` has no complete return contract, and its consumers already disagree (`STR-009`, `STR-007`, `STR-010`, `STR-012`; consumers `STR-016`, `STR-017`, `STR-020`–`STR-022`, `STR-027`, `STR-028`):**
  - **No declared return type:** `STR-009` queues `clearCookie(...)` but never says how a successful result carries `Set-Cookie`. `STR-027` and `STR-028` read `auth.setCookieHeaders`. `AuthContext` also omits the session ID needed by logout and the Guest Pass expiry needed by `GET /api/v1/auth/session` (`STR-010` §2).
  - **Rate-limit field:** `STR-009`, `STR-020`, `STR-021`, and `STR-022` use `auth.rateLimitHeaders`; `STR-027` and `STR-028` use `auth.rateLimit`.
  - **Hard-ban field:** `STR-009`, `STR-011`, `STR-027`, and `STR-031` use `apiTokenHardBanReason`; `CTR-002` and `STR-017` use `hardBanReason`. An unrecognized field loses the intended `details.reason`.
  - **Tablet fall-through:** `STR-009` allows `BAR_GUEST_AUTH_LOCKED` to fall through to `hb_display` only when `allowDisplayFallbackOnLockedGuest === true`. `STR-016`'s `MEDIA_ROUTE_POLICY` never sets it, so the tablet loses media after House Code rotation (`NFR-003`, `REV-009 [G1]`).
  - **Browser rate limits are not enforced:** Step 3 Path B never applies `routePolicy.rateLimitBucket`, so a Co-Host's `photo_upload` limit (`10/min`, keyed by `userProfileId`) has no effect. `STR-017` also needs to check the `admin_export` quota without consuming it, and `STR-009` exposes no such operation.
  - **Server Components cannot call it:** `STR-012` pages (and `STR-023`, `STR-029`, `STR-033`, `STR-034`) have no `Request` object and cannot set cookies or return a `303` `Response` during render.
  - **Fix:** Publish the exact TypeScript types for `RoutePolicy`, `AuthContext`, and the result (including `setCookieHeaders`, rate-limit metadata, session ID, and Guest Pass expiry). Adopt `CTR-002`'s `hardBanReason`. Derive the locked-guest fall-through from `DISPLAY_SESSION` being in `allowedPrincipals`, which removes the extra flag. Enforce buckets for browser principals with a defined key, and export `peek` and `consume`. Add a page adapter with a stated way to clear stale cookies.

- **[B4] Shared storage, error, and helper signatures contradict their consumers (`STR-003`, `STR-004`, `STR-007`, `STR-009`, `STR-010`, `VER-001` `T7`):**
  - **`MediaBlobStore.put`:** `STR-004` defines `put({ key, body, contentType })`; `STR-013` and `STR-014` call `put(key, body, "image/webp")`.
  - **`AppError`:** `STR-003` never defines the constructor, while `STR-007` calls `AppError(403, "PROMOTION_DISPLAY_REQUIRED")`. `STR-013` and `STR-022` throw `ValidationError`, `NotFoundError`, `PayloadTooLargeError`, `UnsupportedMediaTypeError`, and `ServiceUnavailableError`, which `STR-003` does not name.
  - **Helpers:** `STR-003` uses both `csrfOriginMismatchError()` and `csrfOriginMismatch()`. `VER-001` `T7` calls `conflict(...)`, which is not in the helper list. `STR-009` uses `clearCookie`, while `STR-003` exports `serializeClearCookie`.
  - **Validation issues:** `STR-003` and `STR-027` use `{ path, code, message }`; `STR-010` and `STR-013` use `{ field, ... }`.
  - **Idempotency:** `STR-021` imports `withIdempotencyKey`, which `STR-009` never names or gives a signature.
  - **Fix:** Write the exact exports and signatures once in `STR-003`, `STR-004`, and `STR-009`, then align every caller.

- **[B5] Test discovery settings skip required suites (`STR-001` §7, `VER-002`; also `VER-003`–`VER-005`):**
  - `playwright.config.ts` matches only `**/*.e2e.spec.ts`. `VER-002`'s `tests/access/access-ui.spec.ts` does not match, so `T25` and `T26` never run. `catalog-ui.spec.ts`, `reviews-ui.spec.ts`, and `export-ui.spec.ts` have the same problem.
  - The Vitest `integration` project matches only `*.integration.test.ts`. `VER-003` runs `outbox-and-orphan-sweeper.test.ts` and `portable-export.test.ts` through `test:integration`, which will not find them.
  - `VER-002` `T6` and `T7` need PostgreSQL but live in `crypto-projections.unit.test.ts`, outside the serialized integration project.
  - **Fix:** Set `testMatch` to `**/*.spec.ts`, choose one integration filename rule, and rename the affected files in the `VER`s and `STR`s that cite them.

- **[B6] The documented raw-backup restore command fails (`STR-005` §2, `VER-001` `T17`):**
  - `sql/restore.sql` includes its files with `\i 01-user-profiles.sql`. `psql` resolves `\i` from the current directory, so `psql -f sql/restore.sql` run from the archive root looks for `./01-user-profiles.sql` and stops. This breaks the `REV-009 D2` restore path.
  - **Fix:** Use `\ir`, which resolves relative to the script, and have `T17` run the exact documented command from the archive root.

## Gaps & Inconsistencies
- **[G1] Environment names and types differ between producer and consumers (`STR-001`, `STR-002`, `STR-007`–`STR-011`):**
  - `STR-002` defines `TRUSTED_PROXY_IP_HEADER`; `STR-009` reads `env.TRUSTED_PROXY_HEADER`. `STR-002` exposes `cohostAllowlist`; `STR-007`, `STR-008`, `STR-009`, and `STR-011` read `env.COHOST_ALLOWLIST`. `STR-002` exports `getEnv()`, while consumers use an undeclared `env`.
  - `SKIP_STARTUP_CHECKS` is a `"true" | "false"` string but is compared with `=== true`. `ALLOW_LOCAL_MEDIA_IN_PROD` is used without being a schema field or appearing in `STR-001`'s `.env.example` list.
  - The proxy header is optional in production, yet `STR-009` forbids the peer-IP fallback there, leaving every `<ip>` bucket without a key. Require it in production, and define how a multi-hop `X-Forwarded-For` value is parsed.

- **[G2] Startup and deployment wiring has no clear owner (`STR-001`, `STR-002`, `STR-006`; `STR-015`):**
  - `STR-002` says the bootstrap hooks run "once wired by `EPC-002`", while `STR-006` puts that wiring out of scope and assigns it to `STR-002`. `STR-006` also omits `src/db/schema/index.ts` from its targets.
  - The two disagree on whether a failed `reconcileApiTokenGeneration` may stop boot.
  - No in-scope story starts `STR-015`'s `startOutboxRetrySweeper` or schedules `reconcileOrphanMediaBlobs`, so failed deletions would wait for the next trigger.
  - `ADR-001` requires a `railway.toml` and a `drizzle-kit migrate` release command. No story in `EPC-001` owns either, and `drizzle-kit` is a dev dependency absent from the runner image. Boot then fails on missing tables.
  - **Fix:** Name one story for each hook, sweeper, and migration step, and include a migration runner in the image.

- **[G3] Module-level database setup can break `next build` (`STR-002` §2, `STR-001`):** `src/db/index.ts` exports `db` built from validated env values. `next build` imports route modules, so a build without runtime secrets would throw. Specify lazy pool creation that keeps the `DbClient` / `DbTransaction` / `DbExecutor` types, and have `VER-001` build with no runtime env set.

- **[G4] The "32-character" code alphabet has 31 characters (`STR-006`, `STR-007`, `VER-002` `T2`):** `23456789ABCDEFGHJKMNPQRSTUVWXYZ` contains 8 digits and 23 letters. An implementer who trusts "32" and uses `byte & 31` or `randomInt(32)` will sometimes emit `undefined`; `byte % 31` is biased. Specify `crypto.randomInt(alphabet.length)` and correct the count to 31 (about `39.6` bits). `ADR-002`, `DOM-002`, `CTR-002`, and `CMP-001` carry the same wording, so raise that correction separately rather than editing them in place.

- **[G5] Long Co-Host names can make rotation and pairing fail (`STR-006`, `STR-010`):** `display_name` allows 120 characters, but `rotated_by_label` and `paired_by_label` allow 80. `STR-010` does not say how the labels are derived. Define the source for browser and API Token actors, and truncate to 80 code points before writing.

- **[G6] `Idempotency-Key` handling is not safe under concurrency (`STR-009` §2, `STR-010`):**
  - The flow is look up, execute, then insert. Two simultaneous requests with one key can both execute, for example rotating the House Code twice.
  - An expired but unpruned row is ignored by the lookup but still conflicts with the later insert.
  - The fingerprint hashes `rawBody`, while `STR-022` needs normalized metadata plus the file hash.
  - **Fix:** Serialize by actor and key (for example, with a transaction-level advisory lock), replace expired rows on insert, accept a caller-supplied fingerprint, and add a concurrent-replay case to `VER-002` `T16`.

- **[G7] Raw backup consistency and leak checks are incomplete (`STR-005`, `VER-001` `T16`):**
  - The two `COPY` exports and `pg_dump` use separate snapshots. A profile or Review added between them can produce an archive that fails its foreign keys on restore. Export one snapshot from a `REPEATABLE READ` transaction and pass it to `pg_dump --snapshot`.
  - The self-check searches for `verified_email` and excluded table names, not email addresses. It can also reject a valid backup when a Review comment contains one of those words. Check `COPY` headers and table names structurally, and state how email-like text in user-written fields is treated.

- **[G8] `VER-001` probes can pass without testing the requirement (`VER-001`):**
  - **3a:** it imports `./.next/standalone/server.js`, but the image places that file at `/app/server.js`. The resulting module-not-found error satisfies "expect non-zero". Run the image's default command and assert on the reported variable names.
  - **3b:** it checks only `sharp.format.heif?.input?.buffer`, which shows that the HEIF loader exists, not that HEVC decoding works. Decode a real HEIC fixture, as `T1` requires.
  - **Step 2:** it sets only database and media variables, while `parseEnv` also requires `APP_ORIGIN`, `APP_SIGNING_SECRET`, and the Google credentials. Define a test env.
  - No command or file covers `T6` at `360px` or the `512 MB` memory check. The note labels `T16`–`T18` as including CLI cases, which are `T14`–`T15`.

- **[G9] `VER-002` commands and coverage do not fully close `REV-009 D3` (`VER-002`):**
  - **Commands:** `TEST_DATABASE_URL` is never defined. Step 1 starts the development `postgres` service without `--wait` instead of `postgres_test`. Playwright has no app start command, project selection, required app env, or method for creating a Co-Host session.
  - **Missing cases:** `hb_identity` absolute and `7d` idle expiry; `GUEST_PASS_EXPIRED` and `API_TOKEN_EXPIRED`; `pair_create`, `pair_approve`, `pairing_claim`, `api_read`, `api_mutation`, and `photo_upload` limits with `X-RateLimit-*` headers; pairing expiry with handoff wipe; `GET /api/v1/auth/session` null fields; logout; idle-expired display revocation; and API Tokens sent by query parameter or cookie.

- **[G10] OpenAPI output can omit routes silently (`STR-003`, `STR-011` §3, `VER-002` `T24`):** Routes register themselves when their modules load, but `openapi.json/route.ts` is specified to use only the registry. Without an explicit manifest that imports every registration, the document depends on which routes have already loaded. Add the manifest, name its owner, and have `T24` compare documented paths with the expected list.

- **[G11] The error taxonomy count and error headers are wrong (`STR-003`, `EPC-001`, `VER-001` `T7`):**
  - The specs say 31 codes, but the list in `STR-003` contains 34. A test asserting 31 would fail or drop valid codes.
  - `toErrorResponse` omits `Vary: Authorization, Cookie`, which `CTR-002` requires on every `/api/v1/*` response and `VER-002` asserts.

- **[G12] `STR-010` and `STR-011` are marked parallel but edit the same file (`EPC-002`, `STR-010`, `STR-011`):** `STR-011` "extends `STR-010`'s service module" (`services.ts`). `STR-010` also has 14 target files, well beyond the `1–3` file/module size in `REV-009 D1`. Split `STR-010` into entry/House Code/Invite and Display Pairing stories, and give API Token and purge logic their own service file.

- **[G13] The Gate and sign-in error states are incomplete (`STR-008`, `STR-009`, `STR-012`; `STR-023`):**
  - `STR-008` can send `authError=failed`, which `STR-012` does not handle. It can also return a signed-in guest to a catalog page with `authError`, which `STR-023` does not mention.
  - `STR-009` limits `allowLockedBarGuest` strictly to three API routes, but `/gate` must also accept `BAR_GUEST_AUTH_LOCKED`. Without it, the `401` redirects `/gate` to itself.
  - A browser holding only an active `hb_display` gets `403 FORBIDDEN_SCOPE` on `/gate` under Step 3.4. Define what that page renders.

## Suggestions (Non-Blocking)
- **[S1] Align the invite and QR failure threshold (`STR-009`, `STR-010`, `VER-002` `T17`):** `STR-010` returns `429` as soon as the 30th failure sets the block, while `T17` expects it on the 31st request.
- **[S2] Encode nested return paths (`STR-012`):** In `/auth/google/start?returnTo=/admin/displays/pair?code=...`, encode the `returnTo` value.
- **[S3] Use the shared UTC formatter for QR timestamps (`STR-007`):** `toISOString()` includes milliseconds, but the spec promises `YYYY-MM-DDTHH:MM:SSZ`. Use `toIsoUtcSeconds` for `issuedAt` and `expiresAt`.
- **[S4] Correct one ownership reference (`STR-009`):** The global `src/middleware.ts` belongs to `STR-002`, not `STR-003`.
- **[S5] List the missing scaffold files (`STR-001`):** Add the PostCSS and ESLint config files to the targets.
- **[S6] Reserve migration numbers by merge order (`STR-006`, `STR-018`, `STR-025`, `STR-030`):** The planned names skip `0002`, and parallel branches will conflict in Drizzle's migration journal. Regenerate each migration when it merges instead of fixing its number in advance.

## Resolution Log
| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Fixed | Pinned `node:22-trixie-slim`, `sharp@0.33.5`, Trixie `libvips`/`libheif`/`libde265`, build deps, and `postgresql-client` (>= 16) in `STR-001`. |
| B2 | Fixed | Resolved all file ownership and story-order cycles (`types.ts` in `STR-006`, `bootstrap.ts` in `STR-007`, stubs in `STR-001`, explicit story-level prerequisites, `VER-002` test-only routes). |
| B3 | Fixed | Published full `AuthContext`, `RoutePolicy`, `AuthResult`, `authenticatePage`, `hardBanReason`, `auth.rateLimitHeaders`, `auth.setCookieHeaders`, derived locked-guest fallback, browser `photo_upload` limits, and `peekLruQuota`/`consumeLruQuota`. |
| B4 | Fixed | Locked `MediaBlobStore.put({ key, body, contentType })`, `AppError` constructor + subclasses + `csrfOriginMismatchError`/`conflict`, `{ field, code, message }`, `serializeClearCookie`, and `withIdempotencyKey`/`lookupIdempotencyKey`. |
| B5 | Fixed | Aligned Playwright `**/*.e2e.spec.ts` and Vitest `*.integration.test.ts` patterns and moved DB-backed `VER-002` `T6`/`T7` into integration suites. |
| B6 | Fixed | Switched `sql/restore.sql` to `\ir` and verified exact archive-root restore command in `VER-001` `T17`. |
| G1 | Fixed | Standardized `getEnv()`, `TRUSTED_PROXY_IP_HEADER` (required in prod with rightmost-hop XFF parsing), `COHOST_ALLOWLIST`, `ALLOW_LOCAL_MEDIA_IN_PROD`, and boolean `SKIP_STARTUP_CHECKS`. |
| G2 | Fixed | Assigned `bootstrap.ts` hook registration (`STR-007`), sweeper hooks (`STR-015`), `railway.toml`, and `scripts/migrate.ts` (`STR-001`). |
| G3 | Fixed | Made `src/db/index.ts` lazy (`getDb()` + lazy `db` Proxy) and added env-free `next build` check to `VER-001`. |
| G4 | Fixed | Corrected alphabet count to 31 chars (~39.6 bits) using `crypto.randomInt(ALPHABET.length)` in `STR-006`/`STR-007`/`VER-002`. |
| G5 | Fixed | Specified `rotated_by_label` / `paired_by_label` derivation and 80-code-point truncation in `STR-006`/`STR-010`. |
| G6 | Fixed | Serialized `withIdempotencyKey` with transaction advisory lock, expired-row replacement, caller `requestFingerprint`, `lookupIdempotencyKey` pre-check, and concurrent-replay test in `VER-002` `T16`. |
| G7 | Fixed | Used single `REPEATABLE READ` exported snapshot (`pg_dump --snapshot`) and structural `COPY`/table leak checks in `STR-005`/`VER-001`. |
| G8 | Fixed | Fixed `VER-001` probes (`/app/server.js` default CMD, real HEIC decode fixture, full test env, `360px` & `512 MB` checks). |
| G9 | Fixed | Added `postgres_test`, `TEST_DATABASE_URL`, Playwright `webServer`, and all missing cases (`T27`–`T35`) to `VER-002`. |
| G10 | Fixed | Added explicit `src/lib/openapi/manifest.ts` imported by `STR-011` and verified complete path coverage in `VER-002` `T24`. |
| G11 | Fixed | Corrected error count to `34` and added `Vary: Authorization, Cookie` to `toErrorResponse` in `STR-003`. |
| G12 | Fixed | Split `STR-010` (`access-service.ts`) and `STR-011` (`token-purge-service.ts`) so they never edit the same service file. |
| G13 | Fixed | Handled `authError=failed`, `/gate` `BAR_GUEST_AUTH_LOCKED`, and sole `hb_display` notice in `STR-008`/`STR-009`/`STR-012`. |
| S1 | Fixed | Aligned `429` threshold to 31st request (`> 30` failures) across `STR-009`/`STR-010`/`VER-002`. |
| S2 | Fixed | URL-encoded nested `returnTo` query parameter in `STR-012`. |
| S3 | Fixed | Used `toIsoUtcSeconds` for QR timestamps in `STR-007`. |
| S4 | Fixed | Corrected global `src/middleware.ts` owner reference to `STR-002` in `STR-009`. |
| S5 | Fixed | Added `postcss.config.mjs` and `eslint.config.mjs` to `STR-001`. |
| S6 | Fixed | Replaced hardcoded migration numbers with merge-order Drizzle Kit generation across schema stories. |
| REV-009 D1 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
| REV-009 D2 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
| REV-009 D3 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
