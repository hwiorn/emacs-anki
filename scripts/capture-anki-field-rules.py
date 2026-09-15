#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Record which fields Anki counts as empty, and which cloze ordinals it finds.

Both decide which cards a note gets, and both are rules Anki keeps in Rust
(``template.rs`` ``field_is_empty`` and ``cloze.rs``'s tokenizer).  This
produces ``test/data/anki-field-empty.json`` and
``test/data/anki-cloze-ordinals.json`` from what Anki actually generates:

* emptiness: a "Basic (optional reversed card)" note whose ``Add Reverse``
  holds the value earns its second card exactly when Anki counts the value
  as not empty;
* ordinals: a Cloze note whose ``Text`` holds the value gets the cards Anki
  finds deletions for -- or card 0 alone when it finds none, which the
  recording marks as ``none``.

Run with::

    PYTHONPATH=refs/anki-linux/app_packages \\
        refs/anki-linux/python/bin/python3 scripts/capture-anki-field-rules.py
"""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile

EMPTY_CASES = [
    "", " ", "\t", "\n", "\r", "\x0b", "\x0c", "\xa0", " ", "　", "​",
    "<br>", "<BR>", "<br/>", "<br />", "<br  />", "</br>", "<div>", "</div>", "<div />",
    "<div></div>", " <div> <br> </div>\n", "<div class=a></div>", "<p></p>",
    "<b></b>", "<span> </span>", '<img src="x.jpg">', "&nbsp;", "x", "<br>x",
    "<!-- -->", "0", "<div>x</div>", "<br/ >", "< br>", "<br >", "<div  >",
]

CLOZE_CASES = [
    "no cloze", "{{c1::a}}", "{{c1::a}} {{c2::b}}", "{{c2::a}}", "{{c0::a}}",
    "{{c1,2::a}}", "{{c1,1,2::a}}", "{{c0,1,2::a}}", "{{c1,,3::a}}", "{{c,1::a}}",
    "{{c::a}}", "{{c1::unclosed", "{{c1::a}", "{{c1:a}}", "{{C1::a}}",
    "{{c 1::a}}", "{{c01::a}}", "{{c65535::a}}", "{{c65536::a}}",
    "{{c1::outer {{c2::inner}}}}", "{{c1::a::hint}}", "{{c3::a}}{{c1::b}}",
    "}}{{c1::a}}", "{{c1::{{c2::{{c3::{{c4::{{c5::{{c6::{{c7::{{c8::{{c9::{{c10::{{c11::x}}}}}}}}}}}}}}}}}}}}}}",
    "{{c1::a}} {{c5:: }}", "<b>{{c2::x}}</b>",
    # A deletion inside one that never closes: Anki counts neither.
    "{{c1::a {{c2::b}}", "{{c1::a {{c2::b}} }}", "{{c2::b}} {{c1::a",
    "{{c1::{{c2::x}}", "{{c1::a {{c2::b {{c3::c}} }}", "{{c1::x}} {{c2::a {{c3::b}}",
    "{{c1::a}} }} {{c2::b {{c3::c}}}}",
    "{{c1::{{c2::{{c3::{{c4::{{c5::{{c6::{{c7::{{c8::{{c9::{{c10::{{c11::x}}}}}}}}}}}}}}}}}}}}",
]


def main() -> int:
    try:
        from anki.collection import Collection
    except ImportError:
        print("anki is not importable; point PYTHONPATH at an Anki install.",
              file=sys.stderr)
        return 1

    root = pathlib.Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory() as workspace:
        col = Collection(str(pathlib.Path(workspace) / "capture.anki2"))
        deck = col.decks.id("capture")
        optional = col.models.by_name("Basic (optional reversed card)")
        cloze = col.models.by_name("Cloze")

        empty = []
        for value in EMPTY_CASES:
            note = col.new_note(optional)
            note["Front"] = "front"
            # The reverse template is {{#Add Reverse}}{{Back}}{{/Add Reverse}},
            # so Back has to hold something for Add Reverse to decide.
            note["Back"] = "back"
            note["Add Reverse"] = value
            col.add_note(note, deck)
            empty.append({"field": value, "empty": len(note.cards()) == 1})

        ordinals = []
        for value in CLOZE_CASES:
            note = col.new_note(cloze)
            note["Text"] = value
            col.add_note(note, deck)
            ords = sorted(card.ord for card in note.cards())
            ordinals.append({"field": value, "ords": ords})
        col.close()

    data = root / "test" / "data"
    (data / "anki-field-empty.json").write_text(
        json.dumps(empty, ensure_ascii=False, indent=1), encoding="utf-8")
    (data / "anki-cloze-ordinals.json").write_text(
        json.dumps(ordinals, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"wrote {len(empty)} emptiness and {len(ordinals)} ordinal cases")
    return 0


if __name__ == "__main__":
    sys.exit(main())
