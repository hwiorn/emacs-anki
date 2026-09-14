#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Record what Anki stores in `notes.sfld` for a range of fields.

The pure Emacs backend derives the same value, and the only specification
worth checking it against is what Anki actually writes.  This produces
``test/data/anki-sort-fields.json``.

Run against an Anki install, for example the one vendored for research::

    PYTHONPATH=refs/anki-linux/app_packages \\
        refs/anki-linux/python/bin/python3 scripts/capture-anki-sort-fields.py

The cases cover the constructs a field really holds -- markup, media,
entities, non-Latin text, whitespace -- plus the malformed ones, because
Anki's own stripper is a pair of regexes and its behaviour on a `>` inside an
attribute is part of the contract rather than a mistake to improve on.
"""

from __future__ import annotations

import json
import pathlib
import sys
import tempfile

CASES = [
    "plain", "<b>b</b>", "<i>i</i><u>u</u>", "a<br>b<br/>c", "<p>p</p>",
    '<img src="a.png">', "<img src='b.jpg'>", '<img src=c.gif>',
    '<img alt="x" src="d.png" width="10">', '<object data="e.swf"></object>',
    "[sound:s.mp3]", "text [sound:s.mp3] more",
    "&amp;", "&lt;&gt;", "&nbsp;", "&quot;", "&apos;", "&#65;", "&#x41;", "&#160;",
    "&amp;amp;", "&unknown;", "a & b",
    "<style>x{}</style>after", "<script>y()</script>after", "<!--c-->after",
    "<div class='a'>t</div>", "<span style='color:red'>s</span>",
    "<b class='a>b'>t</b>", "<a href='http://x/?a=1&b=2'>link</a>",
    "한글", "日本語 <b>太字</b>", "emoji 😀 <i>x</i>",
    "  spaced  ", "\n newline \n", "\ttab\t",
    "", "<br>", "<div></div>", "<b></b>",
    "nested <b>bo<i>ld</i></b> end",
    '<img src="dir/sub file.png"> and <img src="two.png">',
    "unclosed <b>bold", "</b>orphan", "<>", "<<>>",
    "100% > 50%", "a<b", "x>y",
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
        notetype = col.models.by_name("Basic")
        out = []
        for text in CASES:
            note = col.new_note(notetype)
            note["Front"] = text
            note["Back"] = "b"
            col.add_note(note, deck)
            row = col.db.first(
                "select sfld, csum from notes where id=?", note.id
            )
            out.append({"field": text, "sfld": row[0], "csum": row[1]})
        col.close()

    path = root / "test" / "data" / "anki-sort-fields.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
    print(f"wrote {len(out)} sort fields to {path.relative_to(root)}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
