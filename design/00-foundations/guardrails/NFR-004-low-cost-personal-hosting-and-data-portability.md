---
id: NFR-004
type: nfr
title: "Low-Cost Personal Hosting and Data Portability"
altitude: foundation
status: active
owner: "@zalmb8"
updated: 2026-12-14
links:
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # supersedes: NFR-000
---

# NFR-004: Low-Cost Personal Hosting and Data Portability

## Rule Statement
Because Home Bar serves a single household and its guests rather than commercial traffic, the system architecture must run comfortably within free or low-cost personal cloud tiers with minimal operational upkeep. All persisted Cocktail recipes, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Promotion Mode Settings (pin/exclude overrides and rotation defaults), Reviews, and uploaded photos must remain portable and straightforward to back up or migrate without vendor lock-in, while excluding ephemeral secrets and session credentials from portable exports. Exports are private backups: they include reviewer display names and Home Bar-held avatar copies (never email addresses) and must be stored with the same care as the live data.

## Scope
- Hosting topology, compute, database, and object/image storage selections (to be decided in `02-logical/` and `ADR`s).
- Backup, export, and migration paths for structured data and Cocktail photos.

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Steady-state monthly hosting cost (personal household scale: `< 500` Cocktails, `< 50` concurrent party guests) | `$0–$15 / month` on standard personal/hobby cloud tiers |
| Operational maintenance burden | Managed or single-command deployment; zero manual server patching required for routine use |
| Data portability | Full structured data (Cocktails, Canonical Ingredients, Stocked Bottles, On-Hand Inventory, Promotion Mode Settings (pin/exclude overrides and rotation defaults), Reviews) and photo assets exportable in standard open formats (e.g., JSON/SQL dump + image files), excluding ephemeral secrets/tokens (House Code secrets, OAuth tokens, active Promotion Display Session credentials, API Token secrets/hashes) |

## Enforcement & Verification
- Reviewed during `02-logical/` component and technology selection (`ADR`s must state expected personal-tier cost and export strategy).
- Backup/export procedure documented and verified before production launch (future `VER-XXX`).

## Exceptions
- Optional custom domain registration fees are excluded from the hosting runtime cost target.
