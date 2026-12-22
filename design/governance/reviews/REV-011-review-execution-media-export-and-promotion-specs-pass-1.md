---
id: REV-011
type: rev
title: "Review Execution Media, Export, and Promotion Specs Pass 1"
altitude: execution
status: resolved
verdict: changes_requested
owner: "@zalmb8"
updated: 2026-12-21
links:
  affects: [EPC-003, EPC-006, VER-003, VER-006, STR-013, STR-014, STR-015, STR-016, STR-017, STR-030, STR-031, STR-032, STR-033, STR-034]
---

# REV-011: Review Execution Media, Export, and Promotion Specs Pass 1

## Review Summary

**Pass 1** independent ground-level review of the media/export stream (`EPC-003`, `VER-003`, `STR-013`–`STR-017`) and the Promotion Mode stream (`EPC-006`, `VER-006`, `STR-030`–`STR-034`), checked against `CMP-004`, `CMP-005`, `CTR-006`, `CTR-007`, `DOM-006`, `ADR-001`–`ADR-004`, `REV-009`, `docs/execution-design-plan.md`, and the sibling interfaces in `STR-001`–`STR-004`, `STR-007`–`STR-010`, `STR-012`, `STR-019`, `STR-020`, `STR-022`, `STR-024`, and `STR-026`. The specs carry the approved limits, error codes, and file paths faithfully, but five blockers would stop them composing or running as written: a `MediaBlobStore.put` signature mismatch, `VER-003` suites that the configured test runners never select, `RoutePolicy` fields that do not match `STR-009`, cleanup sweepers that nothing starts, and an offline reload path with no way to load the page. Twelve further gaps cover races, clock edge cases, and harness assertions that can pass without proving their claim.

### Checklist Results

"Matches" means the spec text agrees with its approved source; no implementation exists to run yet.

| Area | Result |
| :--- | :--- |
| Target paths vs. the canonical blueprint | Matches for every `src/modules/*`, `src/db/*`, and `src/app/*` target. `src/components/promotion/*` is not in the blueprint (`[S7]`). |
| Cross-story exports and signatures | `processAndUploadCocktailPhoto`, `buildCocktailPhotoKeys`, `rollbackUploadedPhotoKeys` (`STR-022`), `enqueueMediaDeletions`, `triggerOutboxDrain` (`STR-008`, `STR-022`), `mintRollingQrTokensForDeck` (`STR-007`), and the `CTR-002`/`CTR-003`/`CTR-005`/`CTR-006` projections match. Exceptions: `[B1]`, `[B3]`, `[G2]`. |
| Photo pipeline limits (`10 MB`, `10,000 px`, `40 MP`, `max 2`, `3s`, `503` + `Retry-After: 5`, `150`/`300`/`600 KB`) | Matches. Format policy hole: `[G3]`. Semaphore scope: `[G4]`. |
| Avatar SSRF guard, out-of-transaction, `CMP-001` sole writer | Matches. Testability: `[G2]`. |
| Auth-before-`ETag`, scope-before-`404`, `variant === "display"` | Matches in `STR-016` and `VER-003` `T17`–`T21`, except the locked-guest tablet case (`[B3]`). |
| Export order, exclusions, `2/15m`, `max 1`, CSRF `400` | Matches. Policy field and quota owner: `[B3]`, `[G11]`. |
| `media_deletion_outbox` and `24h` orphan sweeper | Algorithms match; scheduling and conflict handling do not (`[B4]`, `[G1]`). |
| `CTR-006` projections, `1350s` bucket, `304`, zero-token Preview, `422`/`409`/`400` rules | Matches. Concurrency token precision: `[G7]`. |
| Clock anchor, `60s` QR buffer, `12h` wipe, wipe vs. non-wipe codes | Matches for in-session behavior. Cold reload: `[B5]`, `[G5]`. |
| 2-slot DOM, `ObjectURL` bounds, `<= 100`/`<= 100` cache ceilings | Matches. Moderation freshness: `[G6]`. |

## Blockers (Must Fix)

- **[B1] `MediaBlobStore.put` is called with a signature that does not exist (`STR-013`, `STR-014` vs. `STR-004`):** `STR-013` §7 calls `blobStore.put(key, buffer, "image/webp")` and `STR-014` §5 calls `blobStore.put(<avatar key>, webpBuffer, "image/webp")`. `STR-004` defines `put(input: { key, body, contentType }): Promise<void>`. Both stories fail `npm run typecheck` as written. Change both to `put({ key, body, contentType: "image/webp" })`, and have the `VER-003` `T8`/`T9` mocks use the same object shape.

