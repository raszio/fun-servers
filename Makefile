# Operator commands (run on your laptop). See README.md.

.PHONY: help lint
help:
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-12s %s\n", $$1, $$2}'

lint: ## Same checks as CI (needs shellcheck, yamllint)
	scripts/check-repo.sh
	scripts/test-check-repo.sh
	yamllint --strict .
	shellcheck -x -P scripts scripts/*.sh
