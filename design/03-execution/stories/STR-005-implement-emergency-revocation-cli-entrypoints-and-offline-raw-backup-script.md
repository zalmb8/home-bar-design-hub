---
id: STR-005
type: str
title: "Implement Emergency Revocation CLI Entrypoints and Offline Raw Backup Script"
altitude: execution
status: in_progress
owner: "@zalmb8"
updated: 2026-12-22
repos: [home-bar-app]
links:
  parent: [EPC-001]
  implements: [CMP-001, CMP-005, CTR-002, CTR-007]
  governed_by: [NFR-001, NFR-004, ADR-001, ADR-002, ADR-003]
  verified_by: [VER-001]
  informed_by: [RFC-001]
---

# STR-005: Implement Emergency Revocation CLI Entrypoints and Offline Raw Backup Script

## Goal
Implement the two container-packaged operational tools answering `REV-009 [D2]`: the emergency revocation CLI (`scripts/homebar-cli.ts` providing `homebar auth signout-all-cohosts` and `homebar auth revoke-all-api-tokens` with zero token-minting helpers) and the Layer-2 offline raw backup script (`scripts/backup-raw.sh` exporting only the allowlisted domain tables, column-filtered `user_profiles` omitting `verified_email`, column-filtered `review_hides` nulling `hidden_by_api_token_id`, and `media/` blobs with intact foreign-key restorability).

## Scope
**In Scope:**

- `scripts/homebar-cli.ts`: container-packaged TypeScript CLI compiled to `dist/scripts/homebar-cli.js` (invoked via `/usr/local/bin/homebar`, `npm run cli:signout-all-cohosts`, and `npm run cli:revoke-all-api-tokens`) implementing strictly:
  - `homebar auth signout-all-cohosts [--json]`
  - `homebar auth revoke-all-api-tokens [--json]`
- Explicitly forbidding any CLI API Token minting/bootstrap subcommand (`ADR-002` §5.2, `REV-004 [D2]`).
- `scripts/backup-raw.sh`: Layer-2 offline Bash backup script (`set -euo pipefail`, `umask 077`) exporting, from one database snapshot:
  - The pure non-PII domain tables via `pg_dump --data-only --no-owner --no-privileges --table=...`
  - Column-filtered `user_profiles` via `COPY (SELECT id, google_sub, display_name, avatar_hash16, created_at, updated_at FROM public.user_profiles) TO STDOUT` (omitting `verified_email`)
  - Column-filtered `review_hides` via `COPY (SELECT id, cocktail_id, author_user_id, hidden_at, hidden_by_actor_type, hidden_by_user_id, NULL::uuid AS hidden_by_api_token_id, reason FROM public.review_hides) TO STDOUT` (omitting `hidden_by_api_token_id` per `CTR-007` & `DOM-005` so `0` `api_tokens` UUIDs leak and fresh-DB restore satisfies FK constraints without `api_tokens`)
  - Deterministic transactional `sql/restore.sql` driver script requiring zero superuser privileges
  - S3/R2 or local `media/cocktails/` and `media/avatars/` sync + `CHECKSUMS.sha256`
  - Pre-packaging secret/email leak self-assertion and optional `age` encryption (`ADR-001` §6).

**Out of Scope:**

- In-app `POST /api/v1/admin/export` `.tar.gz` streaming endpoint and Co-Host Export UI (`EPC-003` `STR-017`).
- In-app Co-Host API Token creation/revocation routes (`EPC-002` `STR-011`).
- Any headless CLI helper to mint API Tokens, modify `COHOST_ALLOWLIST`, or decrypt the active House Code (explicitly prohibited by `NFR-001` and `ADR-002`).

## Target Files / Modules
- `home-bar-app:scripts/homebar-cli.ts`
- `home-bar-app:scripts/backup-raw.sh`