- **[B2] `VER-003` suites are not selected by the runners `STR-001` configures (`VER-003`, `STR-015`, `STR-017`):**
  - The `integration` project includes only `tests/**/*.integration.test.ts`. `outbox-and-orphan-sweeper.test.ts` and `portable-export.test.ts` do not match, so command 3 selects no tests and `T14`–`T16` never run there. They match the `unit` project instead, which command 2 does not ask for in the outbox case.
  - `playwright.config.ts` uses `testMatch: "**/*.e2e.spec.ts"`. `export-ui.spec.ts` does not match, so `T26` never runs. The command also omits `--project=mobile-360`, so once renamed it would run in both projects.
  - The commands start `postgres` and run `npm run db:migrate` with no `DATABASE_URL`, although `STR-001` provides `postgres_test` for `VER-001`–`VER-006` so runs do not touch the development database.
  - Rename to `outbox-and-orphan-sweeper.integration.test.ts`, `portable-export.integration.test.ts`, and `export-ui.e2e.spec.ts`; use `postgres_test` with an explicit `DATABASE_URL` as `VER-006` does; and update the Verification sections of `STR-015` and `STR-017`.

- **[B3] Route policies do not match `STR-009`'s `RoutePolicy` (`STR-016`, `STR-017`):**
  - **`STR-016`:** `MEDIA_ROUTE_POLICY` omits `allowDisplayFallbackOnLockedGuest: true`. `STR-009` falls through from `BAR_GUEST_AUTH_LOCKED` to `hb_display` only when that flag is set. Without it, a paired tablet that also holds a signed-in guest's `hb_identity` loses its media after a House Code rotation, contradicting `STR-016`'s own acceptance criteria, `CTR-007` Rule 3, `REV-009 [G1]`, and `VER-003` `T20` (C).
  - **`STR-017`:** `EXPORT_ROUTE_POLICY` sets `hardBanReason`; the field is `apiTokenHardBanReason`. The API Token rejection would lose its required `details: { reason: "ADMIN_EXPORT_REQUIRES_COHOST_BROWSER" }` (`T23`).
  - **`STR-017`:** the policy omits `isCoHostOnly: true`, which `STR-009` requires to return `403 FORBIDDEN_COHOST_REQUIRED` to a Guest Pass and `401 COHOST_SESSION_EXPIRED` for a stale Co-Host session.
  - Type both constants with `satisfies RoutePolicy` rather than a bare `as const`, so an unknown field fails to compile. A locked guest calling export also needs one agreed result: `STR-017` and `CTR-007` say `403 FORBIDDEN_COHOST_REQUIRED`, while `STR-009` Path B step 5 returns `401` for `BAR_GUEST_AUTH_LOCKED`. Coordinate that with `REV-010`.

- **[B4] Nothing starts the outbox retry sweeper or the orphan sweeper (`STR-015`, `EPC-003`):** `startOutboxRetrySweeper` and `reconcileOrphanMediaBlobs` are exported from `outbox.ts` and tested in `VER-003`, but no story calls either one. `STR-002`'s `instrumentation.ts` wires only `EPC-002` hooks, and `STR-015` lists only `outbox.ts` as a target. As specified, a failed R2 delete is retried only when a later deletion happens to trigger a drain, and orphaned blobs are never reclaimed, contrary to `ADR-003` §5.3 and `CMP-005` §5. No cadence is given for the orphan sweep either. Add `home-bar-app:src/instrumentation.ts` to `STR-015` (via `registerStartupHook`), state the orphan sweep interval, define shutdown behavior, and add a `VER-003` case proving both loops are registered at startup.

- **[B5] Offline cold reload has no way to load the page (`STR-032`, `STR-033`, `VER-006`):** `DOM-006` State Machine 2 and `ADR-004` §4.4 define cold boot with the network unreachable: resume the cached deck under `12h`, or wipe it before rendering. `/promotion` is a `force-dynamic` server-rendered page, and no story provides a service worker or any other offline copy of the document and its scripts. If a TV reloads or restarts during a Wi-Fi outage, the browser shows its own error page and `evaluateColdBootCache` never runs. `VER-006` `T20` hides this by aborting only `/api/v1/promotion/deck` requests, so the page itself still loads. Specify an offline shell with an exact target path, limited to zero-data HTML and static assets and kept apart from `homebar-promo-media-v1`, and run the `T20` reloads with the browser context fully offline. If the household does not want offline reload, that changes `DOM-006` and `ADR-004` and needs an `RFC`.

## Gaps & Inconsistencies

