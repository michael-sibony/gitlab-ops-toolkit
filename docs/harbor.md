# Registre d'images : mise en place de Harbor

Harbor n'est **pas** dans la stack Compose de ce dépôt : c'est un produit à part entière
(une dizaine de conteneurs), installé avec son propre outil. Ce document décrit sa mise
en place à côté de la forge et son raccordement à GitLab CI.

## Pourquoi Harbor plutôt que le registre intégré de GitLab

| Besoin | Harbor |
| --- | --- |
| Scanner les images à l'envoi | Trivy intégré, rapport par image |
| Bloquer les images vulnérables | politique « empêcher le pull » au-delà d'une sévérité |
| Limiter Docker Hub | projet « proxy cache » qui met en cache les images publiques |
| Comptes de service limités | comptes robots par projet, durée de vie limitée |
| Nettoyage | règles de rétention et ramasse-miettes planifié |
| Immuabilité | tags immuables (une version publiée ne change plus) |
| Signature | Cosign ou Notation, vérification avant déploiement |
| Plusieurs sites | réplication vers un autre Harbor |

Le registre intégré de GitLab reste suffisant pour une petite équipe sans ces besoins.

## Installation (hôte séparé recommandé)

1. Serveur durci avec les rôles `common`, `hardening` et `docker` de ce dépôt
   (`ansible-playbook playbooks/site.yml --tags common,hardening,docker`).
2. Télécharger l'installeur hors ligne depuis les publications officielles de Harbor
   (<https://github.com/goharbor/harbor/releases>), vérifier sa signature, le décompresser
   dans `/opt/harbor`.
3. Copier `harbor.yml.tmpl` en `harbor.yml` et régler au minimum :
   ```yaml
   hostname: registry.example.org
   https:
     port: 443
     certificate: /etc/ssl/registry/fullchain.pem
     private_key: /etc/ssl/registry/privkey.pem
   harbor_admin_password: <secret du vault, changé à la première connexion>
   database:
     password: <secret du vault>
   data_volume: /srv/harbor
   trivy:
     ignore_unfixed: false
     skip_update: false
   log:
     level: info
     local:
       rotate_count: 50
       rotate_size: 200M
       location: /var/log/harbor
   ```
4. Lancer `./install.sh --with-trivy`.
5. Ouvrir 443/tcp dans UFW (`hardening_ufw_allowed_tcp_ports`).

## Configuration

- [ ] Changer le mot de passe `admin`, brancher l'authentification sur l'annuaire
      (LDAP ou OIDC, par exemple GitLab lui-même comme fournisseur OIDC).
- [ ] Désactiver l'auto-inscription.
- [ ] Un projet **privé** par équipe ou produit ; pas de projet public.
- [ ] Sur chaque projet : scan automatique à l'envoi, et « empêcher le pull des images
      vulnérables » à partir de la sévérité *Critical* (puis *High* quand l'équipe est
      prête).
- [ ] Règle d'immuabilité sur les tags de version (`v*`, `[0-9]*`).
- [ ] Règle de rétention : garder les 10 derniers tags et tout ce qui a été tiré depuis
      moins de 30 jours ; ramasse-miettes chaque semaine.
- [ ] Projet `dockerhub` de type **proxy cache** vers Docker Hub, pour que la CI tire
      `registry.example.org/dockerhub/library/python:3.13-slim` au lieu de Docker Hub.
- [ ] Un **compte robot** par projet et par usage (pousser depuis la CI, tirer depuis
      la production), avec expiration.

## Raccordement à GitLab CI

Variables CI au niveau du groupe GitLab (masquées, protégées) : `HARBOR_HOST`,
`HARBOR_ROBOT_USER`, `HARBOR_ROBOT_TOKEN`.

```yaml
build-image:
  stage: build
  image: docker:29.10-cli
  services:
    - docker:29.10-dind
  variables:
    IMAGE: ${HARBOR_HOST}/mon-projet/mon-service
  before_script:
    - echo "$HARBOR_ROBOT_TOKEN" | docker login "$HARBOR_HOST" -u "$HARBOR_ROBOT_USER" --password-stdin
  script:
    - docker build --pull -t "$IMAGE:$CI_COMMIT_SHORT_SHA" .
    - docker push "$IMAGE:$CI_COMMIT_SHORT_SHA"
  rules:
    - if: $CI_COMMIT_BRANCH == $CI_DEFAULT_BRANCH
```

Pour éviter le mode privilégié de Docker-in-Docker, construire avec Buildah ou Kaniko
sur un runner dédié.

Côté runner, utiliser le proxy cache pour les images des jobs : `image:
registry.example.org/dockerhub/library/alpine:3.24`.

## Sauvegarde et exploitation

- Sauvegarder la base PostgreSQL de Harbor (`pg_dump` dans le conteneur
  `harbor-db`) et le dossier `data_volume` (ou le stockage objet si le registre est sur
  S3), ainsi que `harbor.yml` et les certificats.
- Montée de version : suivre le guide officiel (migration de `harbor.yml` avec l'outil
  `prepare`, sauvegarde de la base avant), en recette d'abord, comme pour GitLab.
- Supervision : `GET /api/v2.0/health` renvoie l'état de chaque composant ; Harbor
  expose aussi des métriques Prometheus (à activer dans `harbor.yml`).
