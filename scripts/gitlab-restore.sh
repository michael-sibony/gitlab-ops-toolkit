#!/usr/bin/env bash
# Restauration de GitLab (stack Docker Compose) à partir des archives produites par
# gitlab-backup.sh. Écrase TOUTES les données de l'instance ciblée.
#
# Pré-requis : l'instance tourne déjà avec EXACTEMENT la même version de GitLab que
# celle de la sauvegarde (le nom de l'archive contient la version).
# Après le script : attendre /-/readiness puis lancer post-upgrade-check.sh --deep.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

COMPOSE_FILE="${COMPOSE_FILE:-${SCRIPT_DIR}/../compose/docker-compose.yml}"
BACKUP_FILE=""
CONFIG_FILE=""
ASSUME_YES=0
WITH_GITLAB_RB=0
CONTAINER_BACKUP_DIR="/var/opt/gitlab/backups"

usage() {
  cat <<EOF
Usage : $(basename "$0") --backup ARCHIVE [options]

  -b, --backup ARCHIVE        archive <id>_gitlab_backup.tar à restaurer (obligatoire)
  -c, --config ARCHIVE        archive <id>_gitlab_config.tar (défaut : à côté de --backup)
  -f, --compose-file FICHIER  fichier compose de la stack (défaut : ${COMPOSE_FILE})
      --with-gitlab-rb        restaure aussi gitlab.rb (par défaut : secrets et clés SSH)
  -y, --yes                   ne pas demander de confirmation
  -h, --help                  affiche cette aide
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -b | --backup) BACKUP_FILE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -c | --config) CONFIG_FILE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -f | --compose-file) COMPOSE_FILE="${2:?valeur manquante pour $1}"; shift 2 ;;
      --with-gitlab-rb) WITH_GITLAB_RB=1; shift ;;
      -y | --yes) ASSUME_YES=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "option inconnue : $1" ;;
    esac
  done
  [[ -n "${BACKUP_FILE}" ]] || { usage >&2; die "--backup est obligatoire"; }
  [[ -f "${BACKUP_FILE}" ]] || die "archive introuvable : ${BACKUP_FILE}"
  [[ "$(basename "${BACKUP_FILE}")" == *_gitlab_backup.tar ]] \
    || die "nom d'archive inattendu (attendu : <id>_gitlab_backup.tar)"
  [[ -f "${COMPOSE_FILE}" ]] || die "fichier compose introuvable : ${COMPOSE_FILE}"
}

verify_checksums() {
  local dir id sums
  dir="$(cd "$(dirname "${BACKUP_FILE}")" && pwd)"
  id="$(basename "${BACKUP_FILE}" _gitlab_backup.tar)"
  sums="${dir}/${id}.sha256"
  if [[ -f "${sums}" ]]; then
    log "Vérification des empreintes SHA-256"
    (cd "${dir}" && sha256sum --quiet -c "$(basename "${sums}")") || die "empreintes invalides"
  else
    log "Attention : pas de fichier ${id}.sha256, intégrité non vérifiée"
  fi
}

check_version() {
  local id="$1" backup_version running
  # <horodatage>_<AAAA>_<MM>_<JJ>_<version>[-ee]
  backup_version="$(sed -nE 's/^.*_([0-9]+\.[0-9]+\.[0-9]+)(-ee)?$/\1/p' <<<"${id}")"
  [[ -n "${backup_version}" ]] || die "version introuvable dans l'identifiant ${id}"
  running="$(gitlab_running_version)"
  log "Version de la sauvegarde : ${backup_version} ; version en service : ${running}"
  [[ "${backup_version}" == "${running}" ]] \
    || die "versions différentes : démarrez gitlab/gitlab-ce:${backup_version}-ce.0 avant de restaurer"
}

confirm() {
  if ((ASSUME_YES == 1)); then
    return 0
  fi
  [[ -t 0 ]] || die "pas de terminal pour confirmer : relancer avec --yes"
  local answer
  read -r -p "Toutes les données GitLab vont être écrasées. Taper RESTAURER pour continuer : " answer
  [[ "${answer}" == "RESTAURER" ]] || die "restauration annulée"
}

restore_config() {
  local members=() entry
  while IFS= read -r entry; do
    case "${entry}" in
      gitlab-secrets.json | ssh_host_*) members+=("${entry}") ;;
      gitlab.rb)
        if ((WITH_GITLAB_RB == 1)); then
          members+=("${entry}")
        fi
        ;;
      *) ;;
    esac
  done < <(tar -tf "${CONFIG_FILE}")
  grep -qx 'gitlab-secrets.json' <<<"$(printf '%s\n' "${members[@]}")" \
    || die "gitlab-secrets.json absent de ${CONFIG_FILE}"

  log "Restauration de la configuration : ${members[*]}"
  gitlab_exec tar -C /etc/gitlab -xf - "${members[@]}" <"${CONFIG_FILE}"
  gitlab_exec chmod 0600 /etc/gitlab/gitlab-secrets.json
}

main() {
  parse_args "$@"
  require_cmd docker sha256sum sed
  local id name
  name="$(basename "${BACKUP_FILE}")"
  id="${name%_gitlab_backup.tar}"
  CONFIG_FILE="${CONFIG_FILE:-$(dirname "${BACKUP_FILE}")/${id}_gitlab_config.tar}"
  [[ -f "${CONFIG_FILE}" ]] || die "archive de configuration introuvable : ${CONFIG_FILE}"

  verify_checksums
  check_version "${id}"
  confirm

  log "Copie de l'archive dans le conteneur"
  compose cp "${BACKUP_FILE}" "${GITLAB_SERVICE}:${CONTAINER_BACKUP_DIR}/${name}"
  gitlab_exec chown git:git "${CONTAINER_BACKUP_DIR}/${name}"

  restore_config

  log "Arrêt de puma et sidekiq"
  gitlab_exec gitlab-ctl stop puma >&2
  gitlab_exec gitlab-ctl stop sidekiq >&2

  log "Restauration de ${id} (plusieurs minutes selon le volume)"
  compose exec -T -e GITLAB_ASSUME_YES=1 "${GITLAB_SERVICE}" \
    gitlab-backup restore BACKUP="${id}" force=yes >&2
  gitlab_exec rm -f "${CONTAINER_BACKUP_DIR}/${name}"

  log "Redémarrage du conteneur (reconfigure automatique au démarrage)"
  compose restart "${GITLAB_SERVICE}" >&2

  log "Restauration terminée. Étapes suivantes :"
  log "  1. attendre que /-/readiness réponde 200 ;"
  log "  2. ${SCRIPT_DIR}/post-upgrade-check.sh --deep --token <jeton>"
}

main "$@"
