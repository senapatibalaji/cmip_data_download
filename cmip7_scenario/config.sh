# Settings for the CMIP7 SCENARIO download + regrid pipeline. Edit this file, then run:  bash submit.sh
# (bash submit.sh --dry-run  shows what would be downloaded without submitting anything)

# ---- Site settings (SLURM account, output disk, CDO module, local archives) ----------
# They come from ../site.sh (copy ../site.example.sh to ../site.sh and edit it).
_SITE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/site.sh"
[[ -f "$_SITE" ]] || { echo "ERROR: $_SITE not found - copy site.example.sh to site.sh and edit it" >&2; exit 1; }
source "$_SITE"

# ---- Where data goes ------------------------------------------------------------
# Raw files go to       $OUT_DIR/raw/<VAR>/<dataset_id>/
# Regridded files go to $OUT_DIR/regridded_<GRID_NAME>/<experiment>/<VAR>_<freq>_<branding>/<VAR>_<experiment>_<model>_<member>_<grid>.nc
# NO_REGRID variables:  $OUT_DIR/native/<experiment>/<VAR>_<freq>_<branding>/<VAR>_<experiment>_<model>_<member>_<grid>.nc
OUT_DIR="${OUT_DIR:-$OUT_BASE/cmip7_scenario}"

# ---- Variables ------------------------------------------------------------------
# Space-separated. Each entry is  VAR  or  VAR:BRANDING  or  VAR@LEVEL  (or VAR:BRANDING@LEVEL)
#   VAR            -> the plain time mean (see TEMPORAL_LABELS / SKIP_AREA_LABELS below)
#   VAR:BRANDING   -> one specific CMIP7 branding, e.g. tas:tmax-h2m-hxy-u or rlds:tavg-u-hxy-si
#   VAR@LEVEL      -> one vertical level only (file units, e.g. ta@85000 = 850 hPa); default all levels
# You can also give variables on the command line: bash submit.sh tos psl
VARIABLES="tos uas vas zos thetao rlds rsds rlus rsus hfss hfls sos so mlotst clt tas tauu tauv psl pr uo vo"

# ---- What to search for on ESGF-West (STAC catalogue) ---------------------------
# Leave a filter empty ("") to accept everything. Lists are comma-separated.
EXPERIMENT="scen7-h,scen7-m,scen7-vl"   # comma-separated; ScenarioMIP 2022-2100, continuing "historical"
                                  # (emissions-driven versions, continuing esm-hist: esm-scen7-h,esm-scen7-m,esm-scen7-vl)
FREQUENCY="mon"
ACTIVITY=""                       # e.g. "CMIP"
REGION="glb"
MODELS=""                         # e.g. "UKESM1-3-LL,CanESM6-0-MR"
VARIANTS=""                       # e.g. "r1i1p1f1,r2i1p1f1"; empty = ALL ensemble members
TEMPORAL_LABELS="tavg,ti"         # default branding choice: time means (tavg) and fixed fields (ti);
                                  # skips tmax/tmin/tmaxavg/tminavg/tpt unless asked for with VAR:BRANDING
SKIP_AREA_LABELS="si"             # skips sea-ice-only means (e.g. rlds tavg-u-hxy-si) unless asked for
HORIZONTAL_LABELS="hxy"           # maps only: skips global-mean series (e.g. tos tavg-u-hm-sea)
SKIP_VERTICAL_LABELS="d300m,d700m,d2000m"   # skips depth-averaged versions (e.g. CanESM6 thetao 0-300 m)

# ---- Regridding -----------------------------------------------------------------
GRIDFILE="gridfile_1deg.txt"      # relative to this folder, or an absolute path
GRID_NAME="1deg"
REMAP="remapcon"                  # first choice (conservative, needs cell bounds)
FALLBACK_REMAPS="remapbil remapdis"   # tried in order if REMAP fails (e.g. no cell bounds)
NO_REGRID="areacello areacella"   # kept on the native grid (regridding a cell area is meaningless;
                                  # areas of the 1-degree grid:  cdo gridarea gridfile_1deg.txt out.nc)
CDO_OPTS="-f nc4 -z zip_1"        # netCDF4 + light compression for outputs ("" = uncompressed)
# CDO_MODULE (module providing cdo) is set in ../site.sh
DELETE_RAW=1                      # 1 = delete raw files after a successful regrid

# ---- Very large datasets (UKCM2a-0-HH 3D ocean: 1.8-3.4 TB each) ---------------------
# Above this size a dataset is regridded file by file (restartable, see regrid.sh) in its own
# long job. One CPU per job is the LOTUS limit for the standard/short/long queues.
# Measured (thetao, eORCA12, 75 levels): ~2.5 min and ~5 GB per 6-month file -> ~14 h per variable.
CHUNKED_ABOVE_GB=200
QOS_CHUNKED="long";  TIME_CHUNKED="5-00:00:00";  MEM_CHUNKED="16G"
# 3D ocean variables always use the same weights-once method (in their normal queue): exactly
# remapcon, but the weights are made once per grid. Plain remapcon recomputes them for every depth
# level and, in UKESM1-3-LL (ocean mask changes every January), again every year: days per dataset.
FRACTION_VARS="thetao so uo vo"

# ---- Download checks ------------------------------------------------------------
# Files already in this archive (same DRS path, same size) are symlinked instead of downloaded.
# On JASMIN, /badc/cmip7/data holds the UK models (the same files CEDA serves to ESGF). "" = always download.
LOCAL_ARCHIVE="$CMIP7_ARCHIVE"          # from ../site.sh

# strict = a file whose sha256 differs from the ESGF catalogue counts as failed (that task and its
#          regrid are skipped). As of 2026-11-11 ALL CanESM5-1 files on crd-esgf-drc.ec.gc.ca differ
#          from the catalogue (the files were replaced on the server after publishing).
# warn   = keep a complete download even if its checksum differs; listed in RAW_DIR/CHECKSUM_WARNINGS.txt
CHECKSUM_MODE="${CHECKSUM_MODE:-warn}"

# ---- SLURM ----------------------------------------------------------------------
# ACCOUNT, PARTITION and EXCLUDE_NODES are set in ../site.sh
QOS_DOWNLOAD="standard"; TIME_DOWNLOAD="24:00:00"; MEM_DOWNLOAD="4G"
QOS_REGRID="standard";   TIME_REGRID="24:00:00";   MEM_REGRID="48G"
MAX_PARALLEL=50                   # max download tasks running at once (be kind to data nodes;
                                  # ~1650 of the tasks are CanESM6 on one Canadian server)
DOWNLOAD_TRIES=6                  # attempts per file; a dropped connection resumes, it does not restart
