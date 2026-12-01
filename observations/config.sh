# Settings for the OBSERVATIONS download + 1-degree regrid. Edit this file, then run:  bash submit.sh
# (bash submit.sh --dry-run  shows what would be done without submitting anything)
#
# A one-off job (the user does not want daily updates for observations). Run  bash submit.sh  again later
# to add the newer months: only years that are missing or were incomplete are fetched again.

# ---- Site settings (SLURM account, output disk, CDO module, local archives) ----------
# They come from ../site.sh (copy ../site.example.sh to ../site.sh and edit it).
_SITE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/site.sh"
[[ -f "$_SITE" ]] || { echo "ERROR: $_SITE not found - copy site.example.sh to site.sh and edit it" >&2; exit 1; }
source "$_SITE"

# ---- Where data goes --------------------------------------------------------------
# Final files:  $OUT_DIR/regridded_1deg/<var>_mon_obs/<var>_obs_<DATASET>.nc   (whole globe, all years)
# Year pieces:  $OUT_DIR/pieces/<dataset>/<var>_<YYYY>.nc   (kept, so a later run only redoes new years)
# Downloads:    $OUT_DIR/raw/<dataset>/   (temporary: deleted as soon as they are regridded)
OUT_DIR="${OUT_DIR:-$OUT_BASE/observations}"
GRIDFILE="gridfile_1deg.txt"      # the same 1x1 degree grid as the CMIP7 sets (360 x 180, centres at x.5)
GRID_NAME="1deg"

# ---- Datasets: name  variable(s)  first year  (last year = this year) ----------------
#   oisst  tos      NOAA OISST v2.1 monthly 0.25 deg, one file from NOAA PSL (no years: always the whole file)
#   era5   uas vas  ERA5 10 m u/v wind components, 0.25 deg: monthly means of the HOURLY files in the
#                   JASMIN copy of ERA5 (CEDA archive, ERA5_DIR) - not from CDS (its queue was full for days)
#   oras5  thetao   ORAS5 potential temperature, 75 levels, ORCA025 (1/4 deg), from ICDC (to 2018) and CDS
#   aviso  zos      AVISO/DUACS (C3S vDT2024) absolute dynamic topography, daily 0.25 deg from Copernicus Marine,
#                   averaged to months; the daily files are deleted straight after
DATASETS="oisst era5 oras5 aviso"
FIRST_YEAR_era5=1979
FIRST_YEAR_oras5=1958
FIRST_YEAR_aviso=1993
ERA5_DIR="/badc/ecmwf-era5/data/oper/an_sfc"   # <YYYY>/<MM>/<DD>/ecmwf-era5_oper_an_sfc_<YYYYMMDDHH00>.10u.nc / .10v.nc
ORAS5_CONSOLIDATED_UNTIL=2014     # CDS product_type: consolidated up to this year, operational after
# ORAS5 up to ORAS5_ICDC_UNTIL comes from the public ICDC (Uni Hamburg) copy - the same files as CDS (checked:
# 1960-01 identical after regridding), no queue. Later years come from CDS.
ORAS5_ICDC_UNTIL=2018
ORAS5_ICDC_BACK="https://icdc.cen.uni-hamburg.de/thredds/fileServer/ftpthredds/EASYInit/oras5_backward_extension/ORCA025/votemper/opa0"   # 1958-1978
ORAS5_ICDC="https://icdc.cen.uni-hamburg.de/thredds/fileServer/ftpthredds/EASYInit/oras5/ORCA025/votemper/opa0"                           # 1979-2018
ORAS5_YEARS_PER_REQUEST=30        # ORAS5 years in ONE CDS request (CDS allows 360 months per request)
AVISO_VERSION="vdt2024"
# AVISO comes from the public Copernicus Marine copy of the same C3S product (SEALEVEL_GLO_PHY_CLIMATE_L4_MY_008_057,
# version 202411 = vDT2024), not from CDS: identical files, no login and no queue (CDS was blocked for days)
AVISO_S3="https://s3.waw3-1.cloudferro.com/mdl-native-07"
AVISO_PREFIX="native/SEALEVEL_GLO_PHY_CLIMATE_L4_MY_008_057/c3s_obs-sl_glo_phy-ssh_my_twosat-l4-duacs-0.25deg_P1D_202411"
OISST_URL="https://downloads.psl.noaa.gov/Datasets/noaa.oisst.v2.highres/sst.mon.mean.nc"

# file names of the final products (<var>_obs_<NAME>.nc)
NAME_oisst="OISST-v2-1"; NAME_era5="ERA5"; NAME_oras5="ORAS5"; NAME_aviso="AVISO-DT2024"

# ---- SLURM --------------------------------------------------------------------------
QOS="long"                        # ACCOUNT, PARTITION, EXCLUDE_NODES: ../site.sh
TIME="3-00:00:00"; MEM="16G"     # long: a task may wait many hours in the CDS queue before its download starts
MAX_PARALLEL=1                    # tasks at a time PER DATASET: CDS rejects requests when too many are queued
                                  # for one dataset ("request data sequentially"), so one at a time
PARALLEL_era5=10                  # ERA5 comes from JASMIN disk, not CDS: 10 years at a time
PARALLEL_aviso=4                  # AVISO comes from Copernicus Marine, not CDS: 4 years at a time
PARALLEL_oras5=4                  # ORAS5 up to 2018 comes from ICDC (one line per year); later years: CDS, few lines
CDO_OPTS="-f nc4 -z zip_1"
