#!/usr/bin/env bash
# Sauvegarde complète de GitLab (stack Docker Compose) :
#   1. archive applicative via gitlab-backup (base, dépôts, uploads, artefacts...) ;
#   2. archive de configuration (gitlab-secrets.json, gitlab.rb, clés SSH d'hôte),
#      que gitlab-backup n'inclut PAS et sans laquelle la restauration est inutilisable ;
#   3. empreintes SHA-256, copie hors du conteneur et rotation des anciennes archives.
#
# Les chemins créés sont écrits sur la sortie standard (BACKUP_FILE=..., CONFIG_FILE=...),
# les journaux sur la sortie d'erreur.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

COMPOSE_FILE="${COMPOSE_FILE:-${SCRIPT_DIR}/../compose/docker-compose.yml}"
DEST_DIR="${BACKUP_DEST_DIR:-/srv/backups/gitlab}"
KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
SKIP="${BACKUP_SKIP:-}"
KEEP_IN_CONTAINER=0
CONTAINER_BACKUP_DIR="/var/opt/gitlab/backups"

usage() {
  cat <<EOF
Usage : $(basename "$0") [options]

  -f, --compose-file FICHIER  fichier compose de la stack (défaut : ${COMPOSE_FILE})
  -d, --dest DOSSIER          dossier de destination sur l'hôte (défaut : ${DEST_DIR})
  -k, --keep-days N           supprime les archives de plus de N jours (défaut : ${KEEP_DAYS})
  -s, --skip LISTE            composants exclus, ex. "registry,artifacts" (défaut : aucun)
      --keep-in-container     garde aussi l'archive dans le volume gitlab_backups
  -h, --help                  affiche cette aide

Variables équivalentes : COMPOSE_FILE, BACKUP_DEST_DIR, BACKUP_KEEP_DAYS, BACKUP_SKIP.
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -f | --compose-file) COMPOSE_FILE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -d | --dest) DEST_DIR="${2:?valeur manquante pour $1}"; shift 2 ;;
      -k | --keep-days) KEEP_DAYS="${2:?valeur manquante pour $1}"; shift 2 ;;
      -s | --skip) SKIP="${2:?valeur manquante pour $1}"; shift 2 ;;
      --keep-in-container) KEEP_IN_CONTAINER=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "option inconnue : $1" ;;
    esac
  done
  [[ "${KEEP_DAYS}" =~ ^[0-9]+$ ]] || die "--keep-days attend un entier (reçu : ${KEEP_DAYS})"
  [[ -f "${COMPOSE_FILE}" ]] || die "fichier compose introuvable : ${COMPOSE_FILE}"
}

create_backup() {
  local args=(gitlab-backup create STRATEGY=copy)
  if [[ -n "${SKIP}" ]]; then
    args+=("SKIP=${SKIP}")
  fi
  log "Création de l'archive applicative (${args[*]})"
  gitlab_exec "${args[@]}" >&2
}

latest_backup_name() {
  gitlab_exec sh -c "ls -1t ${CONTAINER_BACKUP_DIR}/*_gitlab_backup.tar 2>/dev/null | head -n 1" \
    | xargs -r basename
}

export_config() {
  local target="$1"
  log "Export de la configuration (gitlab-secrets.json, gitlab.rb, clés SSH d'hôte)"
  # Le $(ls ...) doit être évalué dans le conteneur, pas sur l'hôte.
  # shellcheck disable=SC2016
  gitlab_exec sh -c 'cd /etc/gitlab && tar -cf - gitlab-secrets.json $(ls gitlab.rb ssh_host_* 2>/dev/null)' \
    >"${target}"
  local members
  members="$(tar -tf "${target}")"
  grep -qx 'gitlab-secrets.json' <<<"${members}" \
    || die "gitlab-secrets.json absent de l'archive de configuration"
}

rotate() {
  log "Rotation : suppression des archives de plus de ${KEEP_DAYS} jours dans ${DEST_DIR}"
  find "${DEST_DIR}" -maxdepth 1 -type f \
    \( -name '*_gitlab_backup.tar' -o -name '*_gitlab_config.tar' -o -name '*.sha256' \) \
    -mtime +"${KEEP_DAYS}" -print -delete >&2
}

main() {
  parse_args "$@"
  require_cmd docker sha256sum find tar
  umask 077
  mkdir -p "${DEST_DIR}"
  chmod 700 "${DEST_DIR}"

  create_backup
  local name backup_id config_name
  name="$(latest_backup_name)"
  [[ -n "${name}" ]] || die "aucune archive trouvée dans ${CONTAINER_BACKUP_DIR}"
  backup_id="${name%_gitlab_backup.tar}"
  config_name="${backup_id}_gitlab_config.tar"

  log "Copie de ${name} vers ${DEST_DIR}"
  compose cp "${GITLAB_SERVICE}:${CONTAINER_BACKUP_DIR}/${name}" "${DEST_DIR}/${name}"
  export_config "${DEST_DIR}/${config_name}"

  (cd "${DEST_DIR}" && sha256sum "${name}" "${config_name}" >"${backup_id}.sha256")
  (cd "${DEST_DIR}" && sha256sum --quiet -c "${backup_id}.sha256") \
    || die "empreintes SHA-256 incohérentes après copie"

  if ((KEEP_IN_CONTAINER == 0)); then
    gitlab_exec rm -f "${CONTAINER_BACKUP_DIR}/${name}"
  fi
  rotate

  log "Sauvegarde terminée : $(du -h "${DEST_DIR}/${name}" | cut -f1) de données"
  printf 'BACKUP_ID=%s\nBACKUP_FILE=%s\nCONFIG_FILE=%s\nCHECKSUM_FILE=%s\n' \
    "${backup_id}" "${DEST_DIR}/${name}" "${DEST_DIR}/${config_name}" \
    "${DEST_DIR}/${backup_id}.sha256"
}

main "$@"
