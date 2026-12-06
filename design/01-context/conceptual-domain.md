# Conceptual Domain Model

The 10,000' view of the **Home Bar** domain: the core business concepts, how they relate, and where the domain boundary lies. Keep this file technology-agnostic; component and interface decisions belong in `design/02-logical/`. Terms follow the [glossary](../00-foundations/glossary.md).

## Core Concepts

- **Concept A** — Replace with your domain's primary concept.

## Relationships

```mermaid
flowchart LR
    Actor[Primary Actor] --> ConceptA[Concept A]
```

## Domain Rules

1. Document the invariants that must hold across all logical components.

## Boundaries

**Inside the domain:** Responsibilities owned by this system.

**Outside the domain:** Responsibilities delegated to external systems or actors.
