# The order Anki presents cards in

**Measured against Anki 26.8.1** on seeded collections: cards were written
directly into the `cards` table with chosen queues and due values, the deck
was selected, and `get_queued_cards` was drained one card at a time with each
one answered `Good`.

## The mixed collection

Six cards in one deck: two new, a review due today, a review due yesterday, a
learning card due a minute ago, a learning card due in an hour.

```
counts (new, learn, review): (2, 1, 2)
learn-due        remaining new=2 lrn=1 rev=2
rev-yesterday    remaining new=2 lrn=0 rev=2
new0             remaining new=2 lrn=0 rev=1
rev-today        remaining new=1 lrn=0 rev=1
new1             remaining new=1 lrn=0 rev=0
(queue empty)
```

Four rules fall out, and this backend reproduces all four:

1. **The due learning card comes first**, ahead of both reviews and new cards.
2. **A learning card an hour out is never offered** -- not even at the end,
   when nothing else was left. It is outside the collapse window.
3. **Reviews go oldest due date first**: yesterday's before today's.
4. **New cards do not queue behind the reviews.** They are interleaved.

## The interleave, and why it is not reproduced exactly

Five more collections, varying how many of each:

```
new=3 rev=7   R R N R R N R R N R
new=2 rev=2   R N R N
new=4 rev=4   R N R N R N R N
new=5 rev=2   N R N N R N N
new=1 rev=5   R R R N R R
new=3 rev=0   N N N
new=0 rev=3   R R R
```

`new=3 rev=7` looks like "one new after every `floor(7/3)` reviews", and
`new=2 rev=2` and `new=4 rev=4` agree with it. `new=1 rev=5` does not: that
rule predicts the new card last, and Anki put it fourth of six.

The reason is structural. Anki builds the whole queue when the session opens
and walks it; the stride is a property of what the session *started* with.
Two sessions can reach identical remaining counts by different routes and
continue differently, so no function of the cards still waiting can reproduce
it. A backend that decides one card at a time -- which is what a backend
answering `study_next` does -- cannot recover it without keeping the built
queue, and a built queue goes stale the moment anything else touches the
collection.

So this backend spreads new cards through the reviews rather than matching
the stride, and opens with a new card exactly when new cards outnumber the
reviews left, which is what Anki did in every collection above.

**What this costs:** within one session the order can differ from Anki's.
**What it does not cost:** which cards are due, which are studied, and how
each one is scheduled. Those are the same.

## Daily limits

Schema 11 keeps the allowance and the progress in two places:

```
dconf["1"]["new"]["perDay"] = 20      the limit
dconf["1"]["rev"]["perDay"] = 200
decks["<id>"]["newToday"] = [day, count]    the progress
decks["<id>"]["revToday"] = [day, count]
decks["<id>"]["lrnToday"] = [day, count]
```

The count is paired with the day it belongs to, so a tally from an earlier
day is spent rather than carried forward.

Two things follow, and both are easy to get wrong:

* **The limit is per deck, not per tree.** Summing five decks' limits of
  twenty gives a hundred, which is not what setting twenty meant.
* **Answering has to record the progress.** Otherwise the allowance is
  recomputed from the same stale count on every call, and a deck limited to
  twenty new cards offers them until it runs out. The tally is also what Anki
  reads, so a day studied in Emacs is a day Anki agrees has been studied.
