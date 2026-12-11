#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Persistent JSON bridge for emacs-anki."""

from __future__ import annotations

import base64
import json
import io
import os
import re
import shutil
import sys
import threading
import time
import traceback
import uuid
import mimetypes
import html
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from typing import Any


def _fds_share_the_same_pipe(fd_a: int, fd_b: int) -> bool:
    """Return whether FD_A and FD_B are two descriptors for one open file.

    True exactly when `emacs-anki.el's bridge `make-process' call omits
    `:stderr' the way it does today: the Emacs Lisp Reference Manual
    documents that omitting it "merges" the child's standard error into
    its standard output, which in practice means both descriptors are
    made to reference the very same pipe before this process ever runs.
    `st_dev'/`st_ino' together identify that shared pipe the same way
    they identify a shared regular file; two independent pipes (the shape
    `subprocess.run(capture_output=True)' gives this process in tests)
    never collide on both.
    """
    try:
        a, b = os.fstat(fd_a), os.fstat(fd_b)
    except OSError:
        return False
    return (a.st_dev, a.st_ino) == (b.st_dev, b.st_ino)


def _install_stdout_guard() -> Any:
    """Sever this process's real output pipe from every other writer to
    file descriptors 1 and 2, and return the file object `_json_response'
    must use instead of `sys.stdout'.

    CRITICAL-1, round 4 review: this bridge's contract with whoever reads
    its stdout (`emacs-anki.el's `emacs-anki--process-filter', parsing it
    one line at a time as JSON) is that every line on it is one of this
    process's own `_json_response' replies. `traceback.print_exc(file=
    sys.stderr)' broke that contract not by writing bad JSON -- `_json_
    response' itself always escapes correctly -- but by writing raw,
    un-escaped text to a *different* stream that, absent `:stderr' in the
    caller's `make-process', is the very same pipe: an exception message
    built from caller-controlled input (`note_type_fields's `f"Note type
    not found: {name}"', for instance) can embed a literal newline
    followed by a hand-crafted `{"id":...,"ok":true,"result":...}' line,
    which then lands as its own line on the stream the caller is parsing
    line-by-line -- indistinguishable from a real reply to whatever other
    request happened to be waiting on that id (confirmed directly against
    the reviewer's own `inj3.el', which does exactly this to forge the
    result of a *different*, concurrently in-flight RPC call).

    `lisp/emacs-anki.el' is out of scope for this fix -- a peer agent owns
    it -- so this closes the hole from the bridge side alone, in a way
    that does not depend on the caller ever adding `:stderr': this
    process's own file descriptor 1 is first duplicated (preserving a
    private handle to whatever pipe the caller actually gave it, however
    it was spawned), then descriptor 1 -- and, only when `_fds_share_the_
    same_pipe' finds descriptor 2 is the very same pipe today, descriptor
    2 as well -- are pointed at `os.devnull'.  Every future write through
    the low-level fd (a C extension writing directly, `os.write(1, ...)')
    or through `sys.stdout'/`sys.stderr' (rebound below to wrap the now-
    redirected descriptors) lands on `os.devnull', not on the caller's
    pipe; only the returned file object, wrapping the preserved private
    duplicate, still reaches it, and only `_json_response' writes to
    that.  A caller that already keeps stderr on a genuinely separate
    descriptor (`subprocess.run(capture_output=True)', as this file's own
    `BridgeErrorSanitizationInteropTests' does) is left untouched: only a
    descriptor 2 actually found to alias descriptor 1 is redirected, so
    that existing, legitimate diagnostic channel still carries the full
    traceback exactly as before.
    """
    real_stdout_fd = os.dup(1)
    merged = _fds_share_the_same_pipe(1, 2)
    devnull_fd = os.open(os.devnull, os.O_WRONLY)
    try:
        os.dup2(devnull_fd, 1)
        if merged:
            os.dup2(devnull_fd, 2)
    finally:
        os.close(devnull_fd)
    sys.stdout = os.fdopen(1, "w", encoding="utf-8")
    if merged:
        sys.stderr = os.fdopen(2, "w", encoding="utf-8")
    return os.fdopen(real_stdout_fd, "w", encoding="utf-8", buffering=1)


# Installed only when this file runs as the bridge process itself, never on
# a plain `import` (`test_bridge.py' imports this module in-process to unit
# test `Bridge' directly; redirecting *that* process's own file descriptor
# 1 would swallow the test runner's own output instead of the bridge's).
# Still ahead of the `anki'/`google.protobuf' imports just below, so a
# warning either could print on import never reaches the caller's pipe
# either, the same as everything from a running request.
_REAL_STDOUT = sys.stdout
if __name__ == "__main__":
    _REAL_STDOUT = _install_stdout_guard()

try:
    from google.protobuf.json_format import MessageToDict
except Exception:
    MessageToDict = None

try:
    from anki.utils import field_checksum
except Exception:
    field_checksum = None

try:
    import anki.lang as _anki_lang
except Exception:
    _anki_lang = None


def _json_response(payload: dict[str, Any]) -> None:
    _REAL_STDOUT.write(json.dumps(payload, ensure_ascii=False) + "\n")
    _REAL_STDOUT.flush()


def _error_text(exc: BaseException) -> str:
    """Return the text `main()`'s dispatch loop answers over the wire for EXC.

    MINOR-4, round 3 review: the previous form, `str(exc) or
    exc.__class__.__name__`, named the class only when the message was
    itself empty -- so a caller could not tell, say, a `ValueError` from a
    `RuntimeError` carrying the same message, and mutation testing found no
    existing test catches dropping that fallback entirely (nothing in the
    suite raises a message-less exception). The class name is prefixed
    whenever there is a message to prefix it to, and answered alone only
    when there is not -- never a dangling "ClassName: " with nothing after
    it. Existing callers that substring-match a message (`error-message-
    string' checks in `lisp/emacs-anki-connect.el', assertions in this
    test suite) still find it: the class name is a prefix, not a
    replacement.
    """
    message = str(exc)
    class_name = exc.__class__.__name__
    return f"{class_name}: {message}" if message else class_name


def _log_bridge_noise(stdout_text: str, stderr_text: str) -> None:
    if stdout_text.strip():
        sys.stderr.write("[emacs-anki bridge captured stdout]\n")
        sys.stderr.write(stdout_text)
        if not stdout_text.endswith("\n"):
            sys.stderr.write("\n")
    if stderr_text.strip():
        sys.stderr.write("[emacs-anki bridge captured stderr]\n")
        sys.stderr.write(stderr_text)
        if not stderr_text.endswith("\n"):
            sys.stderr.write("\n")
    if stdout_text.strip() or stderr_text.strip():
        sys.stderr.flush()


def _dispatch_safely(bridge: "Bridge", api: str, args: dict[str, Any]) -> Any:
    capture_out = io.StringIO()
    capture_err = io.StringIO()
    with redirect_stdout(capture_out), redirect_stderr(capture_err):
        result = bridge.dispatch(api, args)
    _log_bridge_noise(capture_out.getvalue(), capture_err.getvalue())
    return result


def _discover_collection_path() -> str:
    explicit = os.environ.get("EMACS_ANKI_COLLECTION_PATH") or os.environ.get(
        "EMACS_ANKI_DB_PATH"
    )
    if explicit:
        return explicit

    home = Path.home()
    roots = [
        home / ".local" / "share" / "Anki2",
        home / "Library" / "Application Support" / "Anki2",
    ]
    appdata = os.environ.get("APPDATA")
    if appdata:
        roots.append(Path(appdata) / "Anki2")

    for root in roots:
        preferred = root / "User 1" / "collection.anki2"
        if preferred.exists():
            return str(preferred)
        for path in sorted(root.glob("*/collection.anki2")):
            if path.exists():
                return str(path)

    raise RuntimeError(
        "Could not find collection.anki2. Set EMACS_ANKI_COLLECTION_PATH explicitly."
    )


def _msg_to_dict(value: Any) -> Any:
    if MessageToDict is None:
        return str(value)
    try:
        return MessageToDict(value, preserving_proto_field_name=True)
    except Exception:
        return str(value)


