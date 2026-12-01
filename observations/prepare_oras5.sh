#!/bin/bash
# Once, before the first ORAS5 download (submit.sh runs it when needed): makes
#   $OUT_DIR/grids/oras5_orca025_with_corners.nc  - the ORAS5 grid with cell corners (make_orca_grid.py)
#   $OUT_DIR/grids/oras5_weights_1deg.nc          - conservative weights ORCA025 -> 1 degree (cdo gencon)
# from ONE ORAS5 file (any month).   bash prepare_oras5.sh <one ORAS5 votemper file>
set -euo pipefail
cd "$(dirname "$0")"; source config.sh
SRC=${1:?usage: bash prepare_oras5.sh <one ORAS5 votemper .nc file>}
[[ -z "$CDO_MODULE" ]] || module load "$CDO_MODULE" 2> /dev/null || true
mkdir -p "$OUT_DIR/grids"
OG="$OUT_DIR/grids/oras5_orca025_with_corners.nc"; W="$OUT_DIR/grids/oras5_weights_${GRID_NAME}.nc"
python make_orca_grid.py "$SRC" "$OG.tmp" && mv -f "$OG.tmp" "$OG"
# no mask in the weights: every level is divided by its own ocean fraction later (see get.sh)
cdo -s -O gencon,"$GRIDFILE" -setmisstoc,0 -setgrid,"$OG" -selindexbox,2,1441,1,1020 -sellevidx,1 -selname,votemper "$SRC" "$W.tmp" \
    && mv -f "$W.tmp" "$W"
echo "made $OG and $W"
