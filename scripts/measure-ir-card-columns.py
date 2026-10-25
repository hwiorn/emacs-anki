#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Record what Anki writes when a card is given a due date, suspended or unsuspended.

The pure Emacs backend has to leave a collection Anki accepts, and the only
specification worth writing the columns against is what Anki itself writes.
This prints findings rather than a fixture: which columns a due date changes
and which it leaves alone, the review-log row it adds, which strings it
accepts, and the queue an unsuspended card goes back to.

Run against an Anki install, for example the one vendored for research::

    PYTHONPATH=refs/anki-linux/app_packages \\
        refs/anki-linux/python/bin/python3 \\
        scripts/measure-ir-card-columns.py
"""

from __future__ import annotations

import pathlib
import tempfile

from anki.collection import Collection

CARD = "id, did, type, queue, due, ivl, factor, reps, lapses, left, odue, odid, mod, usn, data"
REVLOG = "id, cid, usn, ease, ivl, lastIvl, factor, time, type"


def show(title):
    print()
    print("=" * 70)
    print(title)
    print("=" * 70)


def fresh():
    """A collection holding one new card in deck IR; return (col, card id)."""
    col = Collection(str(pathlib.Path(tempfile.mkdtemp()) / "collection.anki2"))
    note = col.new_note(col.models.by_name("Basic"))
    note["Front"] = "f"
    col.add_note(note, col.decks.id("IR"))
    return col, col.db.scalar("select id from cards")


def card(col, label):
    print(label)
    for r in col.db.all(f"select {CARD} from cards order by id"):
        print("   ", r)


def revlog(col):
    print("revlog")
    for r in col.db.all(f"select {REVLOG} from revlog order by id"):
        print("   ", r)


def due_date(label, days, setup=None):
    col, cid = fresh()
    print(f"-- {label}, days={days!r}, today={col.sched.today}")
    if setup:
        setup(col, cid)
    card(col, "before")
    col.sched.set_due_date([cid], days)
    card(col, "after")
    revlog(col)


def as_review(col, cid, factor=2500, ivl=10, due=10):
    col.db.execute(
        "update cards set type=2, queue=2, due=?, ivl=?, factor=?, reps=5, lapses=2 where id=?",
        due, ivl, factor, cid)


def main() -> int:
    show("1. set_due_date on a new card")
    due_date("new card", "3")
    due_date("new card", "0")
    due_date("new card, trailing !", "3!")

    show("2. set_due_date on a review card, with and without !")
    due_date("review card, interval kept", "2", lambda c, i: as_review(c, i, factor=2100))
    due_date("review card, interval reset", "4!", lambda c, i: as_review(c, i, factor=2100))

    show("3. a learning card, a suspended card and a filtered-deck card")
    due_date("learning card", "3", lambda c, i: c.db.execute(
        "update cards set type=1, queue=1, due=?, left=1001, reps=1 where id=?",
        1792891999, i))
    due_date("suspended review card", "2", lambda c, i: (
        as_review(c, i), c.db.execute("update cards set queue=-1 where id=?", i)))
    due_date("card in a filtered deck", "2", lambda c, i: c.db.execute(
        "update cards set type=2, queue=2, due=-5, odue=10, odid=did, ivl=10, did=1 "
        "where id=?", i))

    show("4. which due-date strings Anki accepts")
    col, cid = fresh()
    for text in ("3", "03", " 3", "3-1", "1-3", "3-3", "-3", "3.5", "abc", "", "3!!", "!",
                 "3-", "3 - 5"):
        col.db.execute("update cards set type=0, queue=0, due=1, ivl=0, factor=0 where id=?", cid)
        try:
            col.sched.set_due_date([cid], text)
            print(repr(text), "->", col.db.first("select type, queue, due, ivl from cards"))
        except Exception as exc:  # noqa: BLE001 - recording what it raises is the point
            print(repr(text), "raised", type(exc).__name__)
    try:
        print("no ids ->", repr(str(col.sched.set_due_date([], "2"))))
        print("unknown id ->", repr(str(col.sched.set_due_date([12345], "2"))))
    except Exception as exc:  # noqa: BLE001
        print("ids raised", type(exc).__name__)

    show("5. suspend and unsuspend")
    for label, setup in (
        ("new", None),
        ("review", lambda c, i: as_review(c, i, factor=0)),
        ("learning (due is a time)", lambda c, i: c.db.execute(
            "update cards set type=1, queue=1, due=?, left=1001 where id=?", 1792891999, i)),
        ("relearning by the day", lambda c, i: c.db.execute(
            "update cards set type=3, queue=3, due=4, ivl=3 where id=?", i)),
        ("buried review", lambda c, i: c.db.execute(
            "update cards set type=2, queue=-3, due=10, ivl=10 where id=?", i)),
    ):
        col, cid = fresh()
        print(f"-- {label}")
        if setup:
            setup(col, cid)
        card(col, "before")
        col.sched.suspend_cards([cid])
        card(col, "suspended")
        col.sched.suspend_cards([cid])
        card(col, "suspended again")
        col.sched.unsuspend_cards([cid])
        card(col, "unsuspended")
    show("6. a new card's position, a relearning card and a buried one")
    due_date("new card held in a filtered deck", "3", lambda c, i: c.db.execute(
        "update cards set queue=0, due=-99999, odue=3, odid=did, did=1 where id=?", i))
    due_date("new card already recording a position", "3", lambda c, i: c.db.execute(
        "update cards set data='{\"pos\":7}' where id=?", i))
    due_date("relearning card, interval kept", "5", lambda c, i: c.db.execute(
        "update cards set type=3, queue=3, due=4, ivl=3, factor=2100, left=1001 where id=?", i))
    due_date("relearning card, interval reset", "5!", lambda c, i: c.db.execute(
        "update cards set type=3, queue=3, due=4, ivl=3, factor=2100 where id=?", i))
    for queue in (-2, -3):
        col, cid = fresh()
        print(f"-- buried review card, queue {queue}, unsuspended without being suspended")
        col.db.execute("update cards set type=2, queue=?, due=10, ivl=10, mod=5, usn=7 "
                       "where id=?", queue, cid)
        card(col, "before")
        col.sched.unsuspend_cards([cid])
        card(col, "unsuspended")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
