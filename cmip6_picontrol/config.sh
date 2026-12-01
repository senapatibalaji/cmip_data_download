# Settings for the CMIP6 PICONTROL download + regrid pipeline (CMIP6 versions of the CMIP7 models).
# Edit this file, then run:  bash submit.sh      (bash submit.sh --dry-run  shows what would be done)
# A copy of ../cmip7_historical/ for CMIP6. Only the search (cmip6_search.py) and the JASMIN archive
# path differ. One-off: CMIP6 is finished, so it is NOT in the daily check (run submit.sh again by hand).

# ---- Site settings (SLURM account, output disk, CDO module, local archives) ----------
# They come from ../site.sh (copy ../site.example.sh to ../site.sh and edit it).
_SITE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/site.sh"
[[ -f "$_SITE" ]] || { echo "ERROR: $_SITE not found - copy site.example.sh to site.sh and edit it" >&2; exit 1; }
source "$_SITE"

# ---- Where data goes ------------------------------------------------------------
# Raw files go to       $OUT_DIR/raw/<VAR>/<dataset_id>/   (mostly symlinks into /badc/cmip6)
# Regridded files go to $OUT_DIR/regridded_<GRID_NAME>/<VAR>_<freq>_<table>/<VAR>_<experiment>_<model>_<member>_<grid>.nc
OUT_DIR="${OUT_DIR:-$OUT_BASE/cmip6_picontrol}"

# ---- Variables: VAR:TABLE (CMIP6 table), optionally @LEVEL ------------------------
VARIABLES="tos:Omon zos:Omon thetao:Omon uas:Amon vas:Amon"

# ---- What to search for (comma-separated lists; "" = everything) ------------------
# Searched in: the ORNL esg-search index, ESGF-West + ESGF-East STAC, and (only for gaps) /badc/cmip6.
EXPERIMENT="piControl,control-1950"   # HadGEM3-GC31-HH has only the HighResMIP runs hist-1950 / control-1950
FREQUENCY="mon"
EXPERIMENT_MODELS="control-1950=HadGEM3-GC31-HH"   # the HighResMIP run is used ONLY for HH (HadGEM3-GC31-LL has one too)
# CMIP6 versions of the CMIP7 models (CMIP6 -> CMIP7 pairs chosen 2026-11-29):
#   ACCESS-ESM1-5 -> ACCESS-ESM1-6     CAS-ESM2-0 -> CAS-ESM2-1-CSM     CanESM5 -> CanESM6-0-MR
#   CanESM5-1 -> CanESM5-1 (same model)  HadGEM3-GC31-LL -> UKCM2-0-LL  HadGEM3-GC31-HH -> UKCM2a-0-HH
#   UKESM1-1-LL -> UKESM1-3-LL         KACE-1-0-G -> KACE-2-0-G
# Not published anywhere: UKESM1-1-LL uas/vas; KACE-1-0-G zos/thetao (and tos in piControl).
MODELS="ACCESS-ESM1-5,CAS-ESM2-0,CanESM5,CanESM5-1,HadGEM3-GC31-LL,HadGEM3-GC31-HH,UKESM1-1-LL,KACE-1-0-G"
VARIANTS=""                       # empty = ALL ensemble members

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

# ---- Very large datasets (HadGEM3-GC31-HH 3D ocean, like UKCM2a-0-HH in CMIP7) -----------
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
# On JASMIN, /badc/cmip6/data is CEDA's CMIP6 archive (most of these models). "" = always download.
LOCAL_ARCHIVE="$CMIP6_ARCHIVE"          # from ../site.sh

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
                                  # CanESM5-1 (~700 tasks) all come from one Canadian server)
DOWNLOAD_TRIES=6                  # attempts per file; a dropped connection resumes, it does not restart
