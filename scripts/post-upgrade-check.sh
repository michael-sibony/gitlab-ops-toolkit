#!/usr/bin/env bash
# Contrôles après une montée de version ou une restauration de GitLab.
#
#   - liveness  : /-/liveness répond 200 ;
#   - readiness : /-/readiness?all=1 répond 200 et toutes les sondes sont « ok » ;
#   - connexion : la page /users/sign_in répond 200 ;
#   - version   : /api/v4/version (avec jeton) ou fichier VERSION du conteneur,
#                 comparée à --expected-version ;
#   - --deep    : migrations d'arrière-plan en attente et déchiffrement des secrets
#                 en base (gitlab:doctor:secrets), via le conteneur.
#
# Les sondes /-/* ne répondent qu'aux adresses de GITLAB_MONITORING_WHITELIST.
# Code de sortie : 0 si tout est bon, 1 sinon.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

COMPOSE_FILE="${COMPOSE_FILE:-${SCRIPT_DIR}/../compose/docker-compose.yml}"
URL="${GITLAB_URL:-http://127.0.0.1:8080}"
TOKEN="${GITLAB_TOKEN:-}"
EXPECTED=""
DEEP=0
STRICT=0
WAIT=0
FAILURES=0

usage() {
  cat <<EOF
Usage : $(basename "$0") [options]

  -u, --url URL                 URL de l'instance (défaut : ${URL})
  -e, --expected-version X.Y.Z  version attendue (accepte aussi 19.6.3-ce.0)
  -t, --token JETON             jeton API (lecture) ; sinon variable GITLAB_TOKEN
  -f, --compose-file FICHIER    fichier compose, pour les contrôles via le conteneur
  -w, --wait SECONDES           attend d'abord que /-/readiness réponde 200
      --deep                    ajoute les contrôles internes (lents : 1 à 3 minutes)
      --strict                  échoue aussi s'il reste des migrations d'arrière-plan
  -h, --help                    affiche cette aide
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -u | --url) URL="${2:?valeur manquante pour $1}"; shift 2 ;;
      -e | --expected-version) EXPECTED="${2:?valeur manquante pour $1}"; shift 2 ;;
      -t | --token) TOKEN="${2:?valeur manquante pour $1}"; shift 2 ;;
      -f | --compose-file) COMPOSE_FILE="${2:?valeur manquante pour $1}"; shift 2 ;;
      -w | --wait) WAIT="${2:?valeur manquante pour $1}"; shift 2 ;;
      --deep) DEEP=1; shift ;;
      --strict) STRICT=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "option inconnue : $1" ;;
    esac
  done
  [[ "${WAIT}" =~ ^[0-9]+$ ]] || die "--wait attend un nombre de secondes"
  URL="${URL%/}"
  EXPECTED="${EXPECTED%-ce.*}"
  EXPECTED="${EXPECTED%-ee.*}"
}

pass() { log "OK      $*"; }
warn() { log "ATTENTION $*"; }
fail() {
  log "ÉCHEC   $*"
  FAILURES=$((FAILURES + 1))
}

can_use_container() {
  command -v docker >/dev/null 2>&1 && [[ -f "${COMPOSE_FILE}" ]]
}

wait_ready() {
  ((WAIT > 0)) || return 0
  local deadline=$((SECONDS + WAIT))
  log "Attente de ${URL}/-/readiness (au plus ${WAIT} s)"
  until [[ "$(http_code "${URL}/-/readiness")" == "200" ]]; do
    if ((SECONDS >= deadline)); then
      fail "readiness toujours KO après ${WAIT} s"
      return 0
    fi
    sleep 10
  done
}

check_liveness() {
  local code
  code="$(http_code "${URL}/-/liveness")"
  if [[ "${code}" == "200" ]]; then
    pass "liveness (${URL}/-/liveness)"
  else
    fail "liveness : HTTP ${code} (404 = adresse hors GITLAB_MONITORING_WHITELIST)"
  fi
}

check_readiness() {
  local body
  if body="$(curl -fsS --max-time 30 "${URL}/-/readiness?all=1")" \
    && grep -q '^{"status":"ok"' <<<"${body}"; then
    pass "readiness, toutes sondes (base, Redis, Gitaly, Puma)"
  else
    fail "readiness : ${body:-pas de réponse}"
  fi
}

check_sign_in() {
  local code
  code="$(http_code "${URL}/users/sign_in")"
  if [[ "${code}" == "200" ]]; then
    pass "page de connexion (${URL}/users/sign_in)"
  else
    fail "page de connexion : HTTP ${code}"
  fi
}

check_version() {
  local version="" origin=""
  if [[ -n "${TOKEN}" ]]; then
    local body
    body="$(curl -fsS --max-time 15 -H "PRIVATE-TOKEN: ${TOKEN}" "${URL}/api/v4/version" || true)"
    version="$(sed -nE 's/.*"version":"([^"]+)".*/\1/p' <<<"${body}")"
    origin="API /api/v4/version"
  elif can_use_container; then
    version="$(gitlab_running_version || true)"
    origin="conteneur"
  else
    warn "version non vérifiée : ni jeton API ni accès au conteneur"
    return 0
  fi

  if [[ -z "${version}" ]]; then
    fail "version illisible (${origin})"
  elif [[ -n "${EXPECTED}" && "${version%-ee}" != "${EXPECTED}" ]]; then
    fail "version ${version} au lieu de ${EXPECTED} (${origin})"
  else
    pass "version ${version} (${origin})"
  fi
}

check_background_migrations() {
  local count
  count="$(gitlab_exec gitlab-rails runner \
    'puts Gitlab::Database::BackgroundMigration::BatchedMigration.queued.count' \
    | tail -n 1 | tr -d '[:space:]' || true)"
  if [[ "${count}" == "0" ]]; then
    pass "aucune migration d'arrière-plan en attente"
  elif [[ "${count}" =~ ^[0-9]+$ ]]; then
    if ((STRICT == 1)); then
      fail "${count} migration(s) d'arrière-plan en attente"
    else
      warn "${count} migration(s) d'arrière-plan en cours : attendre avant l'étape suivante"
    fi
  else
    fail "impossible de compter les migrations d'arrière-plan"
  fi
}

check_secrets() {
  local output
  if ! output="$(gitlab_exec gitlab-rake gitlab:doctor:secrets 2>&1)"; then
    fail "gitlab:doctor:secrets a échoué"
    printf '%s\n' "${output}" | tail -n 20 >&2
  elif grep -Eq 'failures: [1-9]' <<<"${output}"; then
    fail "des valeurs chiffrées ne se déchiffrent pas (gitlab-secrets.json incohérent ?)"
    grep -E 'failures: [1-9]' <<<"${output}" >&2
  else
    pass "secrets : toutes les valeurs chiffrées se déchiffrent"
  fi
}

main() {
  parse_args "$@"
  require_cmd curl sed grep
  wait_ready
  check_liveness
  check_readiness
  check_sign_in
  check_version
  if ((DEEP == 1)); then
    can_use_container || die "--deep demande docker et le fichier compose (${COMPOSE_FILE})"
    check_background_migrations
    check_secrets
  fi

  if ((FAILURES > 0)); then
    log "Bilan : ${FAILURES} contrôle(s) en échec"
    exit 1
  fi
  log "Bilan : tous les contrôles sont bons"
}

main "$@"
