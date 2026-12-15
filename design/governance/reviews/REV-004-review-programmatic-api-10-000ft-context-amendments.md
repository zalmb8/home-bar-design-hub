---
id: REV-004
type: rev
title: "Review Programmatic API 10,000ft Context Amendments"
altitude: context
status: resolved
verdict: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  affects: [SYS-001, ACT-001, ACT-002, ACT-003, EXT-001, FLW-001, FLW-002, FLW-003, FLW-004, FLW-005]
  informed_by: [RFC-001]
---

# REV-004: Review Programmatic API 10,000ft Context Amendments

## Review Summary
Advisory review of the `01-context/` amendments (`SYS-001`, `conceptual-domain.md`, `ACT-001`, `ACT-002`, `EXT-001`, `FLW-001`–`FLW-004`) and new entities (`ACT-003: API Client`, `FLW-005: Access Home Bar via Programmatic API`) implementing `RFC-001`. The initial pass identified cross-document auth/gating contradictions in `FLW-002`, `FLW-003`, and `SYS-001`, missing scope boundaries for ingredient/bottle/photo deletion and operational reads in `ACT-003` and `FLW-005`, omitted `list` bans and Co-Host-only wording in `SYS-001` and `conceptual-domain.md`, and minor diagram/wording polish. All blockers, gaps, and suggestions are now fixed, and six logical-altitude questions (`[D1]`–`[D6]`) are cleanly deferred to `02-logical/` alongside the carried-forward `REV-002` items.

## Blockers (Must Fix)
- **[B1] Cross-Document Auth, Gating, and Display-Pairing Contradictions (`FLW-002`, `FLW-003`, `SYS-001`):**
  - `FLW-002` Data Movement and `SYS-001` *Private Guest Access & Photo Gating* omitted valid **API Tokens** (and Promotion Display Sessions for Promotion Mode Hero Photos) when stating which credentials pass Guest Access.
  - `FLW-003` omitted **API Token** from Promotion Mode exclusions and attributed display pairing/revocation, overrides, and inventory updates solely to `FLW-004`/`FLW-001`, contradicting `ACT-003` and `FLW-005`.

## Gaps & Inconsistencies
- **[G1] Unassigned Deletion Scope & Actor-Visible Outcomes (`ACT-003`, `FLW-005`):** Deletion of unreferenced Canonical Ingredients, unpinned Stocked Bottles, and Cocktail Photos was unassigned between `write` and `admin`, and `FLW-005` lacked explicit rows for deleting the last unpinned Stocked Bottle (`conceptual-domain.md` Rule 2) and deleting all photos of a Cocktail (Rules 6 & 8).
- **[G2] Unassigned Operational Read Capabilities (`ACT-003`, `FLW-005`):** Needed explicit scope assignment for reading Promotion Mode Settings (`read`+), hidden Reviews (`admin`), paired Promotion Display Sessions (`admin`), and viewing the active House Code (`admin`, barred on `read`/`write`).
- **[G3] Omitted `list` Ban & Conceptual Domain Drift (`SYS-001`, `conceptual-domain.md`):** `SYS-001` and `conceptual-domain.md` banned "create or revoke" API Tokens without mentioning **list** (inconsistent with `NFR-001`, `ACT-003`, `FLW-004`, `FLW-005`), and `conceptual-domain.md` Core Concepts (**Review**, **Guest Access Policy**, **Promotion Display Session**) contradicted Rule 9 by omitting authorized `API Client` actions.

## Suggestions (Non-Blocking)
- **[S1] Transitive Revocation Caveat (`FLW-004`):** Note in `FLW-004` that revoking a single `write`/`admin` API Token does not revoke Invite Links it minted or Promotion Display Sessions it paired.
- **[S2] Sibling Consistency Updates (`EXT-001`, `ACT-002`, `FLW-001`, `FLW-002`, `FLW-004`):** Note `FLW-005` Google-outage independence and API email redaction in `EXT-001`, add API Token management to `ACT-002` `Cannot` and `FLW-004` non-allowlisted failure row, cross-reference `FLW-004`/`FLW-005` in `FLW-001`, and note `admin` API Client moderation in `FLW-002`.
- **[S3] Diagram, Sequence, and Altitude Polish (`conceptual-domain.md`, `FLW-004`, `FLW-005`, `SYS-001`):** Wire complete `APIToken` edges in `conceptual-domain.md`; record token `last-used` above `alt` in `FLW-005`; add `admin` pairing/offline-revocation failure row and creation/edit wording in `FLW-005`; replace technology-specific "hash"/"hashes" in `FLW-004`/`FLW-005` with "non-reversible verification material"/"credentials"; mention authorized `API Clients` in `SYS-001` Purpose.

