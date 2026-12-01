#!/bin/bash
# Shows which datasets are finished (their 1-degree / native output file exists) and which are still missing.
#
#   bash status.sh                       all datasets found so far (every list in lists/, each dataset once)
#   bash status.sh lists/run_XXXX.tsv    only the datasets of one list (e.g. the latest batch)
#
# Datasets of variables no longer in VARIABLES (config.sh) are not counted.

PIPE_DIR=$(cd "$(dirname "$0")" && pwd)
if [[ -n "${1:-}" ]]; then
    LISTS=("$1"); WHAT=$(basename "$1")
else
    LISTS=("$PIPE_DIR"/lists/run_*.tsv); WHAT="all ${#LISTS[@]} lists"
fi
if [[ ! -f "${LISTS[0]}" ]]; then
    echo "No task list found - run  bash submit.sh --dry-run  first." >&2
    exit 1
fi
source "$PIPE_DIR/config.sh" || exit 1
source "$PIPE_DIR/paths.sh" || exit 1   # final_path: the same output names that download.sh / regrid.sh use

declare -A seen
n_done=0; n_missing=0
while IFS=$'\t' read -r VAR LEVEL DS MODEL MEMBER GRID BRANDING FREQ _; do
    [[ -z "$VAR" ]] && continue
    [[ " $VARIABLES " == *" $VAR "* || " $VARIABLES " == *" $VAR:"* ]] || continue
    F=$(final_path "$VAR" "$LEVEL" "$DS" "$MODEL" "$MEMBER" "$GRID" "$BRANDING" "$FREQ")
    [[ -n "${seen[$F]:-}" ]] && continue
    seen[$F]=1
    if [[ -s "$F" ]]; then
        n_done=$((n_done + 1))
    else
        n_missing=$((n_missing + 1))
        IFS=. read -r -a d <<< "$DS"
        printf "MISSING  %-10s %-12s %-16s %-9s %s\n" "$VAR" "${d[5]}" "$MODEL" "$MEMBER" "$BRANDING"
    fi
done < <(cat "${LISTS[@]}")
echo "Finished: ${n_done} of $((n_done + n_missing)) datasets, missing: ${n_missing}   ($WHAT)"
