#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Record how Anki renders a set of cards, as the parity test's expectations.

The pure Emacs renderer's specification is what Anki prints, so the fixture
it is checked against has to come from Anki rather than from a reading of the
template grammar.  This writes ``test/data/anki-rendered-cards.json``.

Run it against an Anki install, for example the one vendored for research::

    PYTHONPATH=refs/anki-linux/app_packages \\
        refs/anki-linux/python/bin/python3 scripts/capture-anki-rendering.py

The cases cover every default notetype and the things that are easy to render
almost-but-not-quite right: HTML inside a field, non-Latin text, a conditional
in both states, a typed answer, cloze with hints, several deletions sharing an
ordinal, characters Anki escapes inside the cloze attribute, and a cloze note
with no deletion at all.
"""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile

SAMPLES: list[tuple[str, dict[str, str]]] = [
    ("Basic", {"Front": "plain", "Back": "answer"}),
    ("Basic", {"Front": "<b>bold</b> & <i>it</i>", "Back": "a\nb"}),
    ("Basic", {"Front": "한국어 질문", "Back": "답"}),
    ("Basic (and reversed card)", {"Front": "f", "Back": "b"}),
    ("Basic (optional reversed card)", {"Front": "f", "Back": "b", "Add Reverse": ""}),
    ("Basic (optional reversed card)", {"Front": "f", "Back": "b", "Add Reverse": "y"}),
    ("Basic (type in the answer)", {"Front": "capital?", "Back": "Paris"}),
    (
        "Cloze",
        {
            "Text": "The {{c1::mitochondrion}} is the {{c2::powerhouse}}",
            "Back Extra": "bio",
        },
    ),
    (
        "Cloze",
        {
            "Text": "Capital is {{c1::Paris::city}} and {{c1::France::country}}",
            "Back Extra": "",
        },
    ),
    ("Cloze", {"Text": 'He said {{c1::"it & <b>x</b>/y"}} loudly', "Back Extra": "q"}),
    ("Cloze", {"Text": "한 {{c1::글자}} 그리고 {{c2::또}}", "Back Extra": "한"}),
    ("Cloze", {"Text": "no markers at all", "Back Extra": ""}),
]


def main() -> int:
    try:
        from anki.collection import Collection
    except ImportError:
        print(
            "anki is not importable.  Point PYTHONPATH at an Anki install, "
            "for example refs/anki-linux/app_packages.",
            file=sys.stderr,
        )
        return 1

    root = pathlib.Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory() as workspace:
        col = Collection(str(pathlib.Path(workspace) / "capture.anki2"))
        deck = col.decks.id("capture")
        cases = []
        for name, fields in SAMPLES:
            notetype = col.models.by_name(name)
            if notetype is None:
                print(f"no notetype named {name}", file=sys.stderr)
                return 1
            note = col.new_note(notetype)
            for key, value in fields.items():
                note[key] = value
            col.add_note(note, deck)
            for card in note.cards():
                cloze = notetype["type"] == 1
                template = notetype["tmpls"][0 if cloze else card.ord]
                cases.append(
                    {
                        "notetype": name,
                        "ord": card.ord,
                        "qfmt": template["qfmt"],
                        "afmt": template["afmt"],
                        "css": notetype["css"],
                        "fields": fields,
                        "cloze_ordinal": card.ord + 1 if cloze else None,
                        "question": card.question(),
                        "answer": card.answer(),
                    }
                )
        col.close()

    out = root / "test" / "data" / "anki-rendered-cards.json"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(cases, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"wrote {len(cases)} rendered cards to {out.relative_to(root)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
