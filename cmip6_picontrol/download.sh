#!/bin/bash
#SBATCH --job-name=c6p_download
#SBATCH --output=logs/download_%A_%a.out
#SBATCH --error=logs/download_%A_%a.err
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
# Account, partition, qos, time, memory and --array are set by submit.sh from config.sh.

# Step 2: download every file of one dataset (one array task = one line of the run list)
# and check each file's sha256 checksum. Safe to re-run: good files are kept, partial ones resumed.
# When all files are OK (and it was started by submit.sh), it submits regrid.sh for this dataset.
#
#   via SLURM:   bash submit.sh                                   (recommended)
#   by hand:     TASK_ID=3 bash download.sh lists/run_XXXX.tsv

set -uo pipefail
PIPE_DIR=${PIPE_DIR:-$(cd "$(dirname "$0")" && pwd)}
source "$PIPE_DIR/common.sh"

if [[ -s "$FINAL" ]]; then
    echo "Already regridded: $FINAL - nothing to download"
    exit 0
fi

file_ok() {   # file_ok FILE SHA256 SIZE
    [[ -f "$1" ]] || return 1
    if [[ "$2" == "-" ]]; then
        [[ "$(stat -c %s "$1")" == "$3" ]]
        return
    fi
    local actual
    actual=$(sha256sum "$1" | cut -d' ' -f1)
    [[ "$actual" == "$2" ]] && return 0
    # accepted on an earlier run with CHECKSUM_MODE=warn (and unchanged since)
    [[ "$CHECKSUM_MODE" == "warn" && -f "$1.checksum_mismatch" && "$(cat "$1.checksum_mismatch")" == "$actual" ]]
}