- **[G1] Outbox enqueue conflicts and deletion of a live avatar (`STR-015`, `STR-004`, `STR-008`):** `STR-004` makes `object_key` `UNIQUE` and states that `EPC-003` uses `ON CONFLICT (object_key) DO NOTHING`. `STR-015` §2 specifies a plain `INSERT`, so enqueueing a key that is still pending raises `23505` and aborts the caller's transaction. Avatar keys are content-addressed and can recur: a user who changes picture A to B and back to A while A's deletion is still pending or backing off has A restored as current, and the drain then deletes it. Add the conflict clause, and require the drain to skip and clear an avatar row whose key is currently referenced, with the check and the delete ordered so a concurrent sign-in cannot slip between them. Add both sequences to `VER-003`.

- **[G2] Avatar ingestion has no test seam, and its deduplication is never used (`STR-014`, `VER-003`, `STR-008`):** `AvatarIngestOptions` allows injecting DNS and storage but not the HTTPS transport. The SSRF guard blocks loopback, so a local fixture server cannot serve `T9`, `T12`, or `T13`, and the story leaves the client open (`https.request` or `undici`), so the harness cannot know what to mock. Define an injectable transport that still receives the pinned address and `servername`. Separately, `STR-008` calls `ingestGoogleAvatar(userId, pictureUrl)` without `existingAvatarHash16`, so the duplicate-write skip required by `ADR-003` §3 never runs in production. Coordinate that call-site change with `REV-010`.

- **[G3] AVIF files pass the HEIC check (`STR-013`, `VER-003`):** the pipeline accepts an `ftyp` box if any major or compatible brand is in the allowed set, which includes `mif1`. AVIF files commonly list `mif1` as a compatible brand, so they pass and may decode. AVIF is not an accepted format in `ADR-003` §2.2 or `CTR-007`. Reject files that carry an `avif` or `avis` brand with `415 UNSUPPORTED_MEDIA_TYPE` before the allowed-brand check, and add an AVIF input to `T3`.

- **[G4] Avatar transforms bypass the `max 2` limit (`STR-014`, `STR-013`):** `ADR-003` §2.3 limits decode/encode jobs to two per server instance. `STR-013` keeps its semaphore private to the photo pipeline, and `STR-014` runs `sharp` on images up to `4096 × 4096` with no limit. Several guests signing in during uploads can exceed the budget the `512 MB` container depends on. Share one semaphore, and have avatar ingestion return `{ avatarHash16: null }` when it cannot get a slot in time.

- **[G5] A `304` after a backward clock jump can lead to an expired QR code (`STR-032`, `VER-006`):** when `Date.now() < lastCheckInClientEpochMs`, cold boot sets `coldReloadBaseElapsedMs = 0` and hides the QR code. The next `304` subtracts only the time since boot from the persisted remaining lifetime, clears `backwardClockJumpDetected`, and shows the code again. The time spent powered off is never subtracted, so the remaining lifetime can be overstated by up to one `1350s` bucket. If the network then drops, the display can show an expired code, breaking `DOM-006` Invariant 8. Omit `If-None-Match` on the first poll after a detected jump so the server returns fresh `serverTime` and `qrTokenExpiresAt`. Extend `T13` (c) through the `304` and a second outage.

- **[G6] A moderated comment can still appear after check-in (`STR-033`, `VER-006`):** an immediate update happens only if the comment on screen at that moment was hidden or changed. If a different comment on the same slide was hidden, the new deck waits in `pendingDeck` while comment rotation continues from the old list, so the hidden comment can appear for the rest of a slide lasting up to `60s`. Added to the poll interval, that exceeds the `<= 60s` limit in `NFR-003`. The same applies to a preloaded next slide whose Cocktail has just become ineligible. Apply comment removals to the active slide's list at once, and discard an incoming slide that is absent from the new deck. Add both cases to `T18`.

- **[G7] The settings concurrency token only has one-second precision (`STR-031`, `VER-006`):** the `409` check compares `formatUtcIso(updatedAt)`, which drops fractions of a second (`STR-003`). Two saves in the same second produce the same token, so a stale save is accepted and overwrites the other Co-Host's change. This also makes `T10` unreliable, because its consecutive `PUT` calls normally finish within one second. Keep the `CTR-006` format and make each write advance `updated_at` by at least one whole second over the stored value. Add a same-second case to `T10`.

