---
id: REV-003
type: rev
title: "Review Programmatic API Foundations Amendments"
altitude: foundation
status: resolved
verdict: approved
owner: "@zalmb8"
updated: 2026-12-14
links:
  affects: [RFC-001, NFR-001, NFR-002, NFR-004]
---

# REV-003: Review Programmatic API Foundations Amendments

## Review Summary
Advisory review of the `00-foundations/` amendments (`NFR-001`, `NFR-002`, `NFR-004`, and `glossary.md`) and proposal `RFC-001` introducing **API Client** (`ACT-003`) and scoped **API Token** access (`read`, `write`, `admin`). Initial inspection found threshold contradictions inside `NFR-001` (pairing-code approval and hidden-Review clearing) and `NFR-002` (missing `API Token` in gated media delivery), unassigned scope boundaries for deleting ingredients/bottles/photos and operational reads, glossary drift, and an altitude-mismatch issue if foundations and context were reviewed in one `REV`. All findings have been fixed and verified across the foundation tier; logical-altitude deferrals are tracked one hop down in the companion context review `REV-004`.

## Blockers (Must Fix)
- **[B1] Stale Auth & Gated Media Thresholds (`NFR-001`, `NFR-002`):**
  - `NFR-001` Measurable Thresholds still described pairing codes as solely "Co-Host-approved" and hidden-Review clearing as "only a Co-Host", contradicting `NFR-001`'s own Rule Statement granting those actions to `admin`-scoped API Tokens.
  - `NFR-002` enumerated gated media credentials without **API Token** and referred only to Co-Host-uploaded Cocktail photos, contradicting `FLW-005` and `ACT-003` (`governed_by: NFR-002`).

## Gaps & Inconsistencies
- **[G1] Unassigned Deletion Scope (`NFR-001`, `RFC-001`):** Neither `NFR-001` nor `RFC-001` explicitly assigned deletion of unreferenced Canonical Ingredients, unpinned Stocked Bottles, or Cocktail Photos to `write` vs. `admin`.
- **[G2] Unassigned Operational Read Scope (`NFR-001`, `RFC-001`):** Operational reads for current Promotion Mode Settings (`read`+), hidden Reviews (`admin`), paired Promotion Display Sessions (`admin`), and viewing the active House Code (`admin`) were unstated.
- **[G3] Glossary Drift (`glossary.md`):** Existing glossary entries (**Invite Link**, **Cocktail**, **Cocktail Photo**, **Hero Photo**, **On-Hand Inventory**, **Moderated Review**, **Promotion Mode Settings**, **Promotion Display Session**, **Pairing Code**) still omitted authorized `API Client` (`write`/`admin`) authority.
- **[G4] Altitude Split & `RFC-001` Traceability (`RFC-001`):** A single `REV` targeting both `foundation` and `context` entities triggers an altitude-mismatch warning under `make validate-strict`; `RFC-001` `links.affects` also needed to include `NFR-002` and every amended context entity.

## Suggestions (Non-Blocking)
- **[S1] Transitive Revocation Caveat (`NFR-001`):** Note that revoking a single `write` or `admin` API Token does not automatically revoke Invite Links it already minted or Promotion Display Sessions it already paired, reinforcing the 3-step full-lockdown procedure.

## Resolution Log
| Finding | Status | Notes / Linked QST or ADR |
| :--- | :--- | :--- |
| B1 | Fixed | Updated `NFR-001` pairing-code and hidden-Review thresholds to include `admin`-scoped API Tokens, and amended `NFR-002` (`informed_by: [RFC-001]`) to include valid `API Token`s in gated media delivery and authorized `write`/`admin` API Client photo uploads. |
| G1 | Fixed | Assigned deletion of Cocktail Photos, unreferenced Canonical Ingredients, and unpinned Stocked Bottles to `write` scope (while Cocktail deletion stays `admin`) across `NFR-001` and `RFC-001`. |
| G2 | Fixed | Assigned Promotion Mode Settings reads to `read`+ and hidden Reviews, paired Promotion Display Sessions, and viewing the active House Code to `admin` (explicitly rejecting `read`/`write` on those sensitive reads) in `NFR-001` and `RFC-001`. |
| G3 | Fixed | Updated all nine glossary entries in `design/00-foundations/glossary.md` to reflect Co-Host or authorized `API Client` authority consistently. |
| G4 | Fixed | Split reviews into `REV-003` (`altitude: foundation`) and `REV-004` (`altitude: context`), and expanded `RFC-001` `links.affects` and rollout notes to cover every amended file. |
| S1 | Fixed | Added the transitive revocation caveat for `write`/`admin` API Tokens to `NFR-001`. |
