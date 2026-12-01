#!/bin/bash
#SBATCH --job-name=obs_get
#SBATCH --output=logs/get_%A_%a.out
#SBATCH --error=logs/get_%A_%a.out
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
# Account, partition, qos, time, memory and --array are set by submit.sh.

# One array task = one dataset and one year (ORAS5: several years in ONE request; OISST: the whole file): download, regrid to 1 degree,
# delete the download, and write the year piece  $OUT_DIR/pieces/<dataset>/<var>_<YYYY>.nc .
# combine.sh then joins the pieces into the final files.
#
#   via SLURM:  bash submit.sh                                  (recommended)
#   by hand:    TASK_ID=0 bash get.sh lists/todo_XXXX.txt

set -uo pipefail
CODE_DIR=${SLURM_SUBMIT_DIR:-$(cd "$(dirname "$0")" && pwd)}
cd "$CODE_DIR" || exit 1
source config.sh
GRID="$CODE_DIR/$GRIDFILE"
LIST=${1:?usage: TASK_ID=N bash get.sh lists/todo_XXXX.txt}
TASK_ID=${SLURM_ARRAY_TASK_ID:-${TASK_ID:-0}}
read -r DS YEAR MORE <<< "$(sed -n "$((TASK_ID + 1))p" "$LIST")"
[[ -z "${DS:-}" ]] && { echo "ERROR: no line $((TASK_ID + 1)) in $LIST" >&2; exit 1; }

[[ -z "$CDO_MODULE" ]] || module load "$CDO_MODULE" 2> /dev/null || echo "WARNING: could not load module $CDO_MODULE" >&2
RAW="$OUT_DIR/raw/$DS/${YEAR:-all}"; PCS="$OUT_DIR/pieces/$DS"
mkdir -p "$RAW" "$PCS"
echo "$(date '+%F %T') task $TASK_ID: $DS ${YEAR:-} on $(hostname)"

