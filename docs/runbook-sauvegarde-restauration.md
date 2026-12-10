# Runbook : sauvegarde, restauration et test de restauration

Une sauvegarde qui n'a jamais été restaurée n'est qu'une hypothèse. Ce dépôt teste la
restauration **à chaque push** dans la CI (job `smoke-gitlab`) ; en exploitation, un test
de restauration manuel a lieu chaque mois en recette.

## Ce qui est sauvegardé

`scripts/gitlab-backup.sh` produit trois fichiers par sauvegarde :

| Fichier | Contenu | Produit par |
| --- | --- | --- |
| `<id>_gitlab_backup.tar` | base PostgreSQL, dépôts git (Gitaly), wikis, uploads, artefacts CI, LFS, paquets, fichiers sécurisés CI, pages, états Terraform | `gitlab-backup create STRATEGY=copy` |
| `<id>_gitlab_config.tar` | `gitlab-secrets.json`, `gitlab.rb`, clés SSH d'hôte (`ssh_host_*`) | export de `/etc/gitlab` |
| `<id>.sha256` | empreintes SHA-256 des deux archives | `sha256sum` |

`<id>` vaut par exemple `1796862135_2026_12_10_19.6.3` : horodatage, date, **version de
GitLab**. Une archive ne se restaure que sur exactement la même version.

> **`gitlab-backup` n'inclut pas `gitlab-secrets.json`.** Sans ce fichier, la base
> restaurée contient des valeurs chiffrées illisibles : variables CI, jetons des
> runners, secrets 2FA, intégrations. C'est l'erreur de restauration la plus fréquente.
> L'archive de configuration est donc produite à chaque sauvegarde.

Non sauvegardé par défaut : le registre de conteneurs intégré (désactivé dans cette
stack, voir [harbor.md](harbor.md)) et la configuration du runner (`config.toml`), qui
se recrée en réenregistrant le runner.

## Planification et rétention

- Le rôle Ansible `backup` installe `gitlab-backup.service` et `gitlab-backup.timer`
  (chaque nuit à 2 h 30, étalé sur 15 minutes, rattrapé au démarrage si le serveur
  était éteint).
- Rétention locale : `backup_keep_days` (14 jours par défaut, 30 en production dans
  l'inventaire d'exemple). Dans le conteneur, l'archive est supprimée dès qu'elle est
  copiée sur l'hôte.
- Journal : `journalctl -u gitlab-backup.service`.

## Règle 3-2-1 et copie hors site

Trois copies, sur deux supports, dont une hors site. Le serveur ne garde que la copie
locale : il faut une copie hors site, par exemple avec restic vers un stockage objet
compatible S3 (chiffré, avec verrouillage d'objet contre les rançongiciels) :

```bash
restic -r s3:https://stockage.example.org/sauvegardes-gitlab backup /srv/backups/gitlab
restic -r s3:https://stockage.example.org/sauvegardes-gitlab forget --keep-daily 14 --keep-monthly 12 --prune
```

**Séparer les secrets des données** : l'archive `_gitlab_config.tar` donne, avec
l'archive de données, un accès complet à l'instance. La stocker dans un autre coffre
(gestionnaire de secrets, autre dépôt restic avec une autre clé).

## Sauvegarde manuelle

Avant toute intervention :

```bash
# depuis le poste d'exploitation
ansible-playbook playbooks/backup.yml --limit forge_production

# ou directement sur le serveur
sudo /opt/gitlab-ops/scripts/gitlab-backup.sh --dest /srv/backups/gitlab
```

Le script affiche à la fin `BACKUP_FILE=...`, `CONFIG_FILE=...` et `CHECKSUM_FILE=...`.

## Restauration

Pré-requis :

- la stack tourne, avec **la même version de GitLab** que la sauvegarde (le script le
  vérifie et s'arrête sinon) ;
- les trois fichiers sont dans le même dossier ;
- les utilisateurs sont prévenus : la restauration écrase toutes les données.

```bash
sudo /opt/gitlab-ops/scripts/gitlab-restore.sh \
  --backup /srv/backups/gitlab/1796862135_2026_12_10_19.6.3_gitlab_backup.tar
```

Le script :

1. vérifie les empreintes SHA-256 et la version ;
2. demande de taper `RESTAURER` (ou `--yes` pour l'automatisation) ;
3. copie l'archive dans le conteneur, restaure `gitlab-secrets.json` et les clés SSH
   d'hôte (`--with-gitlab-rb` pour restaurer aussi `gitlab.rb`) ;
4. arrête Puma et Sidekiq, lance `gitlab-backup restore`, puis redémarre le conteneur
   (le `reconfigure` est automatique au démarrage).

Ensuite :

```bash
/opt/gitlab-ops/scripts/post-upgrade-check.sh --wait 900 --deep --token "$GITLAB_TOKEN"
```

`--deep` lance `gitlab-rake gitlab:doctor:secrets` : si des valeurs ne se déchiffrent
pas, le `gitlab-secrets.json` restauré ne correspond pas à la base.

Enfin, réenregistrer les runners si le serveur a été reconstruit
(`scripts/register-runner.sh`).

## Test de restauration mensuel (en recette)

| Étape | Attendu |
| --- | --- |
| 1. Copier la dernière sauvegarde de production sur la recette | 3 fichiers, empreintes valides |
| 2. Aligner la version de GitLab de la recette sur celle de l'archive | `post-upgrade-check.sh` indique la bonne version |
| 3. `gitlab-restore.sh --backup ... --yes` | fin sans erreur |
| 4. `post-upgrade-check.sh --wait 900 --deep` | tous les contrôles OK |
| 5. Contrôles manuels : un projet récent, son dépôt, une variable CI masquée, un pipeline | données présentes, variable lisible |
| 6. Noter la durée totale et la date de l'archive | RTO et RPO mesurés |

Consigner le résultat (date, archive, durée, anomalies) dans le cahier d'exploitation.

## Ce que la CI vérifie à chaque push

Le job `smoke-gitlab` de `.github/workflows/ci.yml`, sur un vrai GitLab CE :

1. crée un projet avec un dépôt (données d'avant la sauvegarde) ;
2. lance `gitlab-backup.sh` ;
3. crée un second projet (données d'après la sauvegarde) ;
4. lance `gitlab-restore.sh --yes` puis attend `/-/readiness` ;
5. vérifie que le premier projet et son dépôt sont là, que le second a disparu, que les
   secrets se déchiffrent et que la version est la bonne.

## Dépannage

| Symptôme | Cause probable | Action |
| --- | --- | --- |
| `versions différentes` | l'instance n'a pas la version de l'archive | démarrer l'image `gitlab/gitlab-ce:<version>-ce.0` de l'archive, puis restaurer |
| `gitlab:doctor:secrets` signale des échecs | mauvais `gitlab-secrets.json` | restaurer l'archive `_gitlab_config.tar` du même `<id>` |
| `empreintes invalides` | archive tronquée ou altérée | reprendre une autre copie (hors site) |
| sauvegarde lente ou disque plein | gros artefacts ou paquets | `--skip artifacts` en complément d'une sauvegarde du stockage objet, ou plus d'espace disque |
| erreurs `must be owner of extension` pendant la restauration | message connu de PostgreSQL | sans conséquence si la restauration se termine |
