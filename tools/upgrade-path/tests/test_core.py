"""Tests du calcul de chemin et du chargement des arrêts."""

from __future__ import annotations

import json

import pytest

from gitlab_upgrade_path.core import (
    KIND_CONDITIONAL_STOP,
    KIND_PATCH,
    KIND_STOP,
    KIND_TARGET,
    DowngradeError,
    InvalidVersionError,
    Stop,
    StopsFileError,
    Version,
    compute_path,
    load_stops,
    parse_catalog,
    parse_version,
)


@pytest.fixture(scope="module")
def stops() -> tuple[Stop, ...]:
    return load_stops().stops


def versions(path) -> list[str]:
    return [str(step.version) for step in path.steps]


@pytest.mark.parametrize(
    ("text", "expected"),
    [
        ("17.3", Version(17, 3)),
        ("17.3.2", Version(17, 3, 2)),
        ("v17.3.2", Version(17, 3, 2)),
        ("17.3.2-ce.0", Version(17, 3, 2)),
        ("17.3.2-ee.0", Version(17, 3, 2)),
        ("  19.6.3  ", Version(19, 6, 3)),
    ],
)
def test_parse_version_accepts_common_forms(text: str, expected: Version) -> None:
    assert parse_version(text) == expected


@pytest.mark.parametrize("text", ["17", "abc", "17.3.2.1", "17.x", "", "17.3-ce"])
def test_parse_version_rejects_garbage(text: str) -> None:
    with pytest.raises(InvalidVersionError):
        parse_version(text)


def test_version_display_and_image_tag() -> None:
    assert Version(19, 5).display() == "19.5.x"
    assert Version(19, 6, 3).display() == "19.6.3"
    assert Version(19, 6, 3).image_tag() == "gitlab/gitlab-ce:19.6.3-ce.0"
    assert Version(19, 5).image_tag("ee") == "gitlab/gitlab-ee:19.5.<dernier-correctif>-ee.0"


def test_embedded_data_is_sorted_unique_and_documented() -> None:
    catalog = load_stops()
    keys = [stop.version.minor_key for stop in catalog.stops]
    assert keys == sorted(keys)
    assert len(keys) == len(set(keys))
    assert all(stop.version.patch is None for stop in catalog.stops)
    assert "documentation officielle" in catalog.warning
    assert catalog.source.startswith("https://")
    assert catalog.date


def test_long_path_crosses_every_stop(stops) -> None:
    path = compute_path(parse_version("17.2.4"), parse_version("19.6.3"), stops)
    assert versions(path) == [
        "17.3",
        "17.5",
        "17.8",
        "17.11",
        "18.2",
        "18.5",
        "18.8",
        "18.11",
        "19.2",
        "19.5",
        "19.6.3",
    ]
    assert path.steps[-1].kind == KIND_TARGET
    assert all(step.kind == KIND_STOP for step in path.steps[:-1])
    assert path.warnings == ()


def test_conditional_stop_is_included_by_default(stops) -> None:
    path = compute_path(parse_version("16.10.0"), parse_version("17.2.0"), stops)
    assert versions(path) == ["16.11", "17.1", "17.2.0"]
    assert path.steps[1].kind == KIND_CONDITIONAL_STOP


def test_conditional_stop_can_be_skipped_with_warning(stops) -> None:
    path = compute_path(
        parse_version("16.10.0"), parse_version("17.2.0"), stops, include_conditional=False
    )
    assert versions(path) == ["16.11", "17.2.0"]
    assert any("17.1" in warning for warning in path.warnings)


def test_same_version_needs_nothing(stops) -> None:
    path = compute_path(parse_version("19.6.3"), parse_version("19.6.3"), stops)
    assert path.steps == ()


def test_patch_upgrade_is_a_single_step(stops) -> None:
    path = compute_path(parse_version("19.6.1"), parse_version("19.6.3"), stops)
    assert versions(path) == ["19.6.3"]


