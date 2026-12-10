#!/usr/bin/env bash
# Enregistre le conteneur gitlab-runner de la stack auprès de GitLab (exécuteur docker).
#
# Le jeton (glrt-...) se crée dans Admin > CI/CD > Runners > « New instance runner »,
# ou par l'API (POST /api/v4/user/runners). Les étiquettes, le verrouillage et les
# délais se règlent côté GitLab, pas ici (nouveau flux d'enregistrement).
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

COMPOSE_FILE="${COMPOSE_FILE:-${SCRIPT_DIR}/../compose/docker-compose.yml}"
RUNNER_SERVICE="${RUNNER_SERVICE:-gitlab-runner}"
URL="http://gitlab"
TOKEN="${RUNNER_TOKEN:-}"
NAME="$(hostname)-docker"
IMAGE="alpine:3.24"
CLONE_URL=""
NETWORK_MODE=""

usage() {
  cat <<EOF
Usage : $(basename "$0") --token glrt-... [options]

  -t, --token JETON        jeton d'authentification du runner (ou RUNNER_TOKEN)
  -u, --url URL            URL de GitLab vue depuis le runner (défaut : ${URL})
  -n, --name NOM           nom du runner (défaut : ${NAME})
  -i, --docker-image IMG   image par défaut des jobs (défaut : ${IMAGE})
      --clone-url URL      URL de clonage si différente de external_url
      --network-mode NOM   réseau Docker des conteneurs de job
  -f, --compose-file F     fichier compose de la stack
  -h, --help               affiche cette aide
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -t | --token) TOKEN="${2:?valeur manquante pour $1}"; shift 2 ;;
      -u | --url) URL="${2:?valeur manquante pour $1}"; shift 2 ;;
      -n | --name) NAME="${2:?valeur manquante pour $1}"; shift 2 ;;
      -i | --docker-image) IMAGE="${2:?valeur manquante pour $1}"; shift 2 ;;
      --clone-url) CLONE_URL="${2:?valeur manquante pour $1}"; shift 2 ;;
      --network-mode) NETWORK_MODE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -f | --compose-file) COMPOSE_FILE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "option inconnue : $1" ;;
    esac
  done
  [[ "${TOKEN}" == glrt-* ]] || die "jeton de runner attendu (glrt-...) via --token ou RUNNER_TOKEN"
}

main() {
  parse_args "$@"
  require_cmd docker
  local args=(
    gitlab-runner register --non-interactive
    --url "${URL}"
    --token "${TOKEN}"
    --description "${NAME}"
    --executor docker
    --docker-image "${IMAGE}"
  )
  if [[ -n "${CLONE_URL}" ]]; then
    args+=(--clone-url "${CLONE_URL}")
  fi
  if [[ -n "${NETWORK_MODE}" ]]; then
    args+=(--docker-network-mode "${NETWORK_MODE}")
  fi

  log "Enregistrement du runner « ${NAME} » auprès de ${URL}"
  compose exec -T "${RUNNER_SERVICE}" "${args[@]}" >&2
  log "Vérification de la connexion du runner"
  compose exec -T "${RUNNER_SERVICE}" gitlab-runner verify >&2
}

main "$@"