## Implementation Details
1. **Emergency Revocation CLI (`scripts/homebar-cli.ts` — `ADR-002` §§2.3 & 5.3, `DOM-001`, `DOM-002`):**
   - **Minimal Environment Footprint:** Read only `DATABASE_URL` (plus optional `DB_STATEMENT_TIMEOUT_MS`, capped at `3000ms`). Do **not** require `GOOGLE_CLIENT_ID`, `APP_SIGNING_SECRET`, or `S3_*` so an operator running emergency revocation via `railway run` or `docker exec` succeeds with DB-only credentials. Never print `DATABASE_URL` or any credentials to stdout or stderr.
   - **Strict Subcommand Allowlist & Exit Codes:**
     - Exit `0`: command succeeded (including idempotent `0`-row updates).
     - Exit `1`: missing `DATABASE_URL` or PostgreSQL connection/query error.
     - Exit `2`: invalid arguments, `--help` misuse, or any unrecognized subcommand (explicitly rejecting `create-token`, `mint-token`, `bootstrap-token`, etc. per `ADR-002` §5.2 & `REV-004 [D2]`).
   - **Subcommand 1 — `homebar auth signout-all-cohosts [--json]`:**
     - Opens a single `pg.Client` (or 1-connection `pg.Pool`) with `statement_timeout: 3000`.
     - Executes atomically inside `BEGIN ... COMMIT`:
       ```sql
       UPDATE public.user_sessions
       SET revoked_at = NOW()
       WHERE revoked_at IS NULL
       RETURNING id;
       ```
     - Closes the PostgreSQL connection cleanly before exiting.
     - Outputs either JSON (`{ "command": "auth.signout-all-cohosts", "revokedCount": <n>, "executedAt": "<ISO-8601 UTC Z>", "nextStep": "Rotate COHOST_SESSION_GENERATION in deployment config (e.g. Railway variables) to enforce a deployment-level hard kill switch." }`) when `--json` is passed, or a concise human-readable summary containing the revoked session count and the `COHOST_SESSION_GENERATION` bump guidance (`ADR-002` §2.3).
   - **Subcommand 2 — `homebar auth revoke-all-api-tokens [--json]`:**
     - Executes atomically inside `BEGIN ... COMMIT`:
       ```sql
       UPDATE public.api_tokens
       SET revoked_at = NOW(),
           revoked_reason = 'cli_revoke_all'
       WHERE revoked_at IS NULL
       RETURNING id;
       ```
       *(Matches `DOM-002` §5 `revokedReason` enum `'cli_revoke_all'` and covers both `Active` and `Expired` unrevoked rows per `DOM-002` Transition Rules.)*
     - Closes the PostgreSQL connection cleanly before exiting.
     - Outputs either JSON (`{ "command": "auth.revoke-all-api-tokens", "revokedCount": <n>, "revokedReason": "cli_revoke_all", "executedAt": "<ISO-8601 UTC Z>", "nextStep": "Rotate API_TOKEN_GENERATION in deployment config (e.g. Railway variables) to enforce a deployment-level hard kill switch." }`) when `--json` is passed, or concise operator guidance reminding the operator to also bump `API_TOKEN_GENERATION` (`ADR-002` §5.3).
   - Export testable core functions (`runSignoutAllCohosts(pool)`, `runRevokeAllApiTokens(pool)`, `runCli(argv, deps)`) alongside the `main()` entrypoint guard so `VER-001` can invoke both in-process and subprocess tests cleanly.
