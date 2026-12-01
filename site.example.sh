# Site settings: the ONLY file a new user has to edit.
#   cp site.example.sh site.sh      then edit site.sh      then  bash setup.sh
# site.sh is read by every config.sh (and by cmip7_daily/daily.sh). It is not in git: everyone keeps their own.
# The defaults below are for JASMIN (LOTUS); other SLURM machines need at least ACCOUNT, PARTITION and OUT_BASE.

# ---- SLURM ----------------------------------------------------------------------
ACCOUNT=""                        # your SLURM account (sbatch --account), e.g. the project's group workspace account
PARTITION="standard"              # SLURM partition. The queue names (QOS standard / short / long) are set in each
                                  # folder's config.sh; change them there if your machine uses other names.
EXCLUDE_NODES=""                  # nodes to avoid, e.g. "host1259,host1269" ("" = none)

# ---- Where the data goes -----------------------------------------------------------
# A big disk: the global 1-degree data is several TB, and raw downloads are kept until regridded.
# Each folder writes to $OUT_BASE/<folder name>, e.g. $OUT_BASE/cmip7_historical/regridded_1deg/...
OUT_BASE=""

# ---- Software -----------------------------------------------------------------------
# Module that provides cdo and python3 with numpy + netCDF4 (module load ...). "" = use what is on PATH.
# CDO 2.5.0 (JASMIN jaspy) works. CDO 2.6.1 fails on fixed fields without a time axis (areacello, ...).
CDO_MODULE="jaspy"

# ---- Local copies of the archives ------------------------------------------------------
# Files found here (same path, same size) are symlinked instead of downloaded. "" = always download.
CMIP7_ARCHIVE="/badc/cmip7/data"  # JASMIN: CEDA's CMIP7 archive (UK models)
CMIP6_ARCHIVE="/badc/cmip6/data"  # JASMIN: CEDA's CMIP6 archive
