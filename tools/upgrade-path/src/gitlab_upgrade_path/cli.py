"""Interface en ligne de commande : ``gitlab-upgrade-path 17.2.4 19.6.3``."""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

from gitlab_upgrade_path import __version__
from gitlab_upgrade_path.core import (
    DowngradeError,
    InvalidVersionError,
    StopsCatalog,
    StopsFileError,
    UpgradePath,
    compute_path,
    load_stops,
    parse_version,
)

EPILOG = (
    "Les arrêts viennent d'un fichier JSON relevé à la main : vérifiez-les dans la "
    "documentation officielle GitLab (https://docs.gitlab.com/update/upgrade_paths/) "
    "avant toute montée de version de production."
)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="gitlab-upgrade-path",
        description="Calcule le chemin de montée de version GitLab en respectant les "
        "arrêts obligatoires (required upgrade stops).",
        epilog=EPILOG,
    )
    parser.add_argument("current", help="version actuelle, par exemple 17.2.4")
    parser.add_argument("target", help="version cible, par exemple 19.6.3 ou 19.6")
    parser.add_argument(
        "--format", choices=("text", "json"), default="text", help="format de sortie"
    )
    parser.add_argument(
        "--edition", choices=("ce", "ee"), default="ce", help="édition pour les images Docker"
    )
    parser.add_argument(
        "--skip-conditional",
        action="store_true",
        help="ignorer les arrêts conditionnels (à réserver aux instances non concernées)",
    )
    parser.add_argument(
        "--stops-file",
        type=Path,
        help="fichier JSON d'arrêts à utiliser à la place du fichier intégré",
    )
    parser.add_argument("--version", action="version", version=f"%(prog)s {__version__}")
    return parser


def render_text(path: UpgradePath, catalog: StopsCatalog, edition: str) -> str:
    lines = [
        f"Chemin de montée de version GitLab {edition.upper()} : {path.current} -> {path.target}",
        f"Arrêts relevés le {catalog.date} ({catalog.source}).",
        "À vérifier dans la documentation officielle GitLab avant usage.",
        "",
    ]
    if not path.steps:
        lines.append("Rien à faire : la version actuelle est déjà la version cible.")
    else:
        lines.append(f"{'N°':>3}  {'Version':<9} {'Étape':<36} Image Docker")
        for index, step in enumerate(path.steps, start=1):
            lines.append(
                f"{index:>3}  {step.version.display():<9} {step.label:<36} "
                f"{step.version.image_tag(edition)}"
            )
            if step.note:
                lines.append(f"{'':>5}{'':<10}-> {step.note}")
        lines += [
            "",
            "Avant chaque étape : sauvegarde complète vérifiée (données + gitlab-secrets.json).",
            "Après chaque étape : attendre que les migrations d'arrière-plan soient terminées",
            "(Admin > Monitoring > Background migrations) avant de passer à la suivante.",
        ]
    if path.warnings:
        lines.append("")
        lines += [f"Attention : {warning}" for warning in path.warnings]
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)

    try:
        current = parse_version(args.current)
        target = parse_version(args.target)
    except InvalidVersionError as exc:
        parser.error(str(exc))  # affiche l'usage et quitte avec le code 2
        return 2  # pragma: no cover (jamais atteint, explicite pour les analyseurs)

    try:
        catalog = load_stops(args.stops_file)
    except (OSError, StopsFileError) as exc:
        print(f"erreur : fichier d'arrêts : {exc}", file=sys.stderr)
        return 2

    try:
        path = compute_path(
            current, target, catalog.stops, include_conditional=not args.skip_conditional
        )
    except DowngradeError as exc:
        print(f"erreur : {exc}", file=sys.stderr)
        return 1

    if args.format == "json":
        payload = path.to_dict(args.edition)
        payload["source_arrets"] = catalog.source
        payload["date_releve"] = catalog.date
        print(json.dumps(payload, ensure_ascii=False, indent=2))
    else:
        print(render_text(path, catalog, args.edition))
    return 0


if __name__ == "__main__":  # pragma: no cover
    sys.exit(main())
