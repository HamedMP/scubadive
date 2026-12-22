#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
report=$(./scripts/live-latency.sh <<'LOG'
2026-12-21T11:00:00.010Z  Last transcript receipt to first tool · 123 ms
2026-12-21T11:00:00.011Z  Tool #1 · frame 0 · hover
2026-12-21T11:00:00.041Z  Pointer approach · 30 ms
2026-12-21T11:00:00.042Z  Hover · mouseMoved posted
2026-12-21T11:00:00.493Z  UI settling · 451 ms
2026-12-21T11:00:00.499Z  Frame encoding · 6 ms
2026-12-21T11:00:00.500Z  Tool returned · mac_desktop · 489 ms including review
2026-12-21T11:00:01.021Z  Frame encoding · 12 ms
2026-12-21T11:00:01.022Z  Frame encoding · 48 ms private-payload
2026-12-21T11:00:01.023Z  Video target unavailable · unresolved AX control
LOG
)
grep -Eq '^Frame encoding +2 +9 +12$' <<<"$report"
grep -Eq '^Pointer approach +1 +30 +30$' <<<"$report"
grep -Eq '^Tool execution including review +1 +489 +489$' <<<"$report"
[[ $report == *'Hover events posted 1'* && $report == *'Unavailable video targets 1'* ]]
[[ $report != *private-payload* && $report != *'No transcript'* ]]
echo "PASS stage timings and diagnostic isolation"
