# SPDX-License-Identifier: AGPL-3.0-or-later
import base64
import json
import unittest
import tempfile
import os
import subprocess
import sys
import threading
import zlib

import importlib.util
import scripts.emacs_anki_bridge as emacs_anki_bridge_module
from scripts.emacs_anki_bridge import Bridge

_HAS_ANKI = importlib.util.find_spec("anki") is not None


class _FakeChanges:
    def __init__(self, count):
        self.count = count


class _FakeDecks:
    def __init__(self, *, filtered=True, deck_lookup=None):
        self.filtered = filtered
        self.deck_lookup = deck_lookup or {}

    def is_filtered(self, deck_id):
        return self.filtered

    def by_name(self, name):
        return self.deck_lookup.get(name)


class _FakeSched:
    def __init__(self):
        self.rebuild_called = False
        self.empty_called = False

    def rebuild_filtered_deck(self, _deck_id):
        self.rebuild_called = True
        return _FakeChanges(4)

    def empty_filtered_deck(self, _deck_id):
        self.empty_called = True


class _FakeChangesCounter:
    def __init__(self, count):
        self.count = count


class _FakeCard:
    def __init__(self, nid):
        self.nid = nid


class _FakeBurySched:
    def __init__(self):
        self.last_bury_cards = None
        self.last_bury_notes = None

    def bury_cards(self, card_ids):
        self.last_bury_cards = list(card_ids)
        return _FakeChangesCounter(len(card_ids))

    def bury_notes(self, note_ids):
        self.last_bury_notes = list(note_ids)
        return _FakeChangesCounter(len(note_ids))


class _FakeCol:
    def __init__(self, *, filtered=True, deck_lookup=None):
        self.decks = _FakeDecks(filtered=filtered, deck_lookup=deck_lookup)
        self.sched = _FakeSched()


class BridgeFilteredDeckTests(unittest.TestCase):
    def _bridge_with_col(self, col):
        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: col
        return bridge

    def test_filtered_rebuild_rejects_non_filtered_deck(self):
        col = _FakeCol(filtered=False)
        bridge = self._bridge_with_col(col)
        with self.assertRaisesRegex(ValueError, "not a filtered deck"):
            bridge.filtered_deck_rebuild({"deckId": 12})
        self.assertFalse(col.sched.rebuild_called)

    def test_filtered_empty_rejects_non_filtered_deck(self):
        col = _FakeCol(filtered=False)
        bridge = self._bridge_with_col(col)
        with self.assertRaisesRegex(ValueError, "not a filtered deck"):
            bridge.filtered_deck_empty({"deckId": 12})
        self.assertFalse(col.sched.empty_called)

    def test_filtered_rebuild_accepts_deck_name_lookup(self):
        col = _FakeCol(filtered=True, deck_lookup={"Filtered::Today": {"id": 15}})
        bridge = self._bridge_with_col(col)
        result = bridge.filtered_deck_rebuild({"deck": "Filtered::Today"})
        self.assertEqual(result["count"], 4)
        self.assertTrue(col.sched.rebuild_called)


