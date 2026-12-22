---
id: REV-013
type: rev
title: "Review Ground-Level Execution Design Pass 2"
altitude: execution
status: resolved
verdict: approved
owner: "@zalmb8"
updated: 2026-12-21
links:
  affects: [EPC-001, EPC-002, EPC-003, EPC-004, EPC-005, EPC-006, VER-001, VER-002, VER-003, VER-004, VER-005, VER-006, STR-001, STR-002, STR-003, STR-004, STR-005, STR-006, STR-007, STR-008, STR-009, STR-010, STR-011, STR-012, STR-013, STR-014, STR-015, STR-016, STR-017, STR-018, STR-019, STR-020, STR-021, STR-022, STR-023, STR-024, STR-025, STR-026, STR-027, STR-028, STR-029, STR-030, STR-031, STR-032, STR-033, STR-034]
---

# REV-013: Review Ground-Level Execution Design Pass 2

## Review Summary
- **Pass 2, consolidated (Resolved & Approved).** This pass covers all 46 execution entities, every blocker and gap from `REV-010`–`REV-012`, the cross-epic seams, and `REV-009` `D1`–`D5`.
- Of the 50 Pass 1 blockers and gaps, 39 were already fixed on arrival and the remaining 11 surfaced 4 small blockers (`[B1]`–`[B4]`) and 5 small gaps (`[G1]`–`[G5]`). All 4 blockers, all 5 gaps, and 7 high-value suggestions (`[S1]`, `[S2]`, `[S5]`, `[S7]`–`[S10]`) have now been fixed across the affected specs, closing `REV-009 D1`–`D5` and clearing all 46 execution entities (`EPC-001`–`006`, `VER-001`–`006`, `STR-001`–`034`) for `status: ready`.
- This is a document review. No application code exists yet to run. `docker`, `pg_dump`, and `psql` were not available during review, so `[B1]` rests on published reports of PG 17 `pg_dump` emitting `SET transaction_timeout` into PG 16, and `[B3]` was verified with Node.js.

## Blockers (Must Fix)
- **[B1] The packaged backup is likely to fail its own restore into PostgreSQL 16 (`STR-001` §5, `STR-005`, `EPC-001`, `VER-001` `T16`–`T17`):**
  - Debian Trixie's `postgresql-client` is version 17. Its `pg_dump` writes `SET transaction_timeout = 0;`, a setting PostgreSQL 16 does not have. [Liquibase documents the resulting error](https://support.liquibase.com/hc/en-us/articles/43256993525147-pg-restore-error-unrecognized-configuration-parameter-transaction-timeout). `restore.sql` runs with `ON_ERROR_STOP=1`, so the whole restore stops.
  - `VER-001` can miss this, because `T16`–`T17` use the host's client and step 4c accepts any version from 16 up.
  - **Fix:** in `STR-001` §5, install `postgresql-client-16` from the PostgreSQL apt repository (PGDG), and replace each `>= 16` client statement in `STR-001` and `EPC-001` with "major version 16". In `STR-005`, make the preflight require the same major version as the server. In `VER-001`, require host client 16, change the step 4c pattern to `' 16\.'`, and run one `T16`–`T17` round trip with the image's own `backup-raw.sh`.
- **[B2] Five route stories call a header helper with the wrong type, so `npm run typecheck` fails (`STR-003`, `STR-006`, `STR-009`; callers `STR-020`, `STR-021`, `STR-022`, `STR-027`, `STR-028`):**
  - The callers use `buildApiJsonHeaders(requestId, auth.rateLimitHeaders)`. `STR-006` types that value as `Record<string, string>`, while `STR-003` expects `RateLimitHeaderMeta` (`limit`, `remaining`, `resetEpochSeconds`).
  - The reset field also has three names: `resetEpochSeconds` (`STR-003`), `resetUnixSeconds` (`STR-009`), and `resetUnix` (`STR-017`).
  - **Fix:** in `STR-003`, change the rate-limit parameter of `buildApiJsonHeaders`, `buildConditionalJsonHeaders`, and `buildGatedMediaHeaders` to `rateLimitHeaders?: Readonly<Record<string, string>>`, copied as given. Keep `RateLimitHeaderMeta` only for `applyRateLimitHeaders`. Use `resetUnixSeconds` in all three stories. In `STR-009`, state that `rateLimitHeaders` is `{}` when no quota applies. The five callers then need no change.