## Deferred to Lower Altitude
<!-- Deferred one hop down to 02-logical/ under the design-hub v0.2.0 Altitude Filter. Existing REV-002 [D1], [D2], [D3], and [D6] also apply when triggered programmatically via FLW-005. -->
- **[D1]** What is the exact maximum lifetime cap (and default TTL, plus whether idle expiry applies) for an `API Token`, and how are shorter custom expiries bounded at creation? → `ADR` / `DOM` (Auth & Session ADR; API Token domain model)
- **[D2]** What HTTP authentication scheme, token prefix/format, and non-reversible server-side hashing scheme are used for `API Tokens`; how are gated Cocktail Photos delivered to `API Clients` (`NFR-002` authenticated routes vs. short-lived signed URLs); and is a one-time deployment/CLI bootstrap helper provided to mint an initial token without a browser session? → `ADR` / `CTR` (Auth & Session ADR; API Auth and Media contracts)
- **[D3]** What per-token / per-IP rate-limit quotas and retry signals apply to programmatic API calls (including malformed/invalid token attempts), and how is `last_used` persisted without causing excessive write amplification under personal-tier hosting (`NFR-004`)? → `ADR` / `CMP` / `CTR` (API Ergonomics ADR; Auth component; Programmatic API contracts)
- **[D4]** What API versioning, OpenAPI/schema conventions, pagination/filtering semantics, media upload encoding, and Invite Link TTL validation rules (reject vs. clamp above `7 days`) apply across `read`/`write`/`admin` endpoints? → `ADR` / `CTR` (API Ergonomics ADR; Programmatic API contracts)
- **[D5]** How is the deployment-level "revoke all API tokens" kill switch implemented so revocation is immediate (`0` requests accepted) with zero manual server patching (`NFR-004`), and does each `API Token` record its creating Co-Host identity for audit visibility in `FLW-004` (including after that Co-Host is removed from the allowlist)? → `ADR` / `CMP` / `DOM` (Auth & Session ADR; Auth component; API Token domain model)
- **[D6]** What explicit confirmation parameter or safety check (if any) guards destructive `admin` API mutations (such as deleting a Cocktail with existing Reviews or rotating the House Code) against accidental automated invocations, analogous to the browser confirmation dialog in `FLW-001`? → `CTR` (Cocktail & Guest Access API contracts)

## Resolution Log
| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Fixed | Updated `SYS-001`, `FLW-002`, and `FLW-003` (`informed_by: [RFC-001]`) to include valid `API Tokens` in Guest Access reads/photos, exclude `API Tokens` from Promotion Mode, and acknowledge `FLW-005` display/inventory/override mutations. |
| G1 | Fixed | Assigned deletion of Cocktail Photos, unreferenced Canonical Ingredients, and unpinned Stocked Bottles to `write` scope in `ACT-003` and `FLW-005`, and added explicit `FLW-005` failure/outcome rows for last-bottle and zero-photo deletions. |
| G2 | Fixed | Added Promotion Mode Settings reads to `read`+ and hidden Reviews, paired Promotion Display Sessions, and viewing the active House Code to `admin` (barring `read`/`write`) in `ACT-003` and `FLW-005`. |
| G3 | Fixed | Added **listing** to the API Token ban in `SYS-001` and `conceptual-domain.md`, and aligned Core Concepts (**Review**, **Guest Access Policy**, **Promotion Display Session**) with Rule 9. |
| S1 | Fixed | Added the transitive revocation caveat for `write`/`admin` API Tokens to `FLW-004`. |
| S2 | Fixed | Updated `EXT-001`, `ACT-002`, `FLW-001`, `FLW-002`, and `FLW-004` (`informed_by: [RFC-001]`). |
| S3 | Fixed | Completed `APIToken` edges in `conceptual-domain.md`, moved `last-used` above `alt` in `FLW-005`, added `admin` pairing/offline-revoke failure row, removed technology-specific "hash" wording in `FLW-004`/`FLW-005`, and updated `SYS-001` Purpose. |
| D1 | Deferred | `ADR` / `DOM` (Auth & Session ADR; API Token domain model) |
| D2 | Deferred | `ADR` / `CTR` (Auth & Session ADR; API Auth and Media contracts) |
| D3 | Deferred | `ADR` / `CMP` / `CTR` (API Ergonomics ADR; Auth component; Programmatic API contracts) |
| D4 | Deferred | `ADR` / `CTR` (API Ergonomics ADR; Programmatic API contracts) |
| D5 | Deferred | `ADR` / `CMP` / `DOM` (Auth & Session ADR; Auth component; API Token domain model) |
| D6 | Deferred | `CTR` (Cocktail & Guest Access API contracts) |
