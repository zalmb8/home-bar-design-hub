---
id: NFR-002
type: nfr
title: "Mobile-First Browsing and Cocktail Media Performance"
altitude: foundation
status: active
owner: "@zalmb8"
updated: 2026-12-14
links:
  informed_by: [RFC-001]
  # verified_by: [VER-001]
  # supersedes: NFR-000
---

# NFR-002: Mobile-First Browsing and Cocktail Media Performance

## Rule Statement
The Catalog Viewer and Review submission experience must be designed mobile-first so Bar Guests on cellular data or home Wi-Fi can redeem a Promotion Mode QR code (or Invite Link), browse Makeable Cocktails, and submit a Review quickly without loading raw, unoptimized phone camera uploads. Household-uploaded Cocktail photos (uploaded by a Household Co-Host or an authorized `write`/`admin` API Client; standardized cocktail photography, no guest photo uploads) must be validated, bounded in size, gated behind Guest Access (`NFR-001`), and served in web-optimized dimensions and formats with private browser caching.

## Scope
- Catalog Viewer (Makeable and All Cocktails views), Cocktail detail pages, Review submission flows, and Co-Host mobile quick-actions (On-Hand Inventory toggles and Cocktail photo uploads) on mobile viewports.
- Cocktail image upload, processing/resizing, storage, and delivery pipeline.
- Promotion Mode Hero Photo delivery for large screens (HD/4K displays).

## Measurable Thresholds
| Metric / Condition | Required Target |
| :--- | :--- |
| Mobile viewport usability | Fully usable with no horizontal scrolling at `360px` width |
| Catalog initial page load (warm cache, 4G mobile) | `< 2.0s` Largest Contentful Paint (LCP) |
| Catalog card thumbnail payload | Optimized WebP/AVIF/JPEG variant (`<= 150 KB` target per card thumbnail) |
| Upload file size and type validation | Accept standard image MIME types (JPEG, PNG, WebP, HEIC/HEIF if converted); reject uploads above configured cap (default `10 MB` per photo) |
| Image HTTP caching & gated delivery | Authenticated/gated media routes (or short-lived signed URLs) using `Cache-Control: private` so browsers and authorized clients cache derivatives during an active Guest Pass, Co-Host session, valid API Token, or Promotion Display Session without exposing public bucket URLs or shared CDN caches |

## Enforcement & Verification
- Responsive layout checks across mobile (`360px`–`430px`), tablet, and desktop/TV viewports.
- Automated tests verifying upload MIME/size rejection and thumbnail/display derivative generation (future `VER-XXX`).
- Lazy-loading for below-the-fold catalog images and galleries.

## Exceptions
- High-resolution display variants served to Promotion Mode screens may exceed the mobile thumbnail budget (target `<= 600 KB`) to remain sharp on large TVs.
