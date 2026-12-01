# Sourced by download.sh and regrid.sh. Loads config.sh and works out which dataset this task
# handles, so both steps always agree on file paths.
# Expects PIPE_DIR (the folder holding these scripts) and the script argument: LIST_FILE

source "$PIPE_DIR/config.sh"

LIST=${1:?usage: TASK_ID=N bash $(basename "$0") lists/run_XXXX.tsv}
TASK_ID=${SLURM_ARRAY_TASK_ID:-${TASK_ID:-0}}

if [[ -z "$OUT_DIR" ]]; then
    echo "ERROR: OUT_DIR is not set - edit $PIPE_DIR/config.sh" >&2
    exit 1
fi
[[ "$GRIDFILE" = /* ]] || GRIDFILE="$PIPE_DIR/$GRIDFILE"
[[ "$LIST" = /* ]] || LIST="$PIPE_DIR/$LIST"

if [[ ! -f "$LIST" ]]; then
    echo "ERROR: list $LIST not found" >&2
    exit 1
fi
LINE=$(sed -n "$((TASK_ID + 1))p" "$LIST")
if [[ -z "$LINE" ]]; then
    echo "ERROR: task $TASK_ID has no line in $LIST" >&2
    exit 1
fi
IFS=$'\t' read -r VAR LEVEL DATASET_ID MODEL MEMBER GRID BRANDING FREQ NFILES SIZE_GB <<< "$LINE"
[[ "$LEVEL" == "-" ]] && LEVEL=""

FILES_LIST="$(dirname "$LIST")/files/${DATASET_ID}.files"
RAW_DIR="${OUT_DIR}/raw/${VAR}/${DATASET_ID}"

REGRID=1
[[ " $NO_REGRID " == *" $VAR "* ]] && REGRID=0
EXP=$(echo "$DATASET_ID" | cut -d. -f6)   # MIP-DRS7.CMIP7.<activity>.<institution>.<model>.<experiment>...
source "$PIPE_DIR/paths.sh"      # final_path: the one place where output file names are defined
FINAL=$(final_path "$VAR" "$LEVEL" "$DATASET_ID" "$MODEL" "$MEMBER" "$GRID" "$BRANDING" "$FREQ")
FINAL_DIR=${FINAL%/*}

echo "Task ${TASK_ID}: ${VAR}${LEVEL:+@$LEVEL} ${EXP} ${MODEL} ${MEMBER} ${GRID} ${BRANDING} ${FREQ} (${NFILES} files, ${SIZE_GB} GB)"
echo "  dataset: ${DATASET_ID}"
