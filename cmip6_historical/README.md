# CMIP6: download and 1-degree regridding (CMIP6 versions of the CMIP7 models)

These folders (`cmip6_historical/`, `cmip6_picontrol/`) get the **CMIP6 versions of the CMIP7
models** used in a tropical-Atlantic study, for tos, zos, thetao (Omon) and uas, vas (Amon), monthly. They are regridded to the same
1° × 1° grid as the CMIP7 sets.

They are copies of `../cmip7_historical/`. Downloading, checksums, regridding (including the 3D-ocean
fraction method and the file-by-file regrid of very large datasets), restarts and logs all work the same
way; see that README. Only two things differ:
- the search: `cmip6_search.py`
- the JASMIN archive: `/badc/cmip6/data`

**One-off:** CMIP6 is finished, so these folders are NOT in the daily check. Run `bash submit.sh` again
by hand if needed. Finished datasets are skipped.

## Models (CMIP6 → CMIP7 pairs, as given by the user)

| CMIP6 | CMIP7 |
|---|---|
| ACCESS-ESM1-5 | ACCESS-ESM1-6 |
| CAS-ESM2-0 | CAS-ESM2-1-CSM |
| CanESM5 | CanESM6-0-MR (CanESM6 has no CMIP6 version) |
| CanESM5-1 | CanESM5-1 (the same model in CMIP6 and CMIP7) |
| HadGEM3-GC31-LL | UKCM2-0-LL |
| HadGEM3-GC31-HH | UKCM2a-0-HH. CMIP6 HH has only the HighResMIP runs `hist-1950` / `control-1950`, which the configs include. |
| UKESM1-1-LL | UKESM1-3-LL |
| KACE-1-0-G | KACE-2-0-G |

These were never published in CMIP6, on any ESGF server:
- UKESM1-1-LL uas and vas
- KACE-1-0-G zos and thetao
- KACE-1-0-G tos in piControl

CMIP6 historical ends in 2014.

## Where the data is found (`cmip6_search.py`)
No single CMIP6 catalogue is complete. Checked 2026-11-29:
- the STAC catalogues have no ACCESS-ESM1-5
- the ORNL index has only 5 of the 55 HadGEM3-GC31-LL uas members

So the search combines:
1. **ORNL esg-search index** (`esgf-node.ornl.gov/esgf-1-5-bridge`; LLNL's old index forwards here). It gives datasets and files from every server that holds a copy. Several values go in ONE comma-separated parameter; it has no `retracted` filter, so retracted datasets are dropped in the script.
2. **ESGF-West and ESGF-East STAC** (`discovery.west.esgf.io`, `discovery.east.esgf.io`; East is the European index run by CEDA, which also covers IPSL and DKRZ).
3. **JASMIN `/badc/cmip6`**, only for a model / run / variable that no index lists.

Only the newest version of each dataset is kept. Files that are on JASMIN at the same size are
**symlinked**, not downloaded.

The old servers do not help:
- `esgf-index1.ceda.ac.uk` is retired.
- IPSL and DKRZ esg-search do not answer from JASMIN.

## Output
`$OUT_BASE/cmip6_historical|cmip6_picontrol/regridded_1deg/<var>_mon_<table>/<var>_<experiment>_<model>_<member>_<grid>.nc`
for example `tos_mon_Omon/tos_historical_CanESM5_r1i1p1f1_gn.nc`.

The optional per-person subsets tool (`projects/`, not part of this repository) uses these folders with
`RUNS="... cmip6_historical cmip6_picontrol"`.

## Commands
```
bash submit.sh --dry-run     # search + list of datasets and sizes, nothing submitted
bash submit.sh               # submit (job names c6h_* / c6p_*)
bash status.sh lists/run_XXXX.tsv
```
