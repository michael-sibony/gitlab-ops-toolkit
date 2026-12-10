#!/usr/bin/env bash
# Outils des tests de bout en bout (GitHub Actions et GitLab CI) sur une instance
# GitLab ÉPHÉMÈRE démarrée par la CI. Ne pas utiliser sur une instance de production :
# la commande « token » crée un jeton administrateur.
#
#   smoke-helpers.sh token                       crée un jeton API (root, 2 jours)
#   smoke-helpers.sh create-project NOM          crée un projet avec README, affiche son id
#   smoke-helpers.sh ci-lint FICHIER ID_PROJET   valide un .gitlab-ci.yml avec l'API CI Lint
#   smoke-helpers.sh runner-online               crée un runner d'instance, l'enregistre
#                                                et attend qu'il soit « online »
#   smoke-helpers.sh verify-restore ID_AVANT ID_APRES
#                                                vérifie l'état après restauration
#
# Variables : GITLAB_URL, GITLAB_TOKEN (sauf pour « token »), COMPOSE_FILE.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../lib/common.sh
source "${SCRIPT_DIR}/../lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

COMPOSE_FILE="${COMPOSE_FILE:-${SCRIPT_DIR}/../../compose/docker-compose.yml}"
GITLAB_URL="${GITLAB_URL:-http://127.0.0.1:8080}"

api() {
  local method="$1" path="$2"
  shift 2
  curl -fsS --max-time 60 -X "${method}" -H "PRIVATE-TOKEN: ${GITLAB_TOKEN:?GITLAB_TOKEN non défini}" \
    "${GITLAB_URL}/api/v4/${path}" "$@"
}

api_code() {
  local path="$1"
  http_code "${GITLAB_URL}/api/v4/${path}" -H "PRIVATE-TOKEN: ${GITLAB_TOKEN:?GITLAB_TOKEN non défini}"
}

cmd_token() {
  local ruby output token
  ruby="$(
    cat <<'RUBY'
user = User.find_by(username: 'root') or raise 'compte root introuvable'
attrs = { name: 'smoke-ci', scopes: %w[api create_runner], expires_at: 2.days.from_now }
if PersonalAccessToken.column_names.include?('organization_id')
  attrs[:organization_id] = user.namespace&.organization_id || Organizations::Organization.first.id
end
token = user.personal_access_tokens.create!(attrs)
puts "TOKEN=#{token.token}"
RUBY
  )"
  log "Création d'un jeton API éphémère (gitlab-rails runner, environ une minute)"
  output="$(gitlab_exec gitlab-rails runner "${ruby}")"
  token="$(sed -n 's/^TOKEN=//p' <<<"${output}" | tail -n 1)"
  [[ -n "${token}" ]] || die "jeton non créé : ${output}"
  printf '%s\n' "${token}"
}

cmd_create_project() {
  local name="${1:?nom du projet attendu}" body id
  body="$(api POST projects \
    --data-urlencode "name=${name}" \
    --data-urlencode "initialize_with_readme=true" \
    --data-urlencode "visibility=private")"
  id="$(jq -r '.id' <<<"${body}")"
  [[ "${id}" =~ ^[0-9]+$ ]] || die "création du projet ${name} impossible : ${body}"
  log "Projet ${name} créé (id ${id})"
  printf '%s\n' "${id}"
}

cmd_ci_lint() {
  local file="${1:?fichier attendu}" project="${2:?id de projet attendu}" payload result
  [[ -f "${file}" ]] || die "fichier introuvable : ${file}"
  payload="$(jq -Rs '{content: .}' <"${file}")"
  result="$(api POST "projects/${project}/ci/lint" \
    -H 'Content-Type: application/json' --data "${payload}")"
  if [[ "$(jq -r '.valid' <<<"${result}")" != "true" ]]; then
    jq '{valid, errors, warnings}' <<<"${result}" >&2
    die "${file} refusé par l'API CI Lint de GitLab"
  fi
  local warnings
  warnings="$(jq '.warnings | length' <<<"${result}")"
  if ((warnings > 0)); then
    jq -r '.warnings[]' <<<"${result}" >&2
    die "${file} : ${warnings} avertissement(s) de l'API CI Lint"
  fi
  log "${file} validé par l'API CI Lint, sans erreur ni avertissement"
}

cmd_runner_online() {
  local body runner_id runner_token status="" deadline
  body="$(api POST user/runners \
    --data-urlencode "runner_type=instance_type" \
    --data-urlencode "description=smoke-ci" \
    --data-urlencode "tag_list=docker,smoke" \
    --data-urlencode "run_untagged=true")"
  runner_id="$(jq -r '.id' <<<"${body}")"
  runner_token="$(jq -r '.token' <<<"${body}")"
  [[ "${runner_token}" == glrt-* ]] || die "création du runner impossible : ${body}"
  log "Runner d'instance créé (id ${runner_id})"

  COMPOSE_FILE="${COMPOSE_FILE}" "${SCRIPT_DIR}/../register-runner.sh" \
    --token "${runner_token}" --url http://gitlab --clone-url http://gitlab --name smoke-ci

  deadline=$((SECONDS + 180))
  while ((SECONDS < deadline)); do
    status="$(api GET "runners/${runner_id}" | jq -r '.status')"
    if [[ "${status}" == "online" ]]; then
      log "Runner ${runner_id} « online » : il interroge GitLab pour recevoir des jobs"
      return 0
    fi
    sleep 5
  done
  die "runner ${runner_id} toujours « ${status} » après 180 s"
}

cmd_verify_restore() {
  local before="${1:?id du projet créé avant la sauvegarde}"
  local after="${2:?id du projet créé après la sauvegarde}" code
  code="$(api_code "projects/${before}")"
  [[ "${code}" == "200" ]] || die "projet ${before} (avant sauvegarde) absent : HTTP ${code}"
  code="$(api_code "projects/${before}/repository/files/README.md?ref=main")"
  [[ "${code}" == "200" ]] || die "dépôt du projet ${before} non restauré : HTTP ${code}"
  code="$(api_code "projects/${after}")"
  [[ "${code}" == "404" ]] || die "projet ${after} (après sauvegarde) encore présent : HTTP ${code}"
  log "Restauration conforme : données et dépôt d'avant la sauvegarde présents, ajout postérieur absent"
}

main() {
  local command="${1:-}"
  shift || true
  require_cmd curl jq sed
  case "${command}" in
    token) cmd_token ;;
    create-project) cmd_create_project "$@" ;;
    ci-lint) cmd_ci_lint "$@" ;;
    runner-online) cmd_runner_online ;;
    verify-restore) cmd_verify_restore "$@" ;;
    *) die "commande inconnue : « ${command} » (voir l'en-tête du script)" ;;
  esac
}

main "$@"