THIS_YEAR=$(date +%Y); THIS_MONTH=$((10#$(date +%m)))
last_month() { [[ "$1" -eq "$THIS_YEAR" ]] && echo $((THIS_MONTH - 1)) || echo 12; }   # newest month to ask for

# cds DATASET JSON OUT -> 0 ok, 3 no data (not out yet), 1 error; 3 tries for errors
cds() {
    local rc try
    for try in 1 2 3; do
        python "$CODE_DIR/cds_get.py" "$1" "$2" "$3"; rc=$?
        [[ $rc -ne 1 ]] && return $rc
        echo "  CDS error (try $try of 3)" >&2; sleep 120
    done
    return 1
}

# join the month pieces of a year into the year piece; the month pieces of a full year are deleted
join_year() {   # join_year VAR [YEAR]
    local v=$1 y=${2:-$YEAR} n
    local months=("$PCS/${v}_${y}"[01][0-9].nc)
    [[ -e "${months[0]}" ]] || { echo "  $v: no month of $y (yet)"; return 0; }
    cdo -s -O $CDO_OPTS mergetime "${months[@]}" "$PCS/${v}_${y}.tmp.nc" && mv -f "$PCS/${v}_${y}.tmp.nc" "$PCS/${v}_${y}.nc" || return 1
    n=$(cdo -s ntime "$PCS/${v}_${y}.nc")
    echo "  $v $y: $n months"
    [[ "$n" -eq 12 ]] && rm -f "${months[@]}"   # an incomplete (current) year keeps them for next time
    return 0
}

FAIL=0
case "$DS" in
oisst)   # one file with all months; whole file regridded in one go
    F="$RAW/$(basename "$OISST_URL")"
    wget -q -N -P "$RAW" "$OISST_URL" || { echo "ERROR: download failed: $OISST_URL" >&2; exit 1; }
    cdo -s -O $CDO_OPTS remapcon,"$GRID" -setname,tos -selname,sst "$F" "$PCS/tos_all.tmp.nc" \
        && mv -f "$PCS/tos_all.tmp.nc" "$PCS/tos_all.nc" && rm -f "$F" || FAIL=1
    ;;
era5)    # from the JASMIN copy of ERA5 (CEDA archive, hourly files): monthly mean of the hourly 10 m winds
         # (= the CDS "monthly averaged reanalysis"); a month with any hour missing is skipped
    for m in $(seq -w 1 "$(last_month "$YEAR")"); do
        NH_WANT=$(( 24 * 10#$(date -d "$YEAR-$m-01 +1 month -1 day" +%d) ))
        for pair in uas:10u:eastward_wind vas:10v:northward_wind; do
            IFS=: read -r v s sn <<< "$pair"
            P="$PCS/${v}_${YEAR}${m}.nc"; [[ -s "$P" ]] && continue
            FILES=("$ERA5_DIR/$YEAR/$m"/*/*."$s".nc)
            NH=${#FILES[@]}; [[ -e "${FILES[0]}" ]] || NH=0
            if (( NH != NH_WANT )); then echo "  $YEAR-$m $v: $NH of $NH_WANT hours on JASMIN - skipped"; continue; fi
            if cdo -s -O $CDO_OPTS remapcon,"$GRID" -setattribute,"$v@units=m s-1,$v@standard_name=$sn" -setname,"$v" \
                   -timmean -cat [ "${FILES[@]}" ] "${P%.nc}.tmp.nc"; then
                mv -f "${P%.nc}.tmp.nc" "$P"
            else
                FAIL=1; rm -f "${P%.nc}.tmp.nc"
            fi
        done
        echo "  $YEAR-$m done"
    done
    join_year uas || FAIL=1; join_year vas || FAIL=1
    ;;
oras5)   # 1958-2018 from the public ICDC (Uni Hamburg) copy, one monthly file each (no queue);
         # later years: ONE CDS request for all the missing months of this task's years (CDS allows 360 months).
         # Conservative regrid with the weights made by prepare_oras5.sh
    W="$OUT_DIR/grids/oras5_weights_${GRID_NAME}.nc"; OG="$OUT_DIR/grids/oras5_orca025_with_corners.nc"
    [[ -s "$W" && -s "$OG" ]] || { echo "ERROR: run  bash prepare_oras5.sh  first (no $W)" >&2; exit 1; }
    regrid_oras5() {   # regrid_oras5 FILE YYYYMM
        local N=$1 ym=$2 P="$PCS/thetao_$2.nc"
        local IN="-setgrid,$OG -selindexbox,2,1441,1,1020 -setname,thetao -selname,votemper $N"
        # exactly remapcon: weights made once; each level divided by its own regridded ocean fraction
        if cdo -s -O $CDO_OPTS div -remap,"$GRID","$W" -setmisstoc,0 $IN \
               -setctomiss,0 -remap,"$GRID","$W" -setmisstoc,0 -setrtoc,-1e19,1e19,1 $IN "${P%.nc}.tmp.nc"; then
            mv -f "${P%.nc}.tmp.nc" "$P"; echo "  ${ym:0:4}-${ym:4} done"
        else
            FAIL=1; rm -f "${P%.nc}.tmp.nc"
        fi
        rm -f "$N"
    }
    RY=(); RM=()   # years and months to ask CDS for
    for y in $YEAR $MORE; do
        for m in $(seq -w 1 "$(last_month "$y")"); do
            [[ -s "$PCS/thetao_${y}${m}.nc" ]] && continue
            if (( y <= ORAS5_ICDC_UNTIL )); then
                (( y <= 1978 )) && U=$ORAS5_ICDC_BACK || U=$ORAS5_ICDC
                F="$RAW/votemper_ORAS5_1m_${y}${m}_grid_T_02.nc"
                if curl -sf --retry 3 -o "$F" "$U/votemper_ORAS5_1m_${y}${m}_grid_T_02.nc"; then
                    regrid_oras5 "$F" "$y$m"
                else
                    echo "  $y-$m: download from ICDC failed" >&2; FAIL=1; rm -f "$F"
                fi
            else
                [[ " ${RY[*]} " == *" $y "* ]] || RY+=("$y"); [[ " ${RM[*]} " == *" $m "* ]] || RM+=("$m")
            fi
        done
    done
    if (( ${#RY[@]} )); then
        (( RY[0] <= ORAS5_CONSOLIDATED_UNTIL )) && PT="consolidated" || PT="operational"   # submit.sh never mixes the two
        Z="$RAW/oras5.zip"
        REQ='{"product_type":["'$PT'"],"vertical_resolution":"all_levels","variable":["potential_temperature"],"year":['$(printf '"%s",' "${RY[@]}" | sed 's/,$//')'],"month":['$(printf '"%s",' "${RM[@]}" | sed 's/,$//')']}'
        echo "  one CDS request: years ${RY[*]}, months ${RM[*]}"
        cds reanalysis-oras5 "$REQ" "$Z"; rc=$?
        if [[ $rc -eq 0 ]]; then
            unzip -oq "$Z" -d "$RAW/x" && rm -f "$Z"
            for N in "$RAW/x"/*.nc; do
                ym=$(basename "$N" | grep -oE '_[0-9]{6}_' | tr -d _)
                if [[ -n "$ym" && ! -s "$PCS/thetao_${ym}.nc" ]]; then regrid_oras5 "$N" "$ym"; else rm -f "$N"; fi
            done
            rm -rf "$RAW/x"
        elif [[ $rc -eq 3 ]]; then
            echo "  not on CDS (yet) - skipped"
        else
            FAIL=1
        fi
        rm -f "$Z"
    fi
    for y in $YEAR $MORE; do join_year thetao "$y" || FAIL=1; done
    ;;
aviso)   # DAILY files from the public Copernicus Marine copy (the same C3S files as on CDS, no login, no queue);
         # monthly mean of adt, and the daily files of each month are deleted straight after.
         # A month is only made when all its days are there.
    for m in $(seq -w 1 "$(last_month "$YEAR")"); do
        P="$PCS/zos_${YEAR}${m}.nc"; [[ -s "$P" ]] && continue
        ND=$(date -d "$YEAR-$m-01 +1 month -1 day" +%d)
        KEYS=$(curl -sf --retry 3 "${AVISO_S3}?list-type=2&prefix=${AVISO_PREFIX}/${YEAR}/${m}/" | grep -oE "<Key>[^<]+\.nc</Key>" | sed 's/<[^>]*>//g')
        NK=$(grep -c . <<< "$KEYS")
        if (( NK != 10#$ND )); then echo "  $YEAR-$m: $NK of $ND days available - skipped"; continue; fi
        mkdir -p "$RAW/$m"
        for k in $KEYS; do
            curl -sf --retry 3 -o "$RAW/$m/$(basename "$k")" "$AVISO_S3/$k" || { echo "  download failed: $k" >&2; FAIL=1; }
        done
        F=("$RAW/$m"/*.nc)
        if [[ ${#F[@]} -eq 10#$ND ]] && cdo -s -O $CDO_OPTS remapcon,"$GRID" -setname,zos -monmean -mergetime -apply,-selname,adt [ "${F[@]}" ] "${P%.nc}.tmp.nc"; then
            mv -f "${P%.nc}.tmp.nc" "$P"; echo "  $YEAR-$m done (mean of ${#F[@]} days)"
        else
            FAIL=1; rm -f "${P%.nc}.tmp.nc"
        fi
        rm -rf "$RAW/$m"   # the daily files are never kept
    done
    join_year zos || FAIL=1
    ;;
*)  echo "ERROR: unknown dataset $DS" >&2; exit 1 ;;
esac
rmdir "$RAW" 2> /dev/null
echo "$(date '+%F %T') finished $DS ${YEAR:-} ($([[ $FAIL -eq 0 ]] && echo OK || echo 'WITH ERRORS'))"
exit $FAIL
