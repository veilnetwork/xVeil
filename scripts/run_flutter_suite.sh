#!/usr/bin/env bash
# Worker logs and crash witnesses stay in a private, per-run directory.
set -euo pipefail
ulimit -n 4096
export XVEIL_E2E_EVIDENCE_DIR
XVEIL_E2E_EVIDENCE_DIR=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/xveil-evidence.XXXXXXXX")
trap 'rm -rf -- "$XVEIL_E2E_EVIDENCE_DIR"' EXIT

# Overlapping history requests need timing probes and barriers. Crash
# qualification requires those probes to be off in the rest of the suite.
XVEIL_E2E_HISTORY_OVERLAP=1 XVEIL_E2E_STORAGE_TIMING=1 XVEIL_E2E_HISTORY_WIRE_TRACE=1 \
  flutter test --no-pub test/e2e/multi_source_history_process_e2e_test.dart
# Cold start and the first raw read must finish before the 30s periodic
# sweep. Keep other process fleets off the host during that measurement.
flutter test --no-pub test/e2e/expired_edit_process_e2e_test.dart
flutter test --no-pub --exclude-tags 'history-overlap || startup-ttl'
