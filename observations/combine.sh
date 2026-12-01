#!/bin/bash
#SBATCH --job-name=obs_combine
#SBATCH --output=logs/combine_%j.out
#SBATCH --error=logs/combine_%j.out
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=1
# Joins the year pieces of every dataset into the final global files (submitted by submit.sh to run
# after the get.sh array):  $OUT_DIR/regridded_1deg/<var>_mon_obs/<var>_obs_<NAME>.nc
# A final file is written under a temporary name first, so nobody sees a half-written file.
#   by hand:  bash combine.sh                 (all datasets)
#             bash combine.sh era5 aviso      (only these datasets)
set -uo pipefail
CODE_DIR=${SLURM_SUBMIT_DIR:-$(cd "$(dirname "$0")" && pwd)}
cd "$CODE_DIR" || exit 1
source config.sh
[[ -z "$CDO_MODULE" ]] || module load "$CDO_MODULE" 2> /dev/null || true
FAIL=0
ONLY=" $* "
for item in oisst:tos era5:uas era5:vas oras5:thetao aviso:zos; do
    DS=${item%:*}; V=${item#*:}; NAME_VAR="NAME_$DS"
    [[ $# -gt 0 && "$ONLY" != *" $DS "* ]] && continue
    PIECES=("$OUT_DIR/pieces/$DS/${V}_"[0-9][0-9][0-9][0-9].nc "$OUT_DIR/pieces/$DS/${V}_all.nc")
    EXIST=(); for p in "${PIECES[@]}"; do [[ -s "$p" ]] && EXIST+=("$p"); done
    [[ ${#EXIST[@]} -eq 0 ]] && { echo "$V ($DS): no pieces yet"; continue; }
    D="$OUT_DIR/regridded_${GRID_NAME}/${V}_mon_obs"; F="$D/${V}_obs_${!NAME_VAR}.nc"
    mkdir -p "$D"
    if cdo -s -O $CDO_OPTS mergetime "${EXIST[@]}" "${F%.nc}.tmp.nc" && mv -f "${F%.nc}.tmp.nc" "$F"; then
        Y=$(cdo -s showyear "$F" | xargs); echo "$V ($DS): $(cdo -s ntime "$F") months, ${Y%% *}-${Y##* } -> $F"
    else
        echo "ERROR: could not join $V ($DS)" >&2; rm -f "${F%.nc}.tmp.nc"; FAIL=1
    fi
done
exit $FAIL
