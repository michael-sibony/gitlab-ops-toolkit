# gitlab-upgrade-path

Petit outil en ligne de commande (Python, bibliothèque standard uniquement) qui calcule
le chemin de montée de version d'une instance GitLab auto-hébergée en respectant les
**arrêts obligatoires** (*required upgrade stops*).

> **À vérifier avant usage.** La liste des arrêts est une donnée, relevée à la main dans
> [`src/gitlab_upgrade_path/data/upgrade_stops.json`](src/gitlab_upgrade_path/data/upgrade_stops.json)
> (source : `config/upgrade_path.yml` du dépôt GitLab, relevé du 10/12/2026). Avant une
> montée de version de production, comparez toujours le résultat avec la
> [documentation officielle](https://docs.gitlab.com/update/upgrade_paths/) et
> l'[outil officiel](https://gitlab-com.gitlab.io/support/toolbox/upgrade-path/).

## Installation

```bash
pip install ./tools/upgrade-path          # ou : pip install -e "./tools/upgrade-path[dev]"
```

Sans installation : `PYTHONPATH=tools/upgrade-path/src python3 -m gitlab_upgrade_path ...`

Avec Docker (image non root, construite et scannée par Trivy dans la CI) :

```bash
docker build -t gitlab-upgrade-path tools/upgrade-path
docker run --rm gitlab-upgrade-path 17.2.4 19.6.3
```

## Utilisation

```console
$ gitlab-upgrade-path 18.9.2 19.6.3
Chemin de montée de version GitLab CE : 18.9.2 -> 19.6.3
Arrêts relevés le 2026-12-10 (https://gitlab.com/gitlab-org/gitlab/-/blob/master/config/upgrade_path.yml).
À vérifier dans la documentation officielle GitLab avant usage.

 N°  Version   Étape                                Image Docker
  1  18.11.x   arrêt obligatoire                    gitlab/gitlab-ce:18.11.<dernier-correctif>-ce.0
  2  19.2.x    arrêt obligatoire                    gitlab/gitlab-ce:19.2.<dernier-correctif>-ce.0
  3  19.5.x    arrêt obligatoire                    gitlab/gitlab-ce:19.5.<dernier-correctif>-ce.0
  4  19.6.3    version cible                        gitlab/gitlab-ce:19.6.3-ce.0
...
```

Options utiles :

| Option | Effet |
| --- | --- |
| `--format json` | sortie JSON (utilisée par `ansible/playbooks/upgrade.yml`) |
| `--edition ee` | images `gitlab/gitlab-ee` |
| `--skip-conditional` | ignore les arrêts conditionnels (ex. 17.1), avec un avertissement |
| `--stops-file FICHIER` | utilise une autre liste d'arrêts (même format JSON) |

Codes de sortie : `0` chemin calculé, `1` rétrogradation demandée (impossible : il faut
restaurer une sauvegarde), `2` version ou fichier d'arrêts invalide.

## Règles appliquées

1. Chaque arrêt strictement compris entre la version actuelle et la cible devient une
   étape, au **dernier correctif** de cet arrêt.
2. Si la version actuelle est elle-même un arrêt, la première étape est son dernier
   correctif (à ignorer si c'est déjà le cas).
3. La cible est toujours la dernière étape ; une cible sans correctif (`19.6`) veut dire
   « dernier correctif de 19.6 ».
4. Les arrêts conditionnels sont inclus par défaut : c'est le choix prudent.
5. Au-delà du dernier arrêt connu, l'outil prévient que la liste est peut-être périmée.

Entre deux étapes, attendre la fin des migrations d'arrière-plan
(Admin > Monitoring > Background migrations) : `scripts/post-upgrade-check.sh --deep`
le vérifie.

## Tests

```bash
cd tools/upgrade-path
pip install -e ".[dev]"
ruff check . && ruff format --check .
pytest --cov
```

La couverture minimale exigée est de 90 % (elle est de 100 % aujourd'hui).