local_copy() {   # local_copy SIZE URL... -> prints the path of a same-size copy in LOCAL_ARCHIVE
    [[ -n "$LOCAL_ARCHIVE" ]] || return 1
    local size=$1 url path
    shift
    for url in "$@"; do
        # every ESGF URL ends in the DRS path CMIP6/<activity>/..., which is also the /badc/cmip6/data layout
        # (file:// urls are JASMIN-only datasets found by cmip6_search.py)
        [[ "$url" == */CMIP6/* ]] || continue
        path="${LOCAL_ARCHIVE}/CMIP6/${url#*/CMIP6/}"
        if [[ -r "$path" && "$(stat -Lc %s "$path")" == "$size" ]]; then
            echo "$path"
            return 0
        fi
    done
    return 1
}

TRIES=${DOWNLOAD_TRIES:-6}
mkdir -p "$RAW_DIR"
cd "$RAW_DIR" || exit 1

n_ok=0; n_fail=0; n_local=0
while IFS=$'\t' read -r -u 3 FNAME SHA SIZE URLS; do
    # Already on JASMIN (CEDA's CMIP6 archive /badc/cmip6)? Link to it instead of downloading.
    if LOCAL=$(local_copy "$SIZE" ${URLS//$'\t'/ }); then
        ln -sfn "$LOCAL" "$FNAME"
        echo "  local     $FNAME -> $LOCAL"
        n_ok=$((n_ok + 1)); n_local=$((n_local + 1)); continue
    fi
    if file_ok "$FNAME" "$SHA" "$SIZE"; then
        echo "  have      $FNAME"
        n_ok=$((n_ok + 1)); continue
    fi
    got=0
    clean=1; [[ -s "$FNAME" ]] && clean=0   # clean=0: resuming a partial file left by an earlier run
    for URL in ${URLS//$'\t'/ }; do
        fails=0   # only tries that make NO progress count; a dropped connection that got further just resumes
        while (( fails < TRIES )); do
            before=$(stat -c %s "$FNAME" 2> /dev/null || echo 0)
            # -C - resumes from whatever is already on disk; a stalled transfer (<1 kB/s for 5 min) is aborted
            curl -fsSL --connect-timeout 60 --speed-limit 1024 --speed-time 300 -C - -o "$FNAME" "$URL"
            rc=$?
            if file_ok "$FNAME" "$SHA" "$SIZE"; then got=1; break 2; fi
            pause=$((30 * (fails + 1)))

            if [[ $rc -eq 0 ]]; then
                # transfer completed, but the file is not the one listed in the catalogue
                if [[ "$CHECKSUM_MODE" == "warn" && $clean -eq 1 ]]; then
                    sha256sum "$FNAME" | cut -d' ' -f1 > "$FNAME.checksum_mismatch"
                    echo "$FNAME" >> CHECKSUM_WARNINGS.txt
                    echo "  WARNING: checksum differs from the ESGF catalogue, kept anyway (CHECKSUM_MODE=warn): $FNAME" >&2
                    got=1; break 2
                fi
                fails=$((fails + 1))
                echo "  checksum mismatch (fail $fails/$TRIES) - restarting from zero: $FNAME" >&2
                rm -f "$FNAME"; clean=1
            elif [[ $rc -eq 22 || $rc -eq 33 ]]; then
                # HTTP error or resume refused (e.g. 416 when the partial file is already full length)
                fails=$((fails + 1))
                echo "  curl error $rc (fail $fails/$TRIES) - restarting from zero: $FNAME" >&2
                rm -f "$FNAME"; clean=1
            else
                after=$(stat -c %s "$FNAME" 2> /dev/null || echo 0)
                if (( after > before )); then
                    echo "  connection dropped (curl $rc) at ${after} of ${SIZE} bytes - resuming: $FNAME" >&2
                    pause=5
                else
                    fails=$((fails + 1))
                    echo "  curl error $rc, no progress (fail $fails/$TRIES) - retrying: $FNAME" >&2
                fi
            fi
            (( fails < TRIES )) && sleep "$pause"
        done
    done
    if [[ $got -eq 1 ]]; then
        echo "  download  $FNAME"
        n_ok=$((n_ok + 1))
    else
        echo "  FAILED    $FNAME" >&2
        rm -f "$FNAME"
        n_fail=$((n_fail + 1))
    fi
done 3< "$FILES_LIST"

echo "Done: ${n_ok} files OK (${n_local} linked from ${LOCAL_ARCHIVE:-local archive}), ${n_fail} failed -> $RAW_DIR"
if [[ $n_fail -ne 0 ]]; then
    echo "Not regridding: ${n_fail} file(s) failed. Run bash submit.sh again later to retry them." >&2
    exit 1
fi

# All files are complete and checked -> submit the regrid of this dataset as its own job.
# (Only when started by submit.sh; when run by hand, run regrid.sh yourself.)
if [[ "${SUBMIT_REGRID:-0}" == "1" ]]; then
    Q=$QOS_REGRID; TL=$TIME_REGRID; MEM=$MEM_REGRID
    if awk -v g="$SIZE_GB" -v t="${CHUNKED_ABOVE_GB:-1e12}" 'BEGIN { exit !(g > t) }'; then
        Q=${QOS_CHUNKED:-long}; TL=${TIME_CHUNKED:-5-00:00:00}; MEM=${MEM_CHUNKED:-64G}   # very large: chunked regrid
    fi
    REGRID_OPTS=(--parsable --account="$ACCOUNT" --partition="$PARTITION" --qos="$Q"
                 --time="$TL" --mem="$MEM" --array="$TASK_ID" --chdir="$PIPE_DIR"
                 --comment="$LIST" --export=ALL,PIPE_DIR="$PIPE_DIR")
    [[ -n "${EXCLUDE_NODES:-}" ]] && REGRID_OPTS+=(--exclude="$EXCLUDE_NODES")
    for try in 1 2 3; do
        if RJ=$(sbatch "${REGRID_OPTS[@]}" "$PIPE_DIR/regrid.sh" "$LIST"); then
            echo "Submitted regrid job ${RJ%%;*} (task $TASK_ID) for this dataset"
            exit 0
        fi
        echo "  sbatch failed (try $try/3)" >&2
        sleep 60
    done
    echo "ERROR: could not submit the regrid job - run bash submit.sh again to retry" >&2
    exit 2
fi
