#!/bin/bash
#SBATCH --job-name=cmip7_regrid
#SBATCH --output=logs/regrid_%A_%a.out
#SBATCH --error=logs/regrid_%A_%a.err
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
# Account, partition, qos, time, memory, --array and the dependency are set by submit.sh.

# Step 3: join the time chunks of one dataset and regrid it to the grid in GRIDFILE (1 degree).
# Variables in NO_REGRID (cell areas) are only joined and kept on the native grid.
# A VAR@LEVEL entry keeps one vertical level only.
#
#   via SLURM:   bash submit.sh                                   (recommended)
#   by hand:     TASK_ID=3 bash regrid.sh lists/run_XXXX.tsv

set -uo pipefail
PIPE_DIR=${PIPE_DIR:-$(cd "$(dirname "$0")" && pwd)}
source "$PIPE_DIR/common.sh"

# Load CDO from CDO_MODULE (../site.sh). CDO 2.6.1 cannot read files without a time
# axis (areacello, areacella, fx thkcello) - "cdf_inq_dimlen: Invalid dimension ID".
[[ -z "$CDO_MODULE" ]] || module load "$CDO_MODULE" 2> /dev/null || echo "WARNING: could not load module $CDO_MODULE" >&2
echo "  using $(command -v cdo) ($(cdo --version 2>&1 | head -1 | grep -o 'version [0-9.]*'))"

if [[ -f "$RAW_DIR/CHECKSUM_WARNINGS.txt" ]]; then
    echo "  NOTE: some raw files did not match the ESGF catalogue checksum - see $RAW_DIR/CHECKSUM_WARNINGS.txt"
fi

if [[ -s "$FINAL" ]]; then
    echo "Already done: $FINAL"
    exit 0
fi

FILES=()
while IFS=$'\t' read -r FNAME _; do
    if [[ ! -f "$RAW_DIR/$FNAME" ]]; then
        echo "ERROR: missing $RAW_DIR/$FNAME - run download.sh for this task first" >&2
        exit 1
    fi
    FILES+=("$RAW_DIR/$FNAME")
done < "$FILES_LIST"

