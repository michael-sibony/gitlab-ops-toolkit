#!/usr/bin/env bash
# Crée compose/.env à partir de compose/.env.example :
#   - chaque valeur CHANGE_ME devient un secret aléatoire (openssl rand) ;
#   - --set CLE=VALEUR remplace (ou ajoute) une variable, autant de fois que voulu.
# Le fichier créé est en mode 600 et ignoré par git.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "${SCRIPT_DIR}/lib/common.sh"
trap 'on_error ${LINENO} $?' ERR

EXAMPLE="${SCRIPT_DIR}/../compose/.env.example"
OUTPUT="${SCRIPT_DIR}/../compose/.env"
FORCE=0
OVERRIDES=()

usage() {
  cat <<EOF
Usage : $(basename "$0") [--force] [--set CLE=VALEUR]... [-o FICHIER]

  -o, --output FICHIER   fichier à créer (défaut : compose/.env)
      --example FICHIER  modèle à utiliser (défaut : compose/.env.example)
      --set CLE=VALEUR   remplace ou ajoute une variable
      --force            écrase un fichier existant (les secrets seront régénérés !)
  -h, --help             affiche cette aide
EOF
}

parse_args() {
  while (($# > 0)); do
    case "$1" in
      -o | --output) OUTPUT="${2:?valeur manquante pour $1}"; shift 2 ;;
      --example) EXAMPLE="${2:?valeur manquante pour $1}"; shift 2 ;;
      --set) OVERRIDES+=("${2:?valeur manquante pour $1}"); shift 2 ;;
      --force) FORCE=1; shift ;;
      -h | --help) usage; exit 0 ;;
      *) usage >&2; die "option inconnue : $1" ;;
    esac
  done
}

main() {
  parse_args "$@"
  require_cmd openssl awk mktemp
  [[ -f "${EXAMPLE}" ]] || die "modèle introuvable : ${EXAMPLE}"
  if [[ -e "${OUTPUT}" && "${FORCE}" -eq 0 ]]; then
    die "${OUTPUT} existe déjà (--force pour l'écraser et régénérer les secrets)"
  fi

  umask 077
  local tmp line generated=0 kv key
  tmp="$(mktemp "${OUTPUT}.XXXXXX")"
  # shellcheck disable=SC2064
  trap "rm -f '${tmp}' '${tmp}.new'" EXIT

  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ "${line}" =~ ^([A-Z0-9_]+)=CHANGE_ME$ ]]; then
      printf '%s=%s\n' "${BASH_REMATCH[1]}" "$(openssl rand -hex 24)"
      generated=$((generated + 1))
    else
      printf '%s\n' "${line}"
    fi
  done <"${EXAMPLE}" >"${tmp}"

  for kv in ${OVERRIDES[@]+"${OVERRIDES[@]}"}; do
    key="${kv%%=*}"
    [[ "${kv}" == *=* && "${key}" =~ ^[A-Z0-9_]+$ ]] || die "--set attend CLE=VALEUR (reçu : ${kv})"
    KEY="${key}" KV="${kv}" awk '
      index($0, ENVIRON["KEY"] "=") == 1 { print ENVIRON["KV"]; found = 1; next }
      { print }
      END { if (!found) print ENVIRON["KV"] }
    ' "${tmp}" >"${tmp}.new"
    mv "${tmp}.new" "${tmp}"
  done

  chmod 600 "${tmp}"
  mv "${tmp}" "${OUTPUT}"
  log "Créé : ${OUTPUT} (${generated} secret(s) généré(s), ${#OVERRIDES[@]} valeur(s) imposée(s))"
}

main "$@"
