---
id: STR-015
type: str
title: "Implement Transactional Media Deletion Outbox Drain and 24-Hour Orphan Blob Sweeper"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-23
repos: [home-bar-app]
links:
  parent: [EPC-003]
  implements: [CMP-005, CTR-007]
  governed_by: [NFR-001, NFR-004, ADR-001, ADR-003]
  verified_by: [VER-003]
  informed_by: [RFC-001]
---

# STR-015: Implement Transactional Media Deletion Outbox Drain and 24-Hour Orphan Blob Sweeper

## Goal

Implement the durable transactional `media_deletion_outbox` enqueue/drain helpers (`enqueueMediaDeletions`, `triggerOutboxDrain`), periodic exponential-backoff retry sweeper, and `24-hour`-grace bucket orphan reconciliation sweeper so deleted Cocktail Photos, cascade-deleted Cocktails, superseded avatars, and purged guest profiles leave zero leaked blobs in private object storage without introducing external queue infrastructure.

## Scope

**In Scope:**

- `enqueueMediaDeletions(tx, objectKeys[])` inserting deduplicated, prefix-validated `cocktails/` and `avatars/` object keys into `media_deletion_outbox` inside the caller's ACID PostgreSQL transaction (`CMP-001` and `CMP-002`).
- `drainMediaDeletionOutbox(opts?)` executing idempotent `MediaBlobStore.delete` for due outbox rows outside DB locks, deleting confirmed rows on success, and incrementing `attempts` with bounded exponential backoff (`30s` base, `1h` cap) and sanitized `last_error` on failure.
- `triggerOutboxDrain()` non-blocking post-commit fire-and-forget trigger with in-process single-flight coalescing so concurrent commits never pile up redundant drain loops or emit unhandled promise rejections.
- `startOutboxRetrySweeper(opts?)` (`60s` interval) and `startOrphanMediaSweeper(opts?)` (`6h` interval, `24h` grace) lightweight in-process chained-`setTimeout` loops (`.unref()`'d, stopped on `SIGTERM`/`SIGINT`) requiring zero external queues or cron brokers (`NFR-004`), both registered at startup in `src/instrumentation.ts`.
- `reconcileOrphanMediaBlobs(opts?)` defense-in-depth bucket reconciliation comparing `MediaBlobStore.listPrefix("cocktails/")` and `MediaBlobStore.listPrefix("avatars/")` against authoritative referenced keys (sourced via `CTR-002` and `CTR-003` projections) and reclaiming unreferenced objects strictly older than the `24-hour` (`86,400,000 ms`) grace window.

**Out of Scope:**

- Defining the `media_deletion_outbox` Drizzle table DDL migration and `MediaBlobStore` adapters (owned by `STR-004` in `EPC-001`).
- Calling `enqueueMediaDeletions` during Cocktail Photo/Cocktail deletion (owned by `CMP-002` in `EPC-004`) or avatar refresh/UserProfile purge (owned by `CMP-001` in `EPC-002`).
- Partial-upload rollback prior to DB commit (owned by `STR-013`).

## Story Dependencies

`STR-002` (`src/db/index.ts`, `src/instrumentation.ts`, `registerStartupHook`), `STR-004` (`media_deletion_outbox`, `MediaBlobStore`), `STR-006` (`user_profiles` schema), `STR-007` (`CTR-002` `getUserProfilesForExport`), `STR-019` (`CTR-003` `getCatalogExportProjection`, so `STR-018` too). `STR-008`, `STR-021`, and `STR-022` import `enqueueMediaDeletions`, so they follow this story.

## Target Files / Modules

- `home-bar-app:src/modules/media/outbox.ts` — Exports `enqueueMediaDeletions`, `drainMediaDeletionOutbox`, `triggerOutboxDrain`, `startOutboxRetrySweeper`, `startOrphanMediaSweeper`, `reconcileOrphanMediaBlobs`, `computeNextRetryAt`, and `OutboxDrainResult` / `OrphanSweepResult`.
- `home-bar-app:src/instrumentation.ts` — Register both sweepers with `STR-002`'s `registerStartupHook` and their stop functions as `SIGTERM`/`SIGINT` shutdown hooks.

## Implementation Details

1. **Exported TypeScript Contract (`CTR-007`, `ADR-003` §5):**
   ```ts
   export interface OutboxDrainResult {
     processed: number;
     deleted: number;
     failed: number;
   }

   export interface OrphanSweepResult {
     scanned: number;
     skippedGraceWindow: number;
     referenced: number;
     orphansDeleted: number;
     errors: number;
   }

   export async function enqueueMediaDeletions(
     tx: DbTransaction,
     objectKeys: string[],
   ): Promise<void>;

   export async function drainMediaDeletionOutbox(opts?: {
     batchSize?: number;
     now?: Date;
     blobStore?: MediaBlobStore;
     db?: DbExecutor;
   }): Promise<OutboxDrainResult>;

   export function triggerOutboxDrain(): void;

   export function startOutboxRetrySweeper(opts?: {
     intervalMs?: number;
     blobStore?: MediaBlobStore;
     db?: DbExecutor;
   }): () => void;

   export function startOrphanMediaSweeper(opts?: {
     intervalMs?: number;      // default 21_600_000 (6h)
     graceWindowMs?: number;   // default 86_400_000 (24h)
     blobStore?: MediaBlobStore;
     getReferencedKeys?: () => Promise<Set<string>>;
   }): () => void;

   export async function reconcileOrphanMediaBlobs(opts?: {
     graceWindowMs?: number;
     now?: Date;
     dryRun?: boolean;
     blobStore?: MediaBlobStore;
     getReferencedKeys?: () => Promise<Set<string>>;
   }): Promise<OrphanSweepResult>;
   ```

2. **Transactional Enqueue (`enqueueMediaDeletions`):**
   - Normalize `objectKeys`: trim, drop empty strings, deduplicate via `Set<string>`.
   - Validate every key strictly begins with `"cocktails/"` or `"avatars/"` and contains no `".."` path traversal segment; throw an internal `Error` if a caller passes a malformed key so accidental prefix/root deletions are impossible.
   - If the deduplicated list is empty, return immediately without executing SQL.
   - Insert all keys in a single batched `INSERT INTO media_deletion_outbox (id, object_key, created_at, attempts, last_error, next_retry_at)` statement inside the caller's `tx` (`id`: UUIDv7, `attempts: 0`, `last_error: null`, `created_at: now`, `next_retry_at: now`). The statement ends with `ON CONFLICT (object_key) DO NOTHING` (`STR-004`), so re-enqueueing a key that is still pending never raises `23505` or aborts the caller's transaction. If the caller's transaction rolls back, the outbox rows roll back atomically.

3. **Out-of-Transaction Drain & Exponential Backoff (`drainMediaDeletionOutbox`):**
   - Query due rows in a short read (never holding a DB transaction open across R2 `delete` network calls):
     ```sql
     SELECT id, object_key, attempts
     FROM media_deletion_outbox
     WHERE next_retry_at <= $now
     ORDER BY next_retry_at ASC, created_at ASC, id ASC
     LIMIT $batchSize
     ```
     (`batchSize` defaults to `50`).
   - For each row sequentially (or bounded concurrency `<= 4`):
     - **Live avatar guard (`avatars/{userId}/{hash}.webp` keys only).** Avatar keys are content-addressed, so a picture changed A → B → A makes a pending key live again. Handle each avatar row in its own short transaction, the one exception to "no transaction across a delete", with the delete aborted after `5s`:
       1. `SELECT avatar_hash16 FROM user_profiles WHERE id = $userId FOR SHARE` first (a read-only lock that blocks `STR-008`'s `FOR UPDATE` commit until this row is finished).
       2. If `avatar_hash16` equals the key's hash, **do not delete the blob**; remove the outbox row and count it as neither `deleted` nor `failed`.
       3. Else, if `blobStore.listPrefix("avatars/{userId}/")` shows this key with `lastModified` less than `10 minutes` old, a sign-in may have just re-uploaded it and not yet committed: keep the blob and set `next_retry_at = now + 10 minutes`.
       4. Else delete the blob, then the row, and commit.
       A `put` landing between step 3 and the delete is a sub-second window this story cannot close, because `STR-008` uploads before its transaction.
     - Call `await blobStore.delete(row.objectKey)` (S3/R2 `DeleteObject` is idempotent; `NoSuchKey`/`ENOENT` resolves cleanly as success).
     - **On success:** Execute `DELETE FROM media_deletion_outbox WHERE id = $row.id` and increment `deleted`.
     - **On failure:** Compute bounded exponential backoff via `computeNextRetryAt(attempts, now)`:
       - `delaySeconds = Math.min(3600, 30 * (2 ** Math.min(attempts, 10)))` → `30s, 60s, 120s, 240s, 480s, 960s, 1920s, 3600s` (capped at `1 hour`).
       - Sanitize error text (`String(err?.message ?? err).slice(0, 500)`, redacting any credential-like substrings) and execute:
         ```sql
         UPDATE media_deletion_outbox
         SET attempts = attempts + 1, last_error = $lastError, next_retry_at = $nextRetryAt
         WHERE id = $row.id
         ```
       - Increment `failed` and continue draining remaining rows in the batch.

4. **Non-Blocking Post-Commit Trigger & Periodic Retry Loop (`triggerOutboxDrain`, `startOutboxRetrySweeper`):**
   - `triggerOutboxDrain()` maintains module-level booleans `drainInFlight` and `rerunRequested`:
     - If `drainInFlight` is `true`, set `rerunRequested = true` and return immediately.
     - Otherwise set `drainInFlight = true` and schedule an asynchronous drain pass (`queueMicrotask` / `setImmediate`). When a pass finishes, if `rerunRequested` is `true` (or `result.processed === batchSize` and `result.deleted > 0`), reset `rerunRequested = false` and run one follow-up pass; otherwise clear `drainInFlight = false`.
     - Catch and log all unexpected errors internally so `triggerOutboxDrain()` never produces an unhandled promise rejection.
   - `startOutboxRetrySweeper({ intervalMs = 60_000 })` schedules a chained `setTimeout` calling `drainMediaDeletionOutbox()`, calls `.unref()` on the timer handle so Node tests and graceful container shutdowns exit cleanly, and returns a `stop()` disposer that cancels the active timer.
   - `startOrphanMediaSweeper({ intervalMs = 21_600_000 })` chains `reconcileOrphanMediaBlobs()` the same way: first pass `60s` after startup (so frequent redeploys cannot starve it), then every `6h`. It catches and logs every error.
   - In `src/instrumentation.ts`, call `registerStartupHook("startOutboxRetrySweeper", ...)` and `registerStartupHook("startOrphanMediaSweeper", ...)`, and register each `stop()` as a shutdown hook.

5. **`24-Hour`-Grace Bucket Orphan Reconciliation Sweeper (`reconcileOrphanMediaBlobs`):**
   - Default `graceWindowMs = 86_400_000` (`24 hours` per `ADR-003` §5.3).
   - Default `getReferencedKeys` respects `CMP-005`'s strict component boundary (zero direct queries to sibling tables) by calling allowlisted in-process projections:
     - `CTR-003` `getCatalogExportProjection()` → for every `photo` in `cocktailPhotos`, adds `cocktails/${photo.cocktailId}/${photo.id}/thumb.webp`, `detail.webp`, and `display.webp`.
     - `CTR-002` `getUserProfilesForExport()` → for every `profile` in `userProfiles` where `profile.avatarHash16 !== null`, adds `avatars/${profile.id}/${profile.avatarHash16}.webp`.
   - **Fail closed:** resolve `getReferencedKeys()` completely before listing or deleting anything. If it rejects, the sweep rejects and deletes nothing.
   - Iterate `blobStore.listPrefix("cocktails/")` and `blobStore.listPrefix("avatars/")`:
     - Increment `scanned`.
     - **Grace window check FIRST:** If `now.getTime() - entry.lastModified.getTime() < graceWindowMs`, increment `skippedGraceWindow` and continue (preventing deletion of in-flight photo uploads or sign-in avatar writes).
     - **Referenced check SECOND:** If `referencedKeys.has(entry.key)`, increment `referenced` and continue.
     - **Orphan reclamation:** Unless `dryRun === true`, invoke `await blobStore.delete(entry.key)` (catching and counting per-key errors in `errors` without aborting the sweep) and increment `orphansDeleted`.

## Acceptance Criteria

- [ ] Startup registers both sweepers (`60s` retry, `6h` orphan) and shutdown stops both timers.
- [ ] Enqueueing an already-pending key succeeds without error, and a reverted avatar (A → B → A) is never deleted while `user_profiles.avatar_hash16` references it.
- [ ] A rejected `getReferencedKeys` deletes zero blobs.
- [ ] `enqueueMediaDeletions(tx, keys)` inserts deduplicated rows atomically inside `tx`; rolling back `tx` leaves `0` outbox rows, while committing `tx` persists all keys with `attempts = 0` and `next_retry_at <= now`.
- [ ] `triggerOutboxDrain()` and `drainMediaDeletionOutbox()` delete blobs via `MediaBlobStore.delete` and remove confirmed outbox rows; already-absent blobs (`NoSuchKey`/`ENOENT`) succeed idempotently and clear their outbox rows.
- [ ] Transient `MediaBlobStore.delete` failures retain the outbox row, increment `attempts`, persist sanitized `last_error`, and advance `next_retry_at` using `30s * 2^attempts` capped at `3600s`; subsequent sweeper runs retry once `next_retry_at <= now` and clear the row upon recovery.
- [ ] Concurrent calls to `triggerOutboxDrain()` coalesce cleanly with zero unhandled promise rejections and zero DB locks held during R2 HTTP calls.
- [ ] `reconcileOrphanMediaBlobs()` preserves all unreferenced objects younger than `24 hours`, preserves all referenced objects regardless of age, and deletes every unreferenced object `>= 24 hours` old under both `cocktails/` and `avatars/`.

## Edge Cases & Error Handling

| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Caller passes empty `objectKeys: []` or duplicate keys | Empty array is a no-op; duplicates are deduplicated to one outbox row per unique key. |
| Caller passes invalid key outside `cocktails/` or `avatars/` (e.g., `../secret`) | Rejects before SQL insert with internal validation error; zero outbox rows written. |
| Caller's PostgreSQL transaction rolls back after `enqueueMediaDeletions(tx, ...)` | Outbox rows roll back atomically; zero active blobs are deleted. |
| R2 `DeleteObject` returns `NoSuchKey` (blob already deleted) | Treated as idempotent success; outbox row is deleted. |
| R2 `DeleteObject` fails transiently on attempt 0, succeeds on attempt 1 | Attempt 0 sets `attempts = 1`, `next_retry_at = now + 30s`; retry after `>= 30s` deletes blob and clears row. |
| Unreferenced blob uploaded `23h 59m` ago (`< 24h` grace window) | Skipped (`skippedGraceWindow++`) by `reconcileOrphanMediaBlobs()`. |
| Unreferenced blob uploaded `24h 01m` ago (`>= 24h` grace window) | Reclaimed (`orphansDeleted++`) via `MediaBlobStore.delete`. |
| Referenced blob uploaded `90 days` ago | Preserved (`referenced++`); never deleted by orphan sweeper. |
| `5s` live-avatar delete timeout, `.tmp-*` crash leftovers, or misrouted bare `404` *(routed from `STR-004` review `RES-N2`, `DI-N1`, `COR-N2`)* | Extend `MediaBlobStore.delete(key, opts?: { signal?: AbortSignal })` so `5s` avatar deletes genuinely abort in-flight R2 deletes before releasing the `FOR SHARE` row lock; optionally reclaim aged `.tmp-*` crash artifacts in `LocalFsMediaBlobStore`; verify endpoint config so a misrouted bare `404` does not silently drain outbox rows. |
| Orphaned photo blobs from lost R2 `put` responses, failed rollback deletes, or late `put` cleanup lost on restart *(routed from `STR-013` review `DI-N1`)* | Ensure `reconcileOrphanMediaBlobs()` scans all `cocktails/` and `avatars/` keys against authoritative referenced sets so all three failure paths are reclaimed cleanly after the `24h` grace window. |
| Out-of-tx avatar `put` before commit or A→B→A avatar hash revival *(routed from `STR-014` review `DI-N2`)* | Ensure the `24h` orphan sweeper reclaims unreferenced avatar blobs left by failed commits or timed-out `put`s, and the live-avatar `FOR SHARE` guard prevents deleting an A→B→A revived key while `user_profiles.avatar_hash16` still references it. |
| Calling `getCatalogExportProjection()` from orphan sweeper *(routed from `STR-019` review `DI-N1`)* | Pass no transaction (letting it open its own `REPEATABLE READ READ ONLY` transaction) or pass an explicit `REPEATABLE READ` transaction, never a `READ COMMITTED` transaction. |

## Verification

- Verified by `VER-003` (`home-bar-app:tests/media/outbox-and-orphan-sweeper.integration.test.ts`, Cases `T14`–`T16` and `T27`–`T29`) executed via `DATABASE_URL="$TEST_DATABASE_URL" npm run test:integration -- tests/media/outbox-and-orphan-sweeper.integration.test.ts` in `home-bar-app` (full test env vars in `VER-003`).
