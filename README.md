# gitlab-ops-toolkit

[![CI](https://github.com/michael-sibony/gitlab-ops-toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/michael-sibony/gitlab-ops-toolkit/actions/workflows/ci.yml)
[![CodeQL](https://github.com/michael-sibony/gitlab-ops-toolkit/actions/workflows/codeql.yml/badge.svg)](https://github.com/michael-sibony/gitlab-ops-toolkit/actions/workflows/codeql.yml)
[![Licence MIT](https://img.shields.io/badge/licence-MIT-blue.svg)](LICENSE)
![GitLab CE 19.6.3](https://img.shields.io/badge/GitLab%20CE-19.6.3-fc6d26?logo=gitlab)

Boîte à outils pour installer, durcir, sauvegarder et monter de version une **forge
GitLab auto-hébergée** : GitLab CE, GitLab Runner et SonarQube sur un serveur Debian ou
Ubuntu, avec Docker Compose, Ansible, des scripts d'exploitation et des runbooks en
français.

Tout est vérifié par la CI à chaque push, **sur un vrai GitLab CE démarré dans GitHub
Actions** : démarrage, API, enregistrement d'un runner, sauvegarde, restauration et
contrôle des données restaurées.

## Ce que fait le projet

| Besoin d'exploitation | Réponse dans ce dépôt |
| --- | --- |
| Monter la forge | `compose/` : GitLab CE, Runner (exécuteur docker), SonarQube + PostgreSQL ; versions épinglées, volumes nommés, healthchecks, limites de ressources |
| Préparer et durcir le serveur | `ansible/` : Docker officiel, SSH par clé, UFW, fail2ban, mises à jour de sécurité automatiques, compte non root, sysctl |
| Sauvegarder | `scripts/gitlab-backup.sh` : données + `gitlab-secrets.json` séparé + SHA-256 + rotation, planifié par un minuteur systemd |
| Restaurer | `scripts/gitlab-restore.sh` : contrôle d'intégrité et de version, restauration des secrets, redémarrage |
| Monter de version sans sauter d'arrêt | `tools/upgrade-path/` : calcule le chemin imposé par GitLab ; `playbooks/upgrade.yml` refuse une étape interdite |
| Vérifier après intervention | `scripts/post-upgrade-check.sh` : liveness, readiness, connexion, version API, migrations d'arrière-plan, secrets |
| Qualité du code | `scripts/sonarqube-bootstrap.sh` : mot de passe admin, quality gate « Forge », jeton d'analyse |
| Documenter | `docs/` : architecture, runbooks, PRA, sécurité (ANSSI), SonarQube, Harbor |

## Ce que la CI prouve à chaque push

| Job | Vérification |
| --- | --- |
| `yamllint`, `ansible-lint` (profil production), `shellcheck` (sévérité style) | qualité de tout le code d'infrastructure |
| `python` (3.11, 3.13, 3.15) | ruff + pytest, couverture minimale 90 % (100 % aujourd'hui) |
| `compose` | `docker compose config`, images toutes épinglées, génération du `.env` |
| `trivy` | configuration et secrets, bloquant sur HIGH et CRITICAL, rapport dans l'onglet Security |
| `smoke-gitlab` | **GitLab CE réel** : `/-/readiness`, healthcheck Docker, `/api/v4/version`, runner enregistré et en ligne, `.gitlab-ci.yml` validé par l'API CI Lint, sauvegarde, restauration, vérification des données et des secrets restaurés |
| `smoke-sonarqube` | **SonarQube réel** : mise en service idempotente, analyse de `tools/upgrade-path` avec couverture, quality gate « Forge » au vert |
| `CodeQL` | analyse de sécurité du code Python |

Le même pipeline existe pour GitLab CI dans [`.gitlab-ci.yml`](.gitlab-ci.yml) (jobs
smoke en Docker-in-Docker).

## Démarrage rapide

### Sur un poste ou un serveur avec Docker

```bash
git clone https://github.com/michael-sibony/gitlab-ops-toolkit.git
cd gitlab-ops-toolkit
./scripts/init-env.sh --set GITLAB_EXTERNAL_URL=http://127.0.0.1:8080
docker compose -f compose/docker-compose.yml up -d
./scripts/post-upgrade-check.sh --wait 900          # 3 à 5 minutes au premier démarrage
docker compose -f compose/docker-compose.yml exec gitlab cat /etc/gitlab/initial_root_password
```

GitLab répond sur <http://127.0.0.1:8080> (compte `root`). SonarQube en plus :
`docker compose -f compose/docker-compose.yml --profile qualite up -d`, puis
`./scripts/sonarqube-bootstrap.sh`.

### Sur un serveur, avec Ansible

```bash
cd ansible
ansible-galaxy collection install -r requirements.yml
cp -r inventories/example inventories/mon-env        # adresses, nom de domaine, clés SSH
# créer inventories/mon-env/group_vars/all/vault.yml puis : ansible-vault encrypt ...
ansible-playbook -i inventories/mon-env/hosts.yml playbooks/site.yml --limit forge_recette --ask-vault-pass
```

Puis, pour une montée de version :

```bash
gitlab-upgrade-path 18.9.2 19.6.3      # chemin imposé par les arrêts obligatoires
ansible-playbook -i inventories/mon-env/hosts.yml playbooks/upgrade.yml -e gitlab_upgrade_target=18.11.15-ce.0
```

## Structure

```text
.
├── compose/                  Stack Docker Compose (GitLab CE, Runner, SonarQube, PostgreSQL)
│   ├── docker-compose.yml
│   └── .env.example          versions épinglées et réglages, sans aucun secret
├── ansible/
│   ├── playbooks/            site.yml (déploiement), upgrade.yml (une étape), backup.yml
│   ├── roles/                common, hardening, docker, gitlab_stack, backup
│   └── inventories/example/  inventaire d'exemple (recette, production)
├── scripts/
│   ├── gitlab-backup.sh      sauvegarde + secrets + empreintes + rotation
│   ├── gitlab-restore.sh     restauration contrôlée
│   ├── post-upgrade-check.sh contrôles après montée de version ou restauration
│   ├── init-env.sh           génération de compose/.env
│   ├── register-runner.sh    enregistrement du runner (jeton glrt-)
│   ├── sonarqube-bootstrap.sh
│   └── ci/                   outils des tests de bout en bout
├── tools/upgrade-path/       calcul du chemin de montée de version (Python, pytest)
├── docs/                     architecture, runbooks, PRA, sécurité, SonarQube, Harbor
├── .github/workflows/        CI GitHub Actions et CodeQL
└── .gitlab-ci.yml            pipeline équivalent pour GitLab CI
```

## Documentation

- [Architecture](docs/architecture.md)
- [Runbook : montée de version](docs/runbook-montee-de-version.md)
- [Runbook : sauvegarde, restauration et test de restauration](docs/runbook-sauvegarde-restauration.md)
- [Plan de reprise d'activité](docs/pra.md)
- [Sécurité et durcissement (ANSSI)](docs/securite.md)
- [Exploitation de SonarQube](docs/sonarqube.md)
- [Registre d'images Harbor](docs/harbor.md)

## Choix techniques

- **GitLab Omnibus en conteneur** : PostgreSQL, Redis et Gitaly intégrés, un seul
  conteneur à sauvegarder et à monter de version ; c'est l'architecture recommandée par
  GitLab jusqu'à environ 1 000 utilisateurs.
- **TLS au reverse proxy de l'hôte**, GitLab publié sur `127.0.0.1` seulement ; les
  sondes de santé sont limitées à une liste blanche.
- **Les secrets ne sont jamais dans le dépôt** : `init-env.sh` les génère, Ansible Vault
  les chiffre, et les rôles refusent les valeurs d'exemple.
- **`gitlab-secrets.json` sauvegardé à part** : sans lui, une sauvegarde GitLab est
  inutilisable ; il est stocké séparément des données.
- **Les arrêts obligatoires sont des données** (`upgrade_stops.json`, relevé du
  10/12/2026, à vérifier contre la documentation officielle), pas du code : la liste se
  met à jour sans toucher à la logique.
- **Bash strict et testable** : `set -Eeuo pipefail`, journaux horodatés sur la sortie
  d'erreur, résultats exploitables sur la sortie standard, shellcheck au niveau le plus
  strict.
- **Ansible au profil `production` d'ansible-lint** : noms complets des modules,
  variables préfixées par rôle, permissions explicites, idempotence.
- **Versions épinglées partout** (images, collections, outils de lint, actions), et une
  CI hebdomadaire qui redémarre la stack pour détecter toute dérive.

## Licence

[MIT](LICENSE), Michael Sibony.

---

## English summary

**gitlab-ops-toolkit** is a toolkit to deploy, harden, back up and upgrade a self-hosted
GitLab forge (GitLab CE, GitLab Runner with the docker executor, SonarQube Community with
PostgreSQL) on Debian or Ubuntu. It contains a pinned Docker Compose stack, Ansible roles
(Docker, SSH/UFW/fail2ban hardening, unattended upgrades, deployment, systemd-scheduled
backups, a guarded one-step upgrade playbook), strict Bash scripts (backup including
`gitlab-secrets.json`, restore with version and checksum checks, post-upgrade health
checks), and a small tested Python tool that computes the mandatory GitLab upgrade path
from a documented JSON list of required upgrade stops. Every push runs lint jobs, unit
tests, Trivy and CodeQL, and end-to-end jobs that boot a **real GitLab CE** and a
**real SonarQube** on GitHub Actions: API checks, runner registration, CI Lint validation
of `.gitlab-ci.yml`, an actual backup and restore with data verification, and a
SonarQube analysis gated by a custom quality gate. Documentation (architecture, runbooks,
disaster recovery plan, ANSSI-aligned security notes) is written in French.
