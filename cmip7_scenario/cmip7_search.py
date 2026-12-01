#!/usr/bin/env python3
"""Find CMIP7 datasets for a list of variables in the ESGF-West STAC catalogue.

This is the catalogue behind https://metagrid.esgf-west.org/search
(the old esg-search API there has no CMIP7 data).

Usage:
    python3 cmip7_search.py VAR [VAR ...] --out lists/run.tsv
        [--experiment scen7-h,scen7-vl] [--frequency mon,fx] [--activity CMIP] [--region glb]
        [--models A,B] [--variants r1i1p1f1] [--temporal tavg,ti] [--skip-area si]

Each VAR may be  VAR,  VAR:BRANDING  (one specific branding, e.g. tas:tmax-h2m-hxy-u)
or have  @LEVEL  appended (one vertical level, passed on to regrid.sh).
Without an explicit branding, only brandings whose temporal label is in --temporal,
horizontal label is in --horizontal (hxy = maps), vertical label is not in --skip-vertical
and area label is not in --skip-area are kept (i.e. the plain time-mean map).

Writes:
    <out>                              one line per dataset = one SLURM array task
        var level dataset_id model member grid branding frequency nfiles size_GB
    lists/files/<dataset_id>.files     one line per file: filename sha256 size url [alternative urls...]
Standard library only.
"""
import argparse
import json
import os
import sys
import time
import urllib.error
import urllib.request

STAC_SEARCH = "https://discovery.west.esgf.io/search"
PAGE_SIZE = 50


def split_list(text):
    return [x.strip() for x in (text or "").split(",") if x.strip()]


def parse_token(token):
    """'thetao:tavg-ol-hxy-sea@500' -> ('thetao', 'tavg-ol-hxy-sea', '500')"""
    level = ""
    if "@" in token:
        token, level = token.split("@", 1)
    var, _, branding = token.partition(":")
    return var, branding, level


def build_filter(args, variables):
    clauses = [
        {"op": "in", "args": [{"property": "cmip7:variable_id"}, sorted(set(variables))]},
        {"op": "=", "args": [{"property": "latest"}, True]},
        {"op": "=", "args": [{"property": "retracted"}, False]},
    ]
    for prop, value in {"cmip7:activity_id": args.activity, "cmip7:region": args.region}.items():
        if value:
            clauses.append({"op": "=", "args": [{"property": prop}, value]})
    for prop, values in {"cmip7:experiment_id": split_list(args.experiment),
                         "cmip7:frequency": split_list(args.frequency),
                         "cmip7:source_id": split_list(args.models),
                         "cmip7:variant_label": split_list(args.variants)}.items():
        if values:
            clauses.append({"op": "in", "args": [{"property": prop}, values]})
    return {"op": "and", "args": clauses}


def post_json(url, body, tries=4):
    data = json.dumps(body).encode()
    for attempt in range(1, tries + 1):
        req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=300) as resp:
                return json.load(resp)
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as err:
            if attempt == tries:
                raise
            print(f"  search request failed ({err}); retrying in {10 * attempt}s", file=sys.stderr)
            time.sleep(10 * attempt)


def search(args, variables):
    body = {"collections": ["CMIP7"], "limit": PAGE_SIZE, "filter-lang": "cql2-json",
            "filter": build_filter(args, variables)}
    items, page = [], 0
    while body is not None:
        page += 1
        result = post_json(STAC_SEARCH, body)
        items.extend(result.get("features", []))
        print(f"  page {page}: {len(items)} of {result.get('numberMatched', '?')} datasets", file=sys.stderr)
        nxt = [l for l in result.get("links", []) if l.get("rel") == "next"]
        body = nxt[0].get("body") if nxt and result.get("features") else None
    return items


def file_table(item):
    """Return {filename: [sha256, size, [urls]]} for the HTTPS netCDF files of one dataset."""
    files = {}
    for asset in item.get("assets", {}).values():
        href = asset.get("href", "")
        name = href.split("?")[0].rstrip("/").split("/")[-1]
        if asset.get("protocol") != "https" or not name.endswith(".nc"):
            continue  # skips the Globus web-app link and anything that is not a netCDF file
        checksum = asset.get("file:checksum", "") or ""
        if len(checksum) == 68 and checksum.startswith("1220"):
            checksum = checksum[4:]  # multihash prefix for sha2-256
        entry = files.setdefault(name, [checksum, asset.get("file:size", 0) or 0, []])
        if href not in entry[2]:
            entry[2].append(href)
    return files


