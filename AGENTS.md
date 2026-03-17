# AGENTS

## Mission
- Build an Emacs-native Anki frontend that works in terminal and GUI.
- Keep frontend in Emacs Lisp and backend bridge in Python with direct Anki Python APIs.

## Execution Order
1. Research internal/external APIs and UI patterns.
2. Keep architecture/docs up to date in `docs/` and `README.md`.
3. Implement core features: login, sync, deck table, stats rendering, settings.
4. Verify with lint/byte-compile/tests where available.

## Architecture Rules
- Terminal-first UX is the default.
- Stats rendering supports:
  - `shr` (terminal + GUI)
  - optional `xwidget-webkit` (GUI only)
- Deck and due tables are exposed via tabular UI (`tabulated-list-mode`; vtable can be layered later).
- Python bridge stays persistent so study/browse/sync state is consistent.

## Backend Rules
- Primary backend dependency: official Python package `anki`.
- Bridge protocol is JSON-lines stdin/stdout.
- Keep API names stable and frontend-focused (`config_get`, `study_next`, `browser_search`, `sync_run`).

## Future Expansion
- Replace account credential handling with `auth-source` integration.
- Add optional direct in-process support for `anki-editor` and `emacs-anki-helper` workflows.
