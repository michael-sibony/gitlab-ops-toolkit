#!/usr/bin/env bash
# Mise en service de SonarQube Community, idempotente :
#   1. remplace le mot de passe initial du compte admin ;
#   2. crée la quality gate « Forge » et en fait la gate par défaut ;
#   3. (option) crée un projet et un jeton d'analyse pour la CI.
#
# Le seul résultat écrit sur la sortie standard est SONAR_TOKEN=... (avec --project-key).
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

URL="${SONAR_URL:-http://127.0.0.1:9000}"
ADMIN_PASSWORD="${SONAR_ADMIN_PASSWORD:-}"
INITIAL_PASSWORD="${SONAR_INITIAL_PASSWORD:-admin}"
GATE="Forge"
PROJECT_KEY=""
PROJECT_NAME=""
WAIT=0

usage() {
  cat <<EOF
Usage : $(basename "$0") [options]

  -u, --url URL             URL de SonarQube (défaut : ${URL})
  -p, --admin-password MDP  nouveau mot de passe admin (ou SONAR_ADMIN_PASSWORD)
                            12 caractères minimum, avec majuscule, minuscule, chiffre
                            et caractère spécial
  -g, --gate NOM            nom de la quality gate (défaut : ${GATE})
  -k, --project-key CLE     crée ce projet et affiche un jeton d'analyse
      --project-name NOM    nom affiché du projet (défaut : la clé)
  -w, --wait SECONDES       attend d'abord que SonarQube soit « UP »
  -h, --help                affiche cette aide
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -u | --url) URL="${2:?valeur manquante pour $1}"; shift 2 ;;
      -p | --admin-password) ADMIN_PASSWORD="${2:?valeur manquante pour $1}"; shift 2 ;;
      -g | --gate) GATE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -k | --project-key) PROJECT_KEY="${2:?valeur manquante pour $1}"; shift 2 ;;
      --project-name) PROJECT_NAME="${2:?valeur manquante pour $1}"; shift 2 ;;
      -w | --wait) WAIT="${2:?valeur manquante pour $1}"; shift 2 ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "option inconnue : $1" ;;
    esac
  done
  URL="${URL%/}"
  PROJECT_NAME="${PROJECT_NAME:-${PROJECT_KEY}}"
  ((${#ADMIN_PASSWORD} >= 12)) || die "mot de passe admin absent ou trop court (12 caractères minimum)"
}

# Appel authentifié à l'API web : api MÉTHODE chemin [arguments curl...]
# Écrit le corps de la réponse ; en cas d'erreur HTTP, journalise le message de
# SonarQube et renvoie 1.
api() {
  local method="$1" path="$2" response code
  shift 2
  response="$(curl -sS --max-time 60 -u "admin:${ADMIN_PASSWORD}" -X "${method}" \
    -w '\n%{http_code}' "${URL}/api/${path}" "$@")" || return 1
  code="${response##*$'\n'}"
  response="${response%$'\n'*}"
  if [[ "${code}" != 2* ]]; then
    log "API ${method} ${path} : HTTP ${code} ${response}"
    return 1
  fi
  printf '%s\n' "${response}"
}

wait_up() {
  ((WAIT > 0)) || return 0
  local deadline=$((SECONDS + WAIT))
  log "Attente de SonarQube (au plus ${WAIT} s)"
  until grep -q '"status":"UP"' <<<"$(curl -fsS --max-time 10 "${URL}/api/system/status" 2>/dev/null || true)"; do
    ((SECONDS < deadline)) || die "SonarQube n'est pas « UP » après ${WAIT} s"
    sleep 10
  done
}

credentials_valid() {
  local body
  body="$(curl -fsS --max-time 30 -u "admin:$1" "${URL}/api/authentication/validate" || true)"
  grep -q '"valid":true' <<<"${body}"
}

ensure_admin_password() {
  if credentials_valid "${ADMIN_PASSWORD}"; then
    log "Mot de passe admin déjà en place"
  elif credentials_valid "${INITIAL_PASSWORD}"; then
    log "Remplacement du mot de passe initial du compte admin"
    curl -fsS --max-time 30 -u "admin:${INITIAL_PASSWORD}" -X POST \
      "${URL}/api/users/change_password" \
      --data-urlencode "login=admin" \
      --data-urlencode "previousPassword=${INITIAL_PASSWORD}" \
      --data-urlencode "password=${ADMIN_PASSWORD}"
  else
    die "ni le mot de passe fourni ni le mot de passe initial ne fonctionnent"
  fi
}

# Conditions de la gate, sur le nouveau code : métrique:opérateur:seuil d'erreur.
GATE_CONDITIONS=(
  "new_violations:GT:0"
  "new_security_hotspots_reviewed:LT:100"
  "new_coverage:LT:80"
  "new_duplicated_lines_density:GT:3"
)

ensure_quality_gate() {
  if api GET qualitygates/show -G --data-urlencode "name=${GATE}" >/dev/null 2>&1; then
    log "Quality gate « ${GATE} » déjà présente : alignement des conditions"
  else
    log "Création de la quality gate « ${GATE} »"
    api POST qualitygates/create --data-urlencode "name=${GATE}" >/dev/null
  fi

  # Les versions récentes ajoutent des conditions par défaut à toute nouvelle gate :
  # on met à jour celles qui existent et on crée les autres.
  local gate condition metric op error existing_id
  gate="$(api GET qualitygates/show -G --data-urlencode "name=${GATE}")"
  for condition in "${GATE_CONDITIONS[@]}"; do
    IFS=: read -r metric op error <<<"${condition}"
    # $metric est une variable jq, pas une variable du shell.
    # shellcheck disable=SC2016
    existing_id="$(jq -r --arg metric "${metric}" \
      '.conditions[]? | select(.metric == $metric) | .id' <<<"${gate}")"
    if [[ -n "${existing_id}" ]]; then
      api POST qualitygates/update_condition \
        --data-urlencode "id=${existing_id}" \
        --data-urlencode "metric=${metric}" \
        --data-urlencode "op=${op}" \
        --data-urlencode "error=${error}" >/dev/null
    else
      api POST qualitygates/create_condition \
        --data-urlencode "gateName=${GATE}" \
        --data-urlencode "metric=${metric}" \
        --data-urlencode "op=${op}" \
        --data-urlencode "error=${error}" >/dev/null
    fi
    log "  condition : ${metric} ${op} ${error}"
  done

  api POST qualitygates/set_as_default --data-urlencode "name=${GATE}" >/dev/null
  log "Quality gate par défaut : ${GATE}"
}

ensure_project_token() {
  [[ -n "${PROJECT_KEY}" ]] || return 0
  local found
  found="$(api GET projects/search -G --data-urlencode "projects=${PROJECT_KEY}")"
  if grep -q '"total":0' <<<"${found}"; then
    log "Création du projet ${PROJECT_KEY}"
    api POST projects/create \
      --data-urlencode "project=${PROJECT_KEY}" \
      --data-urlencode "name=${PROJECT_NAME}" >/dev/null
  fi
  local body token
  body="$(api POST user_tokens/generate \
    --data-urlencode "name=analyse-${PROJECT_KEY}-$(date +%Y%m%d%H%M%S)" \
    --data-urlencode "type=PROJECT_ANALYSIS_TOKEN" \
    --data-urlencode "projectKey=${PROJECT_KEY}")"
  token="$(sed -nE 's/.*"token":"([^"]+)".*/\1/p' <<<"${body}")"
  [[ -n "${token}" ]] || die "jeton d'analyse non reçu"
  log "Jeton d'analyse créé pour ${PROJECT_KEY} (à stocker en variable CI masquée)"
  printf 'SONAR_TOKEN=%s\n' "${token}"
}

main() {
  parse_args "$@"
  require_cmd curl sed grep jq
  wait_up
  ensure_admin_password
  ensure_quality_gate
  ensure_project_token
}

main "$@"
