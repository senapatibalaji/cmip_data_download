#!/bin/bash
# Checks that this machine and site.sh are ready, and makes the lists/ and logs/ folders.
# Safe to run any time; it changes nothing except creating missing folders.
#   cp site.example.sh site.sh   # then edit site.sh
#   bash setup.sh

cd "$(dirname "$0")" || exit 1
REPO=$(pwd)
FOLDERS="cmip7_picontrol cmip7_historical cmip7_scenario cmip6_historical cmip6_picontrol observations cmip7_daily"
n_err=0; n_warn=0
ok()   { echo "  OK    $*"; }
warn() { echo "  WARN  $*"; n_warn=$((n_warn + 1)); }
err()  { echo "  ERROR $*"; n_err=$((n_err + 1)); }

echo "Settings (site.sh)"
if [[ ! -f site.sh ]]; then
    err "site.sh not found: cp site.example.sh site.sh, then edit it"
    echo; echo "Fix the errors above and run  bash setup.sh  again."; exit 1
fi
source site.sh
[[ -n "${ACCOUNT:-}" ]]   && ok "ACCOUNT=$ACCOUNT"     || err "ACCOUNT is empty (your SLURM account)"
[[ -n "${PARTITION:-}" ]] && ok "PARTITION=$PARTITION" || err "PARTITION is empty"
if [[ -z "${OUT_BASE:-}" ]]; then
    err "OUT_BASE is empty (a big disk for the data)"
elif mkdir -p "$OUT_BASE" 2> /dev/null && [[ -w "$OUT_BASE" ]]; then
    ok "OUT_BASE=$OUT_BASE (writable, $(df -h --output=avail "$OUT_BASE" 2> /dev/null | tail -1 | xargs) free)"
else
    err "OUT_BASE=$OUT_BASE cannot be created or is not writable"
fi
for a in CMIP7_ARCHIVE CMIP6_ARCHIVE; do
    v=${!a:-}
    if [[ -z "$v" ]]; then ok "$a empty: everything is downloaded"
    elif [[ -d "$v" ]]; then ok "$a=$v (found: files there are linked, not downloaded)"
    else warn "$a=$v not found: set it to \"\" if this machine has no local copy"; fi
done

echo "Software"
if [[ -n "${CDO_MODULE:-}" ]]; then
    if command -v module > /dev/null 2>&1 && module load "$CDO_MODULE" > /dev/null 2>&1; then
        ok "module load $CDO_MODULE"
    else
        err "module load $CDO_MODULE failed (set CDO_MODULE=\"\" to use the cdo and python3 on PATH)"
    fi
fi
for c in sbatch squeue sacct curl sha256sum python3 cdo; do
    command -v "$c" > /dev/null 2>&1 && ok "$c" || err "$c not found"
done
if command -v cdo > /dev/null 2>&1; then
    v=$(cdo --version 2>&1 | grep -o 'version [0-9.]*' | head -1 | cut -d' ' -f2)
    case "$v" in
        2.6.1) warn "CDO $v cannot read files without a time axis (areacello, areacella); 2.5.0 works" ;;
        1.*|2.0*|2.1*|2.2*) warn "CDO $v is old; this was tested with 2.5.0" ;;
        *) ok "CDO $v" ;;
    esac
fi
if command -v python3 > /dev/null 2>&1; then
    python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))' && ok "python3 $(python3 -V 2>&1 | cut -d' ' -f2)" \
        || err "python3 is older than 3.8"
    for m in numpy netCDF4; do
        python3 -c "import $m" 2> /dev/null && ok "python: $m" || warn "python: $m missing (needed only for observations/ ORAS5)"
    done
    python3 -c "import cdsapi" 2> /dev/null && ok "python: cdsapi" || warn "python: cdsapi missing (needed only for observations/: ERA5 or ORAS5 from CDS)"
fi
[[ -f ~/.cdsapirc ]] && ok "~/.cdsapirc (CDS key)" || warn "~/.cdsapirc missing (needed only for observations/ from CDS: https://cds.climate.copernicus.eu/how-to-api)"

echo "Folders"
for d in $FOLDERS; do
    mkdir -p "$d/logs"
    [[ "$d" == cmip7_daily ]] || mkdir -p "$d/lists"
done
ok "lists/ and logs/ in: $FOLDERS"
for d in $FOLDERS; do
    [[ -f "$d/config.sh" ]] || continue
    out=$(cd "$d" && bash -c 'source ./config.sh > /dev/null && echo "$OUT_DIR"' 2>&1) && ok "$d -> $out" || err "$d/config.sh: $out"
done

echo
if (( n_err > 0 )); then
    echo "$n_err error(s), $n_warn warning(s). Fix the errors above and run  bash setup.sh  again."; exit 1
fi
cat << EOF
Ready ($n_warn warning(s)). Next:
  cd $REPO/cmip7_historical          # or any other folder; edit its config.sh (variables, models, ...)
  bash submit.sh --dry-run           # search only: what would be downloaded, and how big
  bash submit.sh                     # submit the downloads + regrids (SLURM)
  bash status.sh                     # progress (which datasets are finished)
Daily check for new CMIP7 data: see cmip7_daily/README.md
EOF
