# Thin Project Design Hub Makefile delegating to the installed `design-hub` CLI.
PYTHON ?= $(if $(wildcard .venv/bin/python),.venv/bin/python,python3)
DESIGN_HUB ?= $(if $(wildcard .venv/bin/design-hub),.venv/bin/design-hub,design-hub)

MD_GLOBS := "*.md" "design/**/*.md" "skills/**/*.md" ".github/PULL_REQUEST_TEMPLATE.md"

.DEFAULT_GOAL := help

.PHONY: help setup validate validate-strict index new renumber check check-diff sync github-setup lint

help: ## Show this summary of targets and variables
	@echo 'Project Design Hub: make targets'
	@echo ''
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*## "} {printf "  make %-16s %s\n", $$1, $$2}'
	@echo ''
	@echo 'Variables'
	@echo '  make new             TYPE=cmp TITLE="Core Service" [OWNER=@handle] [PARENT=SYS-001]'
	@echo '                       [TARGET=CMP-001] [IMPLEMENTS=CMP-001,CTR-001] [ALTITUDE=context]'
	@echo '  make renumber        OLD=CMP-002 NEW=CMP-003 [DRY_RUN=1]'
	@echo '  make check-diff      [BASE=main] [ALLOW=1]   (ALLOW=1 passes --allow-approved-edit)'
	@echo '  make sync            [CHECK=1] [DRY_RUN=1]'
	@echo '  make github-setup    [REPO=owner/repo] [TEAM=1] [DRY_RUN=1]'

setup: ## Create .venv and install the pinned design-hub CLI from requirements-hub.txt
	@if [ ! -x .venv/bin/python ]; then python3 -m venv .venv; fi
	.venv/bin/python -m pip install -r requirements-hub.txt

validate: ## Validate frontmatter, links and cross-file rules (warnings do not fail)
	$(DESIGN_HUB) validate

validate-strict: ## Validate and treat every warning as an error
	$(DESIGN_HUB) validate --strict

index: ## Regenerate INDEX.md and .hub/graph.json
	$(DESIGN_HUB) index

new: ## Scaffold an entity with the next unused ID (see Variables)
	@if [ -z "$$TYPE" ] || [ -z "$$TITLE" ]; then \
		echo 'Usage: make new TYPE=cmp TITLE="Core Service" [OWNER=@handle] [PARENT=SYS-001] [TARGET=CMP-001] [IMPLEMENTS=CMP-001] [ALTITUDE=context]'; \
		exit 1; \
	fi
	$(DESIGN_HUB) new --type "$$TYPE" --title "$$TITLE" \
		$${OWNER:+--owner "$$OWNER"} \
		$${PARENT:+--parent "$$PARENT"} \
		$${TARGET:+--target "$$TARGET"} \
		$${IMPLEMENTS:+--implements "$$IMPLEMENTS"} \
		$${ALTITUDE:+--altitude "$$ALTITUDE"}

renumber: ## Give an entity a new ID and rewrite every reference (see Variables)
	@if [ -z "$$OLD" ] || [ -z "$$NEW" ]; then \
		echo 'Usage: make renumber OLD=CMP-002 NEW=CMP-003 [DRY_RUN=1]'; \
		exit 1; \
	fi
	@dry_flag=""; \
	case "$$DRY_RUN" in 1|true|yes) dry_flag="--dry-run" ;; esac; \
	$(DESIGN_HUB) renumber --old "$$OLD" --new "$$NEW" $$dry_flag

check-diff: ## Block in-place edits to approved/active/accepted entities vs BASE (default main)
	@allow_flag=""; \
	case "$$ALLOW" in 1|true|yes) allow_flag="--allow-approved-edit" ;; esac; \
	$(DESIGN_HUB) check-diff --base "$${BASE:-main}" $$allow_flag

sync: ## Sync framework-managed docs (AGENTS.md, skills/, etc.) with installed design-hub
	@flags=""; \
	case "$$CHECK" in 1|true|yes) flags="$$flags --check" ;; esac; \
	case "$$DRY_RUN" in 1|true|yes) flags="$$flags --dry-run" ;; esac; \
	$(DESIGN_HUB) sync $$flags

github-setup: ## Configure GitHub branch ruleset, override label, and auto-delete branches
	@flags=""; \
	case "$$TEAM" in 1|true|yes) flags="$$flags --team" ;; esac; \
	case "$$DRY_RUN" in 1|true|yes) flags="$$flags --dry-run" ;; esac; \
	$(DESIGN_HUB) github-setup $${REPO:+--repo "$$REPO"} $$flags

define LINT_FALLBACK
import glob, sys
globs = ["*.md", "design/**/*.md", "skills/**/*.md", ".github/PULL_REQUEST_TEMPLATE.md"]
files = sorted({f for g in globs for f in glob.glob(g, recursive=True)})
problems = []
for name in files:
    with open(name, encoding="utf-8") as fh:
        text = fh.read()
    for n, line in enumerate(text.split("\n"), 1):
        if line != line.rstrip(" \t"):
            problems.append(f"{name}:{n} MD009 trailing spaces")
    if text and not text.endswith("\n"):
        problems.append(f"{name}: MD047 file should end with a single newline")
print("note: markdownlint-cli2 not found; ran the built-in MD009/MD047 fallback "
      f"on {len(files)} file(s). Install markdownlint-cli2 for the full CI rule set.")
for p in problems:
    print(p, file=sys.stderr)
sys.exit(1 if problems else 0)
endef
export LINT_FALLBACK

lint: ## Lint Markdown like CI (markdownlint-cli2, or a built-in MD009/MD047 fallback)
	@if command -v markdownlint-cli2 >/dev/null 2>&1; then \
		echo 'markdownlint-cli2 --config .markdownlint.json $(MD_GLOBS)'; \
		markdownlint-cli2 --config .markdownlint.json $(MD_GLOBS); \
	else \
		$(PYTHON) -c "$$LINT_FALLBACK"; \
	fi

check: ## Run hub validation, index freshness, managed-doc sync check, and Markdown lint
	$(DESIGN_HUB) validate
	$(DESIGN_HUB) index --check
	$(DESIGN_HUB) sync --check
	$(MAKE) lint