class Bridge:
    MODEL_CLOZE = 1

    def __init__(self) -> None:
        self.collection_path = _discover_collection_path()
        self._col = None
        self._sync_auth = None
        self._sync_jobs: dict[str, dict[str, Any]] = {}
        self._sync_lock = threading.Lock()
        self._export_jobs: dict[str, dict[str, Any]] = {}
        self._export_lock = threading.Lock()
        self._study_started_at: dict[int, float] = {}
        self._note_type_spec_cache: set[str] = set()

    @staticmethod
    def _sanitize_sched_label(text: Any) -> str:
        return str(text).replace("\u2068", "").replace("\u2069", "")

    def _card_answer_options(self, card: Any) -> list[dict[str, Any]]:
        col = self._col_obj()
        states = col._backend.get_scheduling_states(card.id)
        described = [
            self._sanitize_sched_label(label)
            for label in col._backend.describe_next_states(states)
        ]
        states_dict = _msg_to_dict(states)

        ordered = [
            ("again", 1, "Again"),
            ("hard", 2, "Hard"),
            ("good", 3, "Good"),
            ("easy", 4, "Easy"),
        ]

        options: list[dict[str, Any]] = []
        described_index = 0
        for state_key, ease, label in ordered:
            include = False
            if isinstance(states_dict, dict):
                include = bool(states_dict.get(state_key))
            if include:
                interval = (
                    described[described_index]
                    if described_index < len(described)
                    else ""
                )
                options.append(
                    {
                        "ease": ease,
                        "rating": state_key,
                        "label": label,
                        "interval": interval,
                    }
                )
                described_index += 1

        if options:
            return options

        count = int(col.sched.answerButtons(card))
        fallback = ordered[: max(0, min(count, 4))]
        return [
            {
                "ease": ease,
                "rating": state_key,
                "label": label,
                "interval": "",
            }
            for state_key, ease, label in fallback
        ]

    @staticmethod
    def _av_filenames(tags: list[Any]) -> list[str]:
        files: list[str] = []
        for tag in tags:
            filename = getattr(tag, "filename", None)
            if isinstance(filename, str) and filename:
                files.append(filename)
        return files

    @staticmethod
    def _card_user_flag(card: Any) -> int:
        for method_name in ("user_flag", "userFlag"):
            getter = getattr(card, method_name, None)
            if callable(getter):
                try:
                    return max(0, min(7, int(getter())))
                except Exception:
                    pass
        raw = getattr(card, "flags", 0)
        try:
            return max(0, min(7, int(raw) & 0b111))
        except Exception:
            return 0

    @staticmethod
    def _card_marked(card: Any) -> bool:
        try:
            note = card.note()
            tags = getattr(note, "tags", [])
            return any(str(tag).lower() == "marked" for tag in tags)
        except Exception:
            return False

    @staticmethod
    def _card_leech(card: Any) -> bool:
        try:
            note = card.note()
            tags = getattr(note, "tags", [])
            return any(str(tag).lower() == "leech" for tag in tags)
        except Exception:
            return False

    def _has_running_sync(self) -> bool:
        lock = getattr(self, "_sync_lock", None)
        jobs = getattr(self, "_sync_jobs", None)
        if lock is None or jobs is None:
            return False
        with lock:
            return any(job["state"] in {"queued", "running"} for job in jobs.values())

    def _has_running_export(self) -> bool:
        lock = getattr(self, "_export_lock", None)
        jobs = getattr(self, "_export_jobs", None)
        if lock is None or jobs is None:
            return False
        with lock:
            return any(job["state"] in {"queued", "running"} for job in jobs.values())

    def _study_card_type_info(self, card: Any) -> tuple[str, int | None]:
        try:
            note_type = card.note_type()
            model_type = note_type.get("type") if isinstance(note_type, dict) else None
            is_cloze = model_type == self.MODEL_CLOZE
        except Exception:
            is_cloze = False
        if not is_cloze:
            return ("basic", None)
        try:
            ord_value = int(getattr(card, "ord", 0))
        except Exception:
            ord_value = 0
        return ("cloze", max(1, ord_value + 1))

    @staticmethod
    def _card_note_type_name(card: Any) -> str:
        try:
            note_type = card.note_type()
            if isinstance(note_type, dict):
                name = note_type.get("name", "")
                return str(name).strip()
        except Exception:
            pass
        return ""

    @staticmethod
    def _strip_html_text(value: str) -> str:
        text = re.sub(r"<[^>]+>", "", value or "")
        text = html.unescape(text)
        text = re.sub(r"\s+", " ", text)
        return text.strip()

    @staticmethod
    def _typed_prompt_from_html(front: str, back: str) -> str:
        for source in (front or "", back or ""):
            match = re.search(
                r"<label[^>]*typeprompt[^>]*>(.*?)</label>", source, re.I | re.S
            )
            if match:
                label = Bridge._strip_html_text(match.group(1))
                if label:
                    return label
        return "Type answer"

    @staticmethod
    def _typed_expected_from_back(back: str, cloze_index: int | None) -> str:
        raw = back or ""
        if cloze_index is not None:
            ordinal_pattern = re.compile(
                rf"<span[^>]*class=[\"'][^\"']*cloze[^\"']*[\"'][^>]*data-ordinal=[\"']{cloze_index}[\"'][^>]*>(.*?)</span>",
                re.I | re.S,
            )
            for match in ordinal_pattern.finditer(raw):
                candidate = Bridge._strip_html_text(match.group(1))
                if candidate and candidate != "[...]":
                    return candidate
        generic_pattern = re.compile(
            r"<span[^>]*class=[\"'][^\"']*cloze[^\"']*[\"'][^>]*>(.*?)</span>",
            re.I | re.S,
        )
        for match in generic_pattern.finditer(raw):
            candidate = Bridge._strip_html_text(match.group(1))
            if candidate and candidate != "[...]":
                return candidate
        return ""

    def _study_typed_answer_info(
        self,
        card_type: str,
        cloze_index: int | None,
        front: str,
        back: str,
    ) -> tuple[bool, str, str]:
        combined = f"{front or ''}\n{back or ''}"
        typed_required = bool(
            re.search(r"\[\[type:", combined, re.I)
            or re.search(r"\{\{type:", combined, re.I)
            or re.search(r"id=[\"']?typeans", combined, re.I)
            or re.search(r"getElementById\(['\"]typeans", combined, re.I)
        )
        if not typed_required:
            return (False, "", "")
        prompt = self._typed_prompt_from_html(front, back)
        expected = self._typed_expected_from_back(
            back, cloze_index if card_type == "cloze" else None
        )
        return (True, prompt, expected)

    @staticmethod
    def _ensure_lang_initialized() -> None:
        """Initialize `anki.lang`'s i18n backend before a collection opens.

        `anki.utils.field_checksum` calls `anki.utils.strip_html_media',
        which reads `anki.lang.current_i18n'.  The Anki desktop app sets
        that during its own startup; this standalone bridge never did, so
        the first duplicate check needing a checksum (`duplicateScope`
        `"deck"`, or `checkAllModels`) crashed with `AttributeError:
        'NoneType' object has no attribute 'strip_html'`.

        Always "en", not `anki.lang.get_def_lang()`'s own answer: that
        reads the process locale (`LC_ALL`/`LANG`), and under a
        non-English one it translated the collection's own default deck
        name ("Default" -> "デフォルト" under `ja_JP`), its stock note
        type names (`col.models.by_name("Basic")` then answered `None`),
        and every error message this bridge raises -- while every RPC and
        every caller of this endpoint, Yomitan included, is written
        against the English names and text.  This bridge has never had a
        way to configure a language of its own, so English is what it
        must keep answering in regardless of the host process's own
        locale.
        """
        if _anki_lang is not None and _anki_lang.current_i18n is None:
            _anki_lang.set_lang("en")

    def _col_obj(self):
        if self._col is None:
            from anki.collection import Collection

            self._ensure_lang_initialized()
            self._col = Collection(self.collection_path)
        return self._col

    def close(self) -> None:
        if self._col is not None:
            self._col.close()
            self._col = None

    def health(self) -> dict[str, Any]:
        col = self._col_obj()
        return {
            "collection_path": self.collection_path,
            "current_deck": col.decks.current().get("name", ""),
            "current_model": col.models.current().get("name", ""),
        }

    def config_get(self) -> dict[str, Any]:
        col = self._col_obj()
        return {
            "currentDeck": col.decks.current().get("name", ""),
            "currentModel": col.models.current().get("name", ""),
            "collectionPath": self.collection_path,
        }

    def deck_set_current(self, args: dict[str, Any]) -> bool:
        col = self._col_obj()
        deck_name = str(args.get("deck", "")).strip()
        if not deck_name:
            raise ValueError("deck is required")
        deck = col.decks.by_name(deck_name)
        if not deck:
            return False
        col.decks.set_current(deck["id"])
        return True

    def deck_create(self, args: dict[str, Any]) -> dict[str, Any]:
        name = str(args.get("name", "")).strip()
        if not name:
            raise ValueError("name is required")
        col = self._col_obj()
        changes = col.decks.add_normal_deck_with_name(name)
        return {"deckId": int(changes.id), "name": name}

    @staticmethod
    def _filtered_order_value(raw_order: Any) -> int:
        from anki.decks_pb2 import Deck

        order_enum = Deck.Filtered.SearchTerm.Order
        if raw_order is None:
            return int(order_enum.OLDEST_REVIEWED_FIRST)
        if isinstance(raw_order, int):
            return int(raw_order)
        value = str(raw_order).strip().upper()
        aliases = {
            "OLDEST": order_enum.OLDEST_REVIEWED_FIRST,
            "OLDEST_REVIEWED_FIRST": order_enum.OLDEST_REVIEWED_FIRST,
            "RANDOM": order_enum.RANDOM,
            "INTERVALS_ASCENDING": order_enum.INTERVALS_ASCENDING,
            "INTERVALS_DESCENDING": order_enum.INTERVALS_DESCENDING,
            "LAPSES": order_enum.LAPSES,
            "ADDED": order_enum.ADDED,
            "DUE": order_enum.DUE,
            "REVERSE_ADDED": order_enum.REVERSE_ADDED,
            "RETRIEVABILITY_ASCENDING": order_enum.RETRIEVABILITY_ASCENDING,
            "RETRIEVABILITY_DESCENDING": order_enum.RETRIEVABILITY_DESCENDING,
        }
        if value in aliases:
            return int(aliases[value])
        raise ValueError(
            "order must be one of: OLDEST_REVIEWED_FIRST, RANDOM, INTERVALS_ASCENDING, "
            "INTERVALS_DESCENDING, LAPSES, ADDED, DUE, REVERSE_ADDED, RETRIEVABILITY_ASCENDING, "
            "RETRIEVABILITY_DESCENDING"
        )

    def filtered_deck_create(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        name = str(args.get("name", "")).strip()
        query = str(args.get("query", "")).strip()
        if not name:
            raise ValueError("name is required")
        if not query:
            raise ValueError("query is required")

        limit = int(args.get("limit", 100))
        if limit <= 0:
            raise ValueError("limit must be positive")
        order = self._filtered_order_value(args.get("order"))
        preview_delay = int(args.get("previewDelay", 10))
        if preview_delay < 0:
            raise ValueError("previewDelay must be >= 0")

        deck_id = int(col.decks.new_filtered(name))
        filtered = col.sched.get_or_create_filtered_deck(deck_id)
        filtered.id = deck_id
        filtered.name = name
        filtered.allow_empty = bool(args.get("allowEmpty", True))
        filtered.config.reschedule = bool(args.get("reschedule", True))
        filtered.config.preview_delay = preview_delay
        del filtered.config.search_terms[:]
        term = filtered.config.search_terms.add()
        term.search = query
        term.limit = limit
        term.order = order
        col.sched.add_or_update_filtered_deck(filtered)

        count = 0
        if bool(args.get("rebuild", True)):
            changes = col.sched.rebuild_filtered_deck(deck_id)
            count = int(getattr(changes, "count", 0) or 0)

        return {
            "deckId": deck_id,
            "name": name,
            "query": query,
            "limit": limit,
            "order": order,
            "count": count,
        }

    def deck_tree_flat(self) -> list[dict[str, Any]]:
        col = self._col_obj()
        due_counts: dict[str, dict[str, int]] = {}

        def walk(node: Any, prefix: str = "") -> None:
            for child in node.children:
                fullname = f"{prefix}{child.name}" if prefix else child.name
                due_counts[fullname] = {
                    "newCount": int(child.new_count),
                    "lrnCount": int(child.learn_count),
                    "revCount": int(child.review_count),
                }
                walk(child, fullname + "::")

        tree = col.sched.deck_due_tree()
        walk(tree)
        all_names = {
            str(item.name)
            for item in col.decks.all_names_and_ids(
                skip_empty_default=False, include_filtered=True
            )
        }
        all_names.update(due_counts.keys())
        expanded_names = set(all_names)
        for fullname in list(all_names):
            parts = [part for part in str(fullname).split("::") if part]
            for idx in range(1, len(parts)):
                expanded_names.add("::".join(parts[:idx]))
        all_names = expanded_names

        rows: list[dict[str, Any]] = []
        for fullname in sorted(
            all_names, key=lambda name: tuple(part.lower() for part in name.split("::"))
        ):
            counts = due_counts.get(
                fullname,
                {
                    "newCount": 0,
                    "lrnCount": 0,
                    "revCount": 0,
                },
            )
            rows.append(
                {
                    "name": fullname.split("::")[-1],
                    "fullname": fullname,
                    "newCount": counts["newCount"],
                    "lrnCount": counts["lrnCount"],
                    "revCount": counts["revCount"],
                }
            )
        return rows

    def stats_report(self, args: dict[str, Any]) -> str:
        col = self._col_obj()
        period = int(args.get("period", 0))
        return col.stats().report(period)

    def _queued_summary(self, deck_name: str | None = None) -> dict[str, Any] | None:
        col = self._col_obj()
        if deck_name:
            deck = col.decks.by_name(deck_name)
            if not deck:
                raise ValueError(f"Deck not found: {deck_name}")
            col.decks.set_current(deck["id"])

        queued = col.sched.get_queued_cards(fetch_limit=1)
        if not queued.cards:
            return None

        qcard = queued.cards[0]
        card = col.get_card(qcard.card.id)
        note = card.note() if hasattr(card, "note") else None
        fields = (
            {name: note[name] for name in note.keys()}
            if note is not None and hasattr(note, "keys")
            else {}
        )
        tags = list(getattr(note, "tags", [])) if note is not None else []
        if getattr(card, "timer_started", None) is None:
            card.start_timer()
        self._study_started_at[int(card.id)] = float(card.timer_started or time.time())
        answer_options = self._card_answer_options(card)
        card_type, cloze_index = self._study_card_type_info(card)
        note_type_name = self._card_note_type_name(card)
        front = card.question()
        back = card.answer()
        typed_required, typed_prompt, typed_expected = self._study_typed_answer_info(
            card_type,
            cloze_index,
            front,
            back,
        )
        question_audio = self._av_filenames(card.question_av_tags())
        answer_audio = self._av_filenames(card.answer_av_tags())
        return {
            "cardId": int(card.id),
            "noteId": int(card.nid),
            "deckId": int(card.did),
            "ord": int(getattr(card, "ord", 0)),
            "cardType": card_type,
            "clozeIndex": cloze_index,
            "noteType": note_type_name,
            "typedAnswerRequired": typed_required,
            "typedAnswerPrompt": typed_prompt,
            "typedAnswerExpected": typed_expected,
            "flag": self._card_user_flag(card),
            "marked": self._card_marked(card),
            "leech": self._card_leech(card),
            "fields": fields,
            "tags": tags,
            "front": front,
            "back": back,
            "ansButtonCount": len(answer_options),
            "answerOptions": answer_options,
            "questionAudio": question_audio,
            "answerAudio": answer_audio,
            "replayQuestionAudioOnAnswer": bool(
                card.replay_question_audio_on_answer_side()
            ),
            "remaining": {
                "newCount": int(queued.new_count),
                "lrnCount": int(queued.learning_count),
                "revCount": int(queued.review_count),
            },
        }

    def study_next(self, args: dict[str, Any]) -> dict[str, Any] | None:
        deck_name = args.get("deckName")
        return self._queued_summary(str(deck_name) if deck_name else None)

    def study_answer(self, args: dict[str, Any]) -> dict[str, Any] | None:
        col = self._col_obj()
        card_id = int(args.get("cardId"))
        ease = int(args.get("ease"))
        card = col.get_card(card_id)
        allowed_eases = {opt["ease"] for opt in self._card_answer_options(card)}
        if ease not in allowed_eases:
            raise ValueError(
                f"Ease {ease} not valid for current card. Allowed eases: {sorted(allowed_eases)}"
            )
        started_at = self._study_started_at.get(card_id)
        if started_at is not None:
            card.timer_started = started_at
        elif getattr(card, "timer_started", None) is None:
            card.start_timer()
        col.sched.answerCard(card, ease)
        self._study_started_at.pop(card_id, None)
        return self._queued_summary(None)

    def study_undo(self) -> bool:
        col = self._col_obj()
        if not col.undo_name():
            return False
        col.undo()
        return True

    @staticmethod
    def _card_ids(args: dict[str, Any]) -> list[int]:
        raw_ids = args.get("cardIds")
        if raw_ids is None and "cardId" in args:
            raw_ids = [args.get("cardId")]
        if not isinstance(raw_ids, list) or not raw_ids:
            raise ValueError("cardIds or cardId is required")
        ids = [int(cid) for cid in raw_ids]
        if any(cid <= 0 for cid in ids):
            raise ValueError("cardIds must be positive")
        return ids

    @staticmethod
    def _tag_list(args: dict[str, Any]) -> list[str]:
        raw_tags = args.get("tags")
        if isinstance(raw_tags, str):
            tags = [part.strip() for part in raw_tags.split() if part.strip()]
        elif isinstance(raw_tags, list):
            tags = [str(part).strip() for part in raw_tags if str(part).strip()]
        else:
            tags = []
        if not tags:
            raise ValueError("tags is required")
        return tags

    def _note_ids_from_args(self, args: dict[str, Any]) -> list[int]:
        raw_note_ids = args.get("noteIds")
        if isinstance(raw_note_ids, list) and raw_note_ids:
            note_ids = [int(nid) for nid in raw_note_ids]
            if any(nid <= 0 for nid in note_ids):
                raise ValueError("noteIds must be positive")
            return list(dict.fromkeys(note_ids))
        col = self._col_obj()
        card_ids = self._card_ids(args)
        note_ids = [int(col.get_card(cid).nid) for cid in card_ids]
        return list(dict.fromkeys(note_ids))

    def cards_suspend(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        ids = self._card_ids(args)
        changes = col.sched.suspend_cards(ids)
        return {"count": int(getattr(changes, "count", len(ids)))}

    def cards_unsuspend(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        ids = self._card_ids(args)
        col.sched.unsuspend_cards(ids)
        return {"count": len(ids)}

    def cards_bury(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        ids = self._card_ids(args)
        as_note = bool(args.get("asNote", False))
        if as_note:
            note_ids = [int(col.get_card(cid).nid) for cid in ids]
            changes = col.sched.bury_notes(note_ids)
        else:
            changes = col.sched.bury_cards(ids)
        return {"count": int(getattr(changes, "count", len(ids)))}

    def cards_unbury(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        ids = self._card_ids(args)
        col.sched.unbury_cards(ids)
        return {"count": len(ids)}

    def cards_set_due_date(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        ids = self._card_ids(args)
        days = str(args.get("days", "")).strip()
        if not days:
            raise ValueError("days is required")
        col.sched.set_due_date(ids, days)
        return {"count": len(ids), "days": days}

    def cards_reschedule(self, args: dict[str, Any]) -> dict[str, Any]:
        ids = self._card_ids(args)
        if args.get("minDays") is None or args.get("maxDays") is None:
            raise ValueError("minDays and maxDays are required")
        min_days = int(args.get("minDays"))
        max_days = int(args.get("maxDays"))
        if min_days < 0 or max_days < 0:
            raise ValueError("minDays/maxDays must be >= 0")
        if max_days < min_days:
            raise ValueError("maxDays must be >= minDays")
        if min_days == max_days:
            days = f"{min_days}!"
        else:
            days = f"{min_days}-{max_days}!"
        col = self._col_obj()
        col.sched.set_due_date(ids, days)
        return {
            "count": len(ids),
            "minDays": min_days,
            "maxDays": max_days,
            "days": days,
        }

    def cards_set_flag(self, args: dict[str, Any]) -> dict[str, Any]:
        ids = self._card_ids(args)
        raw_flag = args.get("flag")
        if raw_flag is None:
            raise ValueError("flag is required")
        try:
            flag = int(raw_flag)
        except Exception as exc:
            raise ValueError("flag must be an integer between 0 and 7") from exc
        if flag < 0 or flag > 7:
            raise ValueError("flag must be between 0 and 7")
        col = self._col_obj()
        changes = col.set_user_flag_for_cards(flag, ids)
        return {
            "count": int(getattr(changes, "count", len(ids))),
            "flag": flag,
        }

    def cards_forget(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        ids = self._card_ids(args)
        restore = bool(args.get("restorePosition", False))
        reset_counts = bool(args.get("resetCounts", False))
        col.sched.schedule_cards_as_new(
            ids,
            restore_position=restore,
            reset_counts=reset_counts,
        )
        return {
            "count": len(ids),
            "restorePosition": restore,
            "resetCounts": reset_counts,
        }

    def note_tags_add(self, args: dict[str, Any]) -> dict[str, Any]:
        tags = self._tag_list(args)
        note_ids = self._note_ids_from_args(args)
        col = self._col_obj()
        changes = col.tags.bulk_add(note_ids, " ".join(tags))
        return {
            "count": int(getattr(changes, "count", len(note_ids))),
            "noteIds": note_ids,
            "tags": tags,
        }

    def note_tags_remove(self, args: dict[str, Any]) -> dict[str, Any]:
        tags = self._tag_list(args)
        note_ids = self._note_ids_from_args(args)
        col = self._col_obj()
        changes = col.tags.bulk_remove(note_ids, " ".join(tags))
        return {
            "count": int(getattr(changes, "count", len(note_ids))),
            "noteIds": note_ids,
            "tags": tags,
        }

    def filtered_deck_rebuild(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        deck_id = self._deck_id(args)
        self._require_filtered_deck(col, deck_id)
        changes = col.sched.rebuild_filtered_deck(deck_id)
        return {"count": int(getattr(changes, "count", 0))}

    def filtered_deck_empty(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        deck_id = self._deck_id(args)
        self._require_filtered_deck(col, deck_id)
        col.sched.empty_filtered_deck(deck_id)
        return {"ok": True}

    def filtered_deck_order_labels(self) -> dict[str, Any]:
        col = self._col_obj()
        return {"labels": list(col.sched.filtered_deck_order_labels())}

    @staticmethod
    def _import_log_summary(log: Any) -> dict[str, Any]:
        return {
            "new": len(getattr(log, "new", [])),
            "updated": len(getattr(log, "updated", [])),
            "duplicate": len(getattr(log, "duplicate", [])),
            "conflicting": len(getattr(log, "conflicting", [])),
            "missingNotetype": len(getattr(log, "missing_notetype", [])),
            "missingDeck": len(getattr(log, "missing_deck", [])),
            "emptyFirstField": len(getattr(log, "empty_first_field", [])),
            "foundNotes": int(getattr(log, "found_notes", 0)),
        }

    @staticmethod
    def _update_condition_value(raw_value: Any) -> int:
        import anki.import_export_pb2 as import_export_pb2

        value = str(raw_value or "if_newer").strip().lower().replace("-", "_")
        mapping = {
            "if_newer": import_export_pb2.IMPORT_ANKI_PACKAGE_UPDATE_CONDITION_IF_NEWER,
            "always": import_export_pb2.IMPORT_ANKI_PACKAGE_UPDATE_CONDITION_ALWAYS,
            "never": import_export_pb2.IMPORT_ANKI_PACKAGE_UPDATE_CONDITION_NEVER,
        }
        if value not in mapping:
            raise ValueError("update condition must be if_newer, always, or never")
        return int(mapping[value])

    @staticmethod
    def _delimiter_value(raw_value: Any) -> Any:
        from anki.collection import Delimiter

        if raw_value is None:
            return None
        value = str(raw_value).strip().upper()
        if not value:
            return None
        if value not in Delimiter.keys():
            raise ValueError(
                "delimiter must be one of: TAB, PIPE, SEMICOLON, COLON, COMMA, SPACE"
            )
        return getattr(Delimiter, value)

    @staticmethod
    def _dupe_resolution_value(raw_value: Any) -> Any:
        from anki.collection import DupeResolution

        if raw_value is None:
            return None
        value = str(raw_value).strip().upper()
        if not value:
            return None
        if value not in DupeResolution.keys():
            raise ValueError(
                "dupeResolution must be one of: UPDATE, PRESERVE, DUPLICATE"
            )
        return getattr(DupeResolution, value)

    def import_file(self, args: dict[str, Any]) -> dict[str, Any]:
        path_raw = str(args.get("path", "")).strip()
        if not path_raw:
            raise ValueError("path is required")
        path = os.path.abspath(os.path.expanduser(path_raw))
        if not os.path.isfile(path):
            raise ValueError(f"Import file not found: {path}")
        col = self._col_obj()

        ext = Path(path).suffix.lower()
        if ext in {".apkg", ".colpkg", ".zip"}:
            from anki.collection import (
                ImportAnkiPackageOptions,
                ImportAnkiPackageRequest,
            )

            options = ImportAnkiPackageOptions(
                merge_notetypes=bool(args.get("mergeNotetypes", True)),
                update_notes=self._update_condition_value(args.get("updateNotes")),
                update_notetypes=self._update_condition_value(
                    args.get("updateNotetypes")
                ),
                with_scheduling=bool(args.get("withScheduling", True)),
                with_deck_configs=bool(args.get("withDeckConfigs", True)),
            )
            response = col.import_anki_package(
                ImportAnkiPackageRequest(package_path=path, options=options)
            )
            summary = self._import_log_summary(response.log)
            count = summary["new"] + summary["updated"]
            importer = "ImportAnkiPackageRequest"
        else:
            from anki.collection import ImportCsvRequest

            delimiter = self._delimiter_value(args.get("delimiter"))
            metadata = col.get_csv_metadata(path=path, delimiter=delimiter)
            if args.get("dupeResolution") is not None:
                metadata.dupe_resolution = self._dupe_resolution_value(
                    args.get("dupeResolution")
                )
            if args.get("isHTML") is not None:
                metadata.is_html = bool(args.get("isHTML"))
            if args.get("deck") or args.get("deckId"):
                metadata.deck_id = self._deck_id(args)
            global_tags = args.get("globalTags")
            if isinstance(global_tags, list):
                metadata.global_tags[:] = [str(tag) for tag in global_tags]

            response = col.import_csv(ImportCsvRequest(path=path, metadata=metadata))
            summary = self._import_log_summary(response.log)
            count = summary["new"] + summary["updated"]
            importer = "ImportCsvRequest"

        return {
            "path": path,
            "importer": importer,
            "count": int(count),
            "summary": summary,
        }

    def import_csv_metadata(self, args: dict[str, Any]) -> dict[str, Any]:
        path_raw = str(args.get("path", "")).strip()
        if not path_raw:
            raise ValueError("path is required")
        path = os.path.abspath(os.path.expanduser(path_raw))
        if not os.path.isfile(path):
            raise ValueError(f"CSV file not found: {path}")

        col = self._col_obj()
        delimiter = self._delimiter_value(args.get("delimiter"))
        metadata = col.get_csv_metadata(path=path, delimiter=delimiter)

        preview_rows: list[list[str]] = []
        for row in list(getattr(metadata, "preview", [])):
            if hasattr(row, "vals"):
                preview_rows.append([str(item) for item in list(row.vals)])
            elif isinstance(row, list):
                preview_rows.append([str(item) for item in row])
            else:
                preview_rows.append([str(row)])

        return {
            "path": path,
            "delimiter": int(getattr(metadata, "delimiter", 0)),
            "columnLabels": list(getattr(metadata, "column_labels", [])),
            "preview": preview_rows,
            "isHTML": bool(getattr(metadata, "is_html", False)),
            "tagsColumn": int(getattr(metadata, "tags_column", 0)),
        }

    @staticmethod
    def _resolve_export_format(path: str, args: dict[str, Any]) -> str:
        requested = str(args.get("format", "")).strip().lower()
        if requested:
            return requested
        ext = Path(path).suffix.lower()
        if ext == ".apkg":
            return "apkg"
        if ext == ".colpkg":
            return "colpkg"
        return "notes_txt"

    def _export_limit(
        self, export_format: str, args: dict[str, Any]
    ) -> int | None | Any:
        from anki.collection import DeckIdLimit

        deck_id: int | None = None
        if export_format != "colpkg":
            if args.get("deck") or args.get("deckId"):
                deck_id = self._deck_id(args)
            else:
                raise ValueError("deck or deckId is required for this export format")
        if deck_id is None:
            return None
        return DeckIdLimit(deck_id=deck_id)

    def _run_export(self, export_format: str, path: str, args: dict[str, Any]) -> int:
        col = self._col_obj()
        limit = self._export_limit(export_format, args)
        if export_format == "apkg":
            from anki.collection import ExportAnkiPackageOptions

            return int(
                col.export_anki_package(
                    out_path=path,
                    options=ExportAnkiPackageOptions(
                        with_scheduling=bool(args.get("withScheduling", False)),
                        with_deck_configs=bool(args.get("withDeckConfigs", False)),
                        with_media=bool(args.get("includeMedia", True)),
                        legacy=bool(args.get("legacy", False)),
                    ),
                    limit=limit,
                )
            )
        elif export_format == "colpkg":
            count = int(col.card_count())
            try:
                col.export_collection_package(
                    out_path=path,
                    include_media=bool(args.get("includeMedia", True)),
                    legacy=bool(args.get("legacy", False)),
                )
            finally:
                self._col = None
            return count
        elif export_format == "cards_txt":
            return int(
                col.export_card_csv(
                    out_path=path,
                    limit=limit,
                    with_html=bool(args.get("includeHTML", True)),
                )
            )
        elif export_format == "notes_txt":
            return int(
                col.export_note_csv(
                    out_path=path,
                    limit=limit,
                    with_html=bool(args.get("includeHTML", True)),
                    with_tags=bool(args.get("includeTags", True)),
                    with_deck=bool(args.get("includeDeck", True)),
                    with_notetype=bool(args.get("includeNotetype", True)),
                    with_guid=bool(args.get("includeGuid", False)),
                )
            )
        else:
            raise ValueError(
                "Unsupported export format. Use apkg, colpkg, cards_txt, or notes_txt"
            )

    def export_file(self, args: dict[str, Any]) -> dict[str, Any]:
        path_raw = str(args.get("path", "")).strip()
        if not path_raw:
            raise ValueError("path is required")
        path = os.path.abspath(os.path.expanduser(path_raw))
        export_format = self._resolve_export_format(path, args)

        parent = os.path.dirname(path)
        if parent:
            os.makedirs(parent, exist_ok=True)

        deck_id = None
        if export_format != "colpkg":
            if not (args.get("deck") or args.get("deckId")):
                raise ValueError("deck or deckId is required for this export format")
            deck_id = self._deck_id(args)
        count = self._run_export(export_format, path, args)
        return {
            "path": path,
            "format": export_format,
            "deckId": deck_id,
            "count": int(count),
        }

    def _export_worker(self, job_id: str, args: dict[str, Any]) -> None:
        with self._export_lock:
            job = self._export_jobs[job_id]
            job["state"] = "running"
            job["startedAt"] = time.time()

        try:
            result = self.export_file(args)
            with self._export_lock:
                job = self._export_jobs[job_id]
                job["state"] = "completed"
                job["finishedAt"] = time.time()
                job["result"] = result
                job["error"] = None
        except Exception:
            with self._export_lock:
                job = self._export_jobs[job_id]
                job["state"] = "failed"
                job["finishedAt"] = time.time()
                job["result"] = None
                job["error"] = traceback.format_exc()

    def export_start(self, args: dict[str, Any]) -> dict[str, Any]:
        if self._has_running_sync():
            raise RuntimeError("Sync in progress; retry after it completes")

        with self._export_lock:
            for existing_id, existing in self._export_jobs.items():
                if existing["state"] in {"queued", "running"}:
                    return {
                        "jobId": existing_id,
                        "state": existing["state"],
                        "alreadyRunning": True,
                    }

            job_id = str(uuid.uuid4())
            self._export_jobs[job_id] = {
                "state": "queued",
                "createdAt": time.time(),
                "startedAt": None,
                "finishedAt": None,
                "result": None,
                "error": None,
            }

        worker = threading.Thread(
            target=self._export_worker,
            args=(job_id, dict(args)),
            daemon=True,
        )
        worker.start()
        return {"jobId": job_id, "state": "queued", "alreadyRunning": False}

    def export_poll(self, args: dict[str, Any]) -> dict[str, Any]:
        job_id = str(args.get("jobId", "")).strip()
        if not job_id:
            raise ValueError("jobId is required")
        with self._export_lock:
            job = self._export_jobs.get(job_id)
            if job is None:
                raise ValueError(f"Unknown export job: {job_id}")
            return {
                "jobId": job_id,
                "state": job["state"],
                "createdAt": job["createdAt"],
                "startedAt": job["startedAt"],
                "finishedAt": job["finishedAt"],
                "result": job["result"],
                "error": job["error"],
            }

    def _deck_id(self, args: dict[str, Any]) -> int:
        col = self._col_obj()
        raw_deck_id = args.get("deckId")
        if raw_deck_id is not None:
            deck_id = int(raw_deck_id)
            if deck_id <= 0:
                raise ValueError("deckId must be positive")
            return deck_id

        deck_name = str(args.get("deck", "")).strip()
        if not deck_name:
            raise ValueError("deckId or deck is required")
        deck = col.decks.by_name(deck_name)
        if not deck:
            changes = col.decks.add_normal_deck_with_name(deck_name)
            return int(changes.id)
        return int(deck["id"])

    @staticmethod
    def _require_filtered_deck(col: Any, deck_id: int) -> None:
        if not col.decks.is_filtered(deck_id):
            raise ValueError("Deck is not a filtered deck")

    def browser_search(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        query = str(args.get("query", "")).strip() or ""
        offset = int(args.get("offset", 0))
        limit = int(args.get("limit", 200))
        card_ids = list(col.find_cards(query))
        sliced = card_ids[offset : offset + limit]
        rows: list[dict[str, Any]] = []
        deck_names: dict[int, str] = {}
        note_fronts: dict[int, str] = {}
        for cid in sliced:
            card = col.get_card(cid)
            nid = int(card.nid)
            front = note_fronts.get(nid)
            if front is None:
                note = card.note()
                keys = list(note.keys())
                front = note[keys[0]] if keys else ""
                note_fronts[nid] = front
            did = int(card.did)
            deck_name = deck_names.get(did)
            if deck_name is None:
                deck_name = col.decks.name(did)
                deck_names[did] = deck_name
            rows.append(
                {
                    "cardId": int(card.id),
                    "noteId": nid,
                    "deck": deck_name,
                    "front": front,
                    "queue": int(card.queue),
                    "due": int(card.due),
                    "lapses": int(card.lapses),
                    "ivl": int(card.ivl),
                    "factor": int(card.factor),
                    "reps": int(card.reps),
                }
            )
        return {"total": len(card_ids), "rows": rows}

    def browser_card(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        card_id = int(args.get("cardId"))
        card = col.get_card(card_id)
        note = card.note()
        fields = {name: note[name] for name in note.keys()}
        card_type, cloze_index = self._study_card_type_info(card)
        note_type_name = self._card_note_type_name(card)
        front = card.question()
        back = card.answer()
        typed_required, typed_prompt, typed_expected = self._study_typed_answer_info(
            card_type,
            cloze_index,
            front,
            back,
        )
        question_audio = self._av_filenames(card.question_av_tags())
        answer_audio = self._av_filenames(card.answer_av_tags())
        return {
            "cardId": int(card.id),
            "noteId": int(note.id),
            "deck": col.decks.name(card.did),
            "queue": int(card.queue),
            "cardType": card_type,
            "clozeIndex": cloze_index,
            "noteType": note_type_name,
            "typedAnswerRequired": typed_required,
            "typedAnswerPrompt": typed_prompt,
            "typedAnswerExpected": typed_expected,
            "flag": self._card_user_flag(card),
            "marked": self._card_marked(card),
            "leech": self._card_leech(card),
            "fields": fields,
            "tags": list(note.tags),
            "front": front,
            "back": back,
            "questionAudio": question_audio,
            "answerAudio": answer_audio,
            "replayQuestionAudioOnAnswer": bool(
                card.replay_question_audio_on_answer_side()
            ),
        }

    @staticmethod
    def _optional_tags(args: dict[str, Any]) -> list[str] | None:
        raw_tags = args.get("tags")
        if raw_tags is None:
            return None
        if not isinstance(raw_tags, list):
            raise ValueError("tags must be a list of strings")
        if not all(isinstance(tag, str) for tag in raw_tags):
            raise ValueError("tags must be a list of strings")
        return [tag.strip() for tag in raw_tags if tag.strip()]

    @staticmethod
    def _note_type_spec_from_args(args: dict[str, Any]) -> dict[str, Any] | None:
        raw = args.get("spec")
        if raw is None:
            raw = (
                args.get("noteTypeSpec")
                or args.get("notetypeSpec")
                or args.get("note_type_spec")
            )
        if isinstance(raw, dict):
            return raw
        return None

    @staticmethod
    def _model_field_names(model: Any) -> list[str]:
        if not isinstance(model, dict):
            return []
        rows = model.get("flds")
        if not isinstance(rows, list):
            return []
        result: list[str] = []
        for row in rows:
            if isinstance(row, dict):
                name = str(row.get("name") or "").strip()
                if name:
                    result.append(name)
        return result

    @staticmethod
    def _model_templates(model: Any) -> list[dict[str, Any]]:
        if not isinstance(model, dict):
            return []
        rows = model.get("tmpls")
        if not isinstance(rows, list):
            return []
        result: list[dict[str, Any]] = []
        for row in rows:
            if isinstance(row, dict):
                result.append(row)
        return result

    @staticmethod
    def _models_new_note_type(models: Any, name: str) -> dict[str, Any]:
        for method_name in ("new", "new_notetype", "newNotetype"):
            method = getattr(models, method_name, None)
            if callable(method):
                candidate = method(name)
                if isinstance(candidate, dict):
                    return candidate
        return {"name": name, "flds": [], "tmpls": [], "css": "", "type": 0}

    @staticmethod
    def _models_new_field(models: Any, name: str) -> dict[str, Any]:
        for method_name in ("new_field", "newField"):
            method = getattr(models, method_name, None)
            if callable(method):
                candidate = method(name)
                if isinstance(candidate, dict):
                    return candidate
        return {"name": name}

    @staticmethod
    def _models_add_field(
        models: Any, model: dict[str, Any], field: dict[str, Any]
    ) -> None:
        for method_name in ("add_field", "addField"):
            method = getattr(models, method_name, None)
            if callable(method):
                method(model, field)
                return
        model.setdefault("flds", []).append(field)

    @staticmethod
    def _models_new_template(models: Any, name: str) -> dict[str, Any]:
        for method_name in ("new_template", "newTemplate"):
            method = getattr(models, method_name, None)
            if callable(method):
                candidate = method(name)
                if isinstance(candidate, dict):
                    return candidate
        return {"name": name, "qfmt": "", "afmt": ""}

    @staticmethod
    def _models_add_template(
        models: Any, model: dict[str, Any], template: dict[str, Any]
    ) -> None:
        for method_name in ("add_template", "addTemplate"):
            method = getattr(models, method_name, None)
            if callable(method):
                method(model, template)
                return
        model.setdefault("tmpls", []).append(template)

    @staticmethod
    def _models_commit_note_type(
        models: Any, model: dict[str, Any], created: bool
    ) -> None:
        if created:
            for method_name in ("add", "add_notetype", "addNotetype"):
                method = getattr(models, method_name, None)
                if callable(method):
                    method(model)
                    return
        for method_name in ("save", "update_dict", "save_dict", "update"):
            method = getattr(models, method_name, None)
            if callable(method):
                method(model)
                return

    def note_type_set_kind(self, args: dict[str, Any]) -> dict[str, Any]:
        """Set model type (0=basic, 1=cloze, 2=io) for a note type by name."""
        name = str(args.get("name", "")).strip()
        kind = int(args.get("kind", 1))
        if not name:
            raise ValueError("name is required")
        col = self._col_obj()
        model = col.models.by_name(name)
        if not model:
            raise ValueError(f"Note type not found: {name}")
        old_kind = model.get("type", -1)
        model["type"] = kind
        from anki.utils import to_json_bytes
        col._backend.add_or_update_notetype(
            json=to_json_bytes(model),
            preserve_usn_and_mtime=False,
            skip_checks=True,
        )
        return {"name": name, "oldKind": old_kind, "newKind": kind}

    def note_type_ensure(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        spec = self._note_type_spec_from_args(args)
        if not isinstance(spec, dict):
            raise ValueError("spec (or noteTypeSpec) must be an object")

        update_templates = bool(args.get("updateTemplates", True))
        update_css = bool(args.get("updateCss", True))

        note_type_name = str(
            spec.get("name") or spec.get("noteType") or spec.get("notetype") or ""
        ).strip()
        if not note_type_name:
            raise ValueError("note type spec requires non-empty 'name'")

        raw_fields = spec.get("fields")
        if not isinstance(raw_fields, list) or not raw_fields:
            raise ValueError("note type spec requires non-empty 'fields' list")
        fields: list[str] = []
        for raw_field in raw_fields:
            field_name = str(raw_field or "").strip()
            if field_name:
                fields.append(field_name)
        if not fields:
            raise ValueError("note type spec requires at least one valid field name")

        model_type_raw = (
            str(
                spec.get("type")
                or spec.get("modelType")
                or spec.get("model_type")
                or ""
            )
            .strip()
            .lower()
        )
        model_type = (
            self.MODEL_CLOZE if model_type_raw in {"cloze", "1", "model_cloze"} else 0
        )

        raw_templates = spec.get("templates")
        templates: list[dict[str, str]] = []
        if isinstance(raw_templates, list):
            for row in raw_templates:
                if not isinstance(row, dict):
                    continue
                name = str(row.get("name") or "").strip()
                qfmt = str(row.get("qfmt") or "")
                afmt = str(row.get("afmt") or "")
                if not name:
                    continue
                templates.append({"name": name, "qfmt": qfmt, "afmt": afmt})
        if not templates:
            templates.append(
                {
                    "name": "Card 1",
                    "qfmt": "{{Front}}",
                    "afmt": "{{FrontSide}}<hr id=answer>{{Back}}",
                }
            )

        css = str(spec.get("css") or "")

        cache_basis = {
            "spec": spec,
            "updateTemplates": update_templates,
            "updateCss": update_css,
        }
        try:
            cache_key = json.dumps(cache_basis, ensure_ascii=False, sort_keys=True)
        except Exception:
            cache_key = ""

        models = col.models
        existing = models.by_name(note_type_name)
        if cache_key and cache_key in self._note_type_spec_cache and existing:
            return {
                "name": note_type_name,
                "created": False,
                "updated": False,
                "fieldCount": len(self._model_field_names(existing)),
                "templateCount": len(self._model_templates(existing)),
            }

        model = existing
        created = False
        if not isinstance(model, dict):
            model = self._models_new_note_type(models, note_type_name)
            created = True

        updated = False
        if str(model.get("name") or "") != note_type_name:
            model["name"] = note_type_name
            updated = True

        if model_type_raw:
            if int(model.get("type", -1)) != model_type:
                model["type"] = model_type
                updated = True

        known_fields = set(self._model_field_names(model))
        for field_name in fields:
            if field_name not in known_fields:
                field_obj = self._models_new_field(models, field_name)
                if str(field_obj.get("name") or "").strip() != field_name:
                    field_obj["name"] = field_name
                self._models_add_field(models, model, field_obj)
                known_fields.add(field_name)
                updated = True

        template_rows = self._model_templates(model)
        template_by_name = {
            str(row.get("name") or "").strip(): row
            for row in template_rows
            if isinstance(row, dict)
        }
        for template in templates:
            template_name = template["name"]
            row = template_by_name.get(template_name)
            if row is None:
                row = self._models_new_template(models, template_name)
                row["name"] = template_name
                row["qfmt"] = template["qfmt"]
                row["afmt"] = template["afmt"]
                self._models_add_template(models, model, row)
                template_by_name[template_name] = row
                updated = True
            elif update_templates:
                if str(row.get("qfmt") or "") != template["qfmt"]:
                    row["qfmt"] = template["qfmt"]
                    updated = True
                if str(row.get("afmt") or "") != template["afmt"]:
                    row["afmt"] = template["afmt"]
                    updated = True

        if update_css and css and str(model.get("css") or "") != css:
            model["css"] = css
            updated = True

        if created or updated:
            self._models_commit_note_type(models, model, created)

        if cache_key:
            self._note_type_spec_cache.add(cache_key)

        refreshed = models.by_name(note_type_name)
        if isinstance(refreshed, dict):
            model = refreshed

        return {
            "name": note_type_name,
            "created": created,
            "updated": bool(created or updated),
            "fieldCount": len(self._model_field_names(model)),
            "templateCount": len(self._model_templates(model)),
        }

    def note_types_list(self) -> list[str]:
        """Every note type name, for AnkiConnect's `modelNames`.

        `col.models.all_names()` is deprecated in favour of
        `all_names_and_ids()` (the bundled anki package prints "all_names
        is deprecated: please use 'all_names_and_ids'" on every call), so
        this uses that and keeps only the name, matching
        `col.decks.all_names_and_ids` already used elsewhere in this file.
        """
        col = self._col_obj()
        return [row.name for row in col.models.all_names_and_ids()]

    def note_type_fields(self, args: dict[str, Any]) -> list[str]:
        """Field names of one note type, in order, for `modelFieldNames`."""
        name = str(args.get("modelName") or args.get("name") or "").strip()
        if not name:
            raise ValueError("modelName is required")
        col = self._col_obj()
        model = col.models.by_name(name)
        if not model:
            raise ValueError(f"Note type not found: {name}")
        return self._model_field_names(model)

    def note_create(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        deck_id = self._deck_id(args)
        fields = args.get("fields")
        if not isinstance(fields, dict) or not fields:
            raise ValueError("fields must be a non-empty object")

        note_type_name = str(
            args.get("noteType") or args.get("notetype") or args.get("model") or ""
        ).strip()
        note_type_spec = self._note_type_spec_from_args(args)
        if isinstance(note_type_spec, dict):
            ensured = self.note_type_ensure(
                {
                    "spec": note_type_spec,
                    "updateTemplates": False,
                    "updateCss": False,
                }
            )
            if not note_type_name:
                note_type_name = str(ensured.get("name") or "").strip()
        if note_type_name:
            model = col.models.by_name(note_type_name)
            if not model:
                raise ValueError(f"Note type not found: {note_type_name}")
        else:
            model = col.models.current()
            if not model:
                raise ValueError("No current note type available")

        note = col.new_note(model)
        available_fields = {str(name) for name in note.keys()}

        normalized_fields: dict[str, str] = {}
        for key, value in fields.items():
            field_name = str(key).strip()
            if not field_name:
                raise ValueError("field names must be non-empty strings")
            normalized_fields[field_name] = "" if value is None else str(value)

        unknown_fields = [
            field_name
            for field_name in normalized_fields.keys()
            if field_name not in available_fields
        ]
        if unknown_fields:
            joined = ", ".join(sorted(unknown_fields))
            raise ValueError(f"Unknown fields for note type: {joined}")

        for key, value in normalized_fields.items():
            note[key] = value

        tags = self._optional_tags(args)
        if tags is not None:
            note.tags = tags

        created = col.add_note(note, deck_id)
        note_id = int(getattr(note, "id", 0) or 0)
        card_ids: list[int] = []
        try:
            card_ids = [int(card.id) for card in note.cards()]
        except Exception:
            if note_id > 0:
                try:
                    card_ids = [int(cid) for cid in col.find_cards(f"nid:{note_id}")]
                except Exception:
                    card_ids = []

        if isinstance(created, (int, float)):
            cards_created = int(created)
        else:
            cards_created = int(getattr(created, "count", len(card_ids)))

        model_name = ""
        if isinstance(model, dict):
            model_name = str(model.get("name") or "")

        return {
            "noteId": note_id,
            "deckId": deck_id,
            "noteType": model_name,
            "cardIds": card_ids,
            "cardsCreated": cards_created,
        }

    def notes_create_batch(self, args: dict[str, Any]) -> dict[str, Any]:
        notes = args.get("notes")
        if not isinstance(notes, list) or not notes:
            raise ValueError("notes must be a non-empty list")

        continue_on_error = bool(args.get("continueOnError", False))
        results: list[dict[str, Any]] = []
        errors: list[dict[str, Any]] = []

        for index, note_args in enumerate(notes):
            if not isinstance(note_args, dict):
                message = "note spec must be an object"
                if continue_on_error:
                    errors.append({"index": index, "error": message})
                    continue
                raise ValueError(f"notes[{index}] {message}")
            try:
                created = self.note_create(note_args)
                results.append({"index": index, "result": created})
            except Exception as exc:
                if continue_on_error:
                    errors.append({"index": index, "error": str(exc)})
                    continue
                raise

        return {
            "count": len(results),
            "failed": len(errors),
            "results": results,
            "errors": errors,
        }

    def notes_update_batch(self, args: dict[str, Any]) -> dict[str, Any]:
        notes = args.get("notes")
        if not isinstance(notes, list) or not notes:
            raise ValueError("notes must be a non-empty list")

        continue_on_error = bool(args.get("continueOnError", False))
        results: list[dict[str, Any]] = []
        errors: list[dict[str, Any]] = []

        for index, note_args in enumerate(notes):
            if not isinstance(note_args, dict):
                message = "note spec must be an object"
                if continue_on_error:
                    errors.append({"index": index, "error": message})
                    continue
                raise ValueError(f"notes[{index}] {message}")
            try:
                updated = self.note_update(note_args)
                if updated:
                    note_id = int(note_args.get("noteId"))
                    results.append({"index": index, "noteId": note_id, "updated": True})
            except Exception as exc:
                if continue_on_error:
                    errors.append({"index": index, "error": str(exc)})
                    continue
                raise

        return {
            "count": len(results),
            "failed": len(errors),
            "results": results,
            "errors": errors,
        }

    def note_update(self, args: dict[str, Any]) -> bool:
        col = self._col_obj()
        note_id = int(args.get("noteId"))
        note = col.get_note(note_id)
        fields = args.get("fields") or {}
        if not isinstance(fields, dict):
            raise ValueError("fields must be an object")
        for key, value in fields.items():
            note[str(key)] = str(value)
        tags = args.get("tags")
        if tags is not None:
            if not isinstance(tags, list):
                raise ValueError("tags must be a list of strings")
            if not all(isinstance(tag, str) for tag in tags):
                raise ValueError("tags must be a list of strings")
            note.tags = [str(tag) for tag in tags]
        col.update_note(note)
        return True

    def notes_info(self, args: dict[str, Any]) -> list[dict[str, Any]]:
        """Fields, tags, and cards for the requested note ids, for `notesInfo`.

        Ported from FooSoft/anki-connect@1f7fc80 plugin/__init__.py
        `notesInfo`: a requested id that does not exist answers `{}` at
        that position rather than being skipped, so the reply still lines
        up positionally with the ids that were asked for -- skipping it
        would shift every id after it out of position instead.
        """
        raw_ids = args.get("notes")
        if not isinstance(raw_ids, list):
            raise ValueError("notes must be a list of note ids")
        col = self._col_obj()
        rows: list[dict[str, Any]] = []
        for raw_id in raw_ids:
            try:
                note_id = int(raw_id)
            except (TypeError, ValueError):
                rows.append({})
                continue
            try:
                note = col.get_note(note_id)
            except Exception:
                rows.append({})
                continue
            model = note.note_type() if hasattr(note, "note_type") else None
            model_name = str(model.get("name") or "") if isinstance(model, dict) else ""
            keys = list(note.keys())
            fields = {
                field_name: {"value": note[field_name], "order": order}
                for order, field_name in enumerate(keys)
            }
            try:
                card_ids = [int(card.id) for card in note.cards()]
            except Exception:
                card_ids = []
            rows.append(
                {
                    "noteId": note_id,
                    "modelName": model_name,
                    "tags": list(note.tags),
                    "fields": fields,
                    "cards": card_ids,
                }
            )
        return rows

    @staticmethod
    def _note_first_field_value(note: Any) -> str:
        keys = list(note.keys())
        return str(note[keys[0]]) if keys else ""

    def _note_duplicate_or_empty(
        self, col: Any, note: Any, deck: Any, options: dict[str, Any]
    ) -> int:
        """Return 0 (fine), 1 (empty), or 2 (duplicate).

        Ported from `FooSoft/anki-connect@1f7fc80` `plugin/__init__.py`,
        `isNoteDuplicateOrEmptyInScope` -- read directly for this port (see
        docs/specs/2026-09-15-connect-yomitan-design.md). The default scope
        (no `duplicateScope` of `"deck"`, no `checkAllModels`) delegates to
        the note's own `dupeOrEmpty` the same way upstream does; every other
        scope reproduces upstream's manual checksum query by hand, because
        pylib exposes no higher-level call for a deck- or all-model-scoped
        check.
        """
        scope_options = options.get("duplicateScopeOptions")
        scope_options = scope_options if isinstance(scope_options, dict) else {}
        duplicate_scope = options.get("duplicateScope")
        check_all_models = bool(scope_options.get("checkAllModels"))
        check_children = bool(scope_options.get("checkChildren"))
        scope_deck_name = scope_options.get("deckName")

        if duplicate_scope != "deck" and not check_all_models:
            checker = (
                getattr(note, "dupeOrEmpty", None)
                or getattr(note, "duplicate_or_empty", None)
                or getattr(note, "fields_check", None)
            )
            if callable(checker):
                return int(checker() or 0)
            return 0

        value = self._note_first_field_value(note)
        if not value.strip():
            return 1
        if field_checksum is None:
            raise RuntimeError(
                "anki.utils.field_checksum is not available in this environment"
            )
        csum = field_checksum(value)

        dids: dict[int, bool] | None = None
        if duplicate_scope == "deck":
            did = int(deck["id"]) if isinstance(deck, dict) else int(deck)
            if scope_deck_name is not None:
                deck2 = col.decks.by_name(scope_deck_name)
                if not deck2:
                    # Named scope deck does not exist: cannot be a duplicate.
                    return 0
                did = int(deck2["id"])
            dids = {did: True}
            if check_children:
                for _name, child_id in col.decks.children(did):
                    dids[int(child_id)] = True

        query = "select id from notes where csum=?"
        query_args: list[Any] = [csum]
        note_id = int(getattr(note, "id", 0) or 0)
        if note_id:
            query += " and id!=?"
            query_args.append(note_id)
        if not check_all_models:
            query += " and mid=?"
            query_args.append(getattr(note, "mid", None))

        for existing_note_id in col.db.list(query, *query_args):
            if dids is None:
                return 2
            for card_deck_id in col.db.list(
                "select did from cards where nid=?", existing_note_id
            ):
                if int(card_deck_id) in dids:
                    return 2
        return 0

    def _note_can_add_one(self, col: Any, note_args: Any) -> dict[str, Any]:
        if not isinstance(note_args, dict):
            return {"canAdd": False, "error": "note must be an object"}

        model_name = str(note_args.get("modelName") or "").strip()
        model = col.models.by_name(model_name) if model_name else None
        if not isinstance(model, dict):
            return {"canAdd": False, "error": f"model was not found: {model_name}"}

        deck_name = str(note_args.get("deckName") or "").strip()
        deck = col.decks.by_name(deck_name) if deck_name else None
        if not isinstance(deck, dict):
            return {"canAdd": False, "error": f"deck was not found: {deck_name}"}

        note = col.new_note(model)
        raw_fields = note_args.get("fields")
        if isinstance(raw_fields, dict):
            lower_map = {str(name).lower(): name for name in note.keys()}
            for key, value in raw_fields.items():
                target = lower_map.get(str(key).lower())
                if target is not None:
                    note[target] = "" if value is None else str(value)

        options = note_args.get("options")
        options = options if isinstance(options, dict) else {}

        state = self._note_duplicate_or_empty(col, note, deck, options)
        if state == 1:
            return {"canAdd": False, "error": "cannot create note because it is empty"}
        if state == 2:
            if bool(options.get("allowDuplicate")):
                return {"canAdd": True, "error": None}
            return {
                "canAdd": False,
                "error": "cannot create note because it is a duplicate",
            }
        if state == 0:
            return {"canAdd": True, "error": None}
        # Ported from FooSoft/anki-connect@1f7fc80 plugin/__init__.py
        # createNote's final `else` branch. A real Cloze note type's own
        # dupeOrEmpty() answers 3, not 0/1/2, when no field holds a
        # {{cN::...}} marker (confirmed against the bundled anki package
        # directly); upstream raises this same message for any state past
        # the three it names above.
        return {"canAdd": False, "error": "cannot create note for unknown reason"}

    def notes_can_add(self, args: dict[str, Any]) -> list[dict[str, Any]]:
        """`{canAdd, error}` per note, serving both `canAddNotes` and
        `canAddNotesWithErrorDetail` from one duplicate-check implementation.

        Never lets one malformed or erroring note abort the batch: AnkiConnect's
        own `canAddNotes` catches every exception per note, and a caller
        checking N notes before adding them needs an answer for all N.
        """
        notes = args.get("notes")
        if not isinstance(notes, list):
            raise ValueError("notes must be a list of note objects")
        if not notes:
            # AnkiConnect's own canAddNotes has no special case for an
            # empty list -- `for note in notes: ...` just answers [].
            return []
        col = self._col_obj()
        results: list[dict[str, Any]] = []
        for note_args in notes:
            try:
                results.append(self._note_can_add_one(col, note_args))
            except Exception as exc:
                results.append({"canAdd": False, "error": str(exc)})
        return results

    def notes_delete(self, args: dict[str, Any]) -> dict[str, Any]:
        note_ids = args.get("noteIds", [])
        if not note_ids:
            raise ValueError("noteIds list is required")
        col = self._col_obj()
        col.remove_notes(note_ids)
        return {"deleted": len(note_ids)}

    def media_import(self, args: dict[str, Any]) -> dict[str, Any]:
        path_raw = str(args.get("path", "")).strip()
        if not path_raw:
            raise ValueError("path is required")
        path = os.path.abspath(os.path.expanduser(path_raw))
        if not os.path.isfile(path):
            raise ValueError(f"Media file not found: {path}")

        col = self._col_obj()
        filename = str(col.media.add_file(path))
        mime_type, _ = mimetypes.guess_type(filename)
        return {
            "filename": filename,
            "path": path,
            "mimeType": mime_type or "",
        }

    def media_export(self, args: dict[str, Any]) -> dict[str, Any]:
        filename = str(args.get("filename", "")).strip()
        if not filename:
            raise ValueError("filename is required")
        if os.path.basename(filename) != filename:
            raise ValueError("filename must not include path separators")

        output_dir_raw = str(args.get("outputDir", "")).strip()
        if not output_dir_raw:
            raise ValueError("outputDir is required")
        output_dir = os.path.abspath(os.path.expanduser(output_dir_raw))
        os.makedirs(output_dir, exist_ok=True)

        overwrite = bool(args.get("overwrite", False))
        col = self._col_obj()
        media_dir = Path(str(col.media.dir()))
        source = media_dir / filename
        if not source.exists() or not source.is_file():
            raise ValueError(f"Media not found in collection: {filename}")

        destination = Path(output_dir) / filename
        copied = True
        if destination.exists() and not overwrite:
            copied = False
        else:
            shutil.copy2(source, destination)

        mime_type, _ = mimetypes.guess_type(str(destination))
        return {
            "filename": filename,
            "source": str(source),
            "path": str(destination),
            "copied": copied,
            "mimeType": mime_type or "",
        }

    def media_write_batch(self, args: dict[str, Any]) -> dict[str, Any]:
        files = args.get("files", [])
        if not files:
            raise ValueError("files list is required and must not be empty")

        col = self._col_obj()
        written = 0

        for entry in files:
            name = str(entry.get("name", "")).strip()
            data = str(entry.get("data", ""))
            if not name:
                raise ValueError("each file entry requires a 'name'")
            if os.path.basename(name) != name:
                raise ValueError(f"filename must not include path separators: {name}")
            col.media.write_data(name, data.encode("utf-8"))
            written += 1

        return {"written": written}

    def media_write_file(self, args: dict[str, Any]) -> dict[str, Any]:
        """Write one media file, for AnkiConnect's `storeMediaFile`.

        Separate from `media_write_batch` rather than an extra mode of it:
        that RPC's contract (many files, always UTF-8 text, `{"written":
        count}`) is what `lisp/emacs-anki-image-occlusion.el` already
        depends on and must not change. `storeMediaFile` needs the actual
        filename Anki wrote back (it renames on a content collision) and,
        for Yomitan, base64-decoded bytes rather than text.
        """
        name = str(args.get("name", "")).strip()
        if not name:
            raise ValueError("name is required")
        if os.path.basename(name) != name or "\x00" in name:
            raise ValueError(f"filename must not include path separators: {name}")
        if name in (".", ".."):
            # Neither carries a path separator, so the check above lets
            # both through; `.` would name the media directory itself and
            # `..` its parent, and `deleteExisting`'s default
            # `col.media.trash_files([name])` would then act on one of
            # those instead of a file inside the media directory.
            raise ValueError(f"filename must not be . or ..: {name}")

        data = args.get("data")
        # Ported from FooSoft/anki-connect@1f7fc80 storeMediaFile:
        # `if not (data or path or url): raise ...` treats an empty
        # string the same as a missing field, not as zero bytes to write.
        if not data:
            raise ValueError("data is required")
        encoding = str(args.get("encoding") or "utf8").strip().lower()
        if encoding in ("base64", "b64"):
            try:
                # No `validate=True`: upstream calls plain
                # base64.b64decode(data), whose default (validate=False)
                # discards a character outside the base64 alphabet --
                # including a newline from output wrapped at a fixed
                # width, a common encoder default -- rather than
                # rejecting the whole payload for carrying one.
                payload = base64.b64decode(str(data))
            except Exception as exc:
                raise ValueError(f"data is not valid base64: {exc}") from exc
        elif encoding in ("utf8", "utf-8"):
            payload = str(data).encode("utf-8")
        else:
            raise ValueError(f"unsupported encoding: {encoding}")

        col = self._col_obj()
        # Ported from FooSoft/anki-connect@1f7fc80 storeMediaFile:
        # deleteExisting=True is the default, and it deletes any existing
        # file under this name first so the new content reuses the same
        # name -- without it, a name already in use gets Anki's own
        # renamed variant on a content collision instead.
        if args.get("deleteExisting", True):
            col.media.trash_files([name])
        written_name = col.media.write_data(name, payload)
        return {"filename": str(written_name) if written_name else name}

    def plugins_list(self) -> dict[str, Any]:
        collection_dir = Path(self.collection_path).parent
        addons_root = collection_dir / "addons21"
        rows: list[dict[str, Any]] = []
        if addons_root.exists():
            for item in sorted(addons_root.iterdir()):
                if item.is_dir():
                    rows.append({"name": item.name, "path": str(item)})
        return {"addonsPath": str(addons_root), "rows": rows}

    @staticmethod
    def _redact_secrets(text: str, secrets: tuple[str, ...]) -> str:
        if not text:
            return text
        redacted = text
        for secret in secrets:
            if secret:
                redacted = redacted.replace(secret, "[REDACTED]")
        return redacted

    def sync_login(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        email = str(args.get("email", ""))
        password = str(args.get("password", ""))
        endpoint = args.get("endpoint")
        self._sync_auth = col.sync_login(email, password, endpoint)
        raw = _msg_to_dict(self._sync_auth)
        if isinstance(raw, dict):
            hkey = raw.get("hkey")
            result = {k: v for k, v in raw.items() if k != "hkey"}
            result["authenticated"] = bool(hkey)
            return result
        return {"authenticated": bool(getattr(self._sync_auth, "hkey", None))}

    def _sync_operation(
        self,
        email: str,
        password: str,
        endpoint: Any,
        full_sync_mode: str,
    ) -> dict[str, Any]:
        col = self._col_obj()

        auth = self._sync_auth
        if email and password:
            auth = col.sync_login(email, password, endpoint)
            self._sync_auth = auth
        elif auth is None:
            raise RuntimeError(
                "No sync credentials. Provide email/password or call sync_login first."
            )

        status_before = _msg_to_dict(col.sync_status(auth))
        status_endpoint = status_before.get("new_endpoint")
        if status_endpoint:
            try:
                auth.endpoint = str(status_endpoint)
            except Exception:
                pass

        output = _msg_to_dict(col.sync_collection(auth, False))
        output_endpoint = output.get("new_endpoint")
        if output_endpoint:
            try:
                auth.endpoint = str(output_endpoint)
            except Exception:
                pass
        required = str(output.get("required", ""))
        full_sync_applied = False
        full_sync_mode_used: str | None = None
        full_sync_server_usn = output.get("server_media_usn")

        if required in {"FULL_DOWNLOAD", "FULL_UPLOAD", "FULL_SYNC"}:
            resolved_mode = full_sync_mode
            if resolved_mode == "auto":
                if required == "FULL_DOWNLOAD":
                    resolved_mode = "download"
                elif required == "FULL_UPLOAD":
                    resolved_mode = "upload"
                else:
                    raise RuntimeError(
                        "Full sync conflict requires explicit mode. Set full_sync_mode to upload or download."
                    )

            if resolved_mode not in {"download", "upload"}:
                raise RuntimeError(
                    f"Full sync required ({required}). Set full_sync_mode to download/upload/auto."
                )

            retry_errors: list[str] = []

            def run_full_sync(target_usn: int | None) -> None:
                col.close_for_full_sync()
                try:
                    col.full_upload_or_download(
                        auth=auth,
                        server_usn=target_usn,
                        upload=(resolved_mode == "upload"),
                    )
                finally:
                    col.reopen(after_full_sync=True)

            primary_usn = (
                int(full_sync_server_usn) if full_sync_server_usn is not None else None
            )

            try:
                run_full_sync(primary_usn)
            except Exception as exc:
                retry_errors.append(str(exc))
                if "missing original size" not in str(exc):
                    raise

                if output_endpoint and email and password:
                    auth = col.sync_login(email, password, str(output_endpoint))
                elif output_endpoint:
                    try:
                        auth.endpoint = str(output_endpoint)
                    except Exception:
                        pass

                run_full_sync(None)

            full_sync_applied = True
            full_sync_mode_used = resolved_mode
            output["full_sync_status_after"] = _msg_to_dict(col.sync_status(auth))
            if retry_errors:
                output["full_sync_retry_errors"] = retry_errors

        self._sync_auth = auth

        col.sync_media(auth)
        status_after = _msg_to_dict(col.sync_status(auth))
        media_status = _msg_to_dict(col.media_sync_status())
        return {
            "statusBefore": status_before,
            "syncOutput": output,
            "statusAfter": status_after,
            "mediaStatus": media_status,
            "fullSyncRequired": required,
            "fullSyncApplied": full_sync_applied,
            "fullSyncModeUsed": full_sync_mode_used,
        }

    def _sync_worker(
        self,
        job_id: str,
        email: str,
        password: str,
        endpoint: Any,
        full_sync_mode: str,
    ) -> None:
        with self._sync_lock:
            job = self._sync_jobs[job_id]
            job["state"] = "running"
            job["startedAt"] = time.time()

        try:
            result = self._sync_operation(email, password, endpoint, full_sync_mode)
            with self._sync_lock:
                job = self._sync_jobs[job_id]
                job["state"] = "completed"
                job["finishedAt"] = time.time()
                job["result"] = result
                job["error"] = None
                job["errorType"] = None
                job["errorCode"] = None
                job["traceback"] = None
        except Exception as exc:
            hkey = str(getattr(getattr(self, "_sync_auth", None), "hkey", "") or "")
            secrets = (password, hkey)
            detail = self._redact_secrets(str(exc), secrets)
            error_type = type(exc).__name__
            error_code = None
            if (
                error_type == "RuntimeError"
                and "Full sync conflict requires explicit mode" in detail
            ):
                error_code = "FULL_SYNC_CONFLICT"
            tb = self._redact_secrets(traceback.format_exc(), secrets)
            with self._sync_lock:
                job = self._sync_jobs[job_id]
                job["state"] = "failed"
                job["finishedAt"] = time.time()
                job["result"] = None
                job["error"] = f"{error_type}: {detail}"
                job["errorType"] = error_type
                job["errorCode"] = error_code
                job["traceback"] = tb

    def sync_start(self, args: dict[str, Any]) -> dict[str, Any]:
        if self._has_running_export():
            raise RuntimeError("Export in progress; retry after it completes")

        email = str(args.get("email", ""))
        password = str(args.get("password", ""))
        endpoint = args.get("endpoint")
        full_sync_mode = str(args.get("fullSyncMode", "auto") or "auto")

        with self._sync_lock:
            for existing_id, existing in self._sync_jobs.items():
                if existing["state"] in {"queued", "running"}:
                    return {
                        "jobId": existing_id,
                        "state": existing["state"],
                        "alreadyRunning": True,
                    }

            job_id = str(uuid.uuid4())
            self._sync_jobs[job_id] = {
                "state": "queued",
                "createdAt": time.time(),
                "startedAt": None,
                "finishedAt": None,
                "result": None,
                "error": None,
                "errorType": None,
                "errorCode": None,
                "traceback": None,
            }

        worker = threading.Thread(
            target=self._sync_worker,
            args=(job_id, email, password, endpoint, full_sync_mode),
            daemon=True,
        )
        worker.start()
        return {"jobId": job_id, "state": "queued", "alreadyRunning": False}

    def sync_poll(self, args: dict[str, Any]) -> dict[str, Any]:
        job_id = str(args.get("jobId", "")).strip()
        if not job_id:
            raise ValueError("jobId is required")
        with self._sync_lock:
            job = self._sync_jobs.get(job_id)
            if job is None:
                raise ValueError(f"Unknown sync job: {job_id}")
            return {
                "jobId": job_id,
                "state": job["state"],
                "createdAt": job["createdAt"],
                "startedAt": job["startedAt"],
                "finishedAt": job["finishedAt"],
                "result": job["result"],
                "error": job["error"],
                "errorType": job.get("errorType"),
                "errorCode": job.get("errorCode"),
                "traceback": job.get("traceback"),
            }

    def sync_run(self, args: dict[str, Any]) -> dict[str, Any]:
        email = str(args.get("email", ""))
        password = str(args.get("password", ""))
        endpoint = args.get("endpoint")
        full_sync_mode = str(args.get("fullSyncMode", "auto") or "auto")
        return self._sync_operation(email, password, endpoint, full_sync_mode)

    def _ir_due_cards(self, args: dict[str, Any]) -> list[dict[str, Any]]:
        col = self._col_obj()
        deck = args.get("deck", "IR")
        include_suspended = args.get("include_suspended", False)
        due_query = f'"deck:{deck}" is:due'
        card_ids = col.find_cards(due_query)
        due_ids = set(card_ids)
        if include_suspended:
            card_ids = col.find_cards(f'"deck:{deck}"')
        results = []
        for cid in card_ids:
            card = col.get_card(cid)
            note = card.note()
            fields = {}
            for name, val in zip(note.keys(), note.values()):
                fields[name] = val
            results.append({
                "cardId": card.id,
                "noteId": note.id,
                "modelName": note.note_type()["name"],
                "fields": fields,
                "due": card.due,
                "isDue": cid in due_ids,
                "queue": card.queue,
                "type": card.type,
                "tags": note.tags,
            })
        return results

    def dispatch(self, api: str, args: dict[str, Any]) -> Any:
        if api not in {
            "bridge_ping",
            "sync_poll",
            "sync_start",
            "export_poll",
            "export_start",
        } and (self._has_running_sync() or self._has_running_export()):
            raise RuntimeError("Background job in progress; retry after it completes")
        if api == "bridge_ping":
            return {
                "status": "ok",
                "python": sys.version,
                "health": self.health(),
            }
        if api == "config_get":
            return self.config_get()
        if api == "deck_set_current":
            return self.deck_set_current(args)
        if api == "deck_create":
            return self.deck_create(args)
        if api == "filtered_deck_create":
            return self.filtered_deck_create(args)
        if api == "deck_tree_flat":
            return self.deck_tree_flat()
        if api == "stats_report":
            return self.stats_report(args)
        if api == "study_next":
            return self.study_next(args)
        if api == "study_answer":
            return self.study_answer(args)
        if api == "study_undo":
            return self.study_undo()
        if api == "cards_suspend":
            return self.cards_suspend(args)
        if api == "cards_unsuspend":
            return self.cards_unsuspend(args)
        if api == "cards_bury":
            return self.cards_bury(args)
        if api == "cards_unbury":
            return self.cards_unbury(args)
        if api == "cards_set_due_date":
            return self.cards_set_due_date(args)
        if api == "cards_reschedule":
            return self.cards_reschedule(args)
        if api == "cards_set_flag":
            return self.cards_set_flag(args)
        if api == "cards_forget":
            return self.cards_forget(args)
        if api == "filtered_deck_rebuild":
            return self.filtered_deck_rebuild(args)
        if api == "filtered_deck_empty":
            return self.filtered_deck_empty(args)
        if api == "filtered_deck_order_labels":
            return self.filtered_deck_order_labels()
        if api == "import_file":
            return self.import_file(args)
        if api == "import_csv_metadata":
            return self.import_csv_metadata(args)
        if api == "export_file":
            return self.export_file(args)
        if api == "export_start":
            return self.export_start(args)
        if api == "export_poll":
            return self.export_poll(args)
        if api == "browser_search":
            return self.browser_search(args)
        if api == "browser_card":
            return self.browser_card(args)
        if api == "note_type_set_kind":
            return self.note_type_set_kind(args)
        if api == "note_type_ensure":
            return self.note_type_ensure(args)
        if api == "note_types_list":
            return self.note_types_list()
        if api == "note_type_fields":
            return self.note_type_fields(args)
        if api == "note_create":
            return self.note_create(args)
        if api == "notes_create_batch":
            return self.notes_create_batch(args)
        if api == "notes_update_batch":
            return self.notes_update_batch(args)
        if api == "note_update":
            return self.note_update(args)
        if api == "notes_info":
            return self.notes_info(args)
        if api == "notes_can_add":
            return self.notes_can_add(args)
        if api == "notes_delete":
            return self.notes_delete(args)
        if api == "media_import":
            return self.media_import(args)
        if api == "media_export":
            return self.media_export(args)
        if api == "media_write_batch":
            return self.media_write_batch(args)
        if api == "media_write_file":
            return self.media_write_file(args)
        if api == "note_tags_add":
            return self.note_tags_add(args)
        if api == "note_tags_remove":
            return self.note_tags_remove(args)
        if api == "plugins_list":
            return self.plugins_list()
        if api == "sync_login":
            return self.sync_login(args)
        if api == "sync_start":
            return self.sync_start(args)
        if api == "sync_poll":
            return self.sync_poll(args)
        if api == "sync_run":
            return self.sync_run(args)
        if api == "ir_due_cards":
            return self._ir_due_cards(args)
        if api == "ir_all_cards":
            args["include_suspended"] = True
            return self._ir_due_cards(args)
        raise ValueError(f"Unknown api: {api}")


def main() -> int:
    try:
        import anki  # noqa: F401
    except Exception as exc:
        _json_response(
            {
                "id": None,
                "ok": False,
                "error": (
                    "Failed to import 'anki' module. Install with 'python3 -m pip install anki'. "
                    f"Original error: {exc}"
                ),
            }
        )
        return 2

    bridge = Bridge()
    try:
        for raw_line in sys.stdin:
            line = raw_line.strip()
            if not line:
                continue
            req_id: Any = None
            try:
                request = json.loads(line)
                req_id = request.get("id")
                api = request.get("api")
                args = request.get("args") or {}
                if not isinstance(api, str) or not api:
                    raise ValueError(
                        "Invalid request: 'api' must be a non-empty string"
                    )
                if not isinstance(args, dict):
                    raise ValueError("Invalid request: 'args' must be an object")

                result = _dispatch_safely(bridge, api, args)
                _json_response({"id": req_id, "ok": True, "result": result})
            except Exception as exc:
                # The full traceback -- every frame's absolute file path
                # included -- goes to stderr for whoever is debugging this
                # process (Emacs keeps the bridge's stderr in its own
                # buffer); only the exception's own message is answered
                # over the wire, since an RPC caller sees this text
                # directly (an AnkiConnect action's error is shown to the
                # person using the dictionary extension it came from).
                traceback.print_exc(file=sys.stderr)
                _json_response(
                    {
                        "id": req_id,
                        "ok": False,
                        "error": _error_text(exc),
                    }
                )
    finally:
        bridge.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