def default_branding_ok(props, temporal, skip_area, horizontal=(), skip_vertical=()):
    # branding = temporal-vertical-horizontal-area, e.g. tavg-ol-hxy-sea
    parts = props.get("cmip7:variable_branding_suffix", "").split("-")
    t_label = props.get("cmip7:temporal_label") or (parts[0] if parts else "")
    v_label = props.get("cmip7:vertical_label") or (parts[1] if len(parts) > 1 else "")
    h_label = props.get("cmip7:horizontal_label") or (parts[2] if len(parts) > 2 else "")
    a_label = props.get("cmip7:area_label") or (parts[-1] if parts else "")
    return ((not temporal or t_label in temporal) and a_label not in skip_area
            and (not horizontal or h_label in horizontal) and v_label not in skip_vertical)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("variables", nargs="+")
    parser.add_argument("--out", required=True, help="list file to write, e.g. lists/run.tsv")
    parser.add_argument("--experiment", default="piControl")
    parser.add_argument("--frequency", default="mon,fx")
    parser.add_argument("--activity", default="")
    parser.add_argument("--region", default="glb")
    parser.add_argument("--models", default="")
    parser.add_argument("--variants", default="")
    parser.add_argument("--temporal", default="tavg,ti")
    parser.add_argument("--skip-area", default="si")
    parser.add_argument("--horizontal", default="hxy", help="keep only these horizontal labels (hxy = maps)")
    parser.add_argument("--skip-vertical", default="", help="skip these vertical labels, e.g. d300m,d700m")
    args = parser.parse_args()

    tokens = [parse_token(t) for v in args.variables for t in v.replace(",", " ").split()]
    temporal, skip_area = set(split_list(args.temporal)), set(split_list(args.skip_area))
    horizontal, skip_vertical = set(split_list(args.horizontal)), set(split_list(args.skip_vertical))

    print(f"Searching ESGF-West: {len(tokens)} variables, experiment={args.experiment or 'any'}, "
          f"frequency={args.frequency or 'any'}", file=sys.stderr)
    items = sorted(search(args, [t[0] for t in tokens]), key=lambda it: it["id"])

    files_dir = os.path.join(os.path.dirname(os.path.abspath(args.out)), "files")
    os.makedirs(files_dir, exist_ok=True)

    rows, summary = [], []
    for var, branding, level in tokens:
        picked = []
        for item in items:
            p = item["properties"]
            if p.get("cmip7:variable_id") != var:
                continue
            if branding:
                if p.get("cmip7:variable_branding_suffix") != branding:
                    continue
            elif not default_branding_ok(p, temporal, skip_area, horizontal, skip_vertical):
                continue
            picked.append(item)
        n_before = len(rows)
        for item in picked:
            p = item["properties"]
            files = file_table(item)
            if not files:
                print(f"  WARNING: no HTTPS files listed for {item['id']} - skipped", file=sys.stderr)
                continue
            with open(os.path.join(files_dir, item["id"] + ".files"), "w") as fh:
                for name in sorted(files):
                    sha, size, urls = files[name]
                    fh.write("\t".join([name, sha or "-", str(size)] + urls) + "\n")
            size_gb = sum(f[1] for f in files.values()) / 1e9
            rows.append([var, level or "-", item["id"], p.get("cmip7:source_id", "?"),
                         p.get("cmip7:variant_label", "?"), p.get("cmip7:grid_label", "?"),
                         p.get("cmip7:variable_branding_suffix", "?"), p.get("cmip7:frequency", "?"),
                         str(len(files)), f"{size_gb:.2f}"])
        label = var + (f":{branding}" if branding else "") + (f"@{level}" if level else "")
        new = rows[n_before:]
        summary.append((label, len(new), sum(float(r[9]) for r in new)))

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w") as fh:
        for row in rows:
            fh.write("\t".join(row) + "\n")

    print(f"\n{'task':>4}  {'var':<10} {'experiment':<12} {'model':<16} {'member':<9} {'grid':<5} {'branding':<18} "
          f"{'freq':<4} {'files':>5} {'GB':>7}")
    for i, r in enumerate(rows):
        print(f"{i:>4}  {r[0] + ('@' + r[1] if r[1] != '-' else ''):<10} {r[2].split('.')[5]:<12} {r[3]:<16} {r[4]:<9} "
              f"{r[5]:<5} {r[6]:<18} {r[7]:<4} {r[8]:>5} {float(r[9]):>7.1f}")
    print("\nPer experiment and model:")
    per = {}
    for r in rows:
        k = (r[2].split(".")[5], r[3])
        n, members, gb = per.get(k, (0, set(), 0.0))
        per[k] = (n + 1, members | {r[4]}, gb + float(r[9]))
    for (exp, model), (n, members, gb) in sorted(per.items()):
        print(f"  {exp:<14} {model:<18} {n:>4} datasets {len(members):>3} members {gb:>9.1f} GB")
    print("\nPer variable:")
    for label, n, gb in summary:
        flag = "   <-- nothing found" if n == 0 else ""
        print(f"  {label:<22} {n:>3} datasets {gb:>8.1f} GB{flag}")
    total = sum(float(r[9]) for r in rows)
    print(f"\n{len(rows)} datasets (array tasks), {total:.1f} GB to download -> {args.out}")


if __name__ == "__main__":
    main()
