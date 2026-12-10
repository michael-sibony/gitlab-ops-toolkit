"""Coeur du calcul : versions GitLab, arrêts obligatoires et chemin de montée."""

from __future__ import annotations

import json
import re
from dataclasses import dataclass
from importlib import resources
from pathlib import Path
from typing import Any

_VERSION_RE = re.compile(
    r"^v?(?P<major>\d+)\.(?P<minor>\d+)(?:\.(?P<patch>\d+))?(?:-(?:ce|ee)\.\d+)?$"
)

KIND_PATCH = "correctif"
KIND_STOP = "arret"
KIND_CONDITIONAL_STOP = "arret_conditionnel"
KIND_TARGET = "cible"

KIND_LABELS = {
    KIND_PATCH: "dernier correctif de l'arrêt actuel",
    KIND_STOP: "arrêt obligatoire",
    KIND_CONDITIONAL_STOP: "arrêt conditionnel",
    KIND_TARGET: "version cible",
}

DEFAULT_DATA = "data/upgrade_stops.json"


class InvalidVersionError(ValueError):
    """Version GitLab illisible."""


class StopsFileError(ValueError):
    """Fichier d'arrêts obligatoires invalide."""


class DowngradeError(ValueError):
    """La version cible est plus ancienne que la version actuelle."""


@dataclass(frozen=True)
class Version:
    """Version GitLab. ``patch`` vaut None quand on vise le dernier correctif."""

    major: int
    minor: int
    patch: int | None = None

    @property
    def minor_key(self) -> tuple[int, int]:
        return (self.major, self.minor)

    def __str__(self) -> str:
        if self.patch is None:
            return f"{self.major}.{self.minor}"
        return f"{self.major}.{self.minor}.{self.patch}"

    def display(self) -> str:
        """Version lisible, avec « x » quand le correctif n'est pas fixé."""
        if self.patch is None:
            return f"{self.major}.{self.minor}.x"
        return str(self)

    def image_tag(self, edition: str = "ce") -> str:
        """Image Docker officielle correspondante."""
        patch = "<dernier-correctif>" if self.patch is None else str(self.patch)
        return f"gitlab/gitlab-{edition}:{self.major}.{self.minor}.{patch}-{edition}.0"


def parse_version(text: str) -> Version:
    """Lit « 17.3 », « 17.3.2 », « v17.3.2 » ou « 17.3.2-ce.0 »."""
    match = _VERSION_RE.match(text.strip())
    if match is None:
        raise InvalidVersionError(
            f"version GitLab illisible : {text!r} (attendu par exemple 17.3 ou 17.3.2)"
        )
    patch = match.group("patch")
    return Version(
        major=int(match.group("major")),
        minor=int(match.group("minor")),
        patch=None if patch is None else int(patch),
    )


@dataclass(frozen=True)
class Stop:
    """Arrêt obligatoire (on vise toujours son dernier correctif)."""

    version: Version
    conditional: bool = False
    note: str | None = None


@dataclass(frozen=True)
class StopsCatalog:
    """Liste d'arrêts chargée depuis le fichier JSON."""

    stops: tuple[Stop, ...]
    source: str
    date: str
    warning: str


@dataclass(frozen=True)
class UpgradeStep:
    """Une étape du chemin."""

    version: Version
    kind: str
    note: str | None = None

    @property
    def label(self) -> str:
        return KIND_LABELS[self.kind]


@dataclass(frozen=True)
class UpgradePath:
    """Résultat du calcul."""

    current: Version
    target: Version
    steps: tuple[UpgradeStep, ...]
    warnings: tuple[str, ...] = ()

    def to_dict(self, edition: str = "ce") -> dict[str, Any]:
        return {
            "depuis": str(self.current),
            "vers": str(self.target),
            "edition": edition,
            "etapes": [
                {
                    "ordre": index,
                    "version": str(step.version),
                    "affichage": step.version.display(),
                    "type": step.kind,
                    "libelle": step.label,
                    "image": step.version.image_tag(edition),
                    "note": step.note,
                }
                for index, step in enumerate(self.steps, start=1)
            ],
            "avertissements": list(self.warnings),
        }


