# CMIP7 scenarios: download and 1-degree regridding

These scripts find CMIP7 **scenario** model data (ScenarioMIP, 2022–2100) on ESGF, download it to JASMIN,
and regrid it to a regular 1° × 1° grid (360 × 180). Everything runs as SLURM jobs.

This folder is a copy of the historical pipeline (`../cmip7_historical/`), set up for scenarios:
- the experiments `scen7-h`, `scen7-m`, `scen7-vl` (several at once, set in `config.sh`)
- the same 22 variables
- **all ensemble members**
- output in `$OUT_BASE/cmip7_scenario/`, with **one subfolder per experiment**

The three folders (piControl, historical, scenario) are independent.
Their jobs have different names (here `scen_download`, `scen_regrid`, `scen_watch`), so they can run at the same time.

---

## The process

**Step 0: Choose what you want** (edit `config.sh`)
- the variables (e.g. `tos psl thetao ...`)
- the experiments (`EXPERIMENT="scen7-h,scen7-m,scen7-vl"`), the frequency (`mon`), and the members (`VARIANTS`, empty = all)
- the output folder

**Step 1: Search**
- The script asks the ESGF-West catalogue which datasets exist for your variables and experiments.
- A "dataset" is one variable from one model, one experiment and one ensemble member.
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
- **3D ocean variables and very large datasets** (`FRACTION_VARS`, `CHUNKED_ABOVE_GB`; e.g. the UKCM2a-0-HH 3D ocean) are regridded
  **file by file** in a long job, and the pieces are then joined.
  Finished pieces are kept, so if the job runs out of time, the next `submit.sh` round continues where it stopped.
- Optionally, the raw files are then deleted (`DELETE_RAW=1`).

**Running it**
```bash
cd <repo>/cmip7_scenario
bash submit.sh --dry-run     # only shows what would be downloaded (per experiment, model, variable) - submits nothing
bash submit.sh               # search + submit the download array (each download then submits its regrid)
squeue -u $USER              # watch the jobs (scen_download, scen_regrid)
bash status.sh               # which datasets are finished / missing (a few seconds)
```

**Finishing without watching it:** start the watcher job once after `submit.sh`:
```bash
source ../site.sh; sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=standard watch.sh
```
It waits until this folder's jobs are done, checks what is still missing, and runs `submit.sh`
again (up to 4 rounds) until nothing is missing. Its progress is in `logs/watch_<jobid>.out`.

**Running it again** is safe, and is how you fill gaps:
- Datasets that are already finished are not submitted again (only new or missing ones get jobs).
- **This happens automatically every day:** `../cmip7_daily/` runs `submit.sh` for each run at 06:00
  and fetches newly published models, members and variables (see `../cmip7_daily/README.md`).
- Files already downloaded are kept; half-finished files are resumed.
- Newly published data (new members, new models) is picked up.
- You can run it while an earlier run is still going: datasets that earlier jobs are still
  downloading or regridding are left out automatically (each job carries its task list in its SLURM comment).

**Where the results go** (`OUT_DIR` in `config.sh`)
```
OUT_DIR/regridded_1deg/<experiment>/<var>_<freq>_<branding>/<var>_<experiment>_<model>_<member>_<grid>.nc   <- the 1° data
OUT_DIR/raw/<var>/<dataset>/                    <- downloaded files (temporary)
OUT_DIR/.weights/  OUT_DIR/.parts/              <- working files of the chunked mode (temporary)
```
Example: `regridded_1deg/scen7-h/tos_mon_tavg-u-hxy-sea/tos_scen7-h_UKESM1-3-LL_r1i1p1f1_g126.nc`

---

## The files

| File | What it is for |
|---|---|
| `README.md` | This explanation. |
| `config.sh` | **The only file you normally edit.** Variables, experiments, output folder, regrid method, SLURM account, and download options. |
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

- **The scenarios (CMIP7 ScenarioMIP), all 2022–2100:**
  - `scen7-h` = high, `scen7-m` = medium, `scen7-vl` = very low emissions.
  - These are concentration-driven and continue `historical`.
  - The `esm-scen7-h/m/vl` versions are emissions-driven and continue `esm-hist`. Add them to `EXPERIMENT` if you need them.
- **What existed on ESGF (Nov 2026):**
  - `scen7-m`: only CanESM6-0-MR.
  - FGOALS-f3-L and CAS-ESM2-1-CSM: only some of the 22 variables (atmosphere only, or a few).
  - UKCM2a-0-HH: has no `vo` and no `rlus` in `scen7-h`, and no ocean at all in `scen7-vl`. Its member r2 is atmosphere only.
  - Run `bash submit.sh` again later to pick up new data.
- **Members:**
  - The UKESM1-3-LL scenario members are `r1i1p1f1` to `r3i1p1f1`.
    In historical they are `r1i1p1f2` to `r3i1p1f2`, but the scenario files name the historical member `r1i1p1f1` as their parent
    (`parent_variant_label`). Check this before joining historical and scenario series.
- **Variable names in CMIP7:**
  - `tasmax`/`tasmin` no longer exist. They are `tas` with a different "branding" (e.g. `tmaxavg-h2m-hxy-u`).
  - By default only the normal monthly mean (`tavg`) is downloaded.
  - To get another version, write it in `VARIABLES` as `var:branding`.
- **Which versions are taken:**
  - Maps only (`HORIZONTAL_LABELS="hxy"`), so global-mean series are skipped.
  - Depth-averaged thetao (`d300m/d700m/d2000m`) is skipped.
- **uo / vo:** these are regridded, but they are velocities along the model's own grid lines, not east/north.
  - South of ~50°N the model grid is aligned with east/north.
  - North of ~50°N the grid turns, so there the direction is wrong unless the components are rotated first (speed is still fine).
- **3D ocean (thetao, so, uo, vo) and very large datasets: weights-once mode** (`FRACTION_VARS`, `CHUNKED_ABOVE_GB`):
  - The conservative weights are made once per model grid without a land mask. Every month and level is then divided by
    its own regridded ocean fraction. This is exactly `remapcon` (checked: equal to within 4×10⁻⁶ °C, identical land/seabed masks).
  - Why: plain `remapcon` recomputes its weights for every different mask, i.e. for every depth level.
    - In UKESM1-3-LL the ocean mask also changes every January (1–2 cells at 34 of 75 levels), so `remapcon`
      needed >2 days per dataset; the weights-once mode takes ~30 min.
    - UKCM2a-0-HH (eORCA12): plain `remapcon` ran out of 64 GB memory; weights-once takes ~2.5–5 min per 6-month file.
  - Each source file is regridded on its own and the pieces are joined, so a stopped job continues where it left off.
  - Datasets above `CHUNKED_ABOVE_GB` (the UKCM2a-0-HH ocean) use the `long` queue (5 days); the others the normal queue.
- **CDO version:** the regrid loads `CDO_MODULE` from `../site.sh` (JASMIN: `jaspy`, CDO 2.5.0).
- **If many downloads fail from one server,** lower `MAX_PARALLEL` in `config.sh` and run `bash submit.sh` again.
- **LOTUS limits:** the standard/short/long queues allow 1 CPU per job; standard is at most 24 h, long 5 days.
