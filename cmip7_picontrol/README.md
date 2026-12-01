# CMIP7 download and 1-degree regridding

These scripts find CMIP7 model data on ESGF, download it to JASMIN, and regrid it to a
regular 1° × 1° grid (360 × 180). Everything runs as SLURM job arrays.

---

## The process

**Step 0: Choose what you want** (edit `config.sh`)
- the variables (e.g. `tos psl thetao ...`)
- the experiment (e.g. `piControl`), the frequency (`mon`), and the output folder

**Step 1: Search**
- The script asks the ESGF-West catalogue which datasets exist for your variables.
- A "dataset" is one variable from one model (and one ensemble member).
- It writes a task list: one line per dataset. Each line becomes one job in the array.
- Nothing is downloaded yet.

**Step 2: Download (SLURM array, one task per dataset)**
- Each task downloads all the files of its dataset.
- Every file is checked against the checksum listed by ESGF.
- If the connection drops, the download continues from where it stopped.
- If a file is already on JASMIN (`/badc/cmip7`, e.g. the UK models), it is **linked, not downloaded**.

**Step 3: Regrid (one SLURM job per dataset)**
- When a download task has all its files complete and checked, it submits the regrid job for that dataset.
  (A dataset with a failed file is not regridded; running `bash submit.sh` again retries it.)
- The time pieces are joined into one file (`cdo mergetime`).
- The data is regridded to 1° (`cdo remapcon`, conservative).
- Cell-area variables (`areacello`, `areacella`) are copied as they are, not regridded.
- Optionally, the raw files are then deleted (`DELETE_RAW=1`).

**Running it**
```bash
cd <repo>/cmip7_picontrol
bash submit.sh --dry-run     # only shows what would be downloaded (sizes, models) - submits nothing
bash submit.sh               # search + submit the download array (each download then submits its regrid)
squeue -u $USER              # watch the jobs
bash status.sh               # which datasets are finished / missing (a few seconds)
```

**Finishing without watching it:** start the watcher job once after `submit.sh`:
```bash
source ../site.sh; sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=standard watch.sh
```
It waits until the CMIP7 jobs are done, checks what is still missing, and runs `submit.sh`
again (up to 4 rounds) until nothing is missing. Its progress is in `logs/watch_<jobid>.out`.

**Running it again** is safe, and is how you fill gaps:
- Datasets that are already finished are not submitted again (only new or missing ones get jobs).
- **This happens automatically every day:** `../cmip7_daily/` runs `submit.sh` for each run at 06:00
  and fetches newly published models, members and variables (see `../cmip7_daily/README.md`).
- Files already downloaded are kept; half-finished files are resumed.
- Newly published data is picked up.
- You can run it while an earlier run is still going: datasets that earlier jobs are still
  downloading or regridding are left out automatically (each job carries its task list in its SLURM comment).

**Where the results go** (`OUT_DIR` in `config.sh`, i.e. `$OUT_BASE/cmip7_picontrol/`)
```
OUT_DIR/regridded_1deg/<var>_<freq>_<branding>/<var>_<experiment>_<model>_<member>_<grid>.nc   <- the 1° data
OUT_DIR/native/<var>_<freq>_<branding>/<var>_<experiment>_<model>_<member>_<grid>.nc           <- cell areas (native grid)
OUT_DIR/raw/<var>/<dataset>/                                                        <- downloaded files (temporary)
```
Example: `regridded_1deg/tos_mon_tavg-u-hxy-sea/tos_piControl_UKESM1-3-LL_r1i1p1f1_g126.nc`

---

## The files

| File | What it is for |
|---|---|
| `README.md` | This explanation. |
| `config.sh` | **The only file you normally edit.** Variables, experiment, output folder, regrid method, SLURM account, and download options. |
| `submit.sh` | **The script you run.** Does the search (step 1), then submits the download array (step 2). Each download task submits its own regrid job (step 3). |
| `cmip7_search.py` | Step 1. Asks the ESGF-West catalogue which datasets exist and writes the task list. Called by `submit.sh`; you can also run it alone. |
| `download.sh` | Step 2. One array task: downloads (or links from `/badc`) the files of one dataset, checks them, and then submits `regrid.sh` for that dataset. |
| `regrid.sh` | Step 3. One job per dataset: joins its files and regrids them to 1° with CDO. |
| `status.sh` | Lists which datasets are finished and which are still missing. |
| `watch.sh` | Optional watcher job: keeps resubmitting until nothing is missing, so the run finishes on its own. |
| `common.sh` | Shared helper used by `download.sh` and `regrid.sh`. Reads the task list and works out the folder and file names, so both steps always agree. |
| `gridfile_1deg.txt` | Description of the target 1° grid (360 × 180, centres at 0.5°) used by CDO. |
| `lists/run_<date>.tsv` | The task list of each submission: one line = one dataset = one array task (variable, model, member, grid, size). The line number minus 1 is the array task number. |
| `lists/files/*.files` | For each dataset: its file names, checksums, sizes and download links. |
| `logs/` | SLURM output of every task: `download_<job>_<task>.out/.err`, `regrid_<job>_<task>.out/.err`. Look here if something fails. |

---

## Good to know

- **Variable names in CMIP7:** `tasmax`/`tasmin` no longer exist. They are `tas` with a different
  "branding" (e.g. `tmaxavg-h2m-hxy-u`). By default only the normal monthly mean (`tavg`) is downloaded.
  To get another version, write it in `VARIABLES` as `var:branding`, e.g. `tas:tmaxavg-h2m-hxy-u`.
- **CanESM5-1:** its files on the Canadian server do not match the ESGF checksums. With
  `CHECKSUM_MODE="warn"` they are kept and listed in `CHECKSUM_WARNINGS.txt`; with `"strict"` they are skipped.
- **uo / vo:** these are regridded, but they are velocities along the model's own grid lines, not east/north.
  South of ~50°N the model grid is aligned with east/north, so they can be used as eastward/northward velocity.
  North of ~50°N the grid turns (UKESM: ~15° at 50–60°N, ~30° at 60–70°N, ~45° in the Arctic), so there
  the direction is wrong unless the components are rotated first (speed is still fine).
- **CDO version:** the regrid loads `CDO_MODULE` from `../site.sh` (JASMIN: `jaspy`, CDO 2.5.0). CDO 2.6.1 cannot read
  files without a time axis (e.g. `areacello`).
- **If many downloads fail from one server,** lower `MAX_PARALLEL` in `config.sh` and run `bash submit.sh` again.
- **Same scripts as `../cmip7_historical/` since 13 Nov 2026** (needed for the daily automatic check):
  - Only maps are fetched (`HORIZONTAL_LABELS="hxy"`), so global-mean series (`…-hm-…`) are skipped.
  - Depth averages (`d300m/d700m/d2000m`) are skipped too.
  - 3D ocean (`FRACTION_VARS`) and very large datasets use the weights-once method from historical.
  - The 150 finished datasets are unchanged.