- **[B3] Four harnesses export an environment that the app rejects (`VER-003`, `VER-004`, `VER-005`, `VER-006`; rule in `STR-002` §1):**
  - `APP_SIGNING_SECRET="test-only-signing-secret-0123456789abcdef"` is not hexadecimal and decodes to 30 bytes as base64 or base64url. `STR-002` requires at least 32, so any suite that calls `getEnv()` throws, and the `VER-003` step 6 container does not boot.
  - `VER-004` and `VER-005` also run `export DATABASE_URL="$TEST_DATABASE_URL"` without defining `TEST_DATABASE_URL`. The URL is empty, and `STR-001`'s web server is told to fail when it is unset.
  - **Fix:** in all four files, use the 64-character hexadecimal secret from `VER-001` and `VER-002`. In `VER-004` and `VER-005`, add `export TEST_DATABASE_URL="postgres://homebar:homebar@127.0.0.1:5433/homebar_test"` before the `DATABASE_URL` line. Add `APP_ENV=test` to all four.
- **[B4] Playwright's server and its tests use different settings, so Co-Host UI cases cannot pass (`STR-001` §8 vs. `VER-003` `T26`, `VER-004` `T28`–`T30`, `VER-005` `T22`–`T24`, `VER-006` `T24`–`T25`):**
  - `STR-001` fixes `COHOST_ALLOWLIST=cohost@example.com`. `VER-003`–`VER-006` export `cohost@example.test`, so a seeded Co-Host with that address gets `403 FORBIDDEN_COHOST_REQUIRED`.
  - The server also has its own signing secret and temporary `LOCAL_MEDIA_DIR`. A test process cannot sign a Guest Pass the server accepts, or seed photo files where the server reads them.
  - **Fix:** in `STR-001` §8, make `webServer.env` pass through `APP_SIGNING_SECRET`, `COHOST_ALLOWLIST`, `LOCAL_MEDIA_DIR`, `COHOST_SESSION_GENERATION`, and `API_TOKEN_GENERATION` from `process.env`, and fail if one of the first three is unset. In `VER-003`–`VER-006`, use `cohost@example.com` and export an absolute `LOCAL_MEDIA_DIR="$(mktemp -d)"`. In `VER-001`, add the missing `COHOST_ALLOWLIST` export.

## Gaps & Inconsistencies
- **[G1] `POST /api/v1/cocktails` cannot build its response inside the idempotency transaction (`STR-020` §4, `STR-021` §2, `STR-009` §2):** `withIdempotencyKey` needs `execute(tx)` to return the response body before commit so it can store it. `STR-021` builds that body "after commit" with `getCocktailDetail`, which has no `tx` parameter. Called inside `execute`, it would not see the new Cocktail and would return `null`.
  - **Fix:** in `STR-020`, change the signature to `getCocktailDetail(cocktailId, opts, txOrDb: DbExecutor = db)` and pass the executor to every nested read. In `STR-021`, replace "After commit, return" with "Inside the same transaction, build the body with `getCocktailDetail(cocktailId, opts, tx)`; send it after commit".
- **[G2] Some Co-Host routes omit `isCoHostOnly: true` (`STR-010` §3–4, `STR-011` §2, `STR-022` §1):** `STR-009` returns `403 FORBIDDEN_COHOST_REQUIRED` only when that flag is set. Without it, a locked Google guest gets a `401`, and no code is defined for a Guest Pass holder. `STR-022` promises the `403` but never names the flag.
  - **Fix:** add `isCoHostOnly: true` to the Step 2 purge policy in `STR-011`, to all four routes in `STR-022`, and to these `STR-010` routes: House Code read and rotate, invite links, pairing approval, and display list, revoke, and revoke-all.
