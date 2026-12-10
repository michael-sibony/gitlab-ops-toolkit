# Runbook : montée de version de GitLab

Ce runbook s'applique à chaque montée de version, de la plus petite (correctif de
sécurité) à la plus grosse (plusieurs versions majeures). La règle ne change pas :
**recette d'abord, une étape à la fois, sauvegarde vérifiée avant chaque étape.**

## Principes

1. **Arrêts obligatoires.** GitLab impose de passer par certaines versions (*required
   upgrade stops*, aujourd'hui x.2, x.5, x.8 et x.11). On ne les saute jamais :
   les migrations de base de données en dépendent.
2. **Une étape = une version.** On attend la fin des migrations d'arrière-plan avant
   l'étape suivante.
3. **Pas de rétrogradation.** Une version de GitLab ne se « redescend » pas : le retour
   arrière passe par la restauration de la sauvegarde prise juste avant l'étape.
4. **La recette reçoit une copie des données de production**, restaurée depuis la
   dernière sauvegarde, pour mesurer la vraie durée des migrations.

```mermaid
flowchart TD
  A["Calculer le chemin<br/>gitlab-upgrade-path"] --> B["Recette : restaurer<br/>la sauvegarde de production"]
  B --> C["Étape suivante du chemin<br/>playbook upgrade.yml"]
  C --> D{"Contrôles OK ?<br/>post-upgrade-check.sh --deep"}
  D -- non --> E["Analyser, corriger,<br/>ou restaurer et rejouer"]
  E --> C
  D -- oui --> F{"Dernière étape ?"}
  F -- non --> G["Attendre la fin des<br/>migrations d'arrière-plan"]
  G --> C
  F -- oui --> H["Tests fonctionnels en recette,<br/>durées notées"]
  H --> I["Production : même chemin,<br/>dans la fenêtre annoncée"]
```

## 1. Préparation (une semaine avant)

- [ ] Calculer le chemin :
  ```bash
  gitlab-upgrade-path "$(docker compose exec -T gitlab cat /opt/gitlab/embedded/service/gitlab-rails/VERSION)" 19.6.3
  ```
  puis **le comparer** avec la documentation officielle et l'outil officiel
  (<https://docs.gitlab.com/update/upgrade_paths/>).
- [ ] Lire les notes de version de **chaque** étape : changements cassants,
  fonctionnalités retirées, actions manuelles, versions de PostgreSQL requises.
- [ ] Vérifier la compatibilité des runners (GitLab recommande la même version
  majeure.mineure que l'instance) et des intégrations (SSO, webhooks, API utilisées
  par des scripts internes).
- [ ] Vérifier l'espace disque : au moins 2 fois la taille de la dernière sauvegarde de
  libre, plus environ 3 Go par image GitLab téléchargée.
- [ ] Vérifier que la dernière restauration testée date de moins d'un mois
  ([runbook sauvegarde](runbook-sauvegarde-restauration.md)).
- [ ] Planifier la fenêtre de production (durée mesurée en recette + 50 %), prévenir les
  utilisateurs, nommer qui décide d'un retour arrière.

## 2. Recette

1. Restaurer en recette la dernière sauvegarde de production
   ([procédure](runbook-sauvegarde-restauration.md#restauration)).
2. Pour chaque étape du chemin, dans l'ordre :
   ```bash
   cd ansible
   ansible-playbook playbooks/upgrade.yml -e gitlab_upgrade_target=19.5.10-ce.0
   ```
   Le playbook :
   - refuse une cible qui sauterait un arrêt obligatoire (il appelle
     `tools/upgrade-path`) ;
   - refuse de partir si des migrations d'arrière-plan sont en cours ;
   - lance une sauvegarde complète ;
   - change la version dans `.env`, recrée le conteneur et attend `/-/readiness` ;
   - lance `post-upgrade-check.sh --deep` (sondes, page de connexion, version,
     migrations, déchiffrement des secrets).
3. Entre deux étapes, attendre que les migrations d'arrière-plan soient terminées :
   ```bash
   /opt/gitlab-ops/scripts/post-upgrade-check.sh --deep --strict
   ```
   ou Admin > Monitoring > Background migrations.
4. Tests fonctionnels après la dernière étape :
   - [ ] connexion (compte local et SSO s'il y en a un) ;
   - [ ] `git clone`, `git push` en HTTPS et en SSH ;
   - [ ] création d'une merge request, commentaire, fusion ;
   - [ ] pipeline complet sur un projet type (runner, cache, artefacts) ;
   - [ ] analyse SonarQube et quality gate depuis la CI ;
   - [ ] webhooks et intégrations critiques.
5. Noter la durée de chaque étape et toute action manuelle : elles alimentent le plan
   de production.

## 3. Production

1. **H-24** : rappel aux utilisateurs ; message de diffusion dans GitLab
   (Admin > Messages).
2. **H-0** :
   - mettre les runners en pause (Admin > CI/CD > Runners) pour ne pas couper des jobs ;
   - vérifier qu'aucune migration d'arrière-plan n'est en cours ;
   - lancer une sauvegarde manuelle et **vérifier ses empreintes** :
     ```bash
     ansible-playbook playbooks/backup.yml --limit forge_production
     ```
3. Dérouler les étapes exactement comme en recette :
   ```bash
   ansible-playbook playbooks/upgrade.yml -e upgrade_hosts=forge_production \
     -e gitlab_upgrade_target=19.5.10-ce.0
   ```
4. Après la dernière étape : tests fonctionnels rapides, reprise des runners, fin du
   message de diffusion.
5. Mettre à jour la version épinglée dans l'inventaire (`gitlab_stack_gitlab_version`)
   et dans `compose/.env.example`, puis committer.

## 4. Retour arrière

À décider **avant** de commencer : qui décide, et jusqu'à quelle heure on peut revenir
en arrière dans la fenêtre.

Critères : une sonde reste en échec plus de 30 minutes après l'étape, la page de
connexion ne répond pas, `gitlab:doctor:secrets` signale des erreurs, ou un test
fonctionnel critique échoue sans correctif connu.

Procédure :

1. Remettre la version de l'étape précédente dans `.env` (ou dans l'inventaire) et
   recréer le conteneur : `docker compose up -d gitlab`.
2. Restaurer la sauvegarde prise **juste avant** l'étape :
   ```bash
   /opt/gitlab-ops/scripts/gitlab-restore.sh --backup /srv/backups/gitlab/<id>_gitlab_backup.tar
   ```
3. Attendre `/-/readiness`, puis `post-upgrade-check.sh --deep`.
4. Les écritures faites après la sauvegarde sont perdues : c'est pour cela que les
   runners sont en pause et que les utilisateurs sont prévenus.
5. Ouvrir un ticket avec les journaux (`docker compose logs gitlab`,
   `/var/log/gitlab/gitlab-rails/production.log`) et replanifier.

## 5. Après la montée de version

- [ ] Mettre à jour les runners (`GITLAB_RUNNER_VERSION`).
- [ ] Supprimer les anciennes images : `docker image prune --filter "until=168h"`.
- [ ] Vérifier la sauvegarde de la nuit suivante.
- [ ] Mettre à jour ce runbook si une étape a surpris.
