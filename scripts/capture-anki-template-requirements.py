#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Record the `req` Anki computes for a range of question templates.

A standard note type's `req` decides which cards a note earns.  The pure
Emacs backend computes it when it creates a note type, by a port of
rslib's template parser, and this corpus is what the port is checked
against.  Writes ``test/data/anki-template-requirements.json``.

    PYTHONPATH=refs/anki-linux/app_packages \\
        refs/anki-linux/python/bin/python3 scripts/capture-anki-template-requirements.py
"""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile

FIELDS = ["A", "B", "C"]

TEMPLATES = [
    "{{A}}", "{{B}}", "{{A}}{{B}}", "{{#A}}{{B}}{{/A}}", "{{^A}}{{B}}{{/A}}",
    "{{^A}}{{#B}}{{C}}{{/B}}{{/A}}", "{{#A}}{{#B}}{{A}}{{/B}}{{/A}}",
    "text only", "", "{{Z}}", "{{text:A}}", "{{hint:B}}{{C}}",
    "{{ A }}", "{{#A}}{{/A}}", "{{#A}}x{{/A}}",
    "<!--{{A}}-->{{B}}", "<!--{{^A}}-->{{B}}<!--{{/A}}-->",
    "{{=<% %>=}}<%A%>", "{{=<% %>=}}{{A}}<%B%>",
    "{{FrontSide}}{{A}}", "{{Tags}}", "{{#Tags}}{{A}}{{/Tags}}", "{{Deck}}{{B}}",
    "{{^A}}{{B}}{{/A}}{{#A}}{{A}}{{B}}{{/A}}",
    "{{#A}}{{#B}}{{C}}{{/B}}{{/A}}", "{{#A}}{{B}}{{/A}}{{#C}}{{A}}{{/C}}",
    "{{A}}}}", "{{{A}}}", "{{#c1}}{{A}}{{/c1}}", "{{cloze:A}}",
    "{{type:A}}", "{{B}} <b>{{#C}}{{A}}{{/C}}</b>",
    # A negated conditional whose own key is the only content: requirements
    # use the legacy rule, where the children count whatever the key holds.
    "{{^A}}{{A}}{{/A}}", "{{^A}}{{A}}{{B}}{{/A}}", "{{#B}}{{^A}}{{A}}{{/A}}{{/B}}",
]


def main() -> int:
    try:
        from anki.collection import Collection
    except ImportError:
        print("anki is not importable; point PYTHONPATH at an Anki install.",
              file=sys.stderr)
        return 1
    root = pathlib.Path(__file__).resolve().parent.parent
    out = []
    with tempfile.TemporaryDirectory() as workspace:
        col = Collection(str(pathlib.Path(workspace) / "capture.anki2"))
        mm = col.models
        for index, qfmt in enumerate(TEMPLATES):
            model = mm.new(f"req probe {index}")
            for name in FIELDS:
                mm.add_field(model, mm.new_field(name))
            template = mm.new_template("Card 1")
            template["qfmt"] = qfmt
            template["afmt"] = "{{FrontSide}}"
            mm.add_template(model, template)
            try:
                mm.add(model)
                req = mm.by_name(f"req probe {index}")["req"]
                out.append({"qfmt": qfmt, "req": req})
            except Exception as exc:
                out.append({"qfmt": qfmt, "error": type(exc).__name__})
        col.close()
    path = root / "test" / "data" / "anki-template-requirements.json"
    path.write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"wrote {len(out)} template requirements to {path.relative_to(root)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