- **[G3] Two host commands need a HEIC decoder that the specs say hosts may lack (`VER-001` `T5`, `VER-003` step 2, `STR-013`):** `VER-001 T5` expects `libheif: "ok"` from a suite run on the host. `VER-003` step 2 runs the whole photo suite, including `T1`, while requiring zero failures and zero skips. Prebuilt `sharp` has no HEIC decoder.
  - **Fix:** in `VER-001`, stub the cached probe result in `T5`; step 4d already proves the real value in the container. In `VER-003`, move the HEIC part of `T1` to `tests/media/heic-decode.test.ts`, run it only in step 5, and exclude it from the host unit command. Give `STR-013` the same command.
- **[G4] Two `VER-002` cases contradict the behavior they test (`VER-002` `T15`, `T25`):**
  - `T15(a)` accepts `401 AUTH_REQUIRED` for a removed Co-Host without a Guest Pass. `STR-009` and `VER-002 T35` require `403 FORBIDDEN_COHOST_REQUIRED` on a Co-Host-only route. **Fix:** delete the `401` alternative and name a Co-Host-only route.
  - `T25` submits a valid House Code from an address that has just been locked out. `STR-010` checks the lockout first, for 15 minutes, so the valid code also gets `429`. **Fix:** delete the `hc:<ip>` rows from `rate_limit_buckets` before the valid attempt.
- **[G5] `ServiceUnavailableError` cannot carry the details its callers specify (`STR-003` §1, `STR-013` §4, `STR-017` §2):** the constructor is `(message?, retryAfterSeconds?)`. `STR-013` throws it with `details.reason: "image_pipeline_busy"`, and `STR-017` needs `"export_already_in_progress"`.
  - **Fix:** in `STR-003`, change it to `ServiceUnavailableError(message?, retryAfterSeconds?, details?)`.

## Suggestions (Non-Blocking)
- **[S1]** `STR-002` and `STR-013` both define `assertLibheifAvailable()`. Keep the `STR-002` version and have `STR-013` import it.
- **[S2]** `VER-006` says the web server waits on `/api/health`. `STR-001` correctly uses `/robots.txt`, because health returns `503` on hosts without HEIC support. Correct the `VER-006` sentence.
- **[S3]** `STR-015` reads `user_profiles` directly, although `CMP-005` says it does not read sibling tables. Move that locked read into a small `STR-007` helper.
- **[S4]** Reuse `STR-012`'s `tests/support/sessions.ts` in `VER-003` and `VER-006` instead of separate seeding helpers.
- **[S5]** `VER-004 T17` needs the Review write service from `STR-027`. Add it to the harness prerequisites.
- **[S6]** Put the `STR-030` constants used by `STR-032`–`STR-034` in a file with no server imports, since client code uses them.
- **[S7]** Have the `VER-003` export cases use a new Co-Host per case, so the `2 / 15m` quota does not carry over.
- **[S8]** `STR-011` Out of Scope names `STR-006` as owner of `API_TOKEN_GENERATION` reconciliation. The owner is `STR-007`.
- **[S9]** State in `STR-010` that failed pairing approvals commit their rate-limit counters even though the approval transaction rolls back.
- **[S10]** `APP_ENV` defaults to `development`, and the `Dockerfile` does not set it. A deployment that forgets it skips the HTTPS check and HSTS. Set `APP_ENV=production` in the image.
- **[S11]** Say what `/`, `/cocktails/[id]`, and `/admin/*` show to a browser that holds only an active display cookie. `/gate` already defines this in `STR-012`.

## Pass 1 Carry-Forward
"Partly fixed" rows name the Pass 2 finding that covers the rest.

### `REV-010`

