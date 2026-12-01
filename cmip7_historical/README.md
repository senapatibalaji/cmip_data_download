# CMIP7 historical: download and 1-degree regridding

These scripts find CMIP7 **historical** model data on ESGF, download it to JASMIN, and regrid it to a
regular 1° × 1° grid (360 × 180). Everything runs as SLURM jobs.

This folder is a copy of the piControl pipeline (`../cmip7_picontrol/`) set up for historical:
- 22 variables
- **all ensemble members**
- output in `$OUT_BASE/cmip7_historical/`

The two folders are independent.

---

## The process

**Step 0: Choose what you want** (edit `config.sh`)
- the variables (e.g. `tos psl thetao ...`)
- the experiment (`historical`), the frequency (`mon`), the members (`VARIANTS`, empty = all), and the output folder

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
- **3D ocean variables and very large datasets** (`FRACTION_VARS`, `CHUNKED_ABOVE_GB`; e.g. the UKCM2a-0-HH 3D ocean, 1.8–3.4 TB each)
  are regridded **file by file** in a long job, and the pieces are then joined.
  Finished pieces are kept, so if the job runs out of time, the next `submit.sh` round continues where it stopped.
- Cell-area variables (`areacello`, `areacella`) are copied as they are, not regridded.
- Optionally, the raw files are then deleted (`DELETE_RAW=1`).

**Running it**
```bash
cd <repo>/cmip7_historical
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

**Where the results go** (`OUT_DIR` in `config.sh`)
```
OUT_DIR/regridded_1deg/<var>_<freq>_<branding>/<var>_<experiment>_<model>_<member>_<grid>.nc   <- the 1° data
OUT_DIR/raw/<var>/<dataset>/                                <- downloaded files (temporary)
OUT_DIR/.weights/  OUT_DIR/.parts/                          <- working files of the chunked mode (temporary)
```
Example: `regridded_1deg/tos_mon_tavg-u-hxy-sea/tos_historical_UKESM1-3-LL_r1i1p1f2_g126.nc`

---

## The files

| File | What it is for |
|---|---|
| `README.md` | This explanation. |
| `config.sh` | **The only file you normally edit.** Variables, experiment, output folder, regrid method, SLURM account, and download options. |
| `submit.sh` | **The script you run.** Does the search (step 1), then submits the download array (step 2). Each download task submits its own regrid job (step 3). |
| `cmip7_search.py` | Step 1. Asks the ESGF-West catalogue which datasets exist and writes the task list. Called by `submit.sh`; you can also run it alone. |
| `download.sh` | Step 2. One array task: downloads (or links from `/badc`) the files of one dataset, checks them, and then submits `regrid.sh` for that dataset. |
| `regrid.sh` | Step 3. One job per dataset: joins its files and regrids them to 1° with CDO (file by file for very large datasets). |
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
- **Which versions are taken:** only maps (`HORIZONTAL_LABELS="hxy"`), so global-mean series (`…-hm-sea`) are skipped.
  Depth-averaged thetao (`d300m/d700m/d2000m`, CanESM6) is skipped via `SKIP_VERTICAL_LABELS`.
- **Members:** all members on ESGF are taken.
  - UKESM1-3-LL uses `f2` (e.g. `r1i1p1f2`).
  - UKESM1-3-LL r5i1p1f2 was not yet published for these variables (Nov 2026).
    Run `bash submit.sh` again later to pick up new members; finished datasets are skipped.
- **3D ocean (thetao, so, uo, vo) and very large datasets: weights-once mode** (`FRACTION_VARS`, `CHUNKED_ABOVE_GB`):
  - The conservative weights are made once per model grid without a land mask. Every month and level is then divided by
    its own regridded ocean fraction. This is exactly `remapcon` (checked: equal to within 4×10⁻⁶ °C, identical land/seabed masks).
  - Why: plain `remapcon` recomputes its weights for every different mask, i.e. for every depth level.
    - In UKESM1-3-LL the ocean mask also changes every January (1–2 cells at 34 of 75 levels), so `remapcon`
      needed >2 days per dataset; the weights-once mode takes ~30 min.
    - UKCM2a-0-HH (eORCA12): plain `remapcon` ran out of 64 GB memory; weights-once takes ~2.5–5 min per 6-month file.
  - Each source file is regridded on its own and the pieces are joined, so a stopped job continues where it left off.
  - Datasets above `CHUNKED_ABOVE_GB` (the UKCM2a-0-HH ocean) use the `long` queue (5 days); the others the normal queue.
- **CDO version:** the regrid loads `CDO_MODULE` from `../site.sh` (JASMIN: `jaspy`, CDO 2.5.0). CDO 2.6.1 cannot read
  files without a time axis (e.g. `areacello`).
- **If many downloads fail from one server,** lower `MAX_PARALLEL` in `config.sh` and run `bash submit.sh` again.
- **Which versions are taken:** only maps (`HORIZONTAL_LABELS="hxy"`), so global-mean series (`…-hm-sea`) are skipped.
  Depth-averaged thetao (`d300m/d700m/d2000m`, CanESM6) is skipped via `SKIP_VERTICAL_LABELS`.
- **Members:** all members on ESGF are taken.
  - UKESM1-3-LL uses `f2` (e.g. `r1i1p1f2`).
  - UKESM1-3-LL r5i1p1f2 was not yet published for these variables (Nov 2026).
    Run `bash submit.sh` again later to pick up new members; finished datasets are skipped.
- **Chunked mode (UKCM2a-0-HH ocean):**
  - Weights are made once per grid without a land mask, and every level is divided by its regridded ocean fraction.
    This is the same as `remapcon`, but the weights need not be recomputed for each depth level.
  - Plain `remapcon` cannot do this grid: it recomputes the weights for every depth level (~90 s each) and
    ran out of 64 GB memory on one month of thetao.
  - Checked on thetao (Nov 2026): the result equals plain `remapcon` to within 2×10⁻⁶ °C at levels 1–75,
    with identical land/seabed masks.
  - Speed: ~2.5 min and ~3–5 GB memory per 6-month file, so ~14 h per variable.
    These jobs use the `long` queue (5 days, 1 CPU, 16 GB).
- **LOTUS limits:** the standard/short/long queues allow 1 CPU per job; standard is at most 24 h, long 5 days.
