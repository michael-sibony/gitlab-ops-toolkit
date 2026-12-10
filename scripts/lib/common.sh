# shellcheck shell=bash
# Fonctions communes aux scripts d'exploitation. À sourcer, pas à exécuter.

SCRIPT_NAME="${SCRIPT_NAME:-$(basename "$0")}"
GITLAB_SERVICE="${GITLAB_SERVICE:-gitlab}"

log() {
  printf '%s [%s] %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${SCRIPT_NAME}" "$*" >&2
}

die() {
  log "ERREUR : $*"
  exit 1
}

on_error() {
  log "ERREUR : échec ligne $1 (code $2)"
}

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "${cmd}" >/dev/null 2>&1 || die "commande introuvable : ${cmd}"
  done
}

# docker compose sur le fichier de la stack (COMPOSE_FILE doit être défini).
compose() {
  docker compose -f "${COMPOSE_FILE:?COMPOSE_FILE non défini}" "$@"
}

# Exécute une commande dans le conteneur GitLab, sans pseudo-terminal.
gitlab_exec() {
  compose exec -T "${GITLAB_SERVICE}" "$@"
}

# Version de GitLab qui tourne dans le conteneur (ex. 19.6.3).
gitlab_running_version() {
  gitlab_exec cat /opt/gitlab/embedded/service/gitlab-rails/VERSION | tr -d '[:space:]'
}

# Code HTTP d'une URL (000 si injoignable). Arguments supplémentaires passés à curl.
http_code() {
  local url="$1"
  shift
  curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$@" "${url}" || true
}