class BridgeDeckTests(unittest.TestCase):
    def test_deck_create_returns_id_and_name(self):
        class _FakeChangesWithId:
            def __init__(self, id_value):
                self.id = id_value

        class _FakeDeckManager:
            def __init__(self):
                self.created_name = None

            def add_normal_deck_with_name(self, name):
                self.created_name = name
                return _FakeChangesWithId(321)

        class _FakeCol:
            def __init__(self):
                self.decks = _FakeDeckManager()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.deck_create({"name": "Lang::Korean"})

        self.assertEqual(result["deckId"], 321)
        self.assertEqual(result["name"], "Lang::Korean")
        self.assertEqual(bridge._col.decks.created_name, "Lang::Korean")

    def test_deck_create_requires_non_empty_name(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "name is required"):
            bridge.deck_create({"name": "   "})

    def test_dispatch_routes_deck_create(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.deck_create = lambda args: {"deckId": 77, "name": args["name"]}

        result = bridge.dispatch("deck_create", {"name": "Lang::JP"})

        self.assertEqual(result["deckId"], 77)
        self.assertEqual(result["name"], "Lang::JP")

    @unittest.skipUnless(_HAS_ANKI, "anki package is not installed")
    def test_filtered_deck_create_sets_search_terms_and_rebuilds(self):
        class _SearchTerm:
            def __init__(self):
                self.search = ""
                self.limit = 0
                self.order = 0

        class _SearchTerms(list):
            def add(self):
                term = _SearchTerm()
                self.append(term)
                return term

        class _FilteredConfig:
            def __init__(self):
                self.search_terms = _SearchTerms()
                self.reschedule = False
                self.preview_delay = 0

        class _FilteredDeck:
            def __init__(self):
                self.id = 0
                self.name = ""
                self.allow_empty = False
                self.config = _FilteredConfig()

        class _FakeSched:
            def __init__(self):
                self.filtered = _FilteredDeck()
                self.updated = None
                self.rebuilt = None

            def get_or_create_filtered_deck(self, did):
                self.filtered.id = int(did)
                return self.filtered

            def add_or_update_filtered_deck(self, deck):
                self.updated = deck
                return _FakeChanges(0)

            def rebuild_filtered_deck(self, did):
                self.rebuilt = int(did)
                return _FakeChanges(12)

        class _FakeDecks:
            def __init__(self):
                self.created = None

            def new_filtered(self, name):
                self.created = name
                return 55

        class _FakeCol:
            def __init__(self):
                self.decks = _FakeDecks()
                self.sched = _FakeSched()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.filtered_deck_create(
            {
                "name": "Filtered::Selection Test",
                "query": "cid:1,2,3",
                "limit": 3,
                "order": 6,
                "rebuild": True,
                "allowEmpty": True,
                "reschedule": True,
            }
        )

        self.assertEqual(result["deckId"], 55)
        self.assertEqual(result["count"], 12)
        self.assertEqual(bridge._col.decks.created, "Filtered::Selection Test")
        self.assertEqual(bridge._col.sched.rebuilt, 55)
        self.assertEqual(len(bridge._col.sched.updated.config.search_terms), 1)
        term = bridge._col.sched.updated.config.search_terms[0]
        self.assertEqual(term.search, "cid:1,2,3")
        self.assertEqual(term.limit, 3)
        self.assertEqual(term.order, 6)

    def test_dispatch_routes_filtered_deck_create(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.filtered_deck_create = lambda args: {
            "deckId": 99,
            "name": args["name"],
            "query": args["query"],
        }

        result = bridge.dispatch(
            "filtered_deck_create",
            {"name": "Filtered::X", "query": "cid:1,2"},
        )

        self.assertEqual(result["deckId"], 99)
        self.assertEqual(result["name"], "Filtered::X")

    def test_deck_tree_flat_includes_parent_rows_and_keeps_hierarchy_order(self):
        class _DeckName:
            def __init__(self, name):
                self.name = name

        class _DeckNode:
            def __init__(
                self, name, new_count, learn_count, review_count, children=None
            ):
                self.name = name
                self.new_count = new_count
                self.learn_count = learn_count
                self.review_count = review_count
                self.children = children or []

        class _FakeDecks:
            @staticmethod
            def all_names_and_ids(skip_empty_default=False, include_filtered=True):
                return [
                    _DeckName("Parent"),
                    _DeckName("Parent::Child"),
                    _DeckName("Parent::Sibling"),
                ]

        class _FakeSched:
            @staticmethod
            def deck_due_tree():
                return _DeckNode(
                    "",
                    0,
                    0,
                    0,
                    children=[
                        _DeckNode(
                            "Parent::Child",
                            2,
                            1,
                            0,
                            children=[],
                        ),
                    ],
                )

        class _FakeCol:
            def __init__(self):
                self.decks = _FakeDecks()
                self.sched = _FakeSched()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        rows = bridge.deck_tree_flat()
        names = [row["fullname"] for row in rows]
        self.assertEqual(names, ["Parent", "Parent::Child", "Parent::Sibling"])
        self.assertEqual(rows[0]["newCount"], 0)
        self.assertEqual(rows[1]["newCount"], 2)

    def test_deck_tree_flat_synthesizes_missing_ancestor_rows(self):
        class _DeckName:
            def __init__(self, name):
                self.name = name

        class _DeckNode:
            def __init__(
                self, name, new_count, learn_count, review_count, children=None
            ):
                self.name = name
                self.new_count = new_count
                self.learn_count = learn_count
                self.review_count = review_count
                self.children = children or []

        class _FakeDecks:
            @staticmethod
            def all_names_and_ids(skip_empty_default=False, include_filtered=True):
                return [_DeckName("Solo::Leaf")]

        class _FakeSched:
            @staticmethod
            def deck_due_tree():
                return _DeckNode(
                    "",
                    0,
                    0,
                    0,
                    children=[
                        _DeckNode(
                            "Solo::Leaf",
                            1,
                            0,
                            0,
                            children=[],
                        ),
                    ],
                )

        class _FakeCol:
            def __init__(self):
                self.decks = _FakeDecks()
                self.sched = _FakeSched()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        rows = bridge.deck_tree_flat()
        names = [row["fullname"] for row in rows]
        self.assertEqual(names, ["Solo", "Solo::Leaf"])
        self.assertEqual(rows[0]["newCount"], 0)
        self.assertEqual(rows[1]["newCount"], 1)


class BridgeImportExportTests(unittest.TestCase):
    def test_resolve_export_format_prefers_request(self):
        self.assertEqual(
            Bridge._resolve_export_format("/tmp/out.txt", {"format": "cards_txt"}),
            "cards_txt",
        )

    def test_resolve_export_format_from_extension(self):
        self.assertEqual(Bridge._resolve_export_format("/tmp/out.apkg", {}), "apkg")
        self.assertEqual(Bridge._resolve_export_format("/tmp/out.colpkg", {}), "colpkg")
        self.assertEqual(Bridge._resolve_export_format("/tmp/out.txt", {}), "notes_txt")

    def test_import_requires_existing_file(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "not found"):
            bridge.import_file({"path": "/tmp/definitely-missing.emacs-anki.csv"})

    def test_import_csv_metadata_requires_existing_file(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "CSV file not found"):
            bridge.import_csv_metadata(
                {"path": "/tmp/definitely-missing.emacs-anki.csv"}
            )


class BridgeStudyCardTypeTests(unittest.TestCase):
    def test_study_card_type_info_reports_basic(self):
        class _Card:
            @staticmethod
            def note_type():
                return {"type": 0}

        bridge = Bridge.__new__(Bridge)
        card_type, cloze_index = bridge._study_card_type_info(_Card())
        self.assertEqual(card_type, "basic")
        self.assertIsNone(cloze_index)

    def test_study_card_type_info_reports_cloze_with_index(self):
        class _Card:
            ord = 2

            @staticmethod
            def note_type():
                return {"type": 1}

        bridge = Bridge.__new__(Bridge)
        card_type, cloze_index = bridge._study_card_type_info(_Card())
        self.assertEqual(card_type, "cloze")
        self.assertEqual(cloze_index, 3)

    def test_study_typed_answer_info_extracts_prompt_and_expected_for_cloze(self):
        bridge = Bridge.__new__(Bridge)
        front = (
            '<div class="mem-typing"><label class="mem-typeprompt">Definition</label>'
            "[[type:cloze:Text]]</div>"
        )
        back = (
            '<div class="mem-question">'
            '<span class="cloze" data-ordinal="2">[...]</span></div>'
            '<div class="card-content back">'
            '<span class="cloze" data-ordinal="2">word2</span></div>'
        )
        required, prompt, expected = bridge._study_typed_answer_info(
            "cloze", 2, front, back
        )
        self.assertTrue(required)
        self.assertEqual(prompt, "Definition")
        self.assertEqual(expected, "word2")

    def test_study_typed_answer_info_returns_disabled_without_markers(self):
        bridge = Bridge.__new__(Bridge)
        required, prompt, expected = bridge._study_typed_answer_info(
            "basic", None, "<div>front</div>", "<div>back</div>"
        )
        self.assertFalse(required)
        self.assertEqual(prompt, "")
        self.assertEqual(expected, "")

    @unittest.skipUnless(_HAS_ANKI, "anki package is not installed")
    def test_import_csv_metadata_returns_preview(self):
        class _Row:
            def __init__(self, vals):
                self.vals = vals

        class _FakeMeta:
            delimiter = 4
            column_labels = ["Front", "Back"]
            preview = [_Row(["a", "b"]), _Row(["c", "d"])]
            is_html = False
            tags_column = 0

        class _FakeCol:
            def get_csv_metadata(self, path, delimiter):
                return _FakeMeta()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col
        with tempfile.NamedTemporaryFile(suffix=".csv") as tmp:
            result = bridge.import_csv_metadata(
                {"path": tmp.name, "delimiter": "COMMA"}
            )
        self.assertEqual(result["delimiter"], 4)
        self.assertEqual(result["columnLabels"], ["Front", "Back"])
        self.assertEqual(result["preview"], [["a", "b"], ["c", "d"]])


class BridgeBrowserCardTests(unittest.TestCase):
    def test_browser_card_includes_card_type_and_cloze_index(self):
        class _FakeNote(dict):
            def __init__(self):
                super().__init__({"Text": "{{c1::x}}", "Extra": "note"})
                self.id = 202
                self.tags = ["marked", "leech"]

        class _FakeCard:
            def __init__(self):
                self.id = 101
                self.nid = 202
                self.did = 303
                self.ord = 1
                self.queue = 2
                self._note = _FakeNote()

            @staticmethod
            def note_type():
                return {"type": 1, "name": "Cloze Overlapper"}

            def note(self):
                return self._note

            @staticmethod
            def question():
                return "<div>{{c2::word}}</div>"

            @staticmethod
            def answer():
                return "<div>{{c2::word}}</div>"

            @staticmethod
            def question_av_tags():
                return []

            @staticmethod
            def answer_av_tags():
                return []

            @staticmethod
            def replay_question_audio_on_answer_side():
                return False

        class _FakeDecks:
            @staticmethod
            def name(_did):
                return "Default"

        class _FakeCol:
            def __init__(self):
                self.decks = _FakeDecks()

            @staticmethod
            def get_card(_cid):
                return _FakeCard()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.browser_card({"cardId": 101})

        self.assertEqual(result["cardType"], "cloze")
        self.assertEqual(result["clozeIndex"], 2)
        self.assertEqual(result["noteType"], "Cloze Overlapper")
        self.assertTrue(result["marked"])
        self.assertTrue(result["leech"])
        self.assertIn("typedAnswerRequired", result)
        # MINOR-6: a mutation removing this field from browser_card's
        # return dict survived every other test in this class -- cardsInfo
        # (emacs-anki-connect.el) reads it under the same key, and nothing
        # else here asserted it was ever there.
        self.assertEqual(result["queue"], 2)

    def test_queued_summary_includes_note_type_name(self):
        class _FakeQueuedEntry:
            class card:
                id = 101

        class _FakeQueued:
            cards = [_FakeQueuedEntry()]
            new_count = 1
            learning_count = 2
            review_count = 3

        class _FakeCard:
            def __init__(self):
                self.id = 101
                self.nid = 202
                self.did = 303
                self.ord = 0
                self.timer_started = None

            def start_timer(self):
                self.timer_started = 123.0

            @staticmethod
            def note_type():
                return {"type": 1, "name": "Cloze Overlapper"}

            @staticmethod
            def question():
                return "<div>{{c1::word}}</div>"

            @staticmethod
            def answer():
                return "<div>{{c1::word}}</div>"

            @staticmethod
            def question_av_tags():
                return []

            @staticmethod
            def answer_av_tags():
                return []

            @staticmethod
            def replay_question_audio_on_answer_side():
                return False

        class _FakeSched:
            @staticmethod
            def get_queued_cards(fetch_limit=1):
                return _FakeQueued()

        class _FakeCol:
            def __init__(self):
                self.sched = _FakeSched()

            @staticmethod
            def get_card(_cid):
                return _FakeCard()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col
        bridge._study_started_at = {}
        bridge._card_answer_options = lambda _card: []
        bridge._study_card_type_info = lambda _card: ("cloze", 1)
        bridge._study_typed_answer_info = lambda *_args: (False, "", "")
        bridge._av_filenames = lambda _tags: []
        bridge._card_user_flag = lambda _card: 0
        bridge._card_marked = lambda _card: False
        bridge._card_leech = lambda _card: False

        result = bridge._queued_summary()

        self.assertEqual(result["noteType"], "Cloze Overlapper")

    def test_export_requires_deck_for_deck_formats(self):
        bridge = Bridge.__new__(Bridge)
        bridge._run_export = lambda *_: 0
        with tempfile.TemporaryDirectory() as tmp:
            out_path = os.path.join(tmp, "deck.apkg")
            with self.assertRaisesRegex(ValueError, "deck or deckId is required"):
                bridge.export_file({"path": out_path, "format": "apkg"})

    def test_export_colpkg_does_not_require_deck(self):
        bridge = Bridge.__new__(Bridge)
        bridge._run_export = lambda *_: 8
        with tempfile.TemporaryDirectory() as tmp:
            out_path = os.path.join(tmp, "collection.colpkg")
            result = bridge.export_file({"path": out_path, "format": "colpkg"})
            self.assertEqual(result["format"], "colpkg")
            self.assertEqual(result["deckId"], None)
            self.assertEqual(result["count"], 8)

    @unittest.skipUnless(_HAS_ANKI, "anki package is not installed")
    def test_colpkg_export_captures_count_before_close_and_resets_handle(self):
        class _FakeCol:
            def __init__(self):
                self.closed = False

            def card_count(self):
                if self.closed:
                    raise RuntimeError("collection already closed")
                return 22

            def export_collection_package(self, out_path, include_media, legacy):
                self.closed = True

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col
        count = bridge._run_export("colpkg", "/tmp/dummy.colpkg", {})
        self.assertEqual(count, 22)
        self.assertIsNone(bridge._col)

    def test_export_start_returns_existing_running_job(self):
        bridge = Bridge.__new__(Bridge)
        bridge._sync_jobs = {}
        bridge._sync_lock = threading.Lock()
        bridge._export_jobs = {
            "job-1": {
                "state": "running",
                "createdAt": 1.0,
                "startedAt": 2.0,
                "finishedAt": None,
                "result": None,
                "error": None,
            }
        }
        bridge._export_lock = threading.Lock()

        result = bridge.export_start({"path": "/tmp/out.apkg", "format": "apkg"})

        self.assertEqual(result["jobId"], "job-1")
        self.assertTrue(result["alreadyRunning"])
        self.assertEqual(result["state"], "running")

    def test_export_start_rejects_when_sync_running(self):
        bridge = Bridge.__new__(Bridge)
        bridge._sync_jobs = {
            "sync-1": {
                "state": "running",
                "createdAt": 1.0,
                "startedAt": 2.0,
                "finishedAt": None,
                "result": None,
                "error": None,
            }
        }
        bridge._sync_lock = threading.Lock()
        bridge._export_jobs = {}
        bridge._export_lock = threading.Lock()

        with self.assertRaisesRegex(RuntimeError, "Sync in progress"):
            bridge.export_start({"path": "/tmp/out.apkg", "format": "apkg"})

    def test_export_worker_marks_job_completed(self):
        bridge = Bridge.__new__(Bridge)
        bridge._export_jobs = {
            "job-1": {
                "state": "queued",
                "createdAt": 1.0,
                "startedAt": None,
                "finishedAt": None,
                "result": None,
                "error": None,
            }
        }
        bridge._export_lock = threading.Lock()
        bridge.export_file = lambda _args: {"count": 3, "path": "/tmp/out.apkg"}

        bridge._export_worker("job-1", {"path": "/tmp/out.apkg", "format": "apkg"})

        job = bridge._export_jobs["job-1"]
        self.assertEqual(job["state"], "completed")
        self.assertEqual(job["result"]["count"], 3)
        self.assertIsNone(job["error"])

    def test_export_poll_returns_job_status(self):
        bridge = Bridge.__new__(Bridge)
        bridge._export_jobs = {
            "job-2": {
                "state": "completed",
                "createdAt": 1.0,
                "startedAt": 2.0,
                "finishedAt": 3.0,
                "result": {"count": 5},
                "error": None,
            }
        }
        bridge._export_lock = threading.Lock()

        status = bridge.export_poll({"jobId": "job-2"})

        self.assertEqual(status["jobId"], "job-2")
        self.assertEqual(status["state"], "completed")
        self.assertEqual(status["result"]["count"], 5)

    def test_dispatch_routes_export_start_and_poll(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge._has_running_export = lambda: False
        bridge.export_start = lambda args: {
            "jobId": "exp-1",
            "state": "queued",
            "args": args,
        }
        bridge.export_poll = lambda args: {"jobId": args["jobId"], "state": "completed"}

        started = bridge.dispatch(
            "export_start", {"path": "/tmp/out.apkg", "format": "apkg"}
        )
        polled = bridge.dispatch("export_poll", {"jobId": "exp-1"})

        self.assertEqual(started["jobId"], "exp-1")
        self.assertEqual(polled["state"], "completed")


class BridgeMediaImportTests(unittest.TestCase):
    def test_media_import_returns_canonical_filename(self):
        class _FakeMedia:
            def add_file(self, path):
                self.path = path
                return "image_1.png"

        class _FakeCol:
            def __init__(self):
                self.media = _FakeMedia()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        with tempfile.NamedTemporaryFile(suffix=".png") as tmp:
            result = bridge.media_import({"path": tmp.name})

        self.assertEqual(result["filename"], "image_1.png")
        self.assertTrue(
            result["path"].endswith(os.path.basename(bridge._col.media.path))
        )

    def test_media_import_requires_existing_path(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "Media file not found"):
            bridge.media_import({"path": "/tmp/not-real-media-file.mp3"})

    def test_dispatch_routes_media_import(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.media_import = lambda args: {"filename": "x.png", "path": args["path"]}

        result = bridge.dispatch("media_import", {"path": "/tmp/a.png"})

        self.assertEqual(result["filename"], "x.png")

    def test_media_import_duplicate_returns_backend_renamed_filename(self):
        class _FakeMedia:
            def add_file(self, _path):
                return "image (1).png"

        class _FakeCol:
            def __init__(self):
                self.media = _FakeMedia()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        with tempfile.NamedTemporaryFile(suffix=".png") as tmp:
            result = bridge.media_import({"path": tmp.name})

        self.assertEqual(result["filename"], "image (1).png")


class BridgeMediaExportTests(unittest.TestCase):
    def test_media_export_copies_collection_media_to_target_dir(self):
        with (
            tempfile.TemporaryDirectory() as media_dir,
            tempfile.TemporaryDirectory() as out_dir,
        ):
            source = os.path.join(media_dir, "voice.mp3")
            with open(source, "w", encoding="utf-8") as handle:
                handle.write("mp3")

            class _FakeMedia:
                def dir(self):
                    return media_dir

            class _FakeCol:
                def __init__(self):
                    self.media = _FakeMedia()

            bridge = Bridge.__new__(Bridge)
            bridge._col = _FakeCol()
            bridge._col_obj = lambda: bridge._col

            result = bridge.media_export(
                {"filename": "voice.mp3", "outputDir": out_dir}
            )

            self.assertTrue(os.path.isfile(os.path.join(out_dir, "voice.mp3")))
            self.assertEqual(result["filename"], "voice.mp3")
            self.assertTrue(result["copied"])

    def test_media_export_rejects_path_traversal_filename(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "must not include path separators"):
            bridge.media_export({"filename": "../bad.mp3", "outputDir": "/tmp"})

    def test_dispatch_routes_media_export(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge._has_running_export = lambda: False
        bridge.media_export = lambda args: {
            "filename": args["filename"],
            "path": os.path.join(args["outputDir"], args["filename"]),
            "copied": True,
        }

        result = bridge.dispatch(
            "media_export", {"filename": "a.mp3", "outputDir": "/tmp"}
        )

        self.assertEqual(result["filename"], "a.mp3")


class BridgeNoteUpdateTests(unittest.TestCase):
    def _bridge_with_note(self):
        class _FakeNote(dict):
            def __init__(self):
                super().__init__()
                self.tags = []

        class _FakeCol:
            def __init__(self):
                self.note = _FakeNote()
                self.updated = False

            def get_note(self, _note_id):
                return self.note

            def update_note(self, _note):
                self.updated = True

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col
        bridge._note_type_spec_cache = set()
        return bridge

    def test_note_update_rejects_non_list_tags(self):
        bridge = self._bridge_with_note()
        with self.assertRaisesRegex(ValueError, "tags must be a list of strings"):
            bridge.note_update({"noteId": 1, "fields": {"Front": "Q"}, "tags": "a b"})

    def test_note_update_rejects_non_string_tags(self):
        bridge = self._bridge_with_note()
        with self.assertRaisesRegex(ValueError, "tags must be a list of strings"):
            bridge.note_update(
                {"noteId": 1, "fields": {"Front": "Q"}, "tags": ["ok", 1]}
            )

    def test_note_update_accepts_valid_tags_and_updates_note(self):
        bridge = self._bridge_with_note()
        result = bridge.note_update(
            {"noteId": 1, "fields": {"Front": "Q", "Back": "A"}, "tags": ["x", "y"]}
        )
        self.assertTrue(result)
        self.assertEqual(bridge._col.note["Front"], "Q")
        self.assertEqual(bridge._col.note["Back"], "A")
        self.assertEqual(bridge._col.note.tags, ["x", "y"])
        self.assertTrue(bridge._col.updated)


class BridgeNoteCreateTests(unittest.TestCase):
    def _bridge_with_collection(self):
        class _FakeCardRow:
            def __init__(self, card_id):
                self.id = int(card_id)

        class _FakeNote(dict):
            def __init__(self, field_names, note_id, card_ids):
                super().__init__({name: "" for name in field_names})
                self.tags = []
                self.id = int(note_id)
                self._cards = [_FakeCardRow(cid) for cid in card_ids]

            def cards(self):
                return list(self._cards)

        class _FakeModels:
            def __init__(self):
                self._by_name = {
                    "Basic": {
                        "name": "Basic",
                        "type": 0,
                        "flds": [{"name": "Front"}, {"name": "Back"}],
                        "tmpls": [
                            {"name": "Card 1", "qfmt": "{{Front}}", "afmt": "{{Back}}"}
                        ],
                        "css": "",
                    },
                    "Cloze": {
                        "name": "Cloze",
                        "type": 1,
                        "flds": [{"name": "Text"}, {"name": "Back Extra"}],
                        "tmpls": [
                            {
                                "name": "Card 1",
                                "qfmt": "{{cloze:Text}}",
                                "afmt": "{{FrontSide}}",
                            }
                        ],
                        "css": "",
                    },
                }

            def _copy_model(self, model):
                copied = dict(model)
                copied["flds"] = [dict(row) for row in model.get("flds", [])]
                copied["tmpls"] = [dict(row) for row in model.get("tmpls", [])]
                return copied

            def by_name(self, name):
                model = self._by_name.get(name)
                if model is None:
                    return None
                return self._copy_model(model)

            def current(self):
                return self._copy_model(self._by_name["Basic"])

            def new(self, name):
                return {
                    "name": str(name),
                    "type": 0,
                    "flds": [],
                    "tmpls": [],
                    "css": "",
                }

            @staticmethod
            def new_field(name):
                return {"name": str(name)}

            @staticmethod
            def add_field(model, field):
                model.setdefault("flds", []).append(dict(field))

            @staticmethod
            def new_template(name):
                return {"name": str(name), "qfmt": "", "afmt": ""}

            @staticmethod
            def add_template(model, template):
                model.setdefault("tmpls", []).append(dict(template))

            def add(self, model):
                name = str(model.get("name") or "").strip()
                self._by_name[name] = self._copy_model(model)

            def save(self, model):
                name = str(model.get("name") or "").strip()
                self._by_name[name] = self._copy_model(model)

        class _FakeDecks:
            @staticmethod
            def by_name(name):
                if name == "ClozeOrder::c1c2-check":
                    return {"id": 55}
                if name == "Default":
                    return {"id": 1}
                return None

        class _FakeCol:
            def __init__(self):
                self.models = _FakeModels()
                self.decks = _FakeDecks()
                self.added_note = None
                self.added_deck_id = None

            def new_note(self, model):
                model_name = str(model.get("name") or "")
                if model_name == "Cloze":
                    return _FakeNote(["Text", "Back Extra"], 7001, [9001, 9002])
                if model_name == "Cloze (ovcloze)":
                    field_names = [
                        str(row.get("name") or "") for row in model.get("flds", [])
                    ]
                    field_names = [name for name in field_names if name]
                    return _FakeNote(field_names, 7010, [9010])
                field_names = [
                    str(row.get("name") or "") for row in model.get("flds", [])
                ]
                field_names = [name for name in field_names if name]
                if field_names:
                    return _FakeNote(field_names, 7009, [9009])
                return _FakeNote(["Front", "Back"], 7002, [9003])

            def add_note(self, note, deck_id):
                self.added_note = note
                self.added_deck_id = int(deck_id)
                return len(note.cards())

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col
        bridge._note_type_spec_cache = set()
        return bridge

    def test_note_create_creates_note_with_fields_tags_and_deck(self):
        bridge = self._bridge_with_collection()

        result = bridge.note_create(
            {
                "deck": "ClozeOrder::c1c2-check",
                "noteType": "Cloze",
                "fields": {
                    "Text": "{{c1::alpha}} {{c2::beta}}",
                    "Back Extra": "seq-check",
                },
                "tags": ["mcp", "seq"],
            }
        )

        self.assertEqual(result["deckId"], 55)
        self.assertEqual(result["noteType"], "Cloze")
        self.assertEqual(result["noteId"], 7001)
        self.assertEqual(result["cardIds"], [9001, 9002])
        self.assertEqual(result["cardsCreated"], 2)
        self.assertEqual(bridge._col.added_deck_id, 55)
        self.assertEqual(bridge._col.added_note["Text"], "{{c1::alpha}} {{c2::beta}}")
        self.assertEqual(bridge._col.added_note["Back Extra"], "seq-check")
        self.assertEqual(bridge._col.added_note.tags, ["mcp", "seq"])

    def test_note_create_rejects_empty_fields(self):
        bridge = self._bridge_with_collection()
        with self.assertRaisesRegex(ValueError, "fields must be a non-empty object"):
            bridge.note_create({"deck": "Default", "fields": {}})

    def test_note_create_rejects_unknown_note_type(self):
        bridge = self._bridge_with_collection()
        with self.assertRaisesRegex(ValueError, "Note type not found"):
            bridge.note_create(
                {
                    "deck": "Default",
                    "noteType": "Nope",
                    "fields": {"Front": "Q", "Back": "A"},
                }
            )

    def test_note_create_rejects_unknown_field_name(self):
        bridge = self._bridge_with_collection()
        with self.assertRaisesRegex(ValueError, "Unknown fields"):
            bridge.note_create(
                {
                    "deck": "Default",
                    "fields": {"Nope": "Q"},
                }
            )

    def test_note_create_ensures_note_type_from_spec(self):
        bridge = self._bridge_with_collection()

        result = bridge.note_create(
            {
                "deck": "Default",
                "noteType": "Cloze (ovcloze)",
                "noteTypeSpec": {
                    "name": "Cloze (ovcloze)",
                    "type": "cloze",
                    "fields": ["Title", "Original", "Settings", "Extra"],
                    "templates": [
                        {
                            "name": "Card 1",
                            "qfmt": "<div>{{cloze:Original}}</div>",
                            "afmt": "{{FrontSide}}<hr id=answer>{{Extra}}",
                        }
                    ],
                    "css": ".card { text-align: left; }",
                },
                "fields": {
                    "Title": "Title",
                    "Original": "{{c1::One}} {{c2::Two}}",
                    "Settings": "1|list|line|20",
                    "Extra": "Hint",
                },
            }
        )

        self.assertEqual(result["deckId"], 1)
        self.assertEqual(result["noteType"], "Cloze (ovcloze)")
        self.assertEqual(result["noteId"], 7010)
        self.assertIn("Cloze (ovcloze)", bridge._col.models._by_name)

        ensured = bridge._col.models._by_name["Cloze (ovcloze)"]
        self.assertEqual(ensured["type"], Bridge.MODEL_CLOZE)
        self.assertEqual(
            [row["name"] for row in ensured["flds"]],
            ["Title", "Original", "Settings", "Extra"],
        )
        self.assertEqual(ensured["tmpls"][0]["name"], "Card 1")

    def test_note_type_ensure_accepts_model_type_alias(self):
        bridge = self._bridge_with_collection()

        result = bridge.note_type_ensure(
            {
                "spec": {
                    "name": "Cloze (ovcloze alias)",
                    "modelType": "cloze",
                    "fields": ["Original", "Settings", "Extra"],
                    "templates": [
                        {
                            "name": "Card 1",
                            "qfmt": "<div>{{cloze:Original}}</div>",
                            "afmt": "{{FrontSide}}<hr id=answer><div>{{cloze:Original}}</div>{{Extra}}",
                        }
                    ],
                    "css": ".card { text-align: left; }",
                }
            }
        )

        self.assertEqual(result["name"], "Cloze (ovcloze alias)")
        ensured = bridge._col.models._by_name["Cloze (ovcloze alias)"]
        self.assertEqual(ensured["type"], Bridge.MODEL_CLOZE)

    def test_dispatch_routes_note_type_ensure(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge._has_running_export = lambda: False
        captured = {}

        def _fake_note_type_ensure(args):
            captured["args"] = args
            return {"name": "Cloze (ovcloze)", "created": True, "updated": True}

        bridge.note_type_ensure = _fake_note_type_ensure
        payload = {"spec": {"name": "Cloze (ovcloze)", "fields": ["Original"]}}
        result = bridge.dispatch("note_type_ensure", payload)

        self.assertEqual(result["name"], "Cloze (ovcloze)")
        self.assertEqual(captured["args"], payload)

    def test_dispatch_routes_note_create(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        captured = {}

        def _fake_note_create(args):
            captured["args"] = args
            return {"noteId": 77, "cardsCreated": 2}

        bridge.note_create = _fake_note_create
        payload = {
            "deck": "ClozeOrder::c1c2-check",
            "noteType": "Cloze",
            "fields": {"Text": "{{c1::x}} {{c2::y}}"},
        }
        result = bridge.dispatch("note_create", payload)

        self.assertEqual(result["noteId"], 77)
        self.assertEqual(result["cardsCreated"], 2)
        self.assertEqual(captured["args"], payload)

    def test_notes_create_batch_creates_all_notes(self):
        bridge = self._bridge_with_collection()

        result = bridge.notes_create_batch(
            {
                "notes": [
                    {
                        "deck": "Default",
                        "noteType": "Basic",
                        "fields": {"Front": "Q1", "Back": "A1"},
                        "tags": ["org"],
                    },
                    {
                        "deck": "ClozeOrder::c1c2-check",
                        "noteType": "Cloze",
                        "fields": {"Text": "{{c1::x}} {{c2::y}}"},
                    },
                ]
            }
        )

        self.assertEqual(result["count"], 2)
        self.assertEqual(result["failed"], 0)
        self.assertEqual(len(result["results"]), 2)
        self.assertEqual(result["results"][0]["index"], 0)
        self.assertIn("result", result["results"][0])
        self.assertEqual(result["errors"], [])

    def test_notes_create_batch_continue_on_error_collects_failures(self):
        bridge = self._bridge_with_collection()

        result = bridge.notes_create_batch(
            {
                "continueOnError": True,
                "notes": [
                    {
                        "deck": "Default",
                        "noteType": "Basic",
                        "fields": {"Front": "Q", "Back": "A"},
                    },
                    {
                        "deck": "Default",
                        "noteType": "Basic",
                        "fields": {"Nope": "bad"},
                    },
                ],
            }
        )

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["failed"], 1)
        self.assertEqual(len(result["results"]), 1)
        self.assertEqual(result["results"][0]["index"], 0)
        self.assertEqual(len(result["errors"]), 1)
        self.assertEqual(result["errors"][0]["index"], 1)

    def test_notes_create_batch_rejects_non_list_notes(self):
        bridge = self._bridge_with_collection()
        with self.assertRaisesRegex(ValueError, "notes must be a non-empty list"):
            bridge.notes_create_batch({"notes": {"deck": "Default"}})

    def test_dispatch_routes_notes_create_batch(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        captured = {}

        def _fake_notes_create_batch(args):
            captured["args"] = args
            return {"count": 3, "failed": 0, "results": [], "errors": []}

        bridge.notes_create_batch = _fake_notes_create_batch
        payload = {"notes": [{"deck": "Default", "fields": {"Front": "Q"}}]}
        result = bridge.dispatch("notes_create_batch", payload)

        self.assertEqual(result["count"], 3)
        self.assertEqual(captured["args"], payload)

    def test_notes_update_batch_updates_all_notes(self):
        bridge = Bridge.__new__(Bridge)
        updated = []

        def _fake_note_update(args):
            updated.append(args)
            return True

        bridge.note_update = _fake_note_update

        result = bridge.notes_update_batch(
            {
                "notes": [
                    {"noteId": 11, "fields": {"Front": "A"}},
                    {"noteId": 12, "fields": {"Front": "B"}, "tags": ["x"]},
                ]
            }
        )

        self.assertEqual(result["count"], 2)
        self.assertEqual(result["failed"], 0)
        self.assertEqual(result["results"][0]["index"], 0)
        self.assertEqual(result["results"][0]["noteId"], 11)
        self.assertEqual(len(updated), 2)

    def test_notes_update_batch_continue_on_error_collects_failures(self):
        bridge = Bridge.__new__(Bridge)

        def _fake_note_update(args):
            if int(args.get("noteId")) == 99:
                raise ValueError("bad note")
            return True

        bridge.note_update = _fake_note_update

        result = bridge.notes_update_batch(
            {
                "continueOnError": True,
                "notes": [
                    {"noteId": 1, "fields": {"Front": "A"}},
                    {"noteId": 99, "fields": {"Front": "B"}},
                ],
            }
        )

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["failed"], 1)
        self.assertEqual(result["errors"][0]["index"], 1)

    def test_dispatch_routes_notes_update_batch(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        captured = {}

        def _fake_notes_update_batch(args):
            captured["args"] = args
            return {"count": 2, "failed": 0, "results": [], "errors": []}

        bridge.notes_update_batch = _fake_notes_update_batch
        payload = {"notes": [{"noteId": 1, "fields": {"Front": "Q"}}]}
        result = bridge.dispatch("notes_update_batch", payload)

        self.assertEqual(result["count"], 2)
        self.assertEqual(captured["args"], payload)


class BridgeSchedulerActionTests(unittest.TestCase):
    def test_cards_bury_as_note_uses_bury_notes(self):
        class _FakeCol:
            def __init__(self):
                self.sched = _FakeBurySched()

            def get_card(self, cid):
                return _FakeCard(9000 + int(cid))

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.cards_bury({"cardIds": [7, 9], "asNote": True})

        self.assertEqual(result["count"], 2)
        self.assertEqual(bridge._col.sched.last_bury_notes, [9007, 9009])
        self.assertIsNone(bridge._col.sched.last_bury_cards)

    def test_cards_bury_without_as_note_uses_bury_cards(self):
        class _FakeCol:
            def __init__(self):
                self.sched = _FakeBurySched()

            def get_card(self, _cid):
                raise AssertionError("get_card should not be called for card bury")

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.cards_bury({"cardIds": [11]})

        self.assertEqual(result["count"], 1)
        self.assertEqual(bridge._col.sched.last_bury_cards, [11])
        self.assertIsNone(bridge._col.sched.last_bury_notes)

    def test_cards_set_flag_calls_collection_api(self):
        class _FakeCol:
            def __init__(self):
                self.flag = None
                self.cids = None

            def set_user_flag_for_cards(self, flag, cids):
                self.flag = int(flag)
                self.cids = list(cids)
                return _FakeChangesCounter(len(cids))

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.cards_set_flag({"cardIds": [4, 8], "flag": 3})

        self.assertEqual(result["count"], 2)
        self.assertEqual(result["flag"], 3)
        self.assertEqual(bridge._col.flag, 3)
        self.assertEqual(bridge._col.cids, [4, 8])

    def test_cards_set_flag_rejects_out_of_range(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "between 0 and 7"):
            bridge.cards_set_flag({"cardIds": [2], "flag": 9})

    def test_cards_set_flag_requires_flag(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "flag is required"):
            bridge.cards_set_flag({"cardIds": [2]})

    def test_cards_set_flag_rejects_non_integer(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "flag must be an integer"):
            bridge.cards_set_flag({"cardIds": [2], "flag": "blue"})

    def test_cards_reschedule_uses_due_range_with_bang_suffix(self):
        class _FakeSched:
            def __init__(self):
                self.calls = []

            def set_due_date(self, card_ids, days):
                self.calls.append((list(card_ids), days))

        class _FakeCol:
            def __init__(self):
                self.sched = _FakeSched()

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.cards_reschedule(
            {"cardIds": [4, 8], "minDays": 3, "maxDays": 9}
        )

        self.assertEqual(result["count"], 2)
        self.assertEqual(result["days"], "3-9!")
        self.assertEqual(bridge._col.sched.calls, [([4, 8], "3-9!")])

    def test_cards_reschedule_rejects_invalid_range(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "maxDays must be >= minDays"):
            bridge.cards_reschedule({"cardIds": [1], "minDays": 7, "maxDays": 2})

    def test_dispatch_routes_cards_reschedule(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.cards_reschedule = lambda args: {
            "count": len(args["cardIds"]),
            "minDays": int(args["minDays"]),
            "maxDays": int(args["maxDays"]),
        }

        result = bridge.dispatch(
            "cards_reschedule", {"cardIds": [7], "minDays": 1, "maxDays": 4}
        )

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["minDays"], 1)
        self.assertEqual(result["maxDays"], 4)

    def test_dispatch_routes_cards_set_flag(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.cards_set_flag = lambda args: {"count": 1, "flag": int(args["flag"])}

        result = bridge.dispatch("cards_set_flag", {"cardIds": [1], "flag": 4})

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["flag"], 4)

    def test_note_tags_add_uses_note_ids_from_card_ids(self):
        class _FakeTagManager:
            def __init__(self):
                self.note_ids = None
                self.tags = None

            def bulk_add(self, note_ids, tags):
                self.note_ids = list(note_ids)
                self.tags = tags
                return _FakeChangesCounter(len(note_ids))

        class _FakeCol:
            def __init__(self):
                self.tags = _FakeTagManager()

            def get_card(self, cid):
                return _FakeCard(8000 + int(cid))

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.note_tags_add(
            {"cardIds": [3, 5], "tags": ["korean", "grammar"]}
        )

        self.assertEqual(result["count"], 2)
        self.assertEqual(result["noteIds"], [8003, 8005])
        self.assertEqual(result["tags"], ["korean", "grammar"])
        self.assertEqual(bridge._col.tags.note_ids, [8003, 8005])
        self.assertEqual(bridge._col.tags.tags, "korean grammar")

    def test_note_tags_remove_accepts_note_ids_and_string_tags(self):
        class _FakeTagManager:
            def __init__(self):
                self.note_ids = None
                self.tags = None

            def bulk_remove(self, note_ids, tags):
                self.note_ids = list(note_ids)
                self.tags = tags
                return _FakeChangesCounter(len(note_ids))

        class _FakeCol:
            def __init__(self):
                self.tags = _FakeTagManager()

            def get_card(self, _cid):
                raise AssertionError(
                    "get_card should not be called when noteIds provided"
                )

        bridge = Bridge.__new__(Bridge)
        bridge._col = _FakeCol()
        bridge._col_obj = lambda: bridge._col

        result = bridge.note_tags_remove({"noteIds": [42], "tags": "korean grammar"})

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["noteIds"], [42])
        self.assertEqual(result["tags"], ["korean", "grammar"])
        self.assertEqual(bridge._col.tags.note_ids, [42])
        self.assertEqual(bridge._col.tags.tags, "korean grammar")

    def test_note_tags_add_requires_tags(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "tags is required"):
            bridge.note_tags_add({"noteIds": [1], "tags": []})

    def test_dispatch_routes_note_tags_add(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        captured = {}

        def _fake_note_tags_add(args):
            captured["args"] = args
            return {"count": 1, "tags": list(args["tags"])}

        bridge.note_tags_add = _fake_note_tags_add
        payload = {"cardIds": [1], "tags": ["x"]}
        result = bridge.dispatch("note_tags_add", payload)

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["tags"], ["x"])
        self.assertEqual(captured["args"], payload)

    def test_dispatch_routes_note_tags_remove(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        captured = {}

        def _fake_note_tags_remove(args):
            captured["args"] = args
            return {"count": 1, "tags": list(args["tags"])}

        bridge.note_tags_remove = _fake_note_tags_remove
        payload = {"cardIds": [2], "tags": ["x"]}
        result = bridge.dispatch("note_tags_remove", payload)

        self.assertEqual(result["count"], 1)
        self.assertEqual(result["tags"], ["x"])
        self.assertEqual(captured["args"], payload)


class BridgeSyncWorkerErrorTests(unittest.TestCase):
    def test_sync_worker_records_structured_error_for_full_sync_conflict(self):
        bridge = Bridge.__new__(Bridge)
        bridge._sync_lock = threading.Lock()
        bridge._sync_jobs = {
            "job-1": {
                "state": "queued",
                "createdAt": 0.0,
                "startedAt": None,
                "finishedAt": None,
                "result": None,
                "error": None,
                "errorType": None,
                "errorCode": None,
                "traceback": None,
            }
        }

        def _raise_conflict(*_args):
            raise RuntimeError(
                "Full sync conflict requires explicit mode. Set full_sync_mode to upload or download."
            )

        bridge._sync_operation = _raise_conflict

        bridge._sync_worker("job-1", "", "", None, "auto")

        polled = bridge.sync_poll({"jobId": "job-1"})
        self.assertEqual(polled["state"], "failed")
        self.assertEqual(polled["errorType"], "RuntimeError")
        self.assertEqual(polled["errorCode"], "FULL_SYNC_CONFLICT")
        self.assertIn(
            "RuntimeError: Full sync conflict requires explicit mode", polled["error"]
        )
        self.assertIn("Traceback (most recent call last):", polled["traceback"])


class BridgeMediaWriteBatchTests(unittest.TestCase):
    def _bridge_with_media(self, media):
        class _FakeCol:
            def __init__(self, media_obj):
                self.media = media_obj

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol(media)
        return bridge

    def test_write_multiple_files_returns_correct_count(self):
        written_files = {}

        class _FakeMedia:
            def write_data(self, name, data):
                written_files[name] = data

        bridge = self._bridge_with_media(_FakeMedia())
        result = bridge.media_write_batch({
            "files": [
                {"name": "mask1.svg", "data": "<svg/>"},
                {"name": "mask2.svg", "data": "<svg>x</svg>"},
            ]
        })

        self.assertEqual(result["written"], 2)
        self.assertIn("mask1.svg", written_files)
        self.assertIn("mask2.svg", written_files)
        self.assertEqual(written_files["mask1.svg"], b"<svg/>")

    def test_path_traversal_is_rejected(self):
        class _FakeMedia:
            def write_data(self, name, data):
                pass

        bridge = self._bridge_with_media(_FakeMedia())
        with self.assertRaisesRegex(ValueError, "path separators"):
            bridge.media_write_batch({
                "files": [{"name": "../evil.svg", "data": "<svg/>"}]
            })

    def test_empty_files_list_raises(self):
        bridge = Bridge.__new__(Bridge)
        with self.assertRaisesRegex(ValueError, "files list is required"):
            bridge.media_write_batch({"files": []})

    def test_missing_name_raises(self):
        class _FakeMedia:
            def write_data(self, name, data):
                pass

        class _FakeCol:
            def __init__(self):
                self.media = _FakeMedia()

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()
        with self.assertRaisesRegex(ValueError, "requires a 'name'"):
            bridge.media_write_batch({
                "files": [{"name": "", "data": "<svg/>"}]
            })

    def test_dispatch_routes_media_write_batch(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.media_write_batch = lambda args: {"written": len(args["files"])}

        result = bridge.dispatch("media_write_batch", {
            "files": [{"name": "a.svg", "data": "<svg/>"}]
        })

        self.assertEqual(result["written"], 1)


class BridgeNotesDeleteTests(unittest.TestCase):
    def test_notes_delete_requires_note_ids(self):
        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: None
        with self.assertRaisesRegex(ValueError, "noteIds list is required"):
            bridge.notes_delete({"noteIds": []})

    def test_notes_delete_calls_remove_notes(self):
        class _FakeCol:
            def __init__(self):
                self.removed = None

            def remove_notes(self, ids):
                self.removed = list(ids)

        col = _FakeCol()
        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: col

        result = bridge.notes_delete({"noteIds": [101, 102, 103]})
        self.assertEqual(result["deleted"], 3)
        self.assertEqual(col.removed, [101, 102, 103])

    def test_dispatch_routes_notes_delete(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.notes_delete = lambda args: {"deleted": len(args["noteIds"])}

        result = bridge.dispatch("notes_delete", {"noteIds": [1, 2]})
        self.assertEqual(result["deleted"], 2)


class BridgeNoteTypesListTests(unittest.TestCase):
    def test_note_types_list_returns_all_names(self):
        # col.models.all_names() is deprecated in the bundled anki package
        # ("please use 'all_names_and_ids'") -- this fake has no all_names
        # at all, so the test fails loudly if the implementation still
        # reaches for it instead of all_names_and_ids().
        class _FakeNameId:
            def __init__(self, name, note_type_id):
                self.name = name
                self.id = note_type_id

        class _FakeModels:
            def all_names_and_ids(self):
                return [_FakeNameId("Basic", 1), _FakeNameId("Cloze", 2)]

        class _FakeCol:
            def __init__(self):
                self.models = _FakeModels()

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()

        result = bridge.note_types_list()
        self.assertEqual(result, ["Basic", "Cloze"])

    def test_dispatch_routes_note_types_list(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.note_types_list = lambda: ["Basic"]

        result = bridge.dispatch("note_types_list", {})
        self.assertEqual(result, ["Basic"])


class BridgeNoteTypeFieldsTests(unittest.TestCase):
    def _bridge_with_model(self):
        class _FakeModels:
            def __init__(self):
                self._by_name = {
                    "Basic": {
                        "name": "Basic",
                        "flds": [{"name": "Front"}, {"name": "Back"}],
                    }
                }

            def by_name(self, name):
                return self._by_name.get(name)

        class _FakeCol:
            def __init__(self):
                self.models = _FakeModels()

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()
        return bridge

    def test_note_type_fields_returns_ordered_names(self):
        bridge = self._bridge_with_model()
        result = bridge.note_type_fields({"modelName": "Basic"})
        self.assertEqual(result, ["Front", "Back"])

    def test_note_type_fields_rejects_unknown_note_type(self):
        bridge = self._bridge_with_model()
        with self.assertRaisesRegex(ValueError, "Note type not found: Nope"):
            bridge.note_type_fields({"modelName": "Nope"})

    def test_note_type_fields_rejects_missing_model_name(self):
        bridge = self._bridge_with_model()
        with self.assertRaisesRegex(ValueError, "modelName is required"):
            bridge.note_type_fields({})

    def test_dispatch_routes_note_type_fields(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.note_type_fields = lambda args: ["Front", "Back"]

        result = bridge.dispatch("note_type_fields", {"modelName": "Basic"})
        self.assertEqual(result, ["Front", "Back"])


class BridgeNotesInfoTests(unittest.TestCase):
    def _bridge_with_notes(self):
        class _FakeCardRow:
            def __init__(self, card_id):
                self.id = card_id

        class _FakeNote(dict):
            def __init__(self, note_id, model, field_values, tags, card_ids):
                super().__init__(field_values)
                self.id = note_id
                self.tags = tags
                self._model = model
                self._cards = [_FakeCardRow(cid) for cid in card_ids]

            def note_type(self):
                return self._model

            def cards(self):
                return list(self._cards)

        notes_by_id = {
            501: _FakeNote(
                501,
                {"name": "Basic"},
                {"Front": "cat", "Back": "猫"},
                ["animal"],
                [9001],
            )
        }

        class _FakeCol:
            def get_note(self, note_id):
                if note_id not in notes_by_id:
                    raise KeyError(note_id)
                return notes_by_id[note_id]

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()
        return bridge

    def test_notes_info_returns_fields_tags_cards(self):
        bridge = self._bridge_with_notes()
        result = bridge.notes_info({"notes": [501]})
        self.assertEqual(len(result), 1)
        row = result[0]
        self.assertEqual(row["noteId"], 501)
        self.assertEqual(row["modelName"], "Basic")
        self.assertEqual(row["tags"], ["animal"])
        self.assertEqual(row["cards"], [9001])
        self.assertEqual(row["fields"]["Front"], {"value": "cat", "order": 0})
        self.assertEqual(row["fields"]["Back"], {"value": "猫", "order": 1})

    def test_notes_info_answers_empty_object_for_missing_notes(self):
        # Ported from FooSoft/anki-connect@1f7fc80 plugin/__init__.py
        # notesInfo: a NotFoundError appends {} rather than skipping the
        # slot, so the reply still lines up positionally with the ids
        # that were asked for.
        bridge = self._bridge_with_notes()
        result = bridge.notes_info({"notes": [999, 501, 998]})
        self.assertEqual(result[0], {})
        self.assertEqual(result[1]["noteId"], 501)
        self.assertEqual(result[2], {})

    def test_notes_info_rejects_non_list(self):
        bridge = self._bridge_with_notes()
        with self.assertRaisesRegex(ValueError, "notes must be a list"):
            bridge.notes_info({"notes": "501"})

    def test_dispatch_routes_notes_info(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.notes_info = lambda args: [{"noteId": 1}]

        result = bridge.dispatch("notes_info", {"notes": [1]})
        self.assertEqual(result, [{"noteId": 1}])


class BridgeNotesCanAddTests(unittest.TestCase):
    """Ported from FooSoft/anki-connect@1f7fc80 plugin/__init__.py
    (createNote / isNoteDuplicateOrEmptyInScope), read directly for this
    port; see docs/specs/2026-09-15-connect-yomitan-design.md."""

    @staticmethod
    def _fake_checksum(value):
        return zlib.crc32(str(value).encode("utf-8"))

    def setUp(self):
        self._orig_checksum = emacs_anki_bridge_module.field_checksum
        emacs_anki_bridge_module.field_checksum = self._fake_checksum

    def tearDown(self):
        emacs_anki_bridge_module.field_checksum = self._orig_checksum

    # -- default (global, same-model) scope: driven by note.dupeOrEmpty() --

    def _bridge_default_scope(self, dupe_state):
        class _FakeNote(dict):
            def __init__(self, field_names):
                super().__init__({name: "" for name in field_names})
                self.id = 0
                self.mid = 42

            def dupeOrEmpty(self):
                return dupe_state

        class _FakeModels:
            def by_name(self, name):
                if name != "Basic":
                    return None
                return {"id": 42, "name": "Basic", "flds": [{"name": "Front"}, {"name": "Back"}]}

        class _FakeDecks:
            def by_name(self, name):
                return {"id": 1} if name == "Default" else None

        class _FakeCol:
            def __init__(self):
                self.models = _FakeModels()
                self.decks = _FakeDecks()

            def new_note(self, model):
                return _FakeNote([row["name"] for row in model["flds"]])

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()
        return bridge

    def _note_args(self, **overrides):
        args = {
            "deckName": "Default",
            "modelName": "Basic",
            "fields": {"Front": "cat", "Back": "猫"},
        }
        args.update(overrides)
        return args

    def test_normal_note_can_add(self):
        bridge = self._bridge_default_scope(dupe_state=0)
        result = bridge.notes_can_add({"notes": [self._note_args()]})
        self.assertEqual(result, [{"canAdd": True, "error": None}])

    def test_empty_first_field_cannot_add(self):
        bridge = self._bridge_default_scope(dupe_state=1)
        result = bridge.notes_can_add({"notes": [self._note_args()]})
        self.assertFalse(result[0]["canAdd"])
        self.assertIn("empty", result[0]["error"])

    def test_unknown_dupe_or_empty_state_cannot_add(self):
        # A real Cloze note type's dupeOrEmpty() answers 3, not 0/1/2, when
        # no field holds a {{cN::...}} marker -- confirmed against the
        # bundled anki package directly, not merely inferred from
        # FooSoft/anki-connect@1f7fc80's own createNote, which raises
        # "cannot create note for unknown reason" for exactly this case
        # (anything dupeOrEmpty answers other than 0, 1, or 2).
        bridge = self._bridge_default_scope(dupe_state=3)
        result = bridge.notes_can_add({"notes": [self._note_args()]})
        self.assertFalse(result[0]["canAdd"])
        self.assertEqual(result[0]["error"], "cannot create note for unknown reason")

    def test_duplicate_cannot_add_by_default(self):
        bridge = self._bridge_default_scope(dupe_state=2)
        result = bridge.notes_can_add({"notes": [self._note_args()]})
        self.assertFalse(result[0]["canAdd"])
        self.assertIn("duplicate", result[0]["error"])

    def test_duplicate_can_add_with_allow_duplicate(self):
        bridge = self._bridge_default_scope(dupe_state=2)
        result = bridge.notes_can_add(
            {"notes": [self._note_args(options={"allowDuplicate": True})]}
        )
        self.assertEqual(result, [{"canAdd": True, "error": None}])

    def test_unknown_model_cannot_add(self):
        bridge = self._bridge_default_scope(dupe_state=0)
        result = bridge.notes_can_add(
            {"notes": [self._note_args(modelName="Nope")]}
        )
        self.assertFalse(result[0]["canAdd"])
        self.assertIn("Nope", result[0]["error"])

    def test_unknown_deck_cannot_add(self):
        bridge = self._bridge_default_scope(dupe_state=0)
        result = bridge.notes_can_add(
            {"notes": [self._note_args(deckName="Nope")]}
        )
        self.assertFalse(result[0]["canAdd"])
        self.assertIn("Nope", result[0]["error"])

    def test_malformed_note_does_not_abort_the_batch(self):
        bridge = self._bridge_default_scope(dupe_state=0)
        result = bridge.notes_can_add(
            {"notes": ["not-a-note-object", self._note_args()]}
        )
        self.assertEqual(len(result), 2)
        self.assertFalse(result[0]["canAdd"])
        self.assertEqual(result[1], {"canAdd": True, "error": None})

    def test_rejects_non_list_notes(self):
        bridge = self._bridge_default_scope(dupe_state=0)
        with self.assertRaisesRegex(ValueError, "notes must be a list"):
            bridge.notes_can_add({"notes": "not-a-list"})

    def test_empty_notes_list_answers_empty_list(self):
        # AnkiConnect's own canAddNotes is `for note in notes: ...` with
        # no special case for an empty list -- it just answers [].
        bridge = self._bridge_default_scope(dupe_state=0)
        self.assertEqual(bridge.notes_can_add({"notes": []}), [])

    def test_dispatch_routes_notes_can_add(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.notes_can_add = lambda args: [{"canAdd": True, "error": None}]

        result = bridge.dispatch("notes_can_add", {"notes": [{}]})
        self.assertEqual(result, [{"canAdd": True, "error": None}])

    # -- manual checksum scope: duplicateScope "deck" or checkAllModels --

    def _bridge_manual_scope(self, notes_by_csum, cards_by_note, deck_children=None):
        class _FakeNote(dict):
            def __init__(self, field_names):
                super().__init__({name: "" for name in field_names})
                self.id = 0
                self.mid = 42

        class _FakeModels:
            def by_name(self, name):
                if name != "Basic":
                    return None
                return {"id": 42, "name": "Basic", "flds": [{"name": "Front"}, {"name": "Back"}]}

        class _FakeDecks:
            def __init__(self):
                self._by_name = {"Default": {"id": 1}, "Other": {"id": 2}}
                self._children = deck_children or {}

            def by_name(self, name):
                return self._by_name.get(name)

            def children(self, did):
                return list(self._children.get(did, []))

        class _FakeDb:
            def list(self, query, *args):
                if "from notes" in query:
                    return list(notes_by_csum.get(args[0], []))
                if "from cards" in query:
                    return list(cards_by_note.get(args[0], []))
                raise AssertionError(f"unexpected query: {query}")

        class _FakeCol:
            def __init__(self):
                self.models = _FakeModels()
                self.decks = _FakeDecks()
                self.db = _FakeDb()

            def new_note(self, model):
                return _FakeNote([row["name"] for row in model["flds"]])

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()
        return bridge

    def test_deck_scoped_duplicate_cannot_add(self):
        csum = self._fake_checksum("cat")
        bridge = self._bridge_manual_scope(
            notes_by_csum={csum: [777]}, cards_by_note={777: [1]}
        )
        result = bridge.notes_can_add(
            {
                "notes": [
                    self._note_args(
                        options={"duplicateScope": "deck"}
                    )
                ]
            }
        )
        self.assertFalse(result[0]["canAdd"])
        self.assertIn("duplicate", result[0]["error"])

    def test_deck_scoped_match_in_other_deck_can_add(self):
        csum = self._fake_checksum("cat")
        bridge = self._bridge_manual_scope(
            notes_by_csum={csum: [777]}, cards_by_note={777: [2]}
        )
        result = bridge.notes_can_add(
            {"notes": [self._note_args(options={"duplicateScope": "deck"})]}
        )
        self.assertEqual(result, [{"canAdd": True, "error": None}])

    def test_deck_scoped_check_children_reaches_child_deck(self):
        csum = self._fake_checksum("cat")
        bridge = self._bridge_manual_scope(
            notes_by_csum={csum: [777]},
            cards_by_note={777: [9]},
            deck_children={1: [("Default::sub", 9)]},
        )
        result = bridge.notes_can_add(
            {
                "notes": [
                    self._note_args(
                        options={
                            "duplicateScope": "deck",
                            "duplicateScopeOptions": {"checkChildren": True},
                        }
                    )
                ]
            }
        )
        self.assertFalse(result[0]["canAdd"])

    def test_deck_scoped_options_deck_name_overrides_note_deck(self):
        csum = self._fake_checksum("cat")
        bridge = self._bridge_manual_scope(
            notes_by_csum={csum: [777]}, cards_by_note={777: [2]}
        )
        result = bridge.notes_can_add(
            {
                "notes": [
                    self._note_args(
                        options={
                            "duplicateScope": "deck",
                            "duplicateScopeOptions": {"deckName": "Other"},
                        }
                    )
                ]
            }
        )
        self.assertFalse(result[0]["canAdd"])

    def test_check_all_models_matches_regardless_of_deck(self):
        csum = self._fake_checksum("cat")
        bridge = self._bridge_manual_scope(
            notes_by_csum={csum: [777]}, cards_by_note={}
        )
        result = bridge.notes_can_add(
            {
                "notes": [
                    self._note_args(
                        options={"duplicateScopeOptions": {"checkAllModels": True}}
                    )
                ]
            }
        )
        self.assertFalse(result[0]["canAdd"])

    def test_manual_scope_empty_first_field_cannot_add(self):
        bridge = self._bridge_manual_scope(notes_by_csum={}, cards_by_note={})
        result = bridge.notes_can_add(
            {
                "notes": [
                    self._note_args(
                        fields={"Front": "  ", "Back": "x"},
                        options={"duplicateScope": "deck"},
                    )
                ]
            }
        )
        self.assertFalse(result[0]["canAdd"])
        self.assertIn("empty", result[0]["error"])


class BridgeRealCollectionDuplicateCheckInteropTests(unittest.TestCase):
    """Exercises `_note_duplicate_or_empty` against a real Anki collection.

    Every duplicate-check test above monkeypatches
    `emacs_anki_bridge_module.field_checksum` with a fake crc32, so none of
    them can catch the real `anki.utils.field_checksum` ->
    `anki.utils.strip_html_media` chain crashing because
    `anki.lang.current_i18n` is never initialized outside the Anki desktop
    app (C2).  Skipped unless the bundled Anki package this project ships
    in `refs/` is importable -- run with
    `PYTHONPATH=refs/anki-linux/app_packages:.` and its bundled `python3`
    (see the bridge unittest command in README.md) to exercise it.
    """

    @classmethod
    def setUpClass(cls):
        try:
            from anki.collection import Collection
        except ImportError as exc:
            raise unittest.SkipTest(f"bundled anki package not importable: {exc}")
        cls.Collection = Collection

    def _bridge_with_real_collection(self):
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        bridge = Bridge.__new__(Bridge)
        bridge.collection_path = os.path.join(tmpdir.name, "collection.anki2")
        bridge._col = None
        self.addCleanup(bridge.close)
        return bridge

    @staticmethod
    def _new_note(col, front):
        note = col.new_note(col.models.by_name("Basic"))
        note["Front"] = front
        return note

    def test_deck_scoped_check_does_not_crash_on_uninitialized_i18n(self):
        bridge = self._bridge_with_real_collection()
        col = bridge._col_obj()
        deck = col.decks.by_name("Default")
        note = self._new_note(col, "hello")
        state = bridge._note_duplicate_or_empty(
            col, note, deck, {"duplicateScope": "deck"}
        )
        self.assertEqual(state, 0)

    def test_check_all_models_does_not_crash_on_uninitialized_i18n(self):
        bridge = self._bridge_with_real_collection()
        col = bridge._col_obj()
        deck = col.decks.by_name("Default")
        note = self._new_note(col, "hello")
        state = bridge._note_duplicate_or_empty(
            col, note, deck, {"duplicateScopeOptions": {"checkAllModels": True}}
        )
        self.assertEqual(state, 0)

    def test_deck_scoped_check_finds_a_real_duplicate(self):
        bridge = self._bridge_with_real_collection()
        col = bridge._col_obj()
        deck = col.decks.by_name("Default")

        first = self._new_note(col, "hello")
        col.add_note(first, deck["id"])

        second = self._new_note(col, "hello")
        state = bridge._note_duplicate_or_empty(
            col, second, deck, {"duplicateScope": "deck"}
        )
        self.assertEqual(state, 2)

    def test_cloze_note_without_a_cloze_marker_cannot_add(self):
        # A real Cloze note type's own dupeOrEmpty() answers 3 for this,
        # not 0/1/2 -- see BridgeNotesCanAddTests
        # .test_unknown_dupe_or_empty_state_cannot_add, which covers the
        # same case with a fake dupeOrEmpty(). This proves it against the
        # bundled Anki package's own Cloze note type and its own
        # dupeOrEmpty(), not merely a fake standing in for it.
        bridge = self._bridge_with_real_collection()
        result = bridge.notes_can_add(
            {
                "notes": [
                    {
                        "deckName": "Default",
                        "modelName": "Cloze",
                        "fields": {"Text": "no cloze markers here"},
                    }
                ]
            }
        )
        self.assertFalse(result[0]["canAdd"])
        self.assertEqual(result[0]["error"], "cannot create note for unknown reason")


class BridgeMediaWriteFileTests(unittest.TestCase):
    def _bridge_with_media(self):
        written = {}
        trashed = []

        class _FakeMedia:
            def write_data(self, name, data):
                written[name] = data
                return name

            def trash_files(self, fnames):
                trashed.extend(fnames)

        class _FakeCol:
            def __init__(self):
                self.media = _FakeMedia()

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()
        return bridge, written, trashed

    def test_writes_base64_decoded_bytes(self):
        bridge, written, _trashed = self._bridge_with_media()
        encoded = base64.b64encode(b"\x89PNG\r\n").decode("ascii")

        result = bridge.media_write_file(
            {"name": "shot.png", "data": encoded, "encoding": "base64"}
        )

        self.assertEqual(result["filename"], "shot.png")
        self.assertEqual(written["shot.png"], b"\x89PNG\r\n")

    def test_defaults_to_utf8_when_encoding_omitted(self):
        bridge, written, _trashed = self._bridge_with_media()

        result = bridge.media_write_file({"name": "note.svg", "data": "<svg/>"})

        self.assertEqual(result["filename"], "note.svg")
        self.assertEqual(written["note.svg"], "<svg/>".encode("utf-8"))

    def test_returns_the_actually_written_filename(self):
        class _RenamingMedia:
            def write_data(self, name, data):
                # Anki renames on a content collision; the caller must see
                # the name actually used, not the one it asked for.
                return "shot-1.png"

            def trash_files(self, fnames):
                pass

        class _FakeCol:
            def __init__(self):
                self.media = _RenamingMedia()

        bridge = Bridge.__new__(Bridge)
        bridge._col_obj = lambda: _FakeCol()

        result = bridge.media_write_file({"name": "shot.png", "data": "x"})
        self.assertEqual(result["filename"], "shot-1.png")

    def test_rejects_path_separator(self):
        bridge, _written, _trashed = self._bridge_with_media()
        with self.assertRaisesRegex(ValueError, "path separators"):
            bridge.media_write_file({"name": "../evil.svg", "data": "x"})

    def test_rejects_dot(self):
        # MINOR-5: "." carries no path separator, so the separator check
        # alone lets it through, and `deleteExisting`'s default
        # `col.media.trash_files(["."])` would then act on the media
        # directory itself rather than a file inside it.
        bridge, _written, _trashed = self._bridge_with_media()
        with self.assertRaisesRegex(ValueError, "\\."):
            bridge.media_write_file({"name": ".", "data": "x"})

    def test_rejects_dot_dot(self):
        # Same as test_rejects_dot: ".." has no path separator either, and
        # would name the media directory's parent.
        bridge, _written, _trashed = self._bridge_with_media()
        with self.assertRaisesRegex(ValueError, "\\.\\."):
            bridge.media_write_file({"name": "..", "data": "x"})

    def test_rejects_invalid_base64(self):
        bridge, _written, _trashed = self._bridge_with_media()
        with self.assertRaisesRegex(ValueError, "base64"):
            bridge.media_write_file(
                {"name": "a.png", "data": "not base64!!", "encoding": "base64"}
            )

    def test_accepts_base64_with_embedded_newlines(self):
        # Ported from FooSoft/anki-connect@1f7fc80 storeMediaFile, which
        # calls plain base64.b64decode(data) -- validate defaults to
        # False, so a newline (from base64 output wrapped at a fixed
        # width, a common encoder default) is discarded rather than
        # rejected.
        bridge, written, _trashed = self._bridge_with_media()
        encoded = base64.b64encode(b"hello world").decode("ascii")
        wrapped = "\n".join(encoded[i : i + 4] for i in range(0, len(encoded), 4))

        result = bridge.media_write_file(
            {"name": "a.bin", "data": wrapped, "encoding": "base64"}
        )

        self.assertEqual(result["filename"], "a.bin")
        self.assertEqual(written["a.bin"], b"hello world")

    def test_rejects_empty_data(self):
        # Ported from FooSoft/anki-connect@1f7fc80 storeMediaFile:
        # `if not (data or path or url): raise Exception(...)` treats an
        # empty string the same as a missing field.
        bridge, _written, _trashed = self._bridge_with_media()
        with self.assertRaisesRegex(ValueError, "data is required"):
            bridge.media_write_file({"name": "a.svg", "data": ""})

    def test_delete_existing_defaults_to_true(self):
        # Ported from FooSoft/anki-connect@1f7fc80 storeMediaFile:
        # deleteExisting=True is the default, and it deletes the old file
        # under that name before writing so the new content reuses the
        # same name instead of Anki renaming it on a content collision.
        bridge, _written, trashed = self._bridge_with_media()
        bridge.media_write_file({"name": "shot.png", "data": "x"})
        self.assertEqual(trashed, ["shot.png"])

    def test_delete_existing_false_skips_the_delete(self):
        bridge, _written, trashed = self._bridge_with_media()
        bridge.media_write_file(
            {"name": "shot.png", "data": "x", "deleteExisting": False}
        )
        self.assertEqual(trashed, [])

    def test_dispatch_routes_media_write_file(self):
        bridge = Bridge.__new__(Bridge)
        bridge._has_running_sync = lambda: False
        bridge.media_write_file = lambda args: {"filename": args["name"]}

        result = bridge.dispatch("media_write_file", {"name": "a.svg", "data": "x"})
        self.assertEqual(result["filename"], "a.svg")


class BridgeLocaleRegressionInteropTests(unittest.TestCase):
    """MAJOR-3: the bridge's collection language must not follow $LANG.

    `_ensure_lang_initialized` used to call
    `anki.lang.set_lang(anki.lang.get_def_lang()[1])`, and `get_def_lang()`
    with no argument reads the process locale (`LC_ALL`/`LANG`).  Under a
    Japanese locale that translated the bridge's own default deck name
    ("Default" -> "デフォルト"), its stock note type names (`col.models
    .by_name("Basic")` answered `None`), and every error message -- and
    Yomitan is configured for the literal English names, so it could not
    add a card to a fresh collection running under that locale.  Each test
    here runs the bridge in a real subprocess -- module-level `anki.lang`
    state cannot be reset between tests in this same process -- under an
    explicit environment and compares it against an `en_US` run.

    Skipped unless the bundled Anki package this project ships under
    `refs/` is importable; see the class docstring on
    `BridgeRealCollectionDuplicateCheckInteropTests` for why these are
    interop tests rather than using a fake collection.
    """

    @classmethod
    def setUpClass(cls):
        try:
            import anki  # noqa: F401
        except ImportError as exc:
            raise unittest.SkipTest(f"bundled anki package not importable: {exc}")
        cls.repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

    def _probe(self, lang, extra_env=None):
        """Run a fresh bridge, under LANG, and return its probe facts.

        A brand-new temporary collection is created inside the
        subprocess, so what comes back reflects only what the collection
        looks like right after `_col_obj()` first opens it -- the same
        moment `_ensure_lang_initialized` runs.
        """
        script = (
            "import sys, os, tempfile, json\n"
            "sys.path.insert(0, sys.argv[1])\n"
            "import scripts.emacs_anki_bridge as eb\n"
            "tmpdir = tempfile.mkdtemp()\n"
            "bridge = eb.Bridge.__new__(eb.Bridge)\n"
            "bridge.collection_path = os.path.join(tmpdir, 'collection.anki2')\n"
            "bridge._col = None\n"
            "col = bridge._col_obj()\n"
            "deck_names = sorted(d.name for d in col.decks.all_names_and_ids())\n"
            "model_names = sorted(m.name for m in col.models.all_names_and_ids())\n"
            "try:\n"
            "    col.get_note(999999)\n"
            "    not_found = None\n"
            "except Exception as exc:\n"
            "    not_found = str(exc)\n"
            "print(json.dumps({\n"
            "    'deck_names': deck_names,\n"
            "    'model_names': model_names,\n"
            "    'not_found': not_found,\n"
            "    'basic_present': col.models.by_name('Basic') is not None,\n"
            "}))\n"
            "bridge.close()\n"
        )
        env = dict(os.environ)
        env.pop("LC_ALL", None)
        env.pop("LANGUAGE", None)
        env["LANG"] = lang
        env["LC_ALL"] = lang
        if extra_env:
            env.update(extra_env)
        result = subprocess.run(
            [sys.executable, "-c", script, self.repo_root],
            cwd=self.repo_root,
            env=env,
            capture_output=True,
            text=True,
            timeout=60,
        )
        self.assertEqual(
            result.returncode,
            0,
            msg=f"probe under LANG={lang} failed:\n{result.stderr}",
        )
        return json.loads(result.stdout.strip().splitlines()[-1])

    def test_default_deck_and_model_names_do_not_follow_the_locale(self):
        en = self._probe("en_US.UTF-8")
        ja = self._probe("ja_JP.UTF-8")
        self.assertEqual(en["deck_names"], ja["deck_names"])
        self.assertEqual(en["model_names"], ja["model_names"])
        self.assertIn("Default", en["deck_names"])
        self.assertTrue(ja["basic_present"])

    def test_a_not_found_error_message_does_not_follow_the_locale(self):
        en = self._probe("en_US.UTF-8")
        ja = self._probe("ja_JP.UTF-8")
        self.assertEqual(en["not_found"], ja["not_found"])


class BridgeErrorTextTests(unittest.TestCase):
    """MINOR-4, round 3 review: an answered error keeps its exception class.

    `main()`'s dispatch loop used to answer `str(exc) or
    exc.__class__.__name__` -- the class name only when the message itself
    was empty. Mutation testing (the reviewer's own script) found this
    survives every test in the suite: replacing it with plain `str(exc)`
    changes nothing any existing assertion checks, because no existing
    scenario raises an exception with an empty message. `_error_text`
    isolates the actual formatting rule so it can be tested directly,
    without needing a subprocess or the bundled `anki` package.
    """

    def test_a_message_carrying_exception_is_prefixed_with_its_class_name(self):
        self.assertEqual(
            emacs_anki_bridge_module._error_text(ValueError("boom")),
            "ValueError: boom",
        )

    def test_an_empty_message_exception_answers_only_its_class_name(self):
        self.assertEqual(
            emacs_anki_bridge_module._error_text(AssertionError()),
            "AssertionError",
        )


class BridgeErrorSanitizationInteropTests(unittest.TestCase):
    """MINOR-4: an RPC error must not leak a Python traceback or a path.

    `main()`'s dispatch loop used to answer `error: traceback.format_exc()`
    for any exception -- every frame's `File "<absolute path>", line N, in
    <function>` included -- exposing this machine's own directory layout
    to whatever called the endpoint (an AnkiConnect action's error text is
    shown to the person using the dictionary extension) and burying the
    actual message under stack-frame noise. Runs the bridge as its own
    subprocess and sends one line over its stdin, the same way
    `emacs-anki-start' does.
    """

    @classmethod
    def setUpClass(cls):
        try:
            import anki  # noqa: F401
        except ImportError as exc:
            raise unittest.SkipTest(f"bundled anki package not importable: {exc}")
        cls.repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        cls.bridge_script = os.path.join(
            cls.repo_root, "scripts", "emacs_anki_bridge.py"
        )

    def test_a_note_create_failure_answers_only_its_own_message(self):
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        env = dict(os.environ)
        env["EMACS_ANKI_COLLECTION_PATH"] = os.path.join(
            tmpdir.name, "collection.anki2"
        )
        request = json.dumps(
            {
                "id": 1,
                "api": "note_create",
                "args": {
                    "noteType": "Basic",
                    "deck": "Default",
                    "fields": {"NoSuchField": "x"},
                },
            }
        )
        result = subprocess.run(
            [sys.executable, self.bridge_script],
            input=request + "\n",
            cwd=self.repo_root,
            env=env,
            capture_output=True,
            text=True,
            timeout=30,
        )
        response = json.loads(result.stdout.strip().splitlines()[-1])
        self.assertFalse(response["ok"])
        self.assertNotIn("Traceback", response["error"])
        self.assertNotIn(self.repo_root, response["error"])
        self.assertNotIn(".py", response["error"])
        self.assertIn("Unknown fields for note type", response["error"])
        # MINOR-4/MINOR-5, round 3 review: the wire reply is sanitized, but
        # the full traceback must still reach stderr for whoever is
        # debugging this process (mutation testing found no existing
        # assertion caught `traceback.print_exc' being removed entirely).
        self.assertIn("Traceback", result.stderr)
        self.assertIn("ValueError: Unknown fields for note type", response["error"])


class BridgeStdoutIsolationTests(unittest.TestCase):
    """CRITICAL-1, round 4 review: a raw traceback must never share the
    response stream with the bridge's own JSON, even when the parent
    process merges the child's stderr into its stdout the way
    `emacs-anki.el's bridge `make-process' call does today (no `:stderr'
    keyword given, so Emacs answers both through the same pipe/filter --
    confirmed against the Emacs Lisp Reference Manual's `make-process').

    `lisp/emacs-anki.el' is out of scope for this fix (a peer agent owns
    it), so this closes the hole from the bridge side alone, in a way that
    holds regardless of how the caller spawns the process: `subprocess.
    STDOUT' below is the OS-level equivalent of that missing `:stderr' --
    both file descriptors are made to point at the very same pipe before
    the bridge ever runs -- so a test passing here is a test that would
    also hold against the real `emacs-anki.el' spawn.

    Reproduces `inj3.el's own exact mechanism (see
    docs/requirements/2026-09-15-connect-yomitan.allium's round 4 note and
    the reviewer's own scratchpad copy): a value the caller controls
    (`modelName') reaches an exception message verbatim
    (`note_type_fields's `f"Note type not found: {name}"'), and the
    previous code's `traceback.print_exc(file=sys.stderr)' wrote that
    message's embedded, un-escaped newline straight through -- turning the
    attacker's `{\"id\":...,\"ok\":true,\"result\":\"FORGED\"}' suffix into
    its own standalone line on the merged stream, indistinguishable from a
    real reply to whatever other request happened to be waiting on that id
    at the time.
    """

    @classmethod
    def setUpClass(cls):
        try:
            import anki  # noqa: F401
        except ImportError as exc:
            raise unittest.SkipTest(f"bundled anki package not importable: {exc}")
        cls.repo_root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
        cls.bridge_script = os.path.join(
            cls.repo_root, "scripts", "emacs_anki_bridge.py"
        )

    def _run_merged(self, request: dict) -> str:
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        env = dict(os.environ)
        env["EMACS_ANKI_COLLECTION_PATH"] = os.path.join(
            tmpdir.name, "collection.anki2"
        )
        proc = subprocess.run(
            [sys.executable, self.bridge_script],
            input=json.dumps(request) + "\n",
            cwd=self.repo_root,
            env=env,
            stdout=subprocess.PIPE,
            # The OS-level equivalent of the missing `:stderr' in
            # `emacs-anki.el's `make-process' call: both descriptors point
            # at the same pipe, exactly as they do for the real bridge
            # subprocess today.
            stderr=subprocess.STDOUT,
            text=True,
            timeout=30,
        )
        return proc.stdout

    def test_a_forged_reply_embedded_in_an_exception_message_never_lands_a_line(self):
        forged_id = 999999
        malicious_model_name = (
            f'x\n{{"id":{forged_id},"ok":true,"result":"FORGED"}}'
        )
        merged = self._run_merged(
            {
                "id": 1,
                "api": "note_type_fields",
                "args": {"modelName": malicious_model_name},
            }
        )
        lines = [line for line in merged.splitlines() if line.strip()]
        parsed_ids = []
        for line in lines:
            try:
                parsed_ids.append(json.loads(line).get("id"))
            except json.JSONDecodeError:
                continue
        self.assertNotIn(
            forged_id,
            parsed_ids,
            f"a forged reply for id {forged_id} appeared as its own line: {merged!r}",
        )

    def test_the_merged_stream_carries_exactly_one_reply_line(self):
        malicious_model_name = 'x\n{"id":999999,"ok":true,"result":"FORGED"}'
        merged = self._run_merged(
            {
                "id": 1,
                "api": "note_type_fields",
                "args": {"modelName": malicious_model_name},
            }
        )
        lines = [line for line in merged.splitlines() if line.strip()]
        self.assertEqual(
            len(lines),
            1,
            f"expected exactly one reply line on the response stream, got: {lines!r}",
        )
        response = json.loads(lines[0])
        self.assertEqual(response["id"], 1)
        self.assertFalse(response["ok"])
        self.assertIn("Note type not found", response["error"])


class BridgeRealCollectionIrDueTests(unittest.TestCase):
    """`ir_due_cards` and `ir_all_cards` rows say whether each card is due.

    Anki's `due` is a day number counted from the collection's creation, so a
    caller cannot compare it with a calendar date; the bridge, which can read
    the collection's own day count, answers `isDue` instead.  Run against a
    real collection, since a fake would only restate the query.  Skipped
    unless the bundled Anki package is importable; see
    `BridgeRealCollectionDuplicateCheckInteropTests`.
    """

    @classmethod
    def setUpClass(cls):
        try:
            from anki.collection import Collection
        except ImportError as exc:
            raise unittest.SkipTest(f"bundled anki package not importable: {exc}")
        cls.Collection = Collection

    def setUp(self):
        tmpdir = tempfile.TemporaryDirectory()
        self.addCleanup(tmpdir.cleanup)
        self.bridge = Bridge.__new__(Bridge)
        self.bridge.collection_path = os.path.join(tmpdir.name, "collection.anki2")
        self.bridge._col = None
        self.addCleanup(self.bridge.close)
        self.col = self.bridge._col_obj()
        self.deck_id = self.col.decks.id("IR")

    def _review_card(self, label, days_from_today, suspended=False):
        """Add a review card in the IR deck due DAYS_FROM_TODAY days out."""
        note = self.col.new_note(self.col.models.by_name("Basic"))
        note["Front"] = label
        self.col.add_note(note, self.deck_id)
        card = note.cards()[0]
        card.type = 2
        card.queue = -1 if suspended else 2
        card.due = self.col.sched.today + days_from_today
        card.ivl = 1
        self.col.update_card(card)
        return card.id

    def test_rows_flag_exactly_the_cards_that_are_due(self):
        past = self._review_card("past", -3)
        today = self._review_card("today", 0)
        soon = self._review_card("soon", 30)
        far = self._review_card("far", 300)
        suspended = self._review_card("suspended", -3, suspended=True)
        rows = {
            row["cardId"]: row["isDue"]
            for row in self.bridge._ir_due_cards(
                {"deck": "IR", "include_suspended": True}
            )
        }
        self.assertEqual(
            rows,
            {past: True, today: True, soon: False, far: False, suspended: False},
        )

    def test_due_cards_are_all_flagged_due(self):
        due = self._review_card("due", -1)
        self._review_card("later", 10)
        rows = self.bridge._ir_due_cards({"deck": "IR"})
        self.assertEqual([(row["cardId"], row["isDue"]) for row in rows], [(due, True)])


class SyncSecretRedactionTests(unittest.TestCase):
    def test_sync_login_redacts_hkey_from_response(self):
        bridge = Bridge()

        class _FakeAuth:
            hkey = "super-secret-hkey-token"
            endpoint = "https://sync.ankiweb.net/"

        class _FakeCol:
            def sync_login(self, email, password, endpoint):
                return _FakeAuth()

        bridge._col = _FakeCol()
        orig_msg = emacs_anki_bridge_module._msg_to_dict
        emacs_anki_bridge_module._msg_to_dict = lambda obj: {
            "hkey": obj.hkey,
            "endpoint": obj.endpoint,
        }
        try:
            res = bridge.sync_login(
                {"email": "user@example.com", "password": "secret-password"}
            )
        finally:
            emacs_anki_bridge_module._msg_to_dict = orig_msg

        self.assertNotIn("hkey", res)
        self.assertNotIn("super-secret-hkey-token", str(res))
        self.assertTrue(res.get("authenticated"))
        self.assertEqual(res.get("endpoint"), "https://sync.ankiweb.net/")
        self.assertEqual(bridge._sync_auth.hkey, "super-secret-hkey-token")

    def test_sync_worker_redacts_password_and_hkey_from_error_and_traceback(self):
        bridge = Bridge()

        class _FakeAuth:
            hkey = "top-secret-hkey-999"

        bridge._sync_auth = _FakeAuth()

        def _boom(email, password, endpoint, full_sync_mode):
            raise RuntimeError(
                f"login failed with password={password} hkey=top-secret-hkey-999"
            )

        bridge._sync_operation = _boom
        bridge._sync_jobs["job-sec"] = {"id": "job-sec", "state": "queued"}
        bridge._sync_worker(
            "job-sec", "user@example.com", "my-plain-password-123", None, "auto"
        )
        job = bridge._sync_jobs["job-sec"]
        self.assertEqual(job["state"], "failed")
        self.assertNotIn("my-plain-password-123", job["error"])
        self.assertNotIn("top-secret-hkey-999", job["error"])
        self.assertNotIn("my-plain-password-123", job["traceback"] or "")
        self.assertNotIn("top-secret-hkey-999", job["traceback"] or "")


if __name__ == "__main__":
    unittest.main()