mkdir -p "$FINAL_DIR"
TMP="${FINAL%.nc}.tmp.nc"
SELECT="-selname,${VAR}"
[[ -n "$LEVEL" ]] && SELECT="-sellevel,${LEVEL} ${SELECT}"
MERGE=""
[[ ${#FILES[@]} -gt 1 ]] && MERGE="-mergetime"
export SKIP_SAME_TIME=1   # mergetime: skip repeated time steps where chunks overlap

# ---------------------------------------------------------------------------------------------
# Weights-once mode, for the 3D ocean (FRACTION_VARS) and very large datasets (CHUNKED_ABOVE_GB):
# conservative weights are made ONCE per model grid without any land mask, and every month and
# level is divided by its own regridded "valid ocean" fraction:
#     result = remap(data with land = 0) / remap(1 on ocean, 0 on land)      (both for that month)
# This is exactly remapcon (fractional-area normalisation), but plain remapcon recomputes its
# weights for every different mask: 75 depth levels, and in UKESM1-3-LL the mask also changes
# every January, which made remapcon take days. Each source file is regridded on its own into
# OUT_DIR/.parts/<dataset>/, then all parts are joined. Finished parts are kept, so a job that runs
# out of time is simply continued by the next run (bash submit.sh / the watcher).
# ---------------------------------------------------------------------------------------------
secs_left() {   # seconds until this SLURM job's time limit (large number outside SLURM)
    local left d=0 h=0 m=0 s=0
    left=$(squeue -h -j "${SLURM_JOB_ID:-0}" -o %L 2> /dev/null) || { echo 999999; return; }
    [[ -z "$left" || "$left" == "INVALID" || "$left" == "UNLIMITED" ]] && { echo 999999; return; }
    [[ "$left" == *-* ]] && { d=${left%%-*}; left=${left#*-}; }
    IFS=: read -r -a p <<< "$left"
    case ${#p[@]} in 3) h=${p[0]}; m=${p[1]}; s=${p[2]} ;; 2) m=${p[0]}; s=${p[1]} ;; 1) s=${p[0]} ;; esac
    echo $(( 10#$d * 86400 + 10#$h * 3600 + 10#$m * 60 + 10#$s ))
}

if [[ $REGRID -eq 1 ]] && { [[ " ${FRACTION_VARS:-} " == *" $VAR "* ]] ||
                            awk -v g="$SIZE_GB" -v t="${CHUNKED_ABOVE_GB:-1e12}" 'BEGIN { exit !(g > t) }'; }; then
    WDIR="${OUT_DIR}/.weights"
    PDIR="${OUT_DIR}/.parts/${DATASET_ID}"
    mkdir -p "$WDIR" "$PDIR" "$FINAL_DIR"
    W="${WDIR}/${MODEL}_${GRID}_to_${GRID_NAME}_conservative_nomask.nc"
    echo "Weights-once mode: ${#FILES[@]} files -> parts in $PDIR"

    # 1. weights, once per model grid (other jobs on the same grid wait for them; a lock left by a
    #    killed job is taken over after an hour - making the weights takes a few minutes)
    while [[ ! -s "$W" ]]; do
        if mkdir "${W}.lock" 2> /dev/null; then
            echo "  making weights $W"
            cdo -O gencon,"$GRIDFILE" -setmisstoc,0 -sellevidx,1 -seltimestep,1 ${SELECT} "${FILES[0]}" "${W}.tmp" \
                && mv "${W}.tmp" "$W"
            rmdir "${W}.lock"
            break
        fi
        lock_age=$(( $(date +%s) - $(stat -c %Y "${W}.lock" 2> /dev/null || date +%s) ))
        if (( lock_age > 3600 )); then
            echo "  removing a stale weights lock (${lock_age}s old)"; rmdir "${W}.lock" 2> /dev/null; continue
        fi
        echo "  waiting for another job to finish the weights $W"
        sleep 120
    done
    [[ -s "$W" ]] || { echo "ERROR: weights $W were not created" >&2; exit 1; }

    # 2. one part per source file; finished parts are skipped. The valid fraction is made for every
    #    month: valid points -> 1 with setrtoc (not "mulc,0 addc,1": CDO computes 0 x missing = 0,
    #    which would unmask the seabed), land/seabed -> 0, regridded, and 0 -> missing.
    PARTS=(); n_new=0; t_part=0
    for F in "${FILES[@]}"; do
        P="${PDIR}/$(basename "$F")"
        PARTS+=("$P")
        [[ -s "$P" ]] && continue
        if (( $(secs_left) < 2 * t_part + 1800 )); then
            echo "Stopping before the job time limit: $(ls "$PDIR" | grep -v '^_' | grep -vc '\.tmp$') of ${#FILES[@]} parts done." \
                 "Run bash submit.sh again (or let the watcher do it) to continue." >&2
            exit 3
        fi
        t0=$(date +%s)
        if cdo -O $CDO_OPTS div -remap,"$GRIDFILE","$W" -setmisstoc,0 ${SELECT} "$F" \
               -setctomiss,0 -remap,"$GRIDFILE","$W" -setmisstoc,0 -setrtoc,-1e19,1e19,1 ${SELECT} "$F" "${P}.tmp"; then
            mv "${P}.tmp" "$P"
        else
            rm -f "${P}.tmp"; echo "ERROR: failed on $F" >&2; exit 1
        fi
        t_part=$(( $(date +%s) - t0 )); n_new=$((n_new + 1))
        echo "  part $(ls "$PDIR" | grep -v '^_' | grep -vc '\.tmp$')/${#FILES[@]} done in ${t_part}s: $(basename "$F")"
    done

    # 3. all parts there: join them
    echo "Joining ${#PARTS[@]} parts -> $FINAL"
    if cdo -O $CDO_OPTS mergetime "${PARTS[@]}" "$TMP"; then
        mv "$TMP" "$FINAL"
        rm -rf "$PDIR"
        echo "Written (remapcon via weights-once): $FINAL"
    else
        rm -f "$TMP"; echo "ERROR: joining the parts failed" >&2; exit 1
    fi
    if [[ "$DELETE_RAW" == "1" ]]; then
        rm -rf "$RAW_DIR"
        echo "Deleted raw files: $RAW_DIR"
    fi
    exit 0
fi

if [[ $REGRID -eq 0 ]]; then
    METHODS="native"
else
    METHODS="$REMAP $FALLBACK_REMAPS"
fi

done_ok=0
for METHOD in $METHODS; do
    echo "Processing with ${METHOD} -> $FINAL"
    if [[ "$METHOD" == "native" ]]; then
        cdo -O $CDO_OPTS ${SELECT} ${MERGE} "${FILES[@]}" "$TMP"
    else
        cdo -O $CDO_OPTS "${METHOD},${GRIDFILE}" ${SELECT} ${MERGE} "${FILES[@]}" "$TMP"
    fi
    if [[ $? -eq 0 && -s "$TMP" ]]; then
        mv "$TMP" "$FINAL"
        done_ok=1
        break
    fi
    echo "  ${METHOD} failed, trying the next method" >&2
    rm -f "$TMP"
done

if [[ $done_ok -eq 0 ]]; then
    echo "ERROR: all methods failed for $DATASET_ID" >&2
    exit 1
fi
echo "Written (${METHOD}): $FINAL"

if [[ "$DELETE_RAW" == "1" ]]; then
    rm -rf "$RAW_DIR"
    echo "Deleted raw files: $RAW_DIR"
fi
