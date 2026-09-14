#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Record what Anki does when a note is added and when it is removed.

The pure Emacs backend has to write the same rows, and the only
specification worth writing them against is what Anki actually writes.
This prints its findings rather than producing a fixture, because most of
what matters here is *shape* -- which columns are derived, which are
constant, and which rows appear elsewhere in the collection -- and a
fixture of one collection's ids would record the accident instead.

Run against an Anki install, for example the one vendored for research::

    PYTHONPATH=refs/anki-linux/app_packages \\
        refs/anki-linux/python/bin/python3 \\
        scripts/capture-anki-note-lifecycle.py
"""

from __future__ import annotations

import pathlib
import sys
import tempfile
import time

from anki.collection import Collection


def row(col, sql, *args):
    return col.db.all(sql, *args)


def show(title):
    print()
    print("=" * 70)
    print(title)
    print("=" * 70)


def main() -> int:
    tmp = tempfile.mkdtemp()
    col = Collection(str(pathlib.Path(tmp) / "collection.anki2"))

    basic = col.models.by_name("Basic")
    cloze = col.models.by_name("Cloze")
    deck_id = col.decks.id("Measure")

    show("1. conf nextPos before any note")
    print("nextPos:", col.get_config("nextPos", None))
    print("next_new_card_position: (not on Scheduler in 26.08.1)")

    show("2. adding one note -- what lands in `notes`")
    note = col.new_note(basic)
    print("new_note() before add: id=%r guid=%r mod=%r usn=%r"
          % (note.id, note.guid, note.mod, note.usn))
    print("guid length:", len(note.guid), "chars")
    note["Front"] = "front one"
    note["Back"] = "back one"
    note.tags = ["alpha", "beta"]
    before_ms = int(time.time() * 1000)
    col.add_note(note, deck_id)
    after_ms = int(time.time() * 1000)
    cols = "id, guid, mid, mod, usn, tags, flds, sfld, csum, flags, data"
    for r in row(col, f"select {cols} from notes"):
        print("notes row:", r)
    print("id is epoch ms? %s (add window %d..%d)"
          % (before_ms <= note.id <= after_ms, before_ms, after_ms))
    print("mod is epoch seconds:", note.mod, "now:", int(time.time()))

    show("3. the cards that note got")
    ccols = ("id, nid, did, ord, mod, usn, type, queue, due, ivl, factor, "
             "reps, lapses, left, odue, odid, flags, data")
    for r in row(col, f"select {ccols} from cards order by ord"):
        print("cards row:", r)
    print("nextPos after add:", col.get_config("nextPos", None))

    show("4. a second note -- does `due` advance?")
    n2 = col.new_note(basic)
    n2["Front"] = "front two"
    col.add_note(n2, deck_id)
    print("due values:", row(col, "select nid, ord, due from cards order by nid, ord"))
    print("nextPos:", col.get_config("nextPos", None))
    print("card ids:", [r[0] for r in row(col, "select id from cards order by id")])

    show("5. a cloze note with two ordinals")
    cn = col.new_note(cloze)
    cn["Text"] = "{{c1::one}} and {{c2::two}}"
    col.add_note(cn, deck_id)
    print("cards:", row(col,
          "select ord, due, type, queue from cards where nid = ? order by ord", cn.id))

    show("6. empty note -- does add_note refuse?")
    empty = col.new_note(basic)
    try:
        changes = col.add_note(empty, deck_id)
        print("add_note returned:", changes)
        print("cards for empty note:",
              row(col, "select count(*) from cards where nid = ?", empty.id))
        print("note row present:",
              row(col, "select count(*) from notes where id = ?", empty.id))
    except Exception as exc:  # noqa: BLE001 - recording what it raises is the point
        print("raised %s: %s" % (type(exc).__name__, exc))

    show("7. duplicate first field -- refused or allowed?")
    dup = col.new_note(basic)
    dup["Front"] = "front one"
    dup["Back"] = "different back"
    try:
        col.add_note(dup, deck_id)
        print("allowed. csums:",
              row(col, "select id, sfld, csum from notes where sfld = 'front one'"))
        print("find_notes dupe check:", dup.duplicate_or_empty())
    except Exception as exc:  # noqa: BLE001
        print("raised %s: %s" % (type(exc).__name__, exc))

    show("8. tags -- where do they get registered?")
    print("tags table:", row(col, "select tag, usn, collapsed, config from tags"))
    print("notes.tags column:", row(col, "select id, tags from notes"))

    show("9. id collision -- two notes added in the same millisecond")
    ids = []
    for i in range(3):
        n = col.new_note(basic)
        n["Front"] = "collide %d" % i
        col.add_note(n, deck_id)
        ids.append(n.id)
    print("ids:", ids, "deltas:", [b - a for a, b in zip(ids, ids[1:])])

    show("10. usn on a freshly added note and card")
    print("notes usn values:", row(col, "select distinct usn from notes"))
    print("cards usn values:", row(col, "select distinct usn from cards"))

    show("11. graves before deletion")
    print("graves:", row(col, "select * from graves"))
    print("graves schema:",
          row(col, "select sql from sqlite_master where name = 'graves'"))

    show("12. remove_notes -- what is deleted and what is left behind")
    target = note.id
    target_cards = [r[0] for r in
                    row(col, "select id from cards where nid = ?", target)]
    print("removing note %d with cards %s" % (target, target_cards))
    out = col.remove_notes([target])
    print("remove_notes returned:", out)
    print("notes row left:",
          row(col, "select count(*) from notes where id = ?", target))
    print("cards rows left:",
          row(col, "select count(*) from cards where nid = ?", target))
    print("graves now:", row(col, "select oid, type, usn from graves order by type, oid"))
    print("  (type 0 = card, 1 = note, 2 = deck)")

    show("13. the deleted.txt log Anki keeps beside the collection")
    for p in sorted(pathlib.Path(tmp).iterdir()):
        print(" ", p.name, p.stat().st_size, "bytes")
    log = pathlib.Path(tmp) / "deleted.txt"
    if log.exists():
        print("deleted.txt contents:")
        print(log.read_text())

    show("14. removing a note that does not exist")
    out = col.remove_notes([9999999999999])
    print("remove_notes on a missing id returned:", out)
    print("graves after:", len(row(col, "select * from graves")), "rows")

    show("15. does removal touch the deck or its counts?")
    print("deck mod/usn:", row(col,
          "select id, name, mtime_secs, usn from decks where id = ?", deck_id))

    show("16. the empty note's card -- which ordinal, and is it really empty?")
    print("cards:", row(col,
          "select ord, did, due, type, queue from cards where nid = ?", empty.id))
    print("note flds:", row(col, "select flds, sfld, csum from notes where id = ?",
                            empty.id))

    show("17. a note that satisfies no template -- forced card too?")
    forced = col.models.new("Forced")
    fld = col.models.new_field("Only")
    col.models.add_field(forced, fld)
    tmpl = col.models.new_template("needs-nothing")
    # A template whose front references a field the note will leave empty.
    tmpl["qfmt"] = "{{#Only}}{{Only}}{{/Only}}"
    tmpl["afmt"] = "{{FrontSide}}"
    col.models.add_template(forced, tmpl)
    col.models.add(forced)
    forced = col.models.by_name("Forced")
    fn = col.new_note(forced)
    col.add_note(fn, deck_id)
    print("cards for a note satisfying no template:",
          row(col, "select ord, due, type from cards where nid = ?", fn.id))

    show("18. tag normalisation on the way in")
    cases = [
        ["  padded  "], ["dup", "dup"], ["Case", "case"],
        ["parent::child"], ["with space"], [""], ["a\tb"],
    ]
    for tags in cases:
        n = col.new_note(basic)
        n["Front"] = "tagcase %r" % (tags,)
        n.tags = list(tags)
        col.add_note(n, deck_id)
        stored = row(col, "select tags from notes where id = ?", n.id)[0][0]
        print("%-24r -> %r" % (tags, stored))
    print("tags table now:", [r[0] for r in row(col, "select tag from tags order by tag")])

    show("19. wrong number of fields")
    short = col.new_note(basic)
    short.fields = ["only one"]
    try:
        col.add_note(short, deck_id)
        print("short note stored flds:",
              row(col, "select flds from notes where id = ?", short.id))
    except Exception as exc:  # noqa: BLE001
        print("short raised %s: %s" % (type(exc).__name__, exc))
    long_ = col.new_note(basic)
    long_.fields = ["a", "b", "c", "d"]
    try:
        col.add_note(long_, deck_id)
        print("long note stored flds:",
              row(col, "select flds from notes where id = ?", long_.id))
    except Exception as exc:  # noqa: BLE001
        print("long raised %s: %s" % (type(exc).__name__, exc))

    show("20. guid alphabet across many notes")
    guids = []
    for i in range(40):
        n = col.new_note(basic)
        n["Front"] = "guid %d" % i
        col.add_note(n, deck_id)
        guids.append(n.guid)
    alphabet = sorted(set("".join(guids)))
    print("lengths:", sorted(set(len(g) for g in guids)))
    print("alphabet (%d chars): %s" % (len(alphabet), "".join(alphabet)))
    print("all unique:", len(set(guids)) == len(guids))

    show("21. csum of an empty sort field")
    print(row(col, "select id, sfld, csum from notes where sfld = ''"))

    show("22. removing several notes at once")
    victims = [r[0] for r in row(col,
               "select id from notes order by id desc limit 3")]
    vcards = [r[0] for r in row(col,
              "select id from cards where nid in (%s)"
              % ",".join("?" * len(victims)), *victims)]
    before = len(row(col, "select * from graves"))
    col.remove_notes(victims)
    after = row(col, "select oid, type, usn from graves order by type, oid")
    print("removed %d notes / %d cards; graves %d -> %d"
          % (len(victims), len(vcards), before, len(after)))
    print("every card grave present:",
          all((c, 0, -1) in [tuple(r) for r in after] for c in vcards))
    print("every note grave present:",
          all((n, 1, -1) in [tuple(r) for r in after] for n in victims))

    show("23. removing the same note twice")
    again = col.remove_notes([victims[0]])
    print("second removal returned count:", again.count)
    print("graves rows unchanged:", len(row(col, "select * from graves")) == len(after))

    show("16. col row after all of this")
    print("col:", row(col, "select id, crt, mod, scm, ver, usn, ls from col"))

    col.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