| Finding | Pass 2 result | Evidence |
| :--- | :--- | :--- |
| B1 | Partly fixed | Trixie, `sharp@0.33.5`, and source-build packages are pinned. The unpinned PostgreSQL client breaks the restore: `[B1]`. |
| B2 | Fixed | File ownership and prerequisites agree; the story graph has no cycle (see Seam Results). |
| B3 | Partly fixed | `AuthContext`, `RoutePolicy`, `AuthResult`, and `authenticatePage` agree everywhere. Rate-limit headers do not (`[B2]`), and some policies omit `isCoHostOnly` (`[G2]`). |
| B4 | Partly fixed | `put({ key, body, contentType })`, `{ field, code, message }`, `serializeClearCookie`, and idempotency names agree. `ServiceUnavailableError` cannot carry `details`: `[G5]`. |
| B5 | Fixed | Suite names match the runner patterns in all six `VER`s. |
| B6 | Fixed | `\ir` paths and the archive-root command agree. The remaining restore failure has a different cause: `[B1]`. |
| G1 | Fixed | `STR-001`–`STR-011` use the same names and `getEnv()`. The harness values are a separate problem: `[B3]`, `[B4]`. |
| G2 | Fixed | Hooks, `railway.toml`, and `scripts/migrate.ts` each have one owner. |
| G3 | Fixed | `getDb()` and `db` are lazy; `VER-001` builds with an empty environment. |
| G4 | Fixed | 31 characters with `crypto.randomInt` in `STR-006`, `STR-007`, and `VER-002`. |
| G5 | Fixed | Labels are cut to 80 code points in `STR-010`. |
| G6 | Fixed | Advisory lock, expired-row replacement, and concurrent replay are specified and tested. |
| G7 | Fixed | One exported snapshot and structural leak checks. |
| G8 | Partly fixed | The container probes are real. `T5` still needs a HEIC decoder on the host: `[G3]`. |
| G9 | Partly fixed | Setup and `T27`–`T35` are present. `T15` and `T25` are still wrong: `[G4]`. |
| G10 | Fixed | `manifest.ts` is appended by every route story and checked by `T24`. |
| G11 | Fixed | 34 codes, and `Vary` on error responses. |
| G12 | Fixed | Separate service files for `STR-010` and `STR-011`. |
| G13 | Fixed | `authError`, locked-guest, and sole-display states are specified. |

### `REV-011`

| Finding | Pass 2 result | Evidence |
| :--- | :--- | :--- |
| B1 | Fixed | `STR-013`, `STR-014`, `STR-015`, and `VER-003` use the `STR-004` call shape. |
| B2 | Fixed | File names, projects, and database agree with `STR-001`. |
| B3 | Fixed | `STR-016` and `STR-017` policies match `RoutePolicy`. |
| B4 | Fixed | Both sweepers are registered with teardown in `STR-015`. |
| B5 | Fixed | `public/promotion-sw.js` is specified, copied into the standalone output by `STR-001`, and covered by `VER-006 T20`. |
| G1 | Fixed | `ON CONFLICT DO NOTHING` and the live-avatar guard are present. |
| G2 | Fixed | Injectable transport, and `existingAvatarHash16` is passed by `STR-008`. |
| G3 | Fixed | `avif`/`avis` are rejected before the HEIC brand check. |
| G4 | Fixed | One shared semaphore in `semaphore.ts`. |
| G5 | Fixed | The first poll after a backward jump omits `If-None-Match`; covered by `T13`. |
| G6 | Fixed | Hidden comments are pruned across the active slide; covered by `T18`. |
| G7 | Fixed | `updated_at` advances by at least one second; covered by `T10`. |
| G8 | Fixed | `STR-017`, `STR-033`, and `STR-034` use `authenticatePage`. |
| G9 | Partly fixed | Memory sampling and in-container HEIC are added. The host command still includes `T1`: `[G3]`. |
| G10 | Partly fixed | Server clock and soak data source are defined. The declared environment does not reach the web server: `[B4]`. |
| G11 | Fixed | One `admin_export` store with peek, lock, consume. |
| G12 | Fixed | Cross-epic prerequisites are declared. |

### `REV-012`

