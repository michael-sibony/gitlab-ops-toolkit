# Plan de reprise d'activité (PRA) de la forge

Ce document décrit comment remettre la forge en service après un incident majeur. Les
valeurs entre crochets sont à adapter à chaque organisation.

## Objectifs

| Indicateur | Cible | Comment elle est tenue |
| --- | --- | --- |
| RPO (perte de données maximale) | 24 h | sauvegarde chaque nuit ; sauvegarde manuelle avant chaque intervention |
| RTO (durée maximale d'interruption) | 4 h | reconstruction automatisée (Ansible) + restauration testée chaque mois |

Pour un RPO plus court : sauvegardes plus fréquentes (`backup_on_calendar`), ou
réplication du stockage. Le RTO réel est celui mesuré au dernier test : le noter ici.

| Dernier test complet | Durée mesurée | Archive utilisée |
| --- | --- | --- |
| [date] | [durée] | [identifiant] |

## Scénarios

| Scénario | Exemple | Réponse |
| --- | --- | --- |
| Erreur humaine limitée | projet ou groupe supprimé par erreur | restauration du projet depuis la suppression différée (Admin > Projets), sinon restauration en recette puis export/import du projet |
| Montée de version ratée | migrations en échec, instance instable | retour arrière du [runbook de montée de version](runbook-montee-de-version.md#4-retour-arrière) |
| Corruption de données | base PostgreSQL incohérente, disque défaillant | restauration de la dernière sauvegarde saine sur le même serveur |
| Perte du serveur | panne matérielle, VM supprimée | reconstruction complète (ci-dessous) |
| Compromission, rançongiciel | accès non autorisé, chiffrement des données | isolement, analyse, reconstruction complète sur un serveur neuf **depuis une copie hors site antérieure à la compromission**, rotation de tous les secrets |
| Perte du site ou de l'hébergeur | incident de datacenter | reconstruction complète chez un autre hébergeur depuis la copie hors site |

## Reconstruction complète

Pré-requis, conservés **hors de la forge** (elle peut être indisponible) :

- ce dépôt (clone local ou miroir) et l'inventaire Ansible de l'organisation ;
- le mot de passe du vault Ansible ;
- l'accès à la copie hors site et sa clé de chiffrement ;
- l'accès DNS pour repointer le nom de la forge.

Étapes :

1. **Serveur neuf** Debian 12/13 ou Ubuntu 22.04/24.04, même dimensionnement ou plus.
   Mettre son adresse dans l'inventaire.
2. **Socle** (environ 10 minutes) :
   ```bash
   ansible-playbook playbooks/site.yml --limit <nouvel-hôte> -u <compte-initial> --ask-vault-pass
   ```
   La stack démarre vide, avec la version de `gitlab_stack_gitlab_version`.
3. **Récupérer les archives** depuis la copie hors site dans `/srv/backups/gitlab` :
   `_gitlab_backup.tar`, `_gitlab_config.tar`, `.sha256` du même identifiant.
4. **Aligner la version** : si l'archive vient d'une autre version de GitLab, relancer le
   playbook avec `-e gitlab_stack_gitlab_version=<version de l'archive>-ce.0`.
5. **Restaurer** :
   ```bash
   sudo /opt/gitlab-ops/scripts/gitlab-restore.sh --backup /srv/backups/gitlab/<id>_gitlab_backup.tar
   sudo /opt/gitlab-ops/scripts/post-upgrade-check.sh --wait 900 --deep
   ```
6. **DNS et TLS** : repointer le nom, vérifier le certificat du reverse proxy.
7. **Runners** : réenregistrer chaque runner (`scripts/register-runner.sh`) ; supprimer
   dans Admin > CI/CD > Runners ceux qui ne reviendront pas.
8. **Contrôles fonctionnels** : connexion, clone, push, pipeline, analyse SonarQube.
9. **Communication** : annoncer le retour du service et la date de la dernière donnée
   restaurée (les commits poussés après doivent être repoussés depuis les postes).

Cas de compromission, en plus : nouveaux mots de passe et jetons partout (comptes admin,
jetons personnels, variables CI, jetons des runners, clés de déploiement), analyse des
journaux d'audit, déclaration aux autorités compétentes si des données personnelles sont
concernées.

## SonarQube

SonarQube n'est pas critique pour livrer du code : il est restauré après GitLab.
Sa base se sauvegarde avec `pg_dump` (voir [sonarqube.md](sonarqube.md)) ; l'index de
recherche se reconstruit seul au démarrage.

## Rôles et contacts

| Rôle | Personne | Joignable |
| --- | --- | --- |
| Décide du déclenchement du PRA | [responsable technique] | [téléphone] |
| Exécute la reconstruction | [exploitant d'astreinte] | [téléphone] |
| Communique aux utilisateurs | [référent] | [canal] |
| Hébergeur | [support] | [contrat, numéro] |

## Exercices

- **Chaque mois** : test de restauration en recette
  ([procédure](runbook-sauvegarde-restauration.md#test-de-restauration-mensuel-en-recette)).
- **Chaque année** : exercice de reconstruction complète sur un serveur neuf,
  chronométré, avec mise à jour du RTO mesuré ci-dessus.
- **À chaque push** : la CI du dépôt sauvegarde puis restaure un vrai GitLab
  (job `smoke-gitlab`), ce qui garantit que les scripts fonctionnent avec la version
  épinglée.
