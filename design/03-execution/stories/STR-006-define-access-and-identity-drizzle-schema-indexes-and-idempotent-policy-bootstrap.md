---
id: STR-006
type: str
title: "Define Access and Identity Drizzle Schema, Indexes, and Idempotent Policy Bootstrap"
altitude: execution
status: draft
owner: "@zalmb8"
updated: 2026-12-19
repos: [home-bar-app]
links:
  parent: [EPC-002]
  implements: [CMP-001, DOM-001, DOM-002]
  governed_by: [NFR-001, NFR-003, NFR-004, ADR-001, ADR-002, ADR-004]
  verified_by: [VER-002]
  informed_by: [RFC-001]
---

# STR-006: Define Access and Identity Drizzle Schema, Indexes, and Idempotent Policy Bootstrap

## Goal
Define the Drizzle ORM PostgreSQL 16 schema and initial SQL migration for all 8 `DOM-001` and `DOM-002` tables with exact UUIDv7 primary keys, foreign-key referential actions, `CHECK` constraints, and indexes, and implement the idempotent container-startup/post-restore `GuestAccessPolicy` CSPRNG bootstrap and `API_TOKEN_GENERATION` reconciliation routines.

## Scope
**In Scope:**

- Drizzle table definitions (`pgTable`) and typed row/insert exports for all 8 `CMP-001` tables in `home-bar-app:src/db/schema/access.ts`: `user_profiles`, `user_sessions`, `guest_access_policy`, `promotion_display_sessions`, `display_pairing_codes`, `api_tokens`, `rate_limit_buckets`, and `idempotency_keys`.
- Custom Drizzle `bytea` column helper (`Buffer` <-> PostgreSQL `bytea`) for fixed-length 32-byte SHA-256 digests, 12-byte AES-GCM nonces, and AEAD ciphertexts.
- Versioned Drizzle Kit SQL migration under `home-bar-app:drizzle/` creating all 8 tables, `CHECK` constraints, unique indexes, composite primary key on `idempotency_keys`, and sort/reconciliation indexes.
- Idempotent `bootstrapGuestAccessPolicy(db)` and `reconcileApiTokenGeneration(db)` functions in `home-bar-app:src/modules/access/bootstrap.ts`, designed to be invoked from `home-bar-app:src/instrumentation.ts` on container boot and post-restore initialization.

**Out of Scope:**

- Drizzle pool configuration (`src/db/index.ts`), `src/env.ts`, and `src/instrumentation.ts` host wiring (owned by `EPC-001` / `STR-002`, which imports and invokes `bootstrapGuestAccessPolicy` and `reconcileApiTokenGeneration`).
- HKDF-SHA256, AES-256-GCM, and Argon2id/`scrypt` implementations (owned by `STR-007`; `bootstrap.ts` calls `STR-007` cryptographic helpers via clean function imports or accepts an injected crypto helper for unit testing).
- Catalog, Reviews, Promotion, and `media_deletion_outbox` schemas (owned by `EPC-001`, `EPC-004`–`EPC-006`).
- Emergency revocation CLI scripts (`scripts/homebar-cli.ts`, owned by `EPC-001` / `STR-005`).

## Target Files / Modules
- `home-bar-app:src/db/schema/access.ts` — Drizzle PostgreSQL 16 schema for all 8 `DOM-001` & `DOM-002` tables, custom `bytea` type, constraints, and indexes (re-exported by `home-bar-app:src/db/schema/index.ts`).
- `home-bar-app:drizzle/0001_access_identity_schema.sql` *(or next Drizzle Kit migration sequence)* — Versioned SQL migration generated from `src/db/schema/access.ts`.
- `home-bar-app:src/modules/access/bootstrap.ts` — Idempotent `GuestAccessPolicy` CSPRNG `XXXX-XXXX` bootstrap (`INSERT ... ON CONFLICT (id) DO NOTHING`) and `API_TOKEN_GENERATION` startup reconciliation (`revoked_reason = 'deployment_kill_switch'`).

## Implementation Details
1. **Custom `bytea` Column Type & UUIDv7 Convention (`ADR-004`):**
   - Define `bytea` via Drizzle `customType<{ data: Buffer; driverData: Buffer }>({ dataType: () => "bytea" })`.
   - Every entity table (except singleton `guest_access_policy`, `rate_limit_buckets`, and `idempotency_keys`) uses `uuid("id").primaryKey()` populated in application code with time-ordered **UUIDv7** strings (never PostgreSQL `SERIAL` or `BIGSERIAL`).
