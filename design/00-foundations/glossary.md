# Glossary

Canonical ubiquitous language for **Home Bar**. Every design document, story, and verification harness should use these terms with these exact meanings. When a term is missing or ambiguous, define it here before using it elsewhere.

## Core Terms

| Term | Definition |
| :--- | :--- |
| **Home Bar** | Working name for this single-household cocktail catalog, inventory, rating, and promotion display application. |
| **Household Co-Host** | An allowlisted, Google-authenticated household administrator (`ACT-001`) who manages cocktails, photos, ingredients, on-hand inventory, review moderation, and Promotion Mode settings. |
| **Bar Guest** | Any visitor (`ACT-002`) who browses the public catalog or views Promotion Mode without signing in, and optionally signs in via Google to submit or update a Review. |
| **Cocktail** | A persisted drink entry created by a Household Co-Host containing a title, description, multi-photo gallery (with one Hero Photo), Recipe Items, preparation steps/notes, and discovery tags (e.g., base spirit, flavor profile). |
| **Hero Photo** | The primary image selected for a Cocktail, displayed on catalog cards, Cocktail detail headers, and Promotion Mode slides. |
| **Canonical Ingredient** | A single normalized ingredient record (e.g., `Bourbon`, `Sweet Vermouth`, `Angostura Bitters`, `Expressed Orange Peel`) categorized by type (`Spirit`, `Liqueur`, `Mixer`, `Syrup`, `Bitters`, `Garnish`, etc.) and shared across Cocktails to enable accurate Makeable filtering. |
| **Recipe Item** | The association between a Cocktail and a Canonical Ingredient specifying the measurement quantity, unit, optional preparation note, and whether the ingredient is **Required** or **Optional**. |
| **On-Hand Inventory** | The bar's current binary availability state (`In Stock` or `Out of Stock`) for each Canonical Ingredient, maintained by Household Co-Hosts. |
| **Makeable** | A computed state for a Cocktail indicating that every **Required** Recipe Item in its recipe is currently `In Stock` in On-Hand Inventory. Optional ingredients (such as optional garnishes) do not block Makeable status. |
| **Catalog Viewer** | The public, mobile-first browsing interface where guests discover Cocktails; defaults to showing **Makeable** Cocktails with an option to view all Cocktails and highlight missing required ingredients. |
| **Review** | A single, updatable rating and optional text comment submitted by a Google-authenticated Bar Guest for a specific Cocktail, capturing a 1–5 star rating (half-stars optional), timestamp, and the reviewer's Google display name and profile avatar. |
| **Moderated Review** | A Review hidden or removed from public views and Promotion Mode by a Household Co-Host while preserving auditability or removing unwanted content. |
| **High-Rater Comment** | A non-empty, non-hidden comment from a Review rated **4.0 stars or higher** eligible for display on Promotion Mode slides alongside the reviewer's Google display name and avatar. |
| **Promotion Mode** | A full-screen, unattended display view intended for TVs and tablets that automatically cycles through eligible Cocktails (defaulting to **Makeable** Cocktails with optional Co-Host pin/exclude overrides), showcasing each Hero Photo, aggregate rating, High-Rater Comments, and a scannable QR code. |
