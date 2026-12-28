#!/bin/bash
set -eu

repo_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo_root"

if [[ -d Modules ]]; then
    exec python3 Verification/Tools/guard.py
fi
[[ -d Strand/Screens && -d StrandiOS ]]
command -v rg >/dev/null
violations=""
roots=(Strand/Screens StrandiOS)
for optional in StrandWidgets StrandWatch; do
    if [[ -d "$optional" ]]; then roots+=("$optional"); fi
done
if ! matches=$(rg -n '\.strain\b' "${roots[@]}"); then
    echo "Strain source scan failed or found no expected reads." >&2
    exit 1
fi
while IFS= read -r match; do
    case "$match" in
        Strand/Screens/TrendsView.swift:*|\
        Strand/Screens/TrendsReportView.swift:*|\
        Strand/Screens/WeeklyDigestView.swift:*|\
        Strand/Screens/IntelligenceView.swift:*|\
        Strand/Screens/ManualWorkoutSheet.swift:*|\
        Strand/Screens/InsightsHubView.swift:*|\
        Strand/Screens/ScoringGuideView.swift:*|\
        Strand/Screens/TodayView.swift:*|\
        Strand/Screens/CoupledView.swift:*|\
        Strand/Screens/TrendsSnapshotModels.swift:*|\
        Strand/Screens/TrendsView+SelectedRange.swift:*|\
        StrandiOS/App/SmartAlarmRuntimeController.swift:*|\
        StrandiOS/Widgets/LiveUpdatePolicies.swift:*|\
        StrandiOS/Widgets/LiveActivityController.swift:*)
            ;;
        *)
            violations="${violations}${match}\n"
            ;;
    esac
done <<EOF
$matches
EOF

if [ -n "$violations" ]; then
    printf 'Direct Strain presentation reads require resolver review:\n%b' "$violations"
    exit 1
fi

printf 'Strain surface audit passed: remaining direct reads are classified helpers, V2 engine results, edit-preservation checks, or enum cases.\n'
