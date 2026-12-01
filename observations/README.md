# Observations: download and 1-degree regridding

These scripts download observational datasets and regrid them to the **same 1° × 1° grid as the CMIP7
model sets** (360 × 180, box centres at x.5; `gridfile_1deg.txt` is a copy of the historical one).
Everything runs as SLURM jobs.

Output: `$OUT_BASE/observations/` (whole globe, all years).
Made first for a tropical-Atlantic study (tos, uas, vas, zos, thetao), but usable for any comparison with the
models: the files are on the same grid as the model sets.

**Not part of the daily check.** This is a one-off: run `bash submit.sh` again by hand whenever newer
months are wanted. Only missing or incomplete years are fetched.

---

## Datasets

| Variable | Dataset | Source | Years | Regridding |
|---|---|---|---|---|
| tos | NOAA OISST v2.1 monthly, 0.25° | NOAA PSL, one file `sst.mon.mean.nc` | 1981-09 → | `cdo remapcon` |
| uas, vas | ERA5 monthly means of the 10 m wind **components** (eastward / northward, as in CMIP), 0.25° | **JASMIN copy of ERA5** (`/badc/ecmwf-era5/data/oper/an_sfc`, hourly files): the mean of all hours of the month, the same as the CDS "monthly averaged reanalysis". A month with any hour missing is skipped. | 1979 → | `cdo timmean`, then `remapcon` |
| thetao | ORAS5 potential temperature, all 75 levels, ORCA025 (control run opa0) | 1958–2018: **public ICDC (Uni Hamburg) copy**, one file per month (1958–1978 from its `oras5_backward_extension` folder). 2019 onwards: CDS `reanalysis-oras5` (operational), one request. | 1958 → | conservative, see below |
| zos | AVISO/DUACS absolute dynamic topography `adt` (C3S vDT2024, two-satellite climate record), daily 0.25° → monthly means | **public Copernicus Marine copy** of the same C3S product (`SEALEVEL_GLO_PHY_CLIMATE_L4_MY_008_057`, version 202411): the same daily files as on CDS, no login and no queue. A month is only made when all its days are there. | 1993 → | `cdo monmean`, then `remapcon` |

Notes:
- **zos:** model zos and AVISO adt can differ by a constant offset. Compare anomalies, or remove the
  area mean.
- **AVISO daily files are never kept.** Each month of daily maps is downloaded, averaged, and deleted straight away.
- **ORAS5 grid:** the files from CDS have only the cell centres (`nav_lon/nav_lat`) and no cell corners,
  so `remapcon` cannot use them directly. `make_orca_grid.py` builds the corners:
  - each corner is the mean of the 4 surrounding centres, averaged as 3D vectors
  - the 2 wrap-around columns and the top (north fold) row are dropped (`selindexbox,2,1441,1,1020`)

  `prepare_oras5.sh` makes the weights once. Each level is then regridded and divided by its own
  regridded ocean fraction, which gives exactly the `remapcon` result, the same as for the 3D model ocean.
  Checked over the tropical Atlantic box: the regridded values differ from the original by 0.006 °C at
  the surface and 0.02 °C at level 30.
- **ERA5 and AVISO are not taken from CDS:** in Nov 2026 the CDS queues were full for days.
  - ERA5 is the JASMIN copy.
  - AVISO is the public Copernicus Marine copy. Checked: Jan 2024 from there is identical to the CDS download (largest difference 0).
  - ORAS5 to 2018 is the public ICDC copy. Checked: 1960-01 from ICDC is identical to CDS after regridding (all 75 levels, largest difference 0).
  - Only ORAS5 from 2019 onwards still needs CDS.
- **CDS key:** `~/.cdsapirc`. The licence of each CDS dataset must be accepted once on its CDS web page.

---

## The process

**Step 1: `bash submit.sh`** (`--dry-run` shows the plan only; `--only "oras5 aviso"` for some datasets;
`--after JOBID` lets the join job also wait for an obs job that is already running)
- It finds which dataset-years are missing or incomplete:
  - OISST is fetched again if the NOAA file is newer.
  - The current year is always fetched again.
- It writes a task list (`lists/todo_*.txt`), one line per task:
  - ERA5: one year per task (from JASMIN)
  - ORAS5 up to 2018: one year per task, from ICDC (`PARALLEL_oras5` = 4 at a time)
  - ORAS5 from 2019: all missing years in ONE task and ONE CDS request (CDS allows 360 months per request;
    the current year on its own)
  - AVISO: one year per task (from Copernicus Marine; `PARALLEL_aviso` = 4 years at a time)
  - OISST: the whole file
- It submits **one SLURM array per dataset**, each running **one task at a time** (`MAX_PARALLEL=1`),
  so CDS gets one request at a time per dataset; the datasets run side by side. With more parallel
  tasks, CDS rejected nearly every request ("Maximum number queued requests for this dataset").
- ERA5 is read from JASMIN disk, not CDS, so it runs `PARALLEL_era5` (10) years at a time.
- A join job (`combine.sh`) runs when all the arrays have finished.
- It does nothing if observation jobs are still in the queue.

**Step 2: `get.sh`** (one array task)
- downloads, regrids to 1°, **deletes the download**, and writes year pieces:
  `pieces/<dataset>/<var>_<YYYY>.nc` (OISST: `tos_all.nc`)
- ORAS5 and AVISO are fetched one month at a time. A month not yet on CDS is skipped.
- The month pieces of a full year are joined and then deleted.

**Step 3: `combine.sh`** (`bash combine.sh era5 aviso` joins only those; `submit.sh --only` passes its datasets on)
- joins the pieces into the final file of each variable, through a temporary name, so nobody sees a
  half-written file.

---

## Layout

```
$OUT_BASE/observations/
  regridded_1deg/<var>_mon_obs/<var>_obs_<DATASET>.nc   final files, e.g. tos_mon_obs/tos_obs_OISST-v2-1.nc
  pieces/<dataset>/<var>_<YYYY>.nc                      year pieces (kept: a later run only redoes new years)
  grids/                                                ORAS5 grid with corners + remap weights
  raw/<dataset>/                                        downloads, temporary (empty when nothing runs)
```

Final file names: `tos_obs_OISST-v2-1.nc`, `uas_obs_ERA5.nc`, `vas_obs_ERA5.nc`,
`thetao_obs_ORAS5.nc`, `zos_obs_AVISO-DT2024.nc`.

## Files here

| File | What it does |
|---|---|
| `config.sh` | settings: output folder, datasets, first years, SLURM account/QoS |
| `submit.sh` | finds what is missing and submits `get.sh` + `combine.sh` |
| `get.sh` | one task: download + regrid + delete the download |
| `combine.sh` | joins the year pieces into the final files |
| `cds_get.py` | one CDS request (exit 0 ok, 3 no data yet, 1 error; `get.sh` retries errors 3 times). If CDS says its queue for the dataset is full, it waits 10 min and tries again (up to 2.5 days) |
| `make_orca_grid.py`, `prepare_oras5.sh` | ORAS5 grid with corners and weights (run once; done) |
| `logs/` | `get_<job>_<task>.out`, `combine_<job>.out` |

## Using it with the model data

The final files are on the same 1° grid as the model sets (`../cmip7_*`, `../cmip6_*`), so they can be
compared box by box, or cut to a region with the same `cdo sellonlatbox` as the model files.
