# Research Notes

## Summary

- Existing workspace had no legacy Emacs frontend to preserve.
- The implementation direction was changed to remove runtime dependency on `refs/kian/backend`.
- Python bridge now targets official `anki` package APIs directly.

## Internal Findings

- Existing Emacs code already had process-based JSON RPC and terminal-first rendering patterns.
- Gaps for full screen flow were study and browser transitions.
- Required flow for parity: dashboard -> deck table -> study, plus browser, sync, stats, plugins.

## External/API Findings

- `anki.collection.Collection` in current Anki package exposes required core methods:
  - deck/model/config access
  - scheduler access for due tree and queued study cards
  - card/note search and retrieval
  - sync login/status/collection/media functions
  - stats HTML report generation
- Collection path can be auto-discovered from standard profile locations.

## Verification Findings

- Emacs flow can be verified in batch with ERT by mocking RPC boundaries and asserting:
  - buffer creation
  - mode transitions
  - tabulated-list row shaping
  - command-level state transitions

## Final Technical Direction

- Keep persistent Python bridge process.
- Use direct `anki` package APIs in bridge handlers.
- Implement terminal-first Emacs UI with optional GUI xwidget rendering.
- Verify behavior with ERT plus batch Emacs command execution.
