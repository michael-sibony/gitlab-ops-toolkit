"""Tests de l'interface en ligne de commande."""

from __future__ import annotations

import json
import runpy
import sys

import pytest

from gitlab_upgrade_path import __version__
from gitlab_upgrade_path.cli import main


def test_text_output_lists_steps(capsys) -> None:
    assert main(["17.2.4", "19.6.3"]) == 0
    out = capsys.readouterr().out
    assert "17.2.4 -> 19.6.3" in out
    assert "18.11.x" in out
    assert "gitlab/gitlab-ce:19.6.3-ce.0" in out
    assert "documentation officielle" in out


def test_json_output_is_valid(capsys) -> None:
    assert main(["18.9.0", "19.1.0", "--format", "json", "--edition", "ee"]) == 0
    payload = json.loads(capsys.readouterr().out)
    assert payload["edition"] == "ee"
    assert [step["version"] for step in payload["etapes"]] == ["18.11", "19.1.0"]
    assert payload["source_arrets"].startswith("https://")


def test_nothing_to_do(capsys) -> None:
    assert main(["19.6.3", "19.6.3"]) == 0
    assert "Rien à faire" in capsys.readouterr().out


def test_skip_conditional_prints_warning(capsys) -> None:
    assert main(["16.10.0", "17.2.0", "--skip-conditional"]) == 0
    assert "Attention" in capsys.readouterr().out


def test_downgrade_exit_code(capsys) -> None:
    assert main(["19.6.3", "18.0.0"]) == 1
    assert "rétrograde" in capsys.readouterr().err


def test_invalid_version_exit_code(capsys) -> None:
    with pytest.raises(SystemExit) as exc:
        main(["dix-sept", "19.6.3"])
    assert exc.value.code == 2
    assert "illisible" in capsys.readouterr().err


def test_missing_stops_file_exit_code(tmp_path, capsys) -> None:
    assert main(["17.0", "18.0", "--stops-file", str(tmp_path / "absent.json")]) == 2
    assert "fichier d'arrêts" in capsys.readouterr().err


def test_version_flag(capsys) -> None:
    with pytest.raises(SystemExit) as exc:
        main(["--version"])
    assert exc.value.code == 0
    assert __version__ in capsys.readouterr().out


def test_module_entry_point(monkeypatch, capsys) -> None:
    monkeypatch.setattr(sys, "argv", ["gitlab-upgrade-path", "19.4.0", "19.6.3"])
    with pytest.raises(SystemExit) as exc:
        runpy.run_module("gitlab_upgrade_path", run_name="__main__")
    assert exc.value.code == 0
    assert "19.5.x" in capsys.readouterr().out