| Finding | Pass 2 result | Evidence |
| :--- | :--- | :--- |
| B1 | Partly fixed | Suite names, project, and production server are defined. The Co-Host UI cases still cannot pass: `[B3]`, `[B4]`. |
| G1 | Fixed | `lockAuthorReviews` precedes `lockReviewPair` in `STR-027` and `STR-028`. |
| G2 | Fixed | `23503` is mapped by constraint name. |
| G3 | Partly fixed | Summary and profile projections accept `tx`. `getCocktailDetail` does not: `[G1]`. |
| G4 | Fixed | One `CocktailReviewsSection` interface, wired by `STR-029`. |
| G5 | Fixed | No cycle remains. |
| G6 | Partly fixed | Policy and idempotency names agree. The rate-limit header type does not: `[B2]`. |
| G7 | Fixed | `STR-023`, `STR-024`, and `STR-029` use `authenticatePage`. |
| G8 | Fixed | The three signatures agree. |
| G9 | Fixed | Paging and server search are specified and covered by `T31`–`T32`. |
| G10 | Fixed | `getCatalogFilterFacets()` and `registerDraftCleanup` have owners and tests. |
| G11 | Partly fixed | Both harnesses start `postgres_test`, but neither defines `TEST_DATABASE_URL`: `[B3]`. |
| G12 | Fixed | The truth table is repeated through the real routes. |
| G13 | Fixed | Both cases were added. |

## Seam Results

| Seam | Result |
| :--- | :--- |
| `AuthResult`, `AuthContext`, `RoutePolicy`, `authenticateRequest`, `authenticatePage` | Names and shapes agree in all listed consumers, except `[B2]` and `[G2]`. |
| `withIdempotencyKey`, `lookupIdempotencyKey` | Shapes agree in `STR-009`, `STR-010`, `STR-021`, and `STR-022`, except the `STR-021` response body: `[G1]`. |
| `MediaBlobStore.put`, error factories, validation fields, `serializeClearCookie`, `getEnv()`, lazy `db`, `manifest.ts` | Agree, except `ServiceUnavailableError`: `[G5]`. |
| `AppHeader`, `hb_draft:*`, `registerDraftCleanup` | Agree across `STR-012`, `STR-024`, `VER-002`, and `VER-004 T30`. |
| `public/promotion-sw.js` | Agrees across `STR-001`, `STR-032`, `STR-033`, and `VER-006 T20`. |
| Vitest, Playwright, `postgres_test` | File names, projects, and services agree. Environment values do not: `[B3]`, `[B4]`. |
| Story order | No cycle. Numeric order is not buildable, but the declared prerequisites are. |

One valid build order, by story number: 001, 002, 003, 004, 005, 006, 018, 007, 019, 013, 014, 015, 025, 026, 030, 009, 008, 010, 011, 012, 016, 017, 020, 021, 022, 023, 024, 027, 028, 029, 031, 032, 033, 034. `npm run typecheck && npm run build` should pass at each step once `[B2]`, `[G1]`, and `[G5]` are fixed.

## Resolution Log

| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Fixed | Pinned `postgresql-client-16` (PGDG) in `EPC-001` and `STR-001`, required exact major-version match in `STR-005`, updated `VER-001` host prereq & step 4c (`' 16\.'`), and added step 4e in-container `backup-raw.sh` PG 16 restore round-trip. |
| B2 | Fixed | Standardized `resetUnixSeconds` across `STR-003`, `STR-009`, and `STR-017`; changed `buildApiJsonHeaders`, `buildConditionalJsonHeaders`, and `buildGatedMediaHeaders` in `STR-003` to accept `rateLimitHeaders?: Readonly<Record<string, string>>`; clarified `auth.rateLimitHeaders` defaults to `{}` in `STR-009`. |
| B3 | Fixed | Updated `VER-003`, `VER-004`, `VER-005`, and `VER-006` to export `APP_ENV=test` and the valid 64-hex `APP_SIGNING_SECRET`, and added `TEST_DATABASE_URL` before `DATABASE_URL` in `VER-004` and `VER-005`. |
| B4 | Fixed | Updated `STR-001` §8 `webServer.env` to pass through `APP_SIGNING_SECRET`, `COHOST_ALLOWLIST`, `LOCAL_MEDIA_DIR`, `COHOST_SESSION_GENERATION`, and `API_TOKEN_GENERATION` (failing fast if required vars are unset), aligned `COHOST_ALLOWLIST="cohost@example.com"` and `LOCAL_MEDIA_DIR="$(mktemp -d)"` in `VER-003`–`VER-006`, and exported `COHOST_ALLOWLIST` in `VER-001`. |
| G1 | Fixed | Added `txOrDb: DbExecutor = db` to `getCocktailDetail` (and all nested reads including `getAggregateRatings` and `getCocktailTotalReviewCount`) in `STR-020`, and updated `STR-021` to build the response body inside `withIdempotencyKey`'s transaction before commit. |
| G2 | Fixed | Added `isCoHostOnly: true` to `STR-011` §2 (`DELETE /api/v1/users/[userId]`), all four photo routes in `STR-022`, and all Co-Host admin routes in `STR-010` §§3–4. |
| G3 | Fixed | Stubbed the cached `libheif` probe in `VER-001 T5` (real in-container probe verified in Steps 4b/4d), and split the HEIC part of `VER-003 T1` into `tests/media/heic-decode.test.ts` run strictly in container Step 5 (`VER-003`, `STR-013`). |
| G4 | Fixed | Updated `VER-002 T15` to target `GET /api/v1/access/house-code` expecting strictly `403 FORBIDDEN_COHOST_REQUIRED`, and updated `T25` to delete the `hc:<ip>` row from `rate_limit_buckets` before testing the valid House Code. |
| G5 | Fixed | Added optional `details?` parameter to `ServiceUnavailableError` and `serviceUnavailable` in `STR-003`. |
| S1 | Fixed | `STR-013` now imports and re-exports `assertLibheifAvailable` from `src/instrumentation.ts` (`STR-002`). |
| S2 | Fixed | Updated `VER-006` server note to wait on `/robots.txt` (matching `STR-001` §8). |
| S3 | Deferred | Optional implementation cleanup during `STR-015` / `STR-007` coding. |
| S4 | Deferred | Optional test-helper consolidation during `VER-003` / `VER-006` implementation. |
| S5 | Fixed | Noted `STR-027` Review write service prerequisite for `VER-004 T17`. |
| S6 | Deferred | Keep pure constants server-free when implementing `STR-030` / `STR-032`–`STR-034`. |
| S7 | Fixed | Noted per-case fresh Co-Host seeding in `VER-003` `portable-export.integration.test.ts`. |
| S8 | Fixed | Corrected `STR-011` Out of Scope owner of `API_TOKEN_GENERATION` reconciliation from `STR-006` to `STR-007`. |
| S9 | Fixed | Clarified in `STR-010` that failed pairing approval increments `pair_approve_*` rate-limit buckets outside the rolled-back approval transaction. |
| S10 | Fixed | Added `APP_ENV=production` to the `STR-001` §5 runner stage `ENV`. |
| S11 | Deferred | Non-Promotion pages inherit `STR-009` `403 FORBIDDEN_SCOPE` / pairing-screen handling; can refine copy during `STR-023` / `STR-012` implementation. |
| REV-009 D1 | Answered | `EPC-001`–`EPC-006` and `STR-001`–`STR-034` map every component, migration, route, and UI module to target files. |
| REV-009 D2 | Answered | `STR-005` and `VER-001 T14`–`T18` + Step 4e cover CLI revocations and PG 16 raw backup/restore (`[B1]` fixed). |
| REV-009 D3 | Answered | `VER-002 T1`–`T35` cover access, identity, pairing, and API Token security (`[G2]` and `[G4]` fixed). |
| REV-009 D4 | Answered | `VER-004` and `VER-005` cover catalog, inventory, brand search, photo gallery concurrency, reviews, and retained moderation (`[B3]` and `[B4]` fixed). |
| REV-009 D5 | Answered | `VER-003` and `VER-006` cover gated media pipeline/delivery/export and Promotion Mode freshness, QR watchdog, offline wipe, and 8-hour soak (`[B3]`, `[B4]`, and `[G3]` fixed). |
