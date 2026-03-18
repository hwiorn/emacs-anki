#!/usr/bin/env python3
"""Persistent JSON bridge for emacs-anki."""

from __future__ import annotations

import json
import io
import os
import sys
import threading
import time
import traceback
import uuid
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from typing import Any

try:
    from google.protobuf.json_format import MessageToDict
except Exception:
    MessageToDict = None


def _json_response(payload: dict[str, Any]) -> None:
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
    sys.stdout.flush()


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
    def __init__(self) -> None:
        self.collection_path = _discover_collection_path()
        self._col = None
        self._sync_auth = None
        self._sync_jobs: dict[str, dict[str, Any]] = {}
        self._sync_lock = threading.Lock()
        self._study_started_at: dict[int, float] = {}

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

    def _has_running_sync(self) -> bool:
        with self._sync_lock:
            return any(
                job["state"] in {"queued", "running"}
                for job in self._sync_jobs.values()
            )

    def _col_obj(self):
        if self._col is None:
            from anki.collection import Collection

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

    def deck_tree_flat(self) -> list[dict[str, Any]]:
        col = self._col_obj()
        rows: list[dict[str, Any]] = []

        def walk(node: Any, prefix: str = "") -> None:
            for child in node.children:
                fullname = f"{prefix}{child.name}" if prefix else child.name
                rows.append(
                    {
                        "name": child.name,
                        "fullname": fullname,
                        "newCount": int(child.new_count),
                        "lrnCount": int(child.learn_count),
                        "revCount": int(child.review_count),
                    }
                )
                walk(child, fullname + "::")

        tree = col.sched.deck_due_tree()
        walk(tree)
        rows.sort(key=lambda row: row["fullname"])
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
        if getattr(card, "timer_started", None) is None:
            card.start_timer()
        self._study_started_at[int(card.id)] = float(card.timer_started or time.time())
        answer_options = self._card_answer_options(card)
        question_audio = self._av_filenames(card.question_av_tags())
        answer_audio = self._av_filenames(card.answer_av_tags())
        return {
            "cardId": int(card.id),
            "noteId": int(card.nid),
            "deckId": int(card.did),
            "flag": self._card_user_flag(card),
            "marked": self._card_marked(card),
            "front": card.question(),
            "back": card.answer(),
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

    def browser_search(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        query = str(args.get("query", "")).strip() or ""
        offset = int(args.get("offset", 0))
        limit = int(args.get("limit", 200))
        card_ids = list(col.find_cards(query))
        sliced = card_ids[offset : offset + limit]
        rows: list[dict[str, Any]] = []
        for cid in sliced:
            card = col.get_card(cid)
            note = card.note()
            keys = list(note.keys())
            front = note[keys[0]] if keys else ""
            rows.append(
                {
                    "cardId": int(card.id),
                    "noteId": int(card.nid),
                    "deck": col.decks.name(card.did),
                    "front": front,
                    "queue": int(card.queue),
                    "due": int(card.due),
                }
            )
        return {"total": len(card_ids), "rows": rows}

    def browser_card(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        card_id = int(args.get("cardId"))
        card = col.get_card(card_id)
        note = card.note()
        fields = {name: note[name] for name in note.keys()}
        question_audio = self._av_filenames(card.question_av_tags())
        answer_audio = self._av_filenames(card.answer_av_tags())
        return {
            "cardId": int(card.id),
            "noteId": int(note.id),
            "deck": col.decks.name(card.did),
            "flag": self._card_user_flag(card),
            "marked": self._card_marked(card),
            "fields": fields,
            "tags": list(note.tags),
            "front": card.question(),
            "back": card.answer(),
            "questionAudio": question_audio,
            "answerAudio": answer_audio,
            "replayQuestionAudioOnAnswer": bool(
                card.replay_question_audio_on_answer_side()
            ),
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
            note.tags = [str(tag) for tag in tags]
        col.update_note(note)
        return True

    def plugins_list(self) -> dict[str, Any]:
        collection_dir = Path(self.collection_path).parent
        addons_root = collection_dir / "addons21"
        rows: list[dict[str, Any]] = []
        if addons_root.exists():
            for item in sorted(addons_root.iterdir()):
                if item.is_dir():
                    rows.append({"name": item.name, "path": str(item)})
        return {"addonsPath": str(addons_root), "rows": rows}

    def sync_login(self, args: dict[str, Any]) -> dict[str, Any]:
        col = self._col_obj()
        email = str(args.get("email", ""))
        password = str(args.get("password", ""))
        endpoint = args.get("endpoint")
        self._sync_auth = col.sync_login(email, password, endpoint)
        return _msg_to_dict(self._sync_auth)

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
            output = _msg_to_dict(col.sync_status(auth))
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
        except Exception:
            with self._sync_lock:
                job = self._sync_jobs[job_id]
                job["state"] = "failed"
                job["finishedAt"] = time.time()
                job["result"] = None
                job["error"] = traceback.format_exc()

    def sync_start(self, args: dict[str, Any]) -> dict[str, Any]:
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
            }

    def sync_run(self, args: dict[str, Any]) -> dict[str, Any]:
        email = str(args.get("email", ""))
        password = str(args.get("password", ""))
        endpoint = args.get("endpoint")
        full_sync_mode = str(args.get("fullSyncMode", "auto") or "auto")
        return self._sync_operation(email, password, endpoint, full_sync_mode)

    def dispatch(self, api: str, args: dict[str, Any]) -> Any:
        if (
            api not in {"bridge_ping", "sync_poll", "sync_start"}
            and self._has_running_sync()
        ):
            raise RuntimeError("Sync in progress; retry after it completes")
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
        if api == "browser_search":
            return self.browser_search(args)
        if api == "browser_card":
            return self.browser_card(args)
        if api == "note_update":
            return self.note_update(args)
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
            except Exception:
                _json_response(
                    {
                        "id": req_id,
                        "ok": False,
                        "error": traceback.format_exc(),
                    }
                )
    finally:
        bridge.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
