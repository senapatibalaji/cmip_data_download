"""One request to the Copernicus Climate Data Store (key in ~/.cdsapirc).

    python cds_get.py <dataset> '<request as JSON>' <output file>

Exit code 0 = downloaded; 3 = CDS says there is no data for this request (e.g. a month not out yet);
1 = any other error.

If CDS rejects the request because its queue for this dataset is full ("Maximum number queued
requests"), it waits 10 minutes and tries again, for up to 2.5 days (inside the 3-day SLURM job).
"""
import json
import sys
import time

import cdsapi

dataset, request, target = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3]
WAIT, MAX_WAIT = 600, 60 * 3600
waited = 0
while True:
    try:
        cdsapi.Client(quiet=True, progress=False).retrieve(dataset, request, target)
        break
    except Exception as e:  # noqa: BLE001 - report every CDS failure the same way
        msg = str(e)
        low = msg.lower()
        if "maximum number queued requests" in low and waited < MAX_WAIT:
            print(f"CDS queue for {dataset} is full - waiting {WAIT // 60} min "
                  f"({waited // 3600} h waited so far)", file=sys.stderr, flush=True)
            time.sleep(WAIT); waited += WAIT
            continue
        print(f"CDS request failed: {msg}", file=sys.stderr)
        sys.exit(3 if ("no data" in low or "none of the data" in low or "not available" in low
                       or "nothing to retrieve" in low or "empty" in low) else 1)
print(f"downloaded {target}")