- **[G8] Page-level authentication is not implementable as written (`STR-017`, `STR-033`, `STR-034`):**
  - `STR-033` and `STR-034` call `authenticateRequest(req, ...)` from a Server Component page, which receives no `Request`. Name the adapter that builds one from the incoming headers and cookies, and its owner (`STR-009` is the natural place, since `STR-024` uses the same call).
  - `STR-033` §1 requires the page to forward `Set-Cookie: hb_display=; Max-Age=0`, but Next.js does not allow setting cookies while rendering a Server Component. Drop that requirement and rely on a Route Handler to clear the cookie. `PairingScreen` must then handle a first `POST /api/v1/promotion/pairings` that returns `401 DISPLAY_SESSION_*` for the stale cookie by retrying once.
  - `STR-017` protects `/admin/export` with a "Co-Host admin layout guard", but no story or blueprint entry creates an admin layout. Use the explicit page-level call the other admin pages use.

- **[G9] Two `VER-003` checks do not prove what they claim (`VER-003`):**
  - **Memory flatness:** the check measures `process.memoryUsage().heapUsed`. Node `Buffer` contents live outside that heap, so an implementation that buffers the whole archive could still pass. Measure `arrayBuffers`, `external`, and `rss` as well, sampled at peak during the stream rather than only before and after.
  - **HEIC support:** the pass criteria require `assertLibheifAvailable()` to pass inside the production image, but no command does that. `STR-001` notes that prebuilt `sharp` binaries lack the HEIC decoder, so `T1` can also fail on a developer machine with the stated command. Add an exact container command covering the probe and `T1`, and state where `T1` is expected to run.

- **[G10] `VER-006` does not define its server, server clock, or soak data source (`VER-006`, `STR-031`):**
  - Playwright's `page.clock` moves only browser time. The `>= 22` QR bucket rollovers in `T22` depend on server time, and `960` accelerated check-ins against the real route would hit the `10 req/min` `promotion_checkin` limit. State that `T22` serves the deck and media through route interception with a synchronized synthetic clock, and leave real-route coverage to `T6`, `T18`, and the real-time soak.
  - `T6` needs controlled server time. `mintRollingQrTokensForDeck` accepts `nowUnix`, but `STR-031` never passes one or exposes an injectable clock.
  - No command builds or starts the app before Playwright runs, and `STR-001`'s Playwright configuration has no `webServer`. This also affects `VER-003` `T26`. Add the start step, and specify how tests obtain Co-Host and paired-display sessions.

- **[G11] The export quota has two owners (`STR-017`, `STR-009`):** `STR-009` defines an `admin_export` bucket (`2 / 900s`), while `STR-017` builds a separate one in `export-service.ts` and leaves `rateLimitBucket` unset. `STR-017`'s order (check quota, check lock, then consume) is needed so that a `503` does not cost quota, and `STR-009` offers no check-without-consuming call. Pick one owner: either `STR-009` exposes separate check and consume operations that `STR-017` uses, or the unused bucket is removed from `STR-009`. Coordinate with `REV-010`.

- **[G12] `EPC-003` cannot be built before Wave 2 as it claims (`EPC-003`, `STR-015`, `STR-016`, `STR-017`):** the epic says injectable adapters let `VER-003` run before or after Wave 2. The adapters default to live `catalog`, `reviews`, and `promotion` projection modules, which do not exist until `STR-019`, `STR-026`, and `STR-030` land, so the imports would not compile. The dependency lists for `STR-015`, `STR-016`, and `STR-017` omit those stories. Either add them as dependencies or specify typed interfaces with wiring completed in a named later story.

## Suggestions (Non-Blocking)

- **[S1] Bypass the browser HTTP cache when polling (`STR-032`):** specify `cache: "no-store"` for deck requests. After a wipe the client sends no `If-None-Match`, but the browser may revalidate its own stored copy and return an old `serverTime`, which overstates the QR lifetime.
- **[S2] Check Cocktail existence through `CTR-003` (`STR-031`):** `PUT` settings queries the `cocktails` table directly. `CMP-004` lists `CTR-003` as its catalog read interface, and `listMakeableCocktailsWithHeroAndKeyIngredients({ includeCocktailIds })` already returns every requested Cocktail that exists.
- **[S3] Reuse the shared media header helper (`STR-016`):** reference `buildGatedMediaHeaders` from `STR-003` instead of restating the header list, so the two cannot drift.
- **[S4] Consider failed exports in the quota (`STR-017`):** two mid-stream failures currently lock a Co-Host out for up to 15 minutes. A photo deleted during an export is enough to cause one, because media is read after the database snapshot closes. State whether that is intended.
- **[S5] Extend the blocked IPv6 ranges (`STR-014`):** add `64:ff9b::/96` (NAT64) and `2002::/16` (6to4), which can embed private IPv4 addresses.
- **[S6] State that the orphan sweep fails closed (`STR-015`):** if `getReferencedKeys` rejects, the sweep should delete nothing. Add a `VER-003` case.
- **[S7] Add `src/components/` to the blueprint (`docs/execution-design-plan.md`):** `STR-033` and `STR-034` target `src/components/promotion/*`, which the canonical tree does not list.

