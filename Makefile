# flagsmith-flag-retire — local demo, tests and benchmark.
SHELL := /bin/bash
COMPOSE := docker compose -p flagsmith-retire -f bench/docker-compose.yml
WS ?= $(CURDIR)/demo-workspace

.PHONY: try help up down seed workspace demo test lint validate bench report clean

help: ## list targets
	@grep -E '^[a-z]+:.*## ' $(MAKEFILE_LIST) | sed -E 's/:.*## /\t/' | column -t -s $$'\t'

up: ## start self-hosted Flagsmith (http://localhost:8000)
	$(COMPOSE) up -d

down: ## stop it and drop its database
	$(COMPOSE) down -v

seed: ## (re)create the acme-shop demo project with 10 flags
	bench/seed.sh

workspace: ## fresh fixture repo bound to the demo project, in $(WS)
	bench/new-workspace.sh $(WS)
	mkdir -p $(WS)/.claude/skills && cp -R skills/flagsmith-flag-retire $(WS)/.claude/skills/
	echo '.claude/' >> $(WS)/.git/info/exclude
	@echo "Next: source bench/env.sh && cd $(WS) && claude   →  'clean up our stale Flagsmith flags'"

demo: up seed workspace ## everything needed to try the skill by hand

try: ## 10-second look at the scan, offline (stubbed CLI, no Docker, no account)
	bash tests/try.sh

test: ## offline test suite (stubbed CLI, no Docker)
	bash tests/run.sh

lint: ## shellcheck every script
	shellcheck -x -S warning skills/flagsmith-flag-retire/scripts/*.sh tests/run.sh tests/try.sh tests/stub/flagsmith bench/*.sh

validate: ## Agent Skills spec validation
	uvx --from skills-ref agentskills validate skills/flagsmith-flag-retire

bench: ## token benchmark, skill vs no skill (real, billed claude -p runs)
	bench/run.sh --runs 3 --model sonnet

clean:
	rm -rf $(WS) $(WS).origin.git