2. **Exact `DOM-001` Tables (`src/db/schema/access.ts`):**
   - **`user_profiles`:**
     - `id`: `uuid("id").primaryKey()`
     - `google_sub`: `varchar("google_sub", { length: 255 }).notNull().unique()`
     - `display_name`: `varchar("display_name", { length: 120 }).notNull()`
     - `verified_email`: `varchar("verified_email", { length: 320 })` *(nullable; strictly server-only — never selected by public/export helpers)*
     - `avatar_hash16`: `char("avatar_hash16", { length: 16 })` *(nullable; `CHECK (avatar_hash16 IS NULL OR avatar_hash16 ~ '^[0-9a-f]{16}$')`)*
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `updated_at`: `timestamp("updated_at", { withTimezone: true }).notNull().defaultNow()`
   - **`user_sessions`:**
     - `id`: `uuid("id").primaryKey()`
     - `user_profile_id`: `uuid("user_profile_id").notNull().references(() => userProfiles.id, { onDelete: "cascade" })`
     - `token_hash`: `bytea("token_hash").notNull().unique()` (`CHECK (octet_length(token_hash) = 32)`)
     - `deployment_gen`: `varchar("deployment_gen", { length: 64 }).notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - `last_seen_at`: `timestamp("last_seen_at", { withTimezone: true }).notNull().defaultNow()`
     - `revoked_at`: `timestamp("revoked_at", { withTimezone: true })` *(nullable)*
     - Indexes: `idx_user_sessions_user_profile_id` on `(user_profile_id)`, `idx_user_sessions_active_gen` on `(deployment_gen) WHERE revoked_at IS NULL`.
3. **Exact `DOM-002` Tables (`src/db/schema/access.ts`):**
   - **`guest_access_policy`** *(singleton row)*:
     - `id`: `integer("id").primaryKey()` (`CHECK (id = 1)`)
     - `access_epoch`: `bigint("access_epoch", { mode: "number" }).notNull()` (`CHECK (access_epoch >= 1)`)
     - `house_code_hash`: `text("house_code_hash").notNull()`
     - `house_code_ciphertext`: `bytea("house_code_ciphertext").notNull()`
     - `house_code_nonce`: `bytea("house_code_nonce").notNull()` (`CHECK (octet_length(house_code_nonce) = 12)`)
     - `rotated_at`: `timestamp("rotated_at", { withTimezone: true }).notNull().defaultNow()`
     - `rotated_by_actor_type`: `varchar("rotated_by_actor_type", { length: 32 }).notNull()` (`CHECK (rotated_by_actor_type IN ('cohost_browser', 'api_token', 'bootstrap'))`)
     - `rotated_by_actor_id`: `uuid("rotated_by_actor_id")` *(nullable)*
     - `rotated_by_label`: `varchar("rotated_by_label", { length: 80 }).notNull()`
   - **`promotion_display_sessions`:**
     - `id`: `uuid("id").primaryKey()`
     - `token_hash`: `bytea("token_hash").notNull().unique()` (`CHECK (octet_length(token_hash) = 32)`)
     - `label`: `varchar("label", { length: 80 })` *(nullable)*
     - `paired_by_actor_type`: `varchar("paired_by_actor_type", { length: 32 }).notNull()` (`CHECK (paired_by_actor_type IN ('cohost_browser', 'api_token'))`)
     - `paired_by_actor_id`: `uuid("paired_by_actor_id")` *(nullable)*
     - `paired_by_label`: `varchar("paired_by_label", { length: 80 }).notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `last_check_in_at`: `timestamp("last_check_in_at", { withTimezone: true })` *(**nullable**; initialized `NULL` at pairing approval per `DOM-002` and `REV-009 [G1]`)*
     - `revoked_at`: `timestamp("revoked_at", { withTimezone: true })` *(nullable)*
     - `revoked_reason`: `varchar("revoked_reason", { length: 32 })` *(nullable; `CHECK (revoked_reason IS NULL OR revoked_reason IN ('individual', 'revoke_all'))`)*
     - Indexes: `idx_promotion_display_sessions_sort` on `(created_at DESC, id DESC)`, partial index `idx_promotion_display_sessions_unrevoked` on `(created_at DESC, id DESC) WHERE revoked_at IS NULL`.
   - **`display_pairing_codes`:**
     - `id`: `uuid("id").primaryKey()`
     - `code_hash`: `bytea("code_hash").notNull().unique()` (`CHECK (octet_length(code_hash) = 32)`)
     - `poll_secret_hash`: `bytea("poll_secret_hash").notNull().unique()` (`CHECK (octet_length(poll_secret_hash) = 32)`)
     - `status`: `varchar("status", { length: 16 }).notNull()` (`CHECK (status IN ('pending', 'approved', 'claimed', 'expired'))`)
     - `display_session_id`: `uuid("display_session_id").references(() => promotionDisplaySessions.id, { onDelete: "set null" })` *(nullable)*
     - `handoff_ciphertext`: `bytea("handoff_ciphertext")` *(nullable)*
     - `handoff_nonce`: `bytea("handoff_nonce")` *(nullable; `CHECK (handoff_nonce IS NULL OR octet_length(handoff_nonce) = 12)`)*
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - `approved_at`: `timestamp("approved_at", { withTimezone: true })` *(nullable)*
     - `claimed_at`: `timestamp("claimed_at", { withTimezone: true })` *(nullable)*
     - Indexes: `idx_display_pairing_codes_status_expires` on `(status, expires_at)`.
   - **`api_tokens`:**
     - `id`: `uuid("id").primaryKey()`
     - `token_prefix`: `char("token_prefix", { length: 8 }).notNull()`
     - `token_hash`: `bytea("token_hash").notNull().unique()` (`CHECK (octet_length(token_hash) = 32)`)
     - `label`: `varchar("label", { length: 80 }).notNull()`
     - `scope`: `varchar("scope", { length: 16 }).notNull()` (`CHECK (scope IN ('read', 'write', 'admin'))`)
     - `deployment_gen`: `varchar("deployment_gen", { length: 64 }).notNull()`
     - `created_by_user_id`: `uuid("created_by_user_id").references(() => userProfiles.id, { onDelete: "set null" })` *(nullable; **`ON DELETE SET NULL`** so guest/former-Co-Host profile purges retain token audit history per `DOM-001` & `DOM-002`)*
     - `created_by_display_name`: `varchar("created_by_display_name", { length: 120 }).notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - `last_used_at`: `timestamp("last_used_at", { withTimezone: true })` *(nullable)*
     - `revoked_at`: `timestamp("revoked_at", { withTimezone: true })` *(nullable)*
     - `revoked_reason`: `varchar("revoked_reason", { length: 32 })` *(nullable; `CHECK (revoked_reason IS NULL OR revoked_reason IN ('individual', 'revoke_all', 'deployment_kill_switch', 'cli_revoke_all'))`)*
     - Indexes: `idx_api_tokens_sort` on `(created_at DESC, id DESC)`, `idx_api_tokens_creator` on `(created_by_user_id)`, partial index `idx_api_tokens_unrevoked_gen` on `(deployment_gen) WHERE revoked_at IS NULL`.
   - **`rate_limit_buckets`:**
     - `bucket_key`: `varchar("bucket_key", { length: 160 }).primaryKey()`
     - `count`: `integer("count").notNull()` (`CHECK (count >= 0)`)
     - `window_start`: `timestamp("window_start", { withTimezone: true }).notNull()`
     - `blocked_until`: `timestamp("blocked_until", { withTimezone: true })` *(nullable)*
     - Index: `idx_rate_limit_buckets_window_start` on `(window_start)` for opportunistic pruning.
   - **`idempotency_keys`:**
     - `actor_key`: `varchar("actor_key", { length: 128 }).notNull()`
     - `idempotency_key`: `varchar("idempotency_key", { length: 128 }).notNull()`
     - Composite primary key: `primaryKey({ columns: [table.actorKey, table.idempotencyKey] })`
     - `method`: `varchar("method", { length: 16 }).notNull()`
     - `path`: `varchar("path", { length: 255 }).notNull()`
     - `request_sha256`: `bytea("request_sha256").notNull()` (`CHECK (octet_length(request_sha256) = 32)`)
     - `status_code`: `integer("status_code").notNull()`
     - `response_body`: `jsonb("response_body").notNull()`
     - `created_at`: `timestamp("created_at", { withTimezone: true }).notNull().defaultNow()`
     - `expires_at`: `timestamp("expires_at", { withTimezone: true }).notNull()`
     - Index: `idx_idempotency_keys_expires_at` on `(expires_at)` for opportunistic pruning.
4. **Idempotent `GuestAccessPolicy` Startup & Post-Restore Bootstrap (`src/modules/access/bootstrap.ts`):**
   - Export `bootstrapGuestAccessPolicy(db: DbExecutor, now?: Date): Promise<{ bootstrapped: boolean; accessEpoch: number }>`:
     - Generates a fresh CSPRNG 8-character unambiguous House Code formatted `XXXX-XXXX` using the 32-character alphabet `23456789ABCDEFGHJKMNPQRSTUVWXYZ` (strictly excluding `0`, `O`, `1`, `I`, `L` — 40 bits entropy) via `crypto.ts`.
     - Computes `houseCodeHash` (salted Argon2id/`scrypt` over the canonicalized code) and `{ ciphertext, nonce }` (AES-256-GCM using HKDF `house-code-aead` subkey).
     - Executes an atomic `INSERT INTO guest_access_policy (id, access_epoch, house_code_hash, house_code_ciphertext, house_code_nonce, rotated_at, rotated_by_actor_type, rotated_by_actor_id, rotated_by_label) VALUES (1, 1, ..., now, 'bootstrap', NULL, 'System Bootstrap') ON CONFLICT (id) DO NOTHING RETURNING access_epoch`.
     - If a row was inserted, log a structured info event `{ event: "guest_access_policy_bootstrapped", accessEpoch: 1 }` (**NEVER** logging the generated House Code plaintext, hash, or ciphertext).
     - If conflict occurred (row `id = 1` already exists), read and return `{ bootstrapped: false, accessEpoch }` without modifying the existing House Code or `access_epoch`.
5. **`API_TOKEN_GENERATION` Startup Reconciliation (`src/modules/access/bootstrap.ts`):**
   - Export `reconcileApiTokenGeneration(db: DbExecutor, currentGeneration: string, now?: Date): Promise<{ revokedCount: number }>`:
     - Executes `UPDATE api_tokens SET revoked_at = COALESCE(revoked_at, $now), revoked_reason = 'deployment_kill_switch' WHERE revoked_at IS NULL AND deployment_gen <> $currentGeneration RETURNING id`.
     - Logs structured info `{ event: "api_token_generation_reconciled", revokedCount }` (zero token hashes or prefixes).
     - Also export `runAccessStartupBootstrap(db: DbExecutor)` orchestrating `bootstrapGuestAccessPolicy(db)` followed by `reconcileApiTokenGeneration(db, env.API_TOKEN_GENERATION)`.

## Acceptance Criteria
- [ ] `drizzle-kit migrate` applies cleanly against a fresh PostgreSQL 16 database and creates all 8 tables with every column, `CHECK` constraint, `ON DELETE CASCADE` (`user_sessions.user_profile_id`), `ON DELETE SET NULL` (`api_tokens.created_by_user_id`, `display_pairing_codes.display_session_id`), unique index, composite PK, and sort index specified above.
- [ ] `guest_access_policy` rejects any attempt to insert `id != 1` or `access_epoch < 1` at the database constraint layer.
- [ ] `promotion_display_sessions.last_check_in_at` allows `NULL` on insert and has no non-null default.
- [ ] Deleting a `user_profiles` row cascades to `user_sessions` and sets `api_tokens.created_by_user_id = NULL` while preserving `api_tokens.created_by_display_name`.
- [ ] Calling `bootstrapGuestAccessPolicy(db)` on an empty `guest_access_policy` table seeds `id = 1`, `access_epoch = 1`, `rotated_by_actor_type = 'bootstrap'`, `rotated_by_label = 'System Bootstrap'`, and a valid `XXXX-XXXX` code drawn strictly from the 32-char unambiguous alphabet; calling it concurrently or a second time is a no-op that preserves the existing code and `access_epoch`.
- [ ] Calling `reconcileApiTokenGeneration(db, "2")` marks all unrevoked `api_tokens` rows with `deployment_gen != '2'` (including already-expired rows) with `revoked_at = now` and `revoked_reason = 'deployment_kill_switch'`, while leaving rows with `deployment_gen = '2'` or already-revoked rows untouched.
- [ ] Neither bootstrap nor reconciliation logs any plaintext House Code, hash, ciphertext, or token secret.

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| Concurrent container replicas call `bootstrapGuestAccessPolicy` simultaneously after fresh deploy or backup restore | `ON CONFLICT (id) DO NOTHING` guarantees exactly one singleton row `id = 1` with `access_epoch = 1` and zero unhandled unique-violation errors. |
| `bootstrapGuestAccessPolicy` runs when `APP_SIGNING_SECRET` is missing or `< 32` bytes | Fails fast during startup validation (`src/env.ts` / HKDF derivation) with diagnostic error omitting secret values so deployment aborts cleanly (`CMP-001` Failure Modes). |
| `reconcileApiTokenGeneration` hits a transient PostgreSQL timeout on startup | Logs structured error and allows startup retry or fails boot per `instrumentation.ts`; per-request `deployment_gen == env.API_TOKEN_GENERATION` enforcement in `STR-009` still rejects `100%` of stale tokens (`0` accepted). |
| `avatar_hash16` insert receives uppercase hex or wrong length (e.g., 15 chars) | Rejected by PostgreSQL `CHECK (avatar_hash16 IS NULL OR avatar_hash16 ~ '^[0-9a-f]{16}$')` constraint. |
| `token_hash` or `handoff_nonce` has wrong byte length | Rejected by PostgreSQL `octet_length(...)` `CHECK` constraint (`32` bytes for hashes, `12` bytes for GCM nonces). |

## Verification
- Verified by `VER-002` cases `T1` (migration + DB constraint enforcement + `ON DELETE CASCADE`/`SET NULL`), `T2` (idempotent CSPRNG `XXXX-XXXX` bootstrap on empty/post-restore DB & concurrency safety), and `T3` (`API_TOKEN_GENERATION` startup reconciliation marking prior-generation rows `deployment_kill_switch`).