def test_latest_patch_of_same_minor(stops) -> None:
    path = compute_path(parse_version("19.6.1"), parse_version("19.6"), stops)
    assert [step.version.display() for step in path.steps] == ["19.6.x"]


def test_target_on_a_stop_is_not_duplicated(stops) -> None:
    path = compute_path(parse_version("18.0.1"), parse_version("18.5"), stops)
    assert versions(path) == ["18.2", "18.5"]
    assert path.steps[-1].kind == KIND_TARGET
    assert path.steps[-1].note is not None


def test_current_on_a_stop_starts_with_its_latest_patch(stops) -> None:
    path = compute_path(parse_version("18.2.1"), parse_version("18.4.0"), stops)
    assert versions(path) == ["18.2", "18.4.0"]
    assert path.steps[0].kind == KIND_PATCH


def test_major_jump_goes_through_last_minor(stops) -> None:
    path = compute_path(parse_version("15.4.6"), parse_version("16.0.0"), stops)
    assert versions(path) == ["15.4", "15.11", "16.0.0"]


@pytest.mark.parametrize(("current", "target"), [("19.6.3", "19.5.0"), ("19.6.3", "19.6.1")])
def test_downgrade_is_refused(stops, current: str, target: str) -> None:
    with pytest.raises(DowngradeError):
        compute_path(parse_version(current), parse_version(target), stops)


def test_target_beyond_known_data_warns(stops) -> None:
    path = compute_path(parse_version("19.11.0"), parse_version("20.3.0"), stops)
    assert versions(path) == ["19.11", "20.3.0"]
    assert any("dernier arrêt connu" in warning for warning in path.warnings)


def test_empty_catalog_warns() -> None:
    path = compute_path(Version(1, 0, 0), Version(2, 0, 0), [])
    assert versions(path) == ["2.0.0"]
    assert path.warnings


def test_to_dict_is_json_serialisable(stops) -> None:
    path = compute_path(parse_version("18.9.0"), parse_version("19.1.0"), stops)
    payload = path.to_dict("ce")
    assert json.loads(json.dumps(payload))["etapes"][0]["version"] == "18.11"
    assert payload["etapes"][-1]["image"] == "gitlab/gitlab-ce:19.1.0-ce.0"


def test_custom_stops_file(tmp_path) -> None:
    custom = tmp_path / "stops.json"
    custom.write_text(
        json.dumps(
            {
                "source": "https://example.org/stops",
                "date_releve": "2026-01-01",
                "stops": [{"version": "2.5"}, {"version": "1.5", "conditionnel": True}],
            }
        ),
        encoding="utf-8",
    )
    catalog = load_stops(custom)
    assert [str(stop.version) for stop in catalog.stops] == ["1.5", "2.5"]
    path = compute_path(Version(1, 0, 0), Version(3, 0, 0), catalog.stops)
    assert versions(path) == ["1.5", "2.5", "3.0.0"]


@pytest.mark.parametrize(
    ("payload", "message"),
    [
        ([], "liste"),
        ({"stops": "17.3"}, "liste"),
        ({"stops": [{"note": "x"}]}, "version"),
        ({"stops": [{"version": "dix"}]}, "illisible"),
        ({"stops": [{"version": "17.3.1"}]}, "majeure.mineure"),
        ({"stops": [{"version": "17.3", "conditionnel": "oui"}]}, "booléen"),
        ({"stops": [{"version": "17.3"}, {"version": "17.3"}]}, "deux fois"),
    ],
)
def test_invalid_catalogs_are_rejected(payload, message: str) -> None:
    with pytest.raises(StopsFileError, match=message):
        parse_catalog(payload)


def test_invalid_json_file(tmp_path) -> None:
    broken = tmp_path / "broken.json"
    broken.write_text("{ pas du json", encoding="utf-8")
    with pytest.raises(StopsFileError, match="JSON invalide"):
        load_stops(broken)
