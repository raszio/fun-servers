# Operator commands (run on your laptop). See README.md.
# ARGS passes extra flags to ansible-playbook, e.g. ARGS="-e ansible_host=cs.davi.dev.br" while
# a Server's own DNS name doesn't point at it yet.
ANSIBLE = cd ansible && ansible-playbook --limit $(HOST) $(ARGS)

.PHONY: help deps bootstrap provision check verify lint
help:
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  make %-12s %s\n", $$1, $$2}'

deps: ## Install Ansible collections
	cd ansible && ansible-galaxy collection install -r requirements.yml

bootstrap: ## First run only, on a fresh Server (ec2-user is locked after): make bootstrap HOST=fun-gru1
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	$(ANSIBLE) playbooks/site.yml -e ansible_user=ec2-user
	$(ANSIBLE) playbooks/site.yml

provision: ## Provision a Server (idempotent): make provision HOST=fun-gru1
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	$(ANSIBLE) playbooks/site.yml

check: ## Show drift without changing anything: make check HOST=fun-gru1
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	$(ANSIBLE) playbooks/site.yml --check --diff

verify: ## Assert on the Server that provisioning holds: make verify HOST=fun-gru1
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	$(ANSIBLE) playbooks/verify.yml

lint: ## Same checks as CI (needs shellcheck, yamllint, ansible-lint)
	scripts/check-repo.sh
	scripts/test-check-repo.sh
	yamllint --strict .
	shellcheck -x -P scripts scripts/*.sh
	cd ansible && ansible-lint --project-dir . playbooks/site.yml playbooks/verify.yml
