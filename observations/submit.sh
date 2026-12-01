#!/bin/bash
# Downloads the observations and regrids them to the same 1-degree grid as the CMIP7 sets.
# Finds which dataset-years are missing or incomplete, submits one SLURM array per dataset (get.sh,
# one task at a time, so CDS gets one request at a time per dataset), and then a join job
# (combine.sh) that runs when all the arrays have finished.
#
#   bash submit.sh             find + submit
#   bash submit.sh --dry-run   only show what would be done
#
# Not part of the daily check (the user does not want daily updates for observations): run it by hand
# whenever newer months are wanted - only the new or incomplete years are fetched.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
CODE_DIR=$(pwd)
source config.sh
DRY=0; ONLY=""; AFTER=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --only)    ONLY=$2; shift ;;    # e.g. --only "oras5 aviso": just these datasets
        --after)   AFTER=$2; shift ;;   # a running obs job the join job must also wait for (skips the queue check)
        *) echo "usage: bash submit.sh [--dry-run] [--only \"DATASETS\"] [--after JOBID]"; exit 1 ;;
    esac; shift
done
[[ -n "$ONLY" ]] && DATASETS=$ONLY
mkdir -p lists logs
[[ -z "$CDO_MODULE" ]] || module load "$CDO_MODULE" 2> /dev/null || true

if [[ $DRY -eq 0 && -z "$AFTER" ]] && q=$(squeue -u "$USER" -h -n obs_get,obs_combine 2> /dev/null) && [[ -n "$q" ]]; then
    echo "Observation jobs are still in the queue - nothing submitted."; exit 0
fi

THIS_YEAR=$(date +%Y)
LIST="lists/todo_$(date +%Y%m%d_%H%M%S).txt"; : > "$LIST"
for DS in $DATASETS; do
    PCS="$OUT_DIR/pieces/$DS"
    if [[ "$DS" == oisst ]]; then
        LOCAL=$(stat -c %Y "$PCS/tos_all.nc" 2> /dev/null || echo 0)
        REMOTE=$(curl -sfI "$OISST_URL" | sed -n 's/^last-modified: *//Ip' | tr -d '\r')
        REMOTE=$(date -d "${REMOTE:-now}" +%s 2> /dev/null || echo 1)
        (( REMOTE > LOCAL )) && echo "oisst" >> "$LIST"
        continue
    fi
    FIRST="FIRST_YEAR_$DS"; V=$(case $DS in era5) echo uas;; oras5) echo thetao;; aviso) echo zos;; esac)
    NEED=()
    for (( Y = ${!FIRST}; Y <= THIS_YEAR; Y++ )); do
        P="$PCS/${V}_${Y}.nc"
        if [[ -s "$P" && $Y -lt $THIS_YEAR ]] && [[ "$(cdo -s ntime "$P" 2> /dev/null)" == 12 ]]; then continue; fi
        NEED+=("$Y")
    done
    if [[ "$DS" != oras5 ]]; then
        for Y in "${NEED[@]}"; do echo "$DS $Y" >> "$LIST"; done
        continue
    fi
    # ORAS5: all the years in ONE request (one line), split only by CDS product type and at
    # ORAS5_YEARS_PER_REQUEST years (CDS allows 360 months per request); this year on its own line
    LINE=""; LPT=""
    for Y in "${NEED[@]}"; do (( Y <= ORAS5_ICDC_UNTIL )) && echo "oras5 $Y" >> "$LIST"; done   # ICDC: one line per year
    for Y in $(for Y in "${NEED[@]}"; do (( Y > ORAS5_ICDC_UNTIL )) && echo "$Y"; done) ""; do
        PT=""; [[ -n "$Y" ]] && { (( Y <= ORAS5_CONSOLIDATED_UNTIL )) && PT=c || PT=o; [[ $Y -eq $THIS_YEAR ]] && PT=now; }
        if [[ -n "$LINE" ]] && [[ "$PT" != "$LPT" || $(wc -w <<< "$LINE") -ge $ORAS5_YEARS_PER_REQUEST ]]; then
            echo "oras5$LINE" >> "$LIST"; LINE=""
        fi
        [[ -z "$Y" ]] && break
        LINE+=" $Y"; LPT=$PT
    done
done
N=$(grep -c . "$LIST")
echo "To do: $N tasks (only ORAS5 after $ORAS5_ICDC_UNTIL uses CDS: one request per task)"; awk '{c[$1]++; y[$1]+=NF-1} END {for (k in c) printf "  %-6s %3d tasks, %3d years\n", k, c[k], y[k]}' "$LIST" | sort

if grep -q '^oras5 ' "$LIST" && [[ ! -s "$OUT_DIR/grids/oras5_weights_${GRID_NAME}.nc" ]]; then
    echo "ERROR: ORAS5 weights missing - run once:  bash prepare_oras5.sh <one ORAS5 votemper file>"; exit 1
fi
if [[ $DRY -eq 1 || $N -eq 0 ]]; then
    rm -f "$LIST"; [[ $N -eq 0 ]] && echo "Nothing to submit"; exit 0
fi

OPTS=(--parsable --account="$ACCOUNT" --partition="$PARTITION" --qos="$QOS" --chdir="$CODE_DIR" --export=ALL
      ${EXCLUDE_NODES:+--exclude="$EXCLUDE_NODES"})
# One array per dataset, running ONE task at a time (%1): CDS rejects requests when too many are queued
# for one dataset ("please request data sequentially"). The datasets still run side by side.
# ERA5 is read from JASMIN, not CDS, so it runs PARALLEL_era5 tasks at a time.
JOBS=(); MSG=""
for DS in $(awk '{print $1}' "$LIST" | uniq); do
    DL="${LIST%.txt}_${DS}.txt"; grep "^$DS\b" "$LIST" > "$DL"; ND=$(grep -c . "$DL")
    PAR="PARALLEL_$DS"; PAR=${!PAR:-$MAX_PARALLEL}
    J=$(sbatch "${OPTS[@]}" --job-name=obs_get --time="$TIME" --mem="$MEM" --array="0-$((ND - 1))%${PAR}" \
        get.sh "$CODE_DIR/$DL") || { echo "ERROR: sbatch failed for $DS"; continue; }
    JOBS+=("${J%%;*}"); MSG+=" $DS ${J%%;*} ($ND tasks),"
done
rm -f "$LIST"
[[ ${#JOBS[@]} -eq 0 ]] && { echo "ERROR: nothing submitted"; exit 1; }
DEP=$(IFS=:; echo "${JOBS[*]}${AFTER:+:$AFTER}")
CJ=$(sbatch "${OPTS[@]}" --time=04:00:00 --mem=8G --dependency="afterany:$DEP" combine.sh $ONLY) || CJ="NOT SUBMITTED"
echo "Submitted $N tasks:${MSG%,}. Join job ${CJ%%;*}. Logs: $CODE_DIR/logs/"
