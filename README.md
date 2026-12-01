# CMIP7 / CMIP6 download and 1° regridding on SLURM

Scripts that download monthly CMIP7 and CMIP6 model data from ESGF, check every file, and regrid it to a
regular 1° × 1° grid (360 × 180, conservative remapping). A set of observations is put on the same grid.
Everything runs as SLURM job arrays. Built and used on JASMIN (LOTUS), but works on any SLURM cluster.

- **All models and all ensemble members** that match the filters in `config.sh`, found by searching ESGF.
- **Checks:** every download is checked against the ESGF sha256 checksum. Files already on local disk
  (JASMIN `/badc/cmip7`, `/badc/cmip6`) are linked, not downloaded.
- **Restarts:** a stopped or failed job can simply be resubmitted. Finished datasets are skipped, and partial
  downloads continue where they stopped.
- **Unattended:** a small watcher job resubmits failures until the run is complete, and the optional daily
  job (`cmip7_daily/`) fetches new CMIP7 models, members and variables as they are published.
- **3D ocean:** the same result as `cdo remapcon`, computed once per grid with an ocean-fraction
  normalisation, so it runs in hours instead of days. Very large datasets (1/12° ocean, TBs) are regridded
  file by file in a long job.

## Folders

| Folder | What it makes |
|---|---|
| `cmip7_historical/` | CMIP7 `historical` (search: ESGF-West STAC catalogue) |
| `cmip7_picontrol/` | CMIP7 `piControl` |
| `cmip7_scenario/` | CMIP7 ScenarioMIP `scen7-h`, `scen7-m`, `scen7-vl` (one subfolder per experiment) |
| `cmip6_historical/`, `cmip6_picontrol/` | CMIP6 versions of the same models (search: the ORNL ESGF index, ESGF-West and -East STAC, and the local archive) |
| `observations/` | OISST (tos), ERA5 (uas, vas), ORAS5 (thetao), AVISO (zos) on the same 1° grid |
| `cmip7_daily/` | the daily 06:00 check that runs `submit.sh` of the runs listed in `runs.txt` |

Each run folder has the same scripts:
- `config.sh`: what to get (variables, experiments, models, members) and the queue settings
- `submit.sh`: search, then submit
- `download.sh`, `regrid.sh`: one dataset per array task
- `watch.sh`: retries failures
- `status.sh`: progress

Each folder's `README.md` has the details.

Output: `$OUT_BASE/<folder>/regridded_1deg/<var>_<freq>_<branding or table>/<var>_<experiment>_<model>_<member>_<grid>.nc`

## Requirements
- A SLURM cluster: `sbatch`, `squeue`, `sacct`
- CDO. 2.5.0 was tested. CDO 2.6.1 fails on fixed fields such as `areacello`.
- `python3` (≥ 3.8). The searches use only the standard library. `observations/` also needs `numpy`,
  `netCDF4` and `cdsapi`, plus a CDS key in `~/.cdsapirc`.
- `curl`, `sha256sum`, and internet access from the compute nodes
- Disk space: several TB for all members of the 3D ocean.

On JASMIN, `module load jaspy` provides all of it.

## Quick start
```bash
git clone <this repository> cmip_data && cd cmip_data
cp site.example.sh site.sh      # then edit site.sh: SLURM account, partition, output disk (OUT_BASE)
bash setup.sh                   # checks the machine and the settings, makes lists/ and logs/

cd cmip7_historical
nano config.sh                  # VARIABLES, MODELS, VARIANTS (empty = all), EXPERIMENT, ...
bash submit.sh --dry-run        # search only: datasets per variable and model, and the GB to download
bash submit.sh                  # submit; each download task starts its own regrid job
source ../site.sh; sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=standard watch.sh   # optional watcher
bash status.sh                  # progress
```

The daily check is optional and is started once (see `cmip7_daily/README.md`):
```bash
cd cmip7_daily && source ../site.sh
sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=short daily.sh
```

## Settings
- **`site.sh`:** settings for your machine and account. Each person has their own copy, and it is not in git (see `site.example.sh`).
  - `ACCOUNT`, `PARTITION`, `EXCLUDE_NODES`
  - `OUT_BASE`: each folder writes to `$OUT_BASE/<folder>`
  - `CDO_MODULE`
  - `CMIP7_ARCHIVE`, `CMIP6_ARCHIVE`: local archive copies; empty means always download
- **`<folder>/config.sh`:** what to get and how. The queue names (`standard`, `short`, `long`), the time limits and the memory are set
  there for JASMIN. Change them if your cluster uses other names.
- **JASMIN only:** `observations/` reads ERA5 from the JASMIN archive (`ERA5_DIR` in its `config.sh`).
  Elsewhere, point that to your own copy.

## Notes
- **CMIP7 checksums:** the CMIP7 search uses the ESGF-West STAC catalogue. As of November 2026, the CanESM5-1 files on the Canadian server don't match the catalogue checksums. The default `CHECKSUM_MODE="warn"` keeps them and lists them in `CHECKSUM_WARNINGS.txt`.
- **CMIP6 search:** no single CMIP6 index is complete, so `cmip6_search.py` merges three:
  - the ORNL esg-search bridge
  - the ESGF-West and ESGF-East STAC catalogues
  - the local archive, for datasets that no index lists
