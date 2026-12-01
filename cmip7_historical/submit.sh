#!/bin/bash
# CMIP7 download + 1-degree regrid from ESGF-West, using SLURM job arrays.
#
#   bash submit.sh                    all variables in VARIABLES (config.sh)
#   bash submit.sh tos psl            only these variables (same VAR / VAR:BRANDING / VAR@LEVEL syntax)
#   bash submit.sh --dry-run [VARS]   search and show the task list + sizes, submit nothing
#   Datasets that earlier CMIP7 jobs are still downloading/regridding are left out automatically,
#   so it can be run while an earlier run is still going.
#
# 1. searches ESGF-West with the filters in config.sh -> lists/run_<time>.tsv (one line per dataset)
# 2. submits download.sh as ONE array over all datasets (at most MAX_PARALLEL at once)
# 3. each download task, once all its files are complete and checked, submits regrid.sh for its dataset
# Re-running is safe: finished datasets are not submitted again, downloaded files are kept.

set -euo pipefail
PIPE_DIR=$(cd "$(dirname "$0")" && pwd)
cd "$PIPE_DIR"
source config.sh

DRY_RUN=0; FORCE=0
while [[ "${1:-}" == --* ]]; do
    case "$1" in
        --dry-run) DRY_RUN=1 ;;
        --force)   FORCE=1 ;;
        *) echo "ERROR: unknown option $1 (use --dry-run or --force)" >&2; exit 1 ;;
    esac
    shift
done
VARS=("$@")

# Datasets that earlier CMIP7 jobs are still working on must be left out of this run,
# otherwise two jobs would write the same files. Every job carries its task list in its SLURM
# comment, so (list, task number) tells us the dataset.
BUSY_FILE=$(mktemp)
trap 'rm -f "$BUSY_FILE"' EXIT
if ! ACTIVE=$(squeue -u "$USER" -h -r -n cmip7_download,cmip7_regrid -o "%F_%K|%k" 2> /dev/null); then
    echo "ERROR: squeue failed - cannot check for running CMIP7 jobs. Try again in a minute." >&2
    exit 1
fi
UNKNOWN=""
while IFS='|' read -r JOB COMMENT; do
    [[ -z "$JOB" ]] && continue
    TASK=${JOB##*_}
    if [[ -f "$COMMENT" && "$TASK" =~ ^[0-9]+$ ]]; then
        sed -n "$((TASK + 1))p" "$COMMENT" | cut -f3 >> "$BUSY_FILE"
    else
        UNKNOWN="$UNKNOWN $JOB"
    fi
done <<< "$ACTIVE"
if [[ -n "$UNKNOWN" && $FORCE -eq 0 ]]; then
    echo "ERROR: these CMIP7 jobs are still queued and it is unclear which datasets they handle:$UNKNOWN" >&2
    echo "Wait until they finish, or use  bash submit.sh --force  if you are sure they do not overlap." >&2
    exit 1
fi
[[ ${#VARS[@]} -eq 0 ]] && read -ra VARS <<< "$VARIABLES"
if [[ ${#VARS[@]} -eq 0 ]]; then
    echo "ERROR: no variables - set VARIABLES in config.sh or give them as arguments" >&2
    exit 1
fi
if [[ -z "$OUT_DIR" ]]; then
    echo "ERROR: set OUT_DIR in $PIPE_DIR/config.sh first" >&2
    exit 1
fi

mkdir -p lists logs
LIST="lists/run_$(date +%Y%m%d_%H%M%S).tsv"   # a new list per run, so running jobs never see it change
python3 cmip7_search.py "${VARS[@]}" --out "$LIST" \
    --experiment "$EXPERIMENT" --frequency "$FREQUENCY" --activity "$ACTIVITY" --region "$REGION" \
    --models "$MODELS" --variants "$VARIANTS" --temporal "$TEMPORAL_LABELS" --skip-area "$SKIP_AREA_LABELS" \
    --horizontal "${HORIZONTAL_LABELS:-hxy}" --skip-vertical "${SKIP_VERTICAL_LABELS:-}"

N_BUSY=$(sort -u "$BUSY_FILE" | grep -c . || true)
if [[ $N_BUSY -gt 0 ]]; then
    awk -F'\t' 'NR == FNR { busy[$1] = 1; next } !($3 in busy)' "$BUSY_FILE" "$LIST" > "$LIST.tmp"
    LEFT_OUT=$(awk -F'\t' 'NR == FNR { busy[$1] = 1; next } ($3 in busy) { print "    " $1 " " $4 }' "$BUSY_FILE" "$LIST")
    mv "$LIST.tmp" "$LIST"
    if [[ -n "$LEFT_OUT" ]]; then
        echo
        echo "Left out (still being processed by earlier jobs):"
        echo "$LEFT_OUT"
    fi
fi

# Datasets that are already finished (their 1-degree / native file exists) are not submitted again,
# so a re-run only starts jobs for new or missing data. A dry run keeps them in the list, because
# watch.sh and status.sh use it as the complete list.
source paths.sh   # final_path: the same output names that download.sh / regrid.sh use
N_DONE=0
: > "$LIST.todo"
while IFS= read -r LINE; do
    IFS=$'\t' read -r V LV DS MD MB GR BR FQ _ <<< "$LINE"
    if [[ -s "$(final_path "$V" "$LV" "$DS" "$MD" "$MB" "$GR" "$BR" "$FQ")" ]]; then
        N_DONE=$((N_DONE + 1))
    else
        echo "$LINE" >> "$LIST.todo"
    fi
done < "$LIST"
echo
echo "Already finished: ${N_DONE} of $(wc -l < "$LIST") datasets - new or missing: $(wc -l < "$LIST.todo")"
if [[ $DRY_RUN -eq 1 ]]; then
    rm -f "$LIST.todo"
else
    mv "$LIST.todo" "$LIST"
fi

N=$(wc -l < "$LIST")
if [[ $N -eq 0 ]]; then
    echo "Nothing to submit."
    [[ $DRY_RUN -eq 0 ]] && rm -f "$LIST"   # keep no empty lists
    exit 0
fi
if [[ $DRY_RUN -eq 1 ]]; then
    echo "Dry run - nothing submitted. Task list kept in $PIPE_DIR/$LIST"
    exit 0
fi

COMMON=(--account="$ACCOUNT" --partition="$PARTITION" --chdir="$PIPE_DIR")
[[ -n "${EXCLUDE_NODES:-}" ]] && COMMON+=(--exclude="$EXCLUDE_NODES")

# SUBMIT_REGRID=1: each download task submits the regrid of its dataset once all its files are OK
# (more reliable than an array dependency, which got stuck on LOTUS in run 1)
DL=$(sbatch --parsable "${COMMON[@]}" --export=ALL,PIPE_DIR="$PIPE_DIR",SUBMIT_REGRID=1 \
        --comment="$PIPE_DIR/$LIST" \
        --qos="$QOS_DOWNLOAD" --time="$TIME_DOWNLOAD" --mem="$MEM_DOWNLOAD" \
        --array="0-$((N - 1))%${MAX_PARALLEL}" download.sh "$PIPE_DIR/$LIST")
DL=${DL%%;*}

echo
echo "Submitted $N datasets: download job $DL (task list: $LIST)"
echo "Each download task submits its own regrid job (cmip7_regrid) when its files are complete."
echo "Watch:  squeue -u $USER      Logs:  $PIPE_DIR/logs/"
echo "Output: ${OUT_DIR}/regridded_${GRID_NAME}/  and  ${OUT_DIR}/native/"
