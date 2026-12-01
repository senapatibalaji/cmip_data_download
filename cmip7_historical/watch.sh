#!/bin/bash
#SBATCH --job-name=cmip7_watch
#SBATCH --output=logs/watch_%j.out
#SBATCH --error=logs/watch_%j.out
#SBATCH --time=24:00:00
#SBATCH --mem=2G
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1

# Finishes a CMIP7 run with nobody watching. Runs as its own small SLURM job:
#   1. waits until no cmip7_download / cmip7_regrid jobs are in the queue
#      (meanwhile it frees regrids stuck on an old-style array dependency)
#   2. checks which datasets are still missing (status.sh)
#   3. if any are missing, runs  bash submit.sh  again, and goes back to 1
# It stops when nothing is missing, or after WATCH_MAX_ROUNDS resubmissions.
# Before its 24 h limit it hands over to a new copy of itself (at most WATCH_MAX_HANDOVERS times).
#
# Start it (from this folder):
#   source ../site.sh; sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=standard watch.sh
# Progress: logs/watch_<jobid>.out

set -uo pipefail
PIPE_DIR=${PIPE_DIR:-${SLURM_SUBMIT_DIR:-$(cd "$(dirname "$0")" && pwd)}}
cd "$PIPE_DIR" || exit 1
source config.sh

MAX_ROUNDS=${WATCH_MAX_ROUNDS:-4}
MAX_HANDOVERS=${WATCH_MAX_HANDOVERS:-4}
ROUNDS_FILE=logs/watch_rounds
HANDOVERS_FILE=logs/watch_handovers
deadline=$(( $(date +%s) + 23 * 3600 ))

log() { echo "$(date '+%F %H:%M')  $*"; }

busy() {   # true while CMIP7 jobs are queued - and also if squeue fails (never assume "empty" on an error)
    local out
    out=$(squeue -u "$USER" -h -n cmip7_download,cmip7_regrid 2> /dev/null) || return 0
    [[ -n "$out" ]]
}

release_stuck() {   # regrids from old runs that wait on an array dependency (aftercorr), which can get stuck
    local job task dep dl state
    while read -r job task dep; do
        [[ "$dep" =~ (after[a-z]*):([0-9]+) ]] || continue
        dl=${BASH_REMATCH[2]}
        state=$(sacct -j "${dl}_${task}" -X -n --format=State%20 2> /dev/null | awk 'NR == 1 {print $1}')
        case "$state" in
            COMPLETED) scontrol update JobId="${job}_${task}" Dependency= && log "released regrid ${job}_${task}" ;;
            RUNNING|PENDING|"") ;;
            *) scancel "${job}_${task}" && log "cancelled regrid ${job}_${task} (its download ${dl}_${task} ended $state)" ;;
        esac
    done < <(squeue -u "$USER" -h -r -n cmip7_regrid -t PD -o "%F %K %E" 2> /dev/null | grep -i after)
}

hand_over() {
    local n
    n=$(cat "$HANDOVERS_FILE" 2> /dev/null || echo 0)
    if (( n >= MAX_HANDOVERS )); then
        log "STOP: reached ${MAX_HANDOVERS} hand-overs - check the run by hand (bash status.sh)"
        exit 1
    fi
    echo $((n + 1)) > "$HANDOVERS_FILE"
    sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=standard --chdir="$PIPE_DIR" \
        --export=ALL,PIPE_DIR="$PIPE_DIR" ${EXCLUDE_NODES:+--exclude="$EXCLUDE_NODES"} watch.sh \
        && log "time limit near - handed over to a new watcher job"
    exit 0
}

log "watcher started on $(hostname) (max ${MAX_ROUNDS} resubmission rounds)"
while :; do
    while busy; do
        (( $(date +%s) > deadline )) && hand_over
        release_stuck
        sleep 600
    done

    # Nothing queued: how much is still missing? (a dry run writes a fresh, complete list)
    LIST=$(bash submit.sh --dry-run 2>&1 | sed -n 's/.*Task list kept in //p')
    if [[ ! -f "$LIST" ]]; then
        log "search failed (ESGF unreachable?) - trying again in 10 minutes"
        sleep 600; continue
    fi
    STATUS=$(bash status.sh "$LIST")
    rm -f "$LIST"
    log "$(echo "$STATUS" | tail -1)"
    if echo "$STATUS" | tail -1 | grep -q 'missing: 0 '; then
        log "ALL DONE - nothing missing."
        rm -f "$ROUNDS_FILE" "$HANDOVERS_FILE"
        exit 0
    fi

    rounds=$(cat "$ROUNDS_FILE" 2> /dev/null || echo 0)
    if (( rounds >= MAX_ROUNDS )); then
        log "STOP after ${MAX_ROUNDS} resubmission rounds. Still missing:"
        echo "$STATUS" | grep MISSING
        exit 1
    fi
    echo $((rounds + 1)) > "$ROUNDS_FILE"
    log "round $((rounds + 1)): resubmitting the missing datasets"
    bash submit.sh 2>&1 | grep -E 'Submitted|Nothing|ERROR'
    sleep 300   # give the new jobs time to appear in the queue
    (( $(date +%s) > deadline )) && hand_over
done
