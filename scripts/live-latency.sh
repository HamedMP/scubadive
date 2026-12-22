#!/bin/bash
# Pipe the Mac History "Copy diagnostics" export to this script. Only report
# known timing fields. Never print transcript text or event identifiers.
set -euo pipefail
export LC_ALL=C
awk '
BEGIN {
    count = split("Last transcript receipt to delegation|Last transcript receipt to first tool|Response start to tool request|Desktop dispatch|Tool result to next response|Delegation to response start|Response start to first delta|Tool queue|Pointer approach|Manual input wait|Automatic review|User review|UI settling|Fresh stream frame|Display capture|Frame encoding|Tool execution including review", stages, "[|]")
}
/^[0-9]+-[0-9]+-[0-9]+T[^ ]+  / {
    sub(/^[^ ]+  /, "")
    if ($0 ~ /^Target changed before dispatch · /) changed++
    if ($0 ~ /^Tool rejected · /) rejected++
    if ($0 ~ /^Video target unavailable · /) misses++
    if ($0 == "Desktop · manual takeover") takeovers++
    if ($0 == "Hover · mouseMoved posted") hovers++
    if ($0 ~ /^Tool failed · /) failed++
    if ($0 ~ /^Tool returned · [a-z_]+ · [0-9]+ ms including review$/) {
        sub(/^Tool returned · [a-z_]+ · /, "Tool execution including review · ")
        sub(/ including review$/, "")
    }
    for (i = 1; i <= count; i++) {
        prefix = stages[i] " · "
        if (index($0, prefix) != 1) continue
        value = substr($0, length(prefix) + 1)
        if (value !~ /^[0-9]+ ms$/) continue
        n[i]++
        total[i] += value + 0
        if (max[i] < value + 0) max[i] = value + 0
        break
    }
}
END {
    printf "%-44s %6s %10s %10s\n", "Stage", "Count", "Mean ms", "Max ms"
    for (i = 1; i <= count; i++) if (n[i])
        printf "%-44s %6d %10.0f %10d\n", stages[i], n[i], total[i]/n[i], max[i]
    printf "Target changes before dispatch %d    Rejected tools %d\n", changed, rejected
    printf "Unavailable video targets %d    Manual takeovers %d    Hover events posted %d    Failed tools %d\n", misses, takeovers, hovers, failed
    if (!n[2]) print "No transcript receipt to first tool samples in this export."
}'
