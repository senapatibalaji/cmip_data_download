# Daily check for new CMIP7 data

New CMIP7 data keeps appearing on ESGF: new models, new ensemble members, and variables that were missing.
This small job checks every run once a day, at 06:00, and fetches anything new automatically.

---

## The process

**Every day at 06:00** (a small SLURM job, `cmip7_daily`):
1. **It first makes sure a check is booked for tomorrow and for the day after.** If LOTUS kills one check
   (this happened on 28 Nov 2026), only that day is missed and the chain goes on.
2. **For each run listed in `runs.txt`** (piControl, historical, scenario):
   - **If that run still has jobs in the queue** (downloads, regrids or its watcher), it is skipped that day.
     Nothing is lost: the run's watcher searches ESGF again when its jobs finish.
   - **Otherwise it runs that run's own `bash submit.sh`.**
     - This searches ESGF with the run's own `config.sh` (variables, experiments, members).
     - It submits only the datasets that are **not done yet**. Finished datasets are not touched.
     - If something was submitted, it also starts that run's watcher, which retries any failures until everything is done.
3. **It writes one line per run to `history.txt`**, for example:
   ```
   2026-11-14 06:04  cmip7_picontrol: up to date
   2026-11-14 06:09  cmip7_historical: 22 new or missing datasets submitted: historical UKESM1-3-LL r7i1p1f2 (22)  [download job 1234567, watcher 1234568]
   2026-11-14 06:15  cmip7_scenario: busy - skipped today (its watcher searches ESGF again when its jobs finish)
   ```

**Not handled:** a new *version* of a dataset you already have (rare). The dataset counts as done, so it is not fetched again.

**Running it**
```bash
cd <repo>/cmip7_daily
source ../site.sh                                                    # ACCOUNT, PARTITION
sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=short daily.sh   # start once; it then repeats every day
cat history.txt                                                     # what it found each day
squeue -u $USER -n cmip7_daily                                       # the next two checks (wait until 06:00)
touch STOP                                                          # switch it off (from the next check on)
rm STOP; sbatch --account="$ACCOUNT" --partition="$PARTITION" --qos=short daily.sh   # switch it on again
```

**Adding a new run** (e.g. another experiment):
1. Copy one of the run folders, e.g. `cp -r ../cmip7_historical ../cmip7_newrun`, and empty its `lists/` and `logs/`.
2. Edit its `config.sh`: `EXPERIMENT`, `VARIABLES`, and **a new `OUT_DIR`**.
3. Add `cmip7_newrun` as a new line in `runs.txt`. The next daily check starts it.

---

## The files

| File | What it is for |
|---|---|
| `README.md` | This explanation. |
| `daily.sh` | The daily job. It keeps checks booked for the next two days, then runs `submit.sh` of every run that is not busy. Settings at the top: time of day, SLURM account and queue. |
| `runs.txt` | The runs to check, one folder name per line. |
| `history.txt` | One line per run per day: what was found and submitted. |
| `logs/daily_<jobid>.out` | Full output of each daily check (kept 60 days). |
| `STOP` | Only exists if you created it. While it exists, no checks run and no new ones are booked. |