## Resolution Log

| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Fixed | Aligned `STR-013`, `STR-014`, and `VER-003` mocks on `blobStore.put({ key, body, contentType: "image/webp" })`. |
| B2 | Fixed | Renamed `VER-003` suites to `*.integration.test.ts` and `export-ui.e2e.spec.ts` (`--project=mobile-360`), switched to `postgres_test` + explicit `TEST_DATABASE_URL`, and synced `STR-015`/`STR-017`. |
| B3 | Fixed | Typed policies with `satisfies RoutePolicy`, adopted `hardBanReason` + `isCoHostOnly: true` (`403 FORBIDDEN_COHOST_REQUIRED` for locked guests), and relied on derived `DISPLAY_SESSION` fallback. |
| B4 | Fixed | Registered `startOutboxRetrySweeper` (`60s`) and `startOrphanMediaSweeper` (`6h`) in `src/instrumentation.ts` via `STR-015` with shutdown teardown and `VER-003` startup coverage. |
| B5 | Fixed | Added zero-data offline app-shell Service Worker `public/promotion-sw.js` (`homebar-promo-shell-v1`, isolated from `homebar-promo-media-v1`) in `STR-032`/`STR-033` and full offline `VER-006` `T20` reloads. |
| G1 | Fixed | Added `ON CONFLICT (object_key) DO NOTHING` and live-avatar reference guard before delete in `STR-015` + `VER-003` tests. |
| G2 | Fixed | Added injectable `httpsTransport` test seam in `STR-014` and passed `existingAvatarHash16` from `STR-008`. |
| G3 | Fixed | Rejected `avif`/`avis` brands with `415 UNSUPPORTED_MEDIA_TYPE` before HEIC/HEIF brand allowlist in `STR-013` + `VER-003` `T3`. |
| G4 | Fixed | Extracted shared `src/modules/media/semaphore.ts` (`max 2` `sharp`) used by both `STR-013` and `STR-014`. |
| G5 | Fixed | Omitted `If-None-Match` on first poll after `backwardClockJumpDetected` in `STR-032` and extended `VER-006` `T13` (c). |
| G6 | Fixed | Pruned hidden comments across the full active slide comment list and discarded ineligible preloaded incoming slides in `STR-033` + `VER-006` `T18`. |
| G7 | Fixed | Advanced `promotion_mode_settings.updated_at` by `>= 1s` whole-second step on `PUT` in `STR-031` + same-second `VER-006` `T10` test. |
| G8 | Fixed | Adopted `STR-009` `authenticatePage`, removed Server Component `Set-Cookie` and nonexistent admin layout, and added stale-cookie pairing retry in `STR-033`. |
| G9 | Fixed | Sampled peak `rss`/`external`/`arrayBuffers`/`heapUsed` during export and added in-container Docker HEIC decode command to `VER-003`. |
| G10 | Fixed | Added Playwright `webServer`, test session seeding, injectable server clock in `STR-031` (`T6`), and route-intercepted synchronized clock in `VER-006` `T22`. |
| G11 | Fixed | Unified export quota on `STR-009`'s shared LRU store via `peekLruQuota` → lock → `consumeLruQuota` in `STR-017`. |
| G12 | Fixed | Declared explicit cross-epic story dependencies (`STR-019`, `STR-026`, `STR-030`) in `EPC-003` and `STR-015`–`STR-017`. |
| S1 | Fixed | Specified `cache: "no-store"` on deck `fetch()` in `STR-032`. |
| S2 | Fixed | Used `CTR-003` `listMakeableCocktailsWithHeroAndKeyIngredients({ includeCocktailIds })` for Cocktail existence checks in `STR-031`. |
| S3 | Fixed | Reused `STR-003` `buildGatedMediaHeaders` in `STR-016`. |
| S4 | Fixed | Documented that mid-stream failed exports intentionally consume quota in `STR-017`. |
| S5 | Fixed | Blocked IPv6 NAT64 (`64:ff9b::/96`) and 6to4 (`2002::/16`) in `STR-014`. |
| S6 | Fixed | Required fail-closed orphan sweep when `getReferencedKeys` rejects in `STR-015` + `VER-003`. |
| S7 | Fixed | Added `src/components/` to `docs/execution-design-plan.md`. |
| REV-009 D1 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
| REV-009 D5 | Fixed | Verified for re-audit in consolidated Pass 2 review (`REV-013`). |
