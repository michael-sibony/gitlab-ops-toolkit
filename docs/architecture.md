# Architecture

Forge logicielle auto-hébergée pour une équipe de quelques dizaines à quelques centaines
de personnes : GitLab CE, GitLab Runner, SonarQube Community, sur un serveur
Debian ou Ubuntu durci, déployée et maintenue avec Ansible.

## Vue d'ensemble

```mermaid
flowchart LR
  dev["Développeurs<br/>navigateur, git"]
  ops["Poste d'exploitation<br/>Ansible, tools/upgrade-path"]

  subgraph host["Serveur Debian / Ubuntu durci : UFW, fail2ban, SSH par clé"]
    rp["Reverse proxy TLS de l'hôte<br/>nginx ou Caddy"]
    subgraph stack["Docker Compose « forge », réseau 172.30.0.0/24"]
      gl["GitLab CE<br/>Puma, Sidekiq, Gitaly,<br/>PostgreSQL et Redis intégrés"]
      runner["GitLab Runner<br/>exécuteur docker"]
      sq["SonarQube Community<br/>profil qualite"]
      sqdb[("PostgreSQL 17<br/>base SonarQube")]
    end
    jobs["Conteneurs des jobs CI"]
    timer["Minuteur systemd<br/>gitlab-backup"]
    bk[("Archives locales<br/>/srv/backups/gitlab")]
  end

  offsite[("Copie hors site<br/>chiffrée, règle 3-2-1")]
  harbor["Harbor<br/>registre d'images, optionnel"]

  dev -- "HTTPS 443" --> rp
  rp -- "HTTP 127.0.0.1:8080" --> gl
  dev -- "git SSH 2222" --> gl
  runner -- "API jobs" --> gl
  runner -- "docker.sock" --> jobs
  jobs -- "analyse" --> sq
  sq --> sqdb
  jobs -- "push / pull" --> harbor
  timer -- "gitlab-backup.sh" --> gl
  timer --> bk
  bk -- "rsync ou restic" --> offsite
  ops -- "SSH 22" --> host
```

## Composants

| Composant | Image (épinglée dans `compose/.env.example`) | Données persistantes | Exposition |
| --- | --- | --- | --- |
| GitLab CE | `gitlab/gitlab-ce:19.6.3-ce.0` | volumes `gitlab_config`, `gitlab_data`, `gitlab_logs`, `gitlab_backups` | HTTP sur `127.0.0.1:8080` (derrière le proxy TLS), SSH git sur `2222` |
| GitLab Runner | `gitlab/gitlab-runner:alpine-v19.6.2` | volume `gitlab_runner_config` | aucune (connexions sortantes vers GitLab) |
| SonarQube Community | `sonarqube:26.12.0.136340-community` | volumes `sonarqube_data`, `sonarqube_extensions`, `sonarqube_logs` | HTTP sur `127.0.0.1:9000` |
| PostgreSQL (SonarQube) | `postgres:17.12-alpine` | volume `sonarqube_db` | aucune (réseau interne) |

Chaque service a un healthcheck, des limites de CPU et de mémoire, une rotation des
journaux Docker (5 x 20 Mo) et une politique `restart: unless-stopped`.

## Flux réseau

| Source | Destination | Port | Usage |
| --- | --- | --- | --- |
| Utilisateurs | reverse proxy de l'hôte | 443/tcp | interface web, API, git HTTPS |
| Utilisateurs | conteneur GitLab | 2222/tcp | git over SSH |
| Exploitation | hôte | 22/tcp | SSH d'administration (clé uniquement, comptes listés) |
| Reverse proxy | GitLab | 127.0.0.1:8080 | HTTP local |
| Runner | GitLab | réseau interne `forge_net` | récupération des jobs |
| Hôte | GitLab | 127.0.0.1:8080/-/readiness | sondes (liste blanche `GITLAB_MONITORING_WHITELIST`) |

Les sondes `/-/readiness`, `/-/liveness` et `/-/metrics` ne répondent qu'aux adresses de
la liste blanche : localhost et le sous-réseau Docker de la stack (fixé à
`172.30.0.0/24`), d'où passent les requêtes émises depuis l'hôte.

## Choix de conception

- **GitLab Omnibus en conteneur.** PostgreSQL, Redis et Gitaly sont intégrés : un seul
  conteneur à sauvegarder, à monter de version et à surveiller. C'est l'architecture
  recommandée par GitLab jusqu'à environ 1 000 utilisateurs ; au-delà, il faut passer
  aux architectures de référence (services séparés, ou chart Helm).
- **TLS terminé par l'hôte.** GitLab écoute en HTTP sur le port 80 du conteneur
  (`nginx['listen_https'] = false`), publié seulement sur `127.0.0.1`. Le reverse proxy
  gère les certificats et transmet `X-Forwarded-For`, accepté depuis
  `GITLAB_TRUSTED_PROXIES`.
- **Sous-réseau Docker fixe.** Il rend la liste blanche des sondes et des proxys
  prévisible, au lieu d'ouvrir tout `172.16.0.0/12`.
- **SonarQube dans un profil Compose.** `docker compose up -d` ne démarre que la forge ;
  `--profile qualite` ajoute SonarQube et sa base. Les deux peuvent vivre sur des
  serveurs différents sans changer le fichier.
- **Runner sur le même hôte : acceptable en recette, à éviter en production.** L'exécuteur
  docker monte le socket Docker, ce qui donne aux jobs un accès équivalent à root sur
  l'hôte. En production : runner sur un hôte dédié, ou Docker rootless (voir
  [securite.md](securite.md)).
- **Sauvegardes hors du conteneur.** Les archives sont copiées sur l'hôte, avec
  `gitlab-secrets.json` dans une archive séparée et des empreintes SHA-256, puis doivent
  partir hors site.
- **Versions épinglées partout.** Images Docker, collections Ansible, outils de lint et
  actions CI. Une montée de version est un changement volontaire, relu et testé.

## Dimensionnement indicatif

| Utilisateurs actifs | vCPU | RAM | Disque |
| --- | --- | --- | --- |
| jusqu'à 100 | 4 | 8 Go (GitLab) + 4 Go (SonarQube) | 100 Go SSD + 2 fois le volume des dépôts pour les sauvegardes |
| 100 à 500 | 8 | 16 Go + 4 Go | selon dépôts, artefacts et paquets |

`GITLAB_PUMA_WORKERS`, `GITLAB_SIDEKIQ_CONCURRENCY` et les limites `GITLAB_CPUS` /
`GITLAB_MEMORY` se règlent dans `.env` (ou dans l'inventaire Ansible).

## Hors périmètre

- Haute disponibilité et GitLab Geo (édition EE).
- Registre d'images : voir [harbor.md](harbor.md), à installer sur un hôte séparé.
- Supervision (Prometheus, alertes) : les sondes et `/-/metrics` sont prêtes à être
  collectées, mais aucun serveur de supervision n'est fourni.
