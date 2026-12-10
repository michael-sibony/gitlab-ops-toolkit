COMPOSE := docker compose -f compose/docker-compose.yml
SCRIPTS := scripts/*.sh scripts/lib/*.sh scripts/ci/*.sh

.PHONY: help lint lint-yaml lint-ansible lint-shell test compose-config env up up-qualite down backup check

help: ## Liste les cibles
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'

lint: lint-yaml lint-ansible lint-shell ## Tous les lints

lint-yaml: ## yamllint
	yamllint --strict .

lint-ansible: ## ansible-lint (profil production) et vérification de syntaxe
	cd ansible && ansible-galaxy collection install -r requirements.yml && ansible-lint
	cd ansible && for p in playbooks/*.yml; do ansible-playbook --syntax-check "$$p" || exit 1; done

lint-shell: ## shellcheck
	shellcheck -x -S style $(SCRIPTS)

test: ## Tests et lint de tools/upgrade-path
	cd tools/upgrade-path && ruff check . && ruff format --check . && pytest --cov

compose-config: ## Valide la stack Docker Compose
	$(COMPOSE) --env-file compose/.env.example --profile qualite config --quiet

env: ## Crée compose/.env (secrets générés)
	./scripts/init-env.sh

up: ## Démarre GitLab et le runner
	$(COMPOSE) up -d

up-qualite: ## Démarre aussi SonarQube
	$(COMPOSE) --profile qualite up -d

down: ## Arrête la stack (les volumes sont conservés)
	$(COMPOSE) --profile qualite down

backup: ## Sauvegarde dans ./backups
	./scripts/gitlab-backup.sh --dest ./backups

check: ## Contrôles de santé de GitLab
	./scripts/post-upgrade-check.sh
