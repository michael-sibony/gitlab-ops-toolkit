# Exploitation de SonarQube

SonarQube Community analyse le code poussé dans GitLab et bloque les pipelines dont le
nouveau code ne passe pas la quality gate.

## Démarrage

```bash
cd compose
docker compose --profile qualite up -d
```

Pré-requis du moteur de recherche intégré, sur l'hôte (le rôle Ansible `gitlab_stack`
les règle quand `gitlab_stack_sonarqube_enabled` vaut `true`) :

```bash
sysctl -w vm.max_map_count=524288 fs.file-max=131072
```

Si l'hôte ne peut pas être réglé (CI en Docker-in-Docker), mettre
`SONARQUBE_SEARCH_JAVA_OPTS=-Dnode.store.allow_mmap=false` dans `.env`, au prix des
performances.

## Mise en service : `scripts/sonarqube-bootstrap.sh`

Le script est idempotent : on peut le relancer sans risque. Il demande `curl` et `jq`.

```bash
export SONAR_ADMIN_PASSWORD='...'   # 12 caractères minimum, majuscule, minuscule, chiffre, symbole
./scripts/sonarqube-bootstrap.sh --wait 600 --project-key mon-groupe_mon-projet
```

1. Il remplace le mot de passe initial du compte `admin`.
2. Il crée la quality gate **Forge**, aligne ses conditions sur le tableau ci-dessous
   et en fait la gate par défaut. Les versions récentes de SonarQube pré-remplissent
   toute nouvelle gate : les conditions déjà présentes sont mises à jour, les autres
   sont créées.
3. Avec `--project-key`, il crée le projet et affiche `SONAR_TOKEN=...`, un jeton
   d'analyse limité à ce projet, à mettre en variable CI masquée et protégée.

## Quality gate « Forge »

Approche *Clean as You Code* : les conditions portent sur le **nouveau code**. On
n'exige pas de corriger tout l'existant d'un coup, mais rien de neuf ne doit dégrader
la qualité.

| Condition | Seuil d'échec | Pourquoi |
| --- | --- | --- |
| Nouveaux problèmes (`new_violations`) | plus de 0 | aucun nouveau bug, vulnérabilité ou problème de maintenabilité |
| Points sensibles de sécurité revus (`new_security_hotspots_reviewed`) | moins de 100 % | chaque point sensible est relu par un humain |
| Couverture du nouveau code (`new_coverage`) | moins de 80 % | le code ajouté est testé |
| Duplication du nouveau code (`new_duplicated_lines_density`) | plus de 3 % | pas de copier-coller |

À adapter par projet si besoin (Admin > Quality Gates), mais **toute exception doit
être écrite et datée**.

## Intégration dans GitLab CI

Variables CI du projet (Settings > CI/CD > Variables) : `SONAR_HOST_URL` et
`SONAR_TOKEN` (masquée, protégée).

```yaml
sonarqube:
  stage: test
  image:
    name: sonarsource/sonar-scanner-cli:12.5.0.4351_8.5.0
    entrypoint: [""]
  variables:
    SONAR_USER_HOME: "${CI_PROJECT_DIR}/.sonar"
    GIT_DEPTH: "0"
  cache:
    key: sonar-${CI_JOB_NAME_SLUG}
    paths: [.sonar/cache]
  script:
    - sonar-scanner -Dsonar.qualitygate.wait=true
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

`sonar.qualitygate.wait=true` fait échouer le job si la gate échoue. La CI de ce dépôt
fait exactement cela sur `tools/upgrade-path` (job `smoke-sonarqube`), avec le rapport
de couverture de pytest (`sonar.python.coverage.reportPaths`).

**Limite de l'édition Community** : une seule branche analysée (la branche principale),
pas de décoration des merge requests. Pour analyser chaque merge request, il faut une
édition commerciale ; sinon, garder les tests et le lint dans les merge requests et
l'analyse SonarQube sur la branche principale.

## Sauvegarde

Seule la base PostgreSQL compte ; l'index de recherche se reconstruit au démarrage.

```bash
docker compose exec -T sonarqube-db pg_dump -U sonar -d sonar -Fc > sonar_$(date +%F).dump
# restauration, SonarQube arrêté :
docker compose exec -T sonarqube-db pg_restore -U sonar -d sonar --clean --if-exists < sonar_AAAA-MM-JJ.dump
```

## Montée de version

1. Lire les notes de version (migrations, plugins, version de PostgreSQL supportée).
2. Sauvegarder la base (ci-dessus).
3. Changer `SONARQUBE_VERSION` dans `.env`, puis `docker compose --profile qualite up -d`.
4. Si l'interface affiche une page de maintenance, lancer la migration :
   `curl -u admin:... -X POST http://127.0.0.1:9000/api/system/migrate_db`.
5. Vérifier `api/system/status` (`UP`), puis relancer une analyse sur un projet type.

Les plugins tiers dans `sonarqube_extensions` doivent être compatibles avec la nouvelle
version : les vérifier avant.

## Supervision

- `GET /api/system/status` : `UP`, `STARTING`, `DB_MIGRATION_NEEDED`... (sans
  authentification ; c'est le healthcheck du conteneur).
- `GET /api/system/health` : `GREEN`, `YELLOW`, `RED` (authentification admin ou code
  d'accès système `SONAR_WEB_SYSTEMPASSCODE`).

## Dépannage

| Symptôme | Cause | Action |
| --- | --- | --- |
| le conteneur redémarre en boucle, `max virtual memory areas vm.max_map_count is too low` | réglage noyau manquant | `sysctl -w vm.max_map_count=524288` |
| `DB_MIGRATION_NEEDED` après une montée de version | migration non lancée | `POST /api/system/migrate_db` |
| la gate passe alors que le code est mauvais | première analyse : pas encore de « nouveau code » | normal ; la gate s'applique dès la deuxième analyse |
| couverture à 0 % | chemin du rapport incorrect | vérifier `sonar.python.coverage.reportPaths` et des chemins relatifs dans `coverage.xml` |
