# Sécurité et durcissement

Ce document relie les mesures appliquées par ce dépôt aux recommandations de l'ANSSI,
puis liste le durcissement de GitLab lui-même. La correspondance est indicative : à
relire avec la version en vigueur des guides et l'analyse de risque de l'organisation.

Références :

- ANSSI, *Guide d'hygiène informatique* (42 mesures) ;
- ANSSI, *Recommandations de configuration d'un système GNU/Linux* ;
- ANSSI, *Recommandations pour un usage sécurisé d'(Open)SSH* ;
- ANSSI, *Recommandations de sécurité relatives au déploiement de conteneurs Docker*.

## Correspondance avec le guide d'hygiène

| Thème du guide | Ce que fait ce dépôt | Reste à l'organisation |
| --- | --- | --- |
| Connaître le système d'information | inventaire Ansible versionné, versions épinglées, schéma d'architecture | cartographie globale, registre des traitements |
| Authentifier et contrôler les accès | SSH par clé uniquement, `root` interdit, `AllowUsers`, compte d'administration nominatif, sudo journalisé | politique de mots de passe, 2FA obligatoire dans GitLab (voir plus bas), revue des comptes |
| Sécuriser les postes | hors périmètre | postes d'administration dédiés et à jour |
| Sécuriser le réseau | UFW refus par défaut, GitLab et SonarQube publiés sur `127.0.0.1`, sous-réseau Docker dédié, sondes en liste blanche, `fail2ban` | filtrage en amont, VPN ou bastion pour l'administration |
| Sécuriser l'administration | administration par SSH et Ansible uniquement, secrets dans Ansible Vault, `.env` en mode 600 | coffre de secrets d'équipe, traçabilité des interventions |
| Gérer le nomadisme | hors périmètre | accès distants via VPN |
| Maintenir le système à jour | `unattended-upgrades` (sécurité), runbook de montée de version de GitLab, CI hebdomadaire qui redémarre la stack | veille des avis de sécurité GitLab et des bulletins CERT-FR |
| Superviser, auditer, réagir | `LogLevel VERBOSE` pour SSH, journald, rotation des journaux Docker, sondes de santé | collecte centralisée des journaux, alertes, revue des journaux d'audit |
| Sauvegarder | sauvegarde quotidienne avec secrets séparés, empreintes, restauration testée en CI et chaque mois, PRA | copie hors site immuable, exercice annuel |

## Durcissement du système (rôle `hardening`)

| Mesure | Détail |
| --- | --- |
| SSH | `PermitRootLogin no`, authentification par clé seule, `MaxAuthTries 3`, `LoginGraceTime 30`, pas de redirection X11, d'agent ni de ports, `AllowUsers` obligatoire (le rôle refuse une liste vide pour éviter de perdre l'accès) |
| Pare-feu | UFW : entrant refusé par défaut, SSH avec limitation de débit, ports listés dans `hardening_ufw_allowed_tcp_ports` |
| fail2ban | prison `sshd` sur le journal systemd, bannissement par UFW |
| Mises à jour | `unattended-upgrades` quotidien ; paquets Docker exclus (leur mise à jour redémarre les conteneurs : fenêtre de maintenance) |
| Noyau | redirections ICMP et routage source refusés, `rp_filter`, SYN cookies, `kptr_restrict`, `dmesg_restrict`, `ptrace_scope`, liens protégés |
| Comptes | compte d'administration non root ; le rôle `common` refuse de tourner avec la clé SSH d'exemple |
| Heure | `chrony` actif (journaux horodatés de façon fiable) |

## Docker : points d'attention

- **Les ports publiés par Docker contournent UFW.** Docker écrit ses propres règles
  iptables. Parades appliquées : GitLab HTTP et SonarQube publiés sur `127.0.0.1`
  seulement ; seul le SSH git (2222) est publié sur toutes les interfaces. Pour filtrer
  davantage, ajouter des règles dans la chaîne `DOCKER-USER`.
- **Socket Docker du runner.** L'exécuteur docker monte `/var/run/docker.sock` : un job
  malveillant peut prendre le contrôle de l'hôte. En production : runner sur un hôte
  dédié et jetable, Docker rootless, ou construction d'images sans démon (Buildah,
  Kaniko). Ne jamais activer `privileged` sans besoin.
- `no-new-privileges` est appliqué au runner, à SonarQube et à PostgreSQL.
- `live-restore` garde les conteneurs actifs pendant un redémarrage du démon.
- Personne n'est ajouté au groupe `docker` par défaut (droit équivalent à root).
- Images épinglées par version ; pour aller plus loin, épingler par empreinte
  (`image@sha256:...`) et scanner les images (Trivy, ou Harbor).

## Durcissement de GitLab

Réglages à faire dans Admin > Paramètres après l'installation (vérifier leur
disponibilité selon l'édition et la version) :

- [ ] désactiver l'inscription libre, ou la limiter à un domaine avec validation par un
      administrateur ;
- [ ] imposer l'authentification à deux facteurs à tous les utilisateurs ;
- [ ] visibilité par défaut des projets et groupes : privée ; restreindre la visibilité
      publique ;
- [ ] activer le mode administrateur (ré-authentification pour les actions
      d'administration) ;
- [ ] imposer une date d'expiration aux jetons d'accès personnels ;
- [ ] interdire aux webhooks et intégrations les requêtes vers le réseau local ;
- [ ] activer les limites de débit (API, connexions, Git over HTTP) ;
- [ ] branches protégées par défaut, fusion après revue ;
- [ ] détection de secrets dans les pipelines (gabarit `Secret-Detection`) ;
- [ ] SMTP configuré pour les notifications de sécurité (nouvelle connexion, 2FA) ;
- [ ] désactiver Gravatar et toute ressource externe non nécessaire.

## Secrets

- `compose/.env` est créé par `scripts/init-env.sh` (secrets aléatoires, mode 600) et
  ignoré par git.
- Côté Ansible, les secrets vivent dans `group_vars/all/vault.yml`, chiffré avec
  `ansible-vault` ; le modèle `vault.example.yml` ne contient que des valeurs factices,
  refusées par les rôles.
- Dans la CI : variables masquées et protégées (jetons SonarQube, comptes robots
  Harbor) ; jamais de secret dans `.gitlab-ci.yml`.
- La CI de ce dépôt lance Trivy (configuration et secrets) et CodeQL à chaque push.
