# Operator commands (run on your laptop). See README.md.
# ARGS passes extra flags to ansible-playbook, e.g. ARGS="--diff". Hosts are reached by their own DNS name
# (ansible/inventory.yml); ARGS="-e ansible_host=<name>" only if that name is broken (break-glass).
ANSIBLE = cd ansible && ansible-playbook --limit $(HOST) $(ARGS)

.PHONY: help deps bootstrap provision check verify deploy status stop zt lint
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

# deploy/status/zt SSH to the Server's own DNS name (dns: in server.yml). SSH_NAME overrides it: an escape
# hatch for a broken record, not the normal path (SSH_HOST, its old name, still works). DEPLOY_ARGS passes
# options to scripts/deploy.sh, e.g. a side-by-side test:
#   make deploy HOST=fun-gru1 APP=cs16 DEPLOY_ARGS="--name cs16-test --port 27016"
SSH_NAME ?= $(SSH_HOST)
HOST_OPT = $(if $(SSH_NAME),--ssh-name $(SSH_NAME))
deploy: ## Deploy an App from git (HEAD): make deploy HOST=fun-gru1 APP=cs16
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	@test -n "$(APP)" || (echo "APP=... required" && exit 1)
	scripts/deploy.sh $(HOST_OPT) $(DEPLOY_ARGS) $(HOST) $(APP)

status: ## Instance state, DNS and containers: make status HOST=fun-gru1
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	scripts/server.sh status $(HOST_OPT) $(HOST)

stop: ## Stop the instance (asks first). Start is the n8n form: make stop HOST=fun-gru1
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	scripts/server.sh stop $(HOST)

zt: ## ZeroTier controller (App zerotier) over SSH: make zt HOST=fun-gru1 CMD="authorize <device-id> <name>"
	@test -n "$(HOST)" || (echo "HOST=... required" && exit 1)
	@test -n "$(CMD)" || (echo "CMD=... required (status, members, authorize, deauthorize, rename, remove, apply)" && exit 1)
	scripts/zerotier.sh $(HOST_OPT) $(HOST) $(CMD)

lint: ## Same checks as CI (needs shellcheck, yamllint, ansible-lint)
	scripts/check-repo.sh
	scripts/test-check-repo.sh
	scripts/test-deploy.sh
	scripts/test-app-state.sh
	scripts/test-fastdl.sh
	scripts/test-zerotier.sh
	yamllint --strict .
	shellcheck -x -P scripts scripts/*.sh ansible/roles/app_state/files/fun-app-state
	cd ansible && ansible-lint --project-dir . playbooks/site.yml playbooks/verify.yml
