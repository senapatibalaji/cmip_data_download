#!/bin/bash
#SBATCH --job-name=cmip7_daily
#SBATCH --output=logs/daily_%j.out
#SBATCH --error=logs/daily_%j.out
#SBATCH --time=04:00:00
#SBATCH --mem=2G
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1

# Once a day: fetches new CMIP7 data (new models, new members, new variables) for every run in runs.txt.
#   1. books tomorrow's check first (so the daily chain goes on even if this job gets killed)
#   2. for each run: if its jobs are still in the queue, it is skipped today (its watcher searches ESGF
#      again anyway when they finish); otherwise it runs that run's own  bash submit.sh , which searches
#      ESGF and submits only datasets that are not done yet, and then starts the run's watcher (watch.sh)
#   3. writes one line per run to history.txt
#   4. per-person subsets (../projects): cuts any new 1-degree files to each person's region
#      (bash ../projects/update.sh) and writes one line per person to history.txt
#
# Start once (from this folder):  source ../site.sh; sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=short daily.sh
# Stop:                           touch STOP
# What it found:                  history.txt        Details: logs/daily_<jobid>.out

set -uo pipefail
DAILY_DIR=${DAILY_DIR:-${SLURM_SUBMIT_DIR:-$(cd "$(dirname "$0")" && pwd)}}
cd "$DAILY_DIR" || exit 1
mkdir -p logs

DAILY_TIME="06:00"                     # time of day of the check
SITE="$DAILY_DIR/../site.sh"           # ACCOUNT, PARTITION, EXCLUDE_NODES (copy ../site.example.sh to ../site.sh)
[[ -f "$SITE" ]] || { echo "ERROR: $SITE not found - copy site.example.sh to site.sh and edit it" >&2; exit 1; }
source "$SITE"
QOS="short"
KEEP_LOG_DAYS=60                       # older logs/daily_*.out are deleted

log()  { echo "$(date '+%F %H:%M')  $*"; }
hist() { log "$*"; echo "$(date '+%F %H:%M')  $*" >> history.txt; }

if [[ -f STOP ]]; then
    hist "STOP file found - no check, and no further checks booked (rm STOP, then sbatch daily.sh, to restart)"
    exit 0
fi

# 1. keep a check booked for tomorrow AND the day after, so that one check killed by LOTUS
#    (it happened on 28 Nov 2026) does not end the daily chain - only that day is missed
book_next() {
    local begins n day when id try ok
    if ! begins=$(squeue -u "$USER" -h -n cmip7_daily -t PD -o %S 2> /dev/null); then
        log "WARNING: squeue failed - booking the next checks anyway"; begins=""
    fi
    for n in 1 2; do
        day=$(date -d "+$n day" +%F)
        if grep -q "^$day" <<< "$begins"; then
            log "check for $day already booked"; continue
        fi
        when="${day}T${DAILY_TIME}:00"
        ok=0
        for try in 1 2 3; do
            if id=$(sbatch --parsable --account="$ACCOUNT" --partition="$PARTITION" --qos="$QOS" \
                    --begin="$when" --chdir="$DAILY_DIR" --export=ALL,DAILY_DIR="$DAILY_DIR" \
                    ${EXCLUDE_NODES:+--exclude="$EXCLUDE_NODES"} daily.sh); then
                log "check booked: job ${id%%;*} at $when"; ok=1; break
            fi
            sleep 60
        done
        [[ $ok -eq 1 ]] || hist "ERROR: could not book the check for $day - restart with: cd $DAILY_DIR && sbatch --account=$ACCOUNT --partition=$PARTITION --qos=$QOS daily.sh"
    done
}

# true while any of my jobs (downloads, regrids, watcher) works in this run's folder; unknown = busy
run_busy() {
    local dir=$1 dirp jobs
    dirp=$(cd "$dir" && pwd -P)
    jobs=$(squeue -u "$USER" -h -o '%Z' 2> /dev/null) || return 0
    grep -qxF -e "$dir" -e "$dirp" <<< "$jobs"
}

log "daily check started on $(hostname)"
book_next
find logs -name 'daily_*.out' -mtime +"$KEEP_LOG_DAYS" -delete 2> /dev/null

# 2. check every run
PARENT=$(cd "$DAILY_DIR/.." && pwd)
while read -r RUN _; do
    [[ -z "$RUN" || "$RUN" == \#* ]] && continue
    [[ "$RUN" == /* ]] && DIR=$RUN || DIR="$PARENT/$RUN"
    NAME=$(basename "$DIR")
    if [[ ! -f "$DIR/submit.sh" ]]; then
        hist "$NAME: ERROR - no submit.sh in $DIR (check runs.txt)"; continue
    fi
    if run_busy "$DIR"; then
        hist "$NAME: busy - skipped today (its watcher searches ESGF again when its jobs finish)"; continue
    fi

    log "$NAME: searching ESGF"
    OUT=$(cd "$DIR" && bash submit.sh 2>&1); rc=$?
    echo "$OUT" | grep -vE '^ *[0-9]+  |page [0-9]+:'      # into this job's log, without the long dataset table
    if [[ $rc -ne 0 ]]; then
        hist "$NAME: ERROR - submit.sh failed (ESGF search down?) - see logs/daily_${SLURM_JOB_ID:-manual}.out"; continue
    fi
    if grep -q '^Nothing to submit' <<< "$OUT"; then
        hist "$NAME: up to date"; continue
    fi

    N=$(sed -n 's/^Submitted \([0-9]*\) datasets.*/\1/p' <<< "$OUT")
    DL=$(sed -n 's/^Submitted .*download job \([0-9]*\).*/\1/p' <<< "$OUT")
    LIST=$(sed -n 's/^Submitted .*(task list: \(.*\))$/\1/p' <<< "$OUT")
    # what is new, e.g. "historical UKESM1-3-LL r7i1p1f2 (22)"
    WHAT=$(awk -F'\t' '{split($3, d, "."); n[d[6] " " $4 " " $5]++}
                       END {for (k in n) print k " (" n[k] ")"}' "$DIR/$LIST" 2> /dev/null | sort)
    N_GROUPS=$(grep -c . <<< "$WHAT")
    WHAT=$(head -8 <<< "$WHAT" | paste -sd ';' | sed 's/;/, /g')
    (( N_GROUPS > 8 )) && WHAT="$WHAT, and $((N_GROUPS - 8)) more"

    # a fresh watcher for this run retries failures until everything is done
    rm -f "$DIR/logs/watch_rounds" "$DIR/logs/watch_handovers"
    W=$(cd "$DIR" && sbatch --parsable --account="$ACCOUNT" --partition="$PARTITION" --qos=standard \
            ${EXCLUDE_NODES:+--exclude="$EXCLUDE_NODES"} watch.sh 2>&1) || W="NOT STARTED ($W)"
    hist "$NAME: ${N:-?} new or missing datasets submitted: $WHAT  [download job ${DL:-?}, watcher ${W%%;*}]"
done < runs.txt

# 4. per-person subsets: cut the 1-degree files that are new since yesterday to each person's region
PROJ_UPDATE="$PARENT/projects/update.sh"
if [[ -f "$PROJ_UPDATE" ]]; then
    log "projects: looking for new files to cut"
    OUT=$(bash "$PROJ_UPDATE" 2>&1) || true
    grep -v '^SUMMARY ' <<< "$OUT"
    while read -r _ LINE; do
        hist "projects/$LINE"
    done < <(grep '^SUMMARY ' <<< "$OUT")
fi
log "daily check finished"