def parse_catalog(data: Any) -> StopsCatalog:
    """Valide le contenu JSON et construit le catalogue trié."""
    if not isinstance(data, dict) or not isinstance(data.get("stops"), list):
        raise StopsFileError("le fichier doit contenir un objet avec une liste « stops »")

    stops: list[Stop] = []
    for index, item in enumerate(data["stops"]):
        if not isinstance(item, dict) or not isinstance(item.get("version"), str):
            raise StopsFileError(f"arrêt n°{index + 1} : champ « version » manquant")
        try:
            version = parse_version(item["version"])
        except InvalidVersionError as exc:
            raise StopsFileError(f"arrêt n°{index + 1} : {exc}") from exc
        if version.patch is not None:
            raise StopsFileError(
                f"arrêt n°{index + 1} : donner majeure.mineure seulement ({item['version']})"
            )
        conditional = item.get("conditionnel", False)
        if not isinstance(conditional, bool):
            raise StopsFileError(f"arrêt n°{index + 1} : « conditionnel » doit être un booléen")
        note = item.get("note")
        stops.append(Stop(version=version, conditional=conditional, note=note))

    keys = [stop.version.minor_key for stop in stops]
    if len(keys) != len(set(keys)):
        raise StopsFileError("la liste contient deux fois le même arrêt")

    return StopsCatalog(
        stops=tuple(sorted(stops, key=lambda stop: stop.version.minor_key)),
        source=str(data.get("source", "inconnue")),
        date=str(data.get("date_releve", "inconnue")),
        warning=str(data.get("avertissement", "")),
    )


def load_stops(path: Path | str | None = None) -> StopsCatalog:
    """Charge les arrêts intégrés au paquet, ou ceux d'un fichier fourni."""
    if path is None:
        raw = resources.files("gitlab_upgrade_path").joinpath(DEFAULT_DATA).read_text("utf-8")
    else:
        raw = Path(path).read_text(encoding="utf-8")
    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise StopsFileError(f"JSON invalide : {exc}") from exc
    return parse_catalog(data)


def _check_direction(current: Version, target: Version) -> None:
    if target.minor_key < current.minor_key:
        raise DowngradeError(
            f"{target} est plus ancienne que {current} : GitLab ne se rétrograde pas, "
            "il faut restaurer une sauvegarde de l'ancienne version"
        )
    same_minor = target.minor_key == current.minor_key
    if (
        same_minor
        and target.patch is not None
        and current.patch is not None
        and target.patch < current.patch
    ):
        raise DowngradeError(f"{target} est plus ancienne que {current}")


def compute_path(
    current: Version,
    target: Version,
    stops: tuple[Stop, ...] | list[Stop],
    *,
    include_conditional: bool = True,
) -> UpgradePath:
    """Calcule les étapes pour aller de ``current`` à ``target``.

    Règles appliquées :
    - chaque arrêt strictement compris entre la version actuelle et la cible est
      une étape, au dernier correctif de l'arrêt ;
    - si la version actuelle est elle-même un arrêt, on commence par son dernier
      correctif ;
    - la cible est toujours la dernière étape ;
    - les arrêts conditionnels sont inclus par défaut (choix prudent).
    """
    _check_direction(current, target)
    ordered = sorted(stops, key=lambda stop: stop.version.minor_key)
    warnings: list[str] = []

    if target.minor_key == current.minor_key:
        if target.patch is not None and target.patch == current.patch:
            return UpgradePath(current, target, (), ())
        step = UpgradeStep(target, KIND_TARGET, "simple mise à jour de correctif")
        return UpgradePath(current, target, (step,), ())

    steps: list[UpgradeStep] = []
    active_keys = {
        stop.version.minor_key for stop in ordered if include_conditional or not stop.conditional
    }
    if current.minor_key in active_keys:
        steps.append(
            UpgradeStep(
                Version(current.major, current.minor),
                KIND_PATCH,
                "à appliquer si la version actuelle n'est pas déjà le dernier correctif",
            )
        )

    for stop in ordered:
        if not current.minor_key < stop.version.minor_key < target.minor_key:
            continue
        if stop.conditional and not include_conditional:
            warnings.append(
                f"Arrêt conditionnel {stop.version} ignoré : vérifiez qu'il ne concerne pas "
                "votre instance."
            )
            continue
        kind = KIND_CONDITIONAL_STOP if stop.conditional else KIND_STOP
        steps.append(UpgradeStep(stop.version, kind, stop.note))

    target_note = None
    if target.minor_key in active_keys:
        target_note = "la cible est elle-même un arrêt obligatoire"
    steps.append(UpgradeStep(target, KIND_TARGET, target_note))

    if ordered and target.minor_key > ordered[-1].version.minor_key:
        warnings.append(
            f"La cible dépasse le dernier arrêt connu ({ordered[-1].version}) : des arrêts "
            "plus récents peuvent manquer dans les données, vérifiez la documentation officielle."
        )
    if not ordered:
        warnings.append("Aucun arrêt chargé : le chemin calculé n'a aucune valeur.")

    return UpgradePath(current, target, tuple(steps), tuple(warnings))
