# Folder sync session admission and scheduling

Automatic desktop folder sync was lazy until its settings screen was
opened. Reloading the pair list also replaced each schedule, canceling
the quiet timer and forgetting pending events during a pass. A missing
directory or synchronous watcher failure prevented even the periodic
sweep from being installed.

Changes:
- Start automation for a ready desktop session with an available cloud
  service, independent of navigation. Lock/session teardown seals admission,
  retires watchers, invalidates the old build, and prevents new work from
  using the old store. Synthetic tests explicitly override admission.
- Reconcile schedules rather than replacing unchanged ones. Keep pending
  events and the in-flight guard, remove obsolete schedules, and retry
  automatic work that arrived while a manual pass was busy.
- Configure the sweep even if the OS watcher cannot start; retry watcher
  attachment on a later sweep. Avoid a synchronous directory existence
  pre-check in the UI isolate. Report background pass and stream errors.
- Only the newest reload of the same build updates the displayed pair list.

Validation:
- All folder-sync tests, saved-versions UI, root app and session-admission
  tests: 196 passed, 1 platform-gated skip.
- Explicit regressions for a reload during a held pass, a failed watcher
  recovering on a sweep, watcher retirement and reattachment on session
  admission change, and startup without opening settings.
- The native FS-only test fixture was freshly built by the repository's
  prepare script, from vendored Veil HEAD 38afadd0 in a separate /private/tmp
  target. It was not installed as a production SDK.
- Flutter analyzer: no issues in lib or changed tests.
- No release or deployment.