2. **Offline Raw Backup Script (`scripts/backup-raw.sh` — `ADR-001` §6, `CMP-005` §6, `CTR-007`, `REV-009 [D2]`):**
   - **Safety & Private Backup Permissions (`NFR-004`):**
     - `#!/usr/bin/env bash`, `set -euo pipefail`, `umask 077` (all temp staging dirs and output tarballs created `0700`/`0600`).
     - `trap cleanup EXIT` removing temporary staging directory on normal exit or failure.
   - **CLI Flags & Environment Variables:**
     - Flags: `--output-dir <path>` (default `./backups`), `--skip-media` (for SQL-only tests/runs), `--encrypt-recipient <age-public-key>` (optional `age` encryption per `ADR-001` §6).
     - Required env: `DATABASE_URL`. Media sync env: `MEDIA_STORE_MODE` (`r2` default or `local`), `LOCAL_MEDIA_DIR` (when `local`), or `S3_ENDPOINT`, `S3_BUCKET`, `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY` (when `r2`).
     - Preflight tool check: verify `pg_dump` (exact same major version as the target PostgreSQL server—major version `16`—so `pg_dump` never emits newer-server parameters such as PG 17's `SET transaction_timeout` that fail restore under `ON_ERROR_STOP=1`), `psql`, `tar`, `gzip`, and `sha256sum` (or `shasum`) exist; when media sync runs in `r2` mode, require `aws` or `rclone`; when `--encrypt-recipient` is set, require `age`. Exit `2` with clear message if any prerequisite is missing or if `pg_dump`'s major version does not match the server's.
   - **Single Exported Snapshot:** All three SQL files come from one snapshot. A holder `psql` session (fed through a FIFO, so the script also runs on Bash 3.2) runs `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SELECT pg_export_snapshot();` and stays open until the exports finish. Each `COPY` session runs `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY; SET TRANSACTION SNAPSHOT '<id>'; COPY ...; COMMIT;`, and `pg_dump` receives `--snapshot=<id>`. The cleanup trap ends the holder session.
   - **Exact Table Export Specification (10 Restorable Tables, 8 Excluded Secret/Ops Tables):**
     - **File 1 — `sql/01-user-profiles.sql` (Column-Filtered `user_profiles`, Omitting `verified_email`):**
       - Runs:
         ```sql
         COPY (
           SELECT id, google_sub, display_name, avatar_hash16, created_at, updated_at
           FROM public.user_profiles
           ORDER BY id ASC
         ) TO STDOUT WITH (FORMAT text);
         ```
       - Wraps output in valid PostgreSQL `COPY public.user_profiles (id, google_sub, display_name, avatar_hash16, created_at, updated_at) FROM stdin;` ... `\.` block so restoring into a fresh schema populates `verified_email` as `NULL` (`0` email addresses in backup) while preserving `google_sub` for post-restore OIDC binding (`DOM-001`, `CTR-007`) and keeping `reviews`/`review_hides` foreign keys valid.
     - **File 2 — `sql/02-domain-tables.sql` (`pg_dump --table=...` Pure Non-PII Domain Tables):**
       - Runs `pg_dump "$DATABASE_URL" --snapshot="$SNAPSHOT_ID" --data-only --no-owner --no-privileges --format=plain` explicitly passing strictly the pure non-PII domain tables:
         - `--table=public.canonical_ingredients`
         - `--table=public.stocked_bottles`
         - `--table=public.cocktails`
         - `--table=public.recipe_items`
         - `--table=public.cocktail_photos`
         - `--table=public.reviews`
         - `--table=public.promotion_mode_settings`
         - `--table=public.promotion_cocktail_overrides`
       - *(Note: `review_hides` is the 9th allowlisted domain table from `ADR-001` §6 / `CTR-007` and is exported immediately after in `sql/03-review-hides.sql` via column-filtered `COPY` so `hidden_by_api_token_id`—an FK to the excluded `api_tokens` table per `DOM-005`—is deterministically nulled rather than leaking an `api_tokens.id` UUID or breaking fresh-DB foreign keys!)*
     - **File 3 — `sql/03-review-hides.sql` (Column-Filtered `review_hides`, Nulling `hidden_by_api_token_id`):**
       - Runs:
         ```sql
         COPY (
           SELECT id, cocktail_id, author_user_id, hidden_at, hidden_by_actor_type, hidden_by_user_id, NULL::uuid AS hidden_by_api_token_id, reason
           FROM public.review_hides
           ORDER BY id ASC
         ) TO STDOUT WITH (FORMAT text);
         ```
       - Wraps output in `COPY public.review_hides (id, cocktail_id, author_user_id, hidden_at, hidden_by_actor_type, hidden_by_user_id, hidden_by_api_token_id, reason) FROM stdin;` ... `\.`. Preserves `hidden_by_actor_type = 'api_token'` (valid under `DOM-005`'s `CHECK` constraint) and `DeletedWithRetainedHide` tombstones with zero `api_tokens` FK failures on restore.
     - **File 4 — `sql/restore.sql` (Deterministic Zero-Superuser Restore Script):**
       - Wraps `\ir 01-user-profiles.sql`, `\ir 02-domain-tables.sql`, and `\ir 03-review-hides.sql` (`\ir` resolves relative to `restore.sql`, not the current directory) inside `BEGIN; DELETE FROM public.promotion_mode_settings; ... COMMIT;` so an operator first migrates the fresh database (`DATABASE_URL="$NEW_DATABASE_URL" npm run db:migrate`, from the repo) and then, **from the extracted archive root**, runs `psql "$NEW_DATABASE_URL" --set ON_ERROR_STOP=1 -f sql/restore.sql` in exact FK topological order with zero superuser `--disable-triggers` required.
       - Documents post-restore boot step: starting the app triggers `EPC-002`'s idempotent `GuestAccessPolicy` bootstrap (`access_epoch = 1`, CSPRNG `XXXX-XXXX` House Code), after which a Co-Host configures env vars, re-pairs displays, and mints fresh API Tokens (`ADR-001` §6, `DOM-002`).
     - **Strictly Excluded Tables (MUST NEVER appear in any SQL dump):**
       `guest_access_policy`, `user_sessions`, `display_pairing_codes`, `promotion_display_sessions`, `api_tokens`, `rate_limit_buckets`, `idempotency_keys`, `media_deletion_outbox`.
   - **Media Sync (`media/`):**
     - Unless `--skip-media` is passed:
       - If `MEDIA_STORE_MODE=r2`: sync strictly `cocktails/` and `avatars/` prefixes from `s3://$S3_BUCKET/` into `$STAGING/media/cocktails/` and `$STAGING/media/avatars/` via `AWS_ACCESS_KEY_ID="$S3_ACCESS_KEY_ID" AWS_SECRET_ACCESS_KEY="$S3_SECRET_ACCESS_KEY" aws s3 sync --endpoint-url "$S3_ENDPOINT"` (falling back to `rclone copy` if `aws` is absent).
       - If `MEDIA_STORE_MODE=local`: copy strictly `$LOCAL_MEDIA_DIR/cocktails` and `$LOCAL_MEDIA_DIR/avatars` (when present) into `$STAGING/media/`.
   - **Pre-Archive Security Self-Check & Checksums:**
     - Before creating the tarball, check `sql/*.sql` structurally, not by searching text: parse every `COPY public.<table> (<columns>) FROM stdin;` header and skip its data rows up to `\.`. Abort with exit code `1` and remove the staging directory if a table is not one of the 10 restorable tables, if the `user_profiles` column list contains `verified_email`, or if any `review_hides` row has a value other than `\N` in the `hidden_by_api_token_id` field.
     - User-written text (Review comments, display names, notes) is household content and is preserved verbatim, including any email-like strings or table names a person typed. The no-email guarantee covers the `verified_email` column.
     - Generate `CHECKSUMS.sha256` across `sql/` and `media/`.
     - Package into `$OUTPUT_DIR/home-bar-raw-backup-<YYYY-MM-DDTHH-MM-SSZ>.tar.gz` (`chmod 600`), optionally encrypting to `.tar.gz.age` and deleting the unencrypted `.tar.gz` when `--encrypt-recipient` is provided.
     - Print final archive path, file counts, and private-backup reminder (`NFR-004`) to stdout.

## Acceptance Criteria
- [ ] `homebar auth signout-all-cohosts` atomically sets `revoked_at = NOW()` on all active `user_sessions` rows, leaves already-revoked rows' original `revoked_at` untouched, prints `COHOST_SESSION_GENERATION` bump guidance, and exits `0`.
- [ ] `homebar auth revoke-all-api-tokens` atomically sets `revoked_at = NOW()` and `revoked_reason = 'cli_revoke_all'` on all unrevoked `api_tokens` rows (both `Active` and `Expired`), leaves already-revoked rows untouched, prints `API_TOKEN_GENERATION` bump guidance, and exits `0`.
- [ ] Running `homebar auth create-token` (or any unrecognized subcommand) fails immediately with exit code `2`; zero CLI token-minting code paths exist (`ADR-002` §5.2).
- [ ] `scripts/backup-raw.sh` exports `user_profiles` without `verified_email`, exports `review_hides` with `hidden_by_api_token_id` nulled, dumps only the 8 remaining pure non-PII domain tables via `pg_dump --table=...`, syncs `media/cocktails/` and `media/avatars/`, writes `CHECKSUMS.sha256`, and creates a `0600` `.tar.gz` archive.
- [ ] The resulting archive contains `0` `verified_email` values, `0` excluded secret tables, and `0` `api_tokens` IDs/hashes, and restores cleanly into a freshly migrated PostgreSQL 16 database via `psql --set ON_ERROR_STOP=1 -f sql/restore.sql` run from the archive root, with all foreign keys intact even when rows are written concurrently with the backup.
- [ ] Post-restore, `guest_access_policy` contains `0` rows until startup bootstrap idempotently seeds `id = 1`, `access_epoch = 1`, and a CSPRNG `XXXX-XXXX` House Code (`DOM-002`).

## Edge Cases & Error Handling
| Scenario | Expected Behavior / Status Code |
| :--- | :--- |
| `homebar auth signout-all-cohosts` or `revoke-all-api-tokens` run when `0` active rows exist | Completes idempotently with `revokedCount: 0` and exit code `0`. |
| Operator runs `homebar auth mint-token` or invalid flag | Prints concise usage listing only the two revocation subcommands and exits `2` (`ADR-002` §5.2). |
| `DATABASE_URL` unset or unreachable during CLI invocation | Prints sanitized connection error (never echoing `DATABASE_URL` password) and exits `1`. |
| `review_hides` contains a row moderated by an `admin` API Token (`hidden_by_actor_type = 'api_token'`, non-null `hidden_by_api_token_id`) | `scripts/backup-raw.sh` exports `hidden_by_api_token_id` as `NULL` (`\N`), preventing `api_tokens` UUID leakage and ensuring fresh-DB restore satisfies `review_hides_hidden_by_api_token_id_fkey` and `DOM-005` `CHECK` constraints cleanly. |
| `user_profiles` contains Co-Host and Bar Guest `verified_email` addresses | Column-filtered `COPY` omits `verified_email` completely; restored rows have `verified_email IS NULL` and no `verified_email` value exists anywhere in the archive (`NFR-001`, `NFR-004`). |
| `scripts/backup-raw.sh` fails mid-way (e.g., `pg_dump` or `aws s3 sync` error) | `set -euo pipefail` aborts immediately with non-zero exit code; `trap cleanup EXIT` removes partial staging directory and leaves no half-written tarball behind. |
| `LOCAL_MEDIA_DIR` has zero uploaded photos yet in `local` mode | Script creates empty `media/` cleanly without failing `cp`, records SQL checksums, and produces a valid archive. |
| `pg_dump` or `psql` binary missing from PATH | Preflight check exits `2` with clear missing-dependency message before touching DB or output directory. |

## Verification
- Verified by `VER-001` (`home-bar-app:tests/foundation/cli-revocation.integration.test.ts`, `home-bar-app:tests/foundation/backup-raw.integration.test.ts`, and `docker exec` `/usr/local/bin/homebar` probe).
