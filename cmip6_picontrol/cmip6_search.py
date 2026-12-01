#!/usr/bin/env python3
"""Find CMIP6 datasets for a list of variables, from every ESGF index reachable from JASMIN.

The CMIP6 catalogues are not complete on their own (checked 2026-11-29). For example, the STAC
catalogues have no ACCESS-ESM1-5, and the ORNL index has only 5 of 55 HadGEM3-GC31-LL uas members.
So the results are combined:
  1. ORNL esg-search bridge (https://esgf-node.ornl.gov/esgf-1-5-bridge; LLNL's old index forwards here).
     Gives datasets and files (urls, sha256, size) from every data node holding a copy.
  2. ESGF-West STAC (discovery.west.esgf.io, collection cmip6) and ESGF-East STAC
     (discovery.east.esgf.io, collection CMIP6; the European index run by CEDA).
     Adds datasets and download urls the ORNL index does not have.
  3. JASMIN's CEDA archive (--local-archive, e.g. /badc/cmip6/data): ONLY for a model / experiment /
     variable / table for which no index lists anything (e.g. HadGEM3-GC31-HH control-1950 thetao).
For each dataset only the newest version is kept. Retracted datasets are dropped.

Usage:
    python3 cmip6_search.py VAR:TABLE [VAR:TABLE ...] --out lists/run.tsv
        [--experiment historical,hist-1950] [--frequency mon] [--models A,B] [--variants r1i1p1f1]
        [--local-archive /badc/cmip6/data]

Each VAR may have  @LEVEL  appended (one vertical level, passed on to regrid.sh).

Writes the same files as cmip7_search.py, so download.sh / regrid.sh are unchanged:
    <out>                              one line per dataset = one SLURM array task
        var level dataset_id model member grid table frequency nfiles size_GB
    lists/files/<dataset_id>.files     one line per file: filename sha256 size url [alternative urls...]
    (sha256 "-" = check the size only: md5-only catalogue entries and JASMIN-only files)
Standard library only.
"""
import argparse
import glob
import json
import os
import re
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

ORNL = "https://esgf-node.ornl.gov/esgf-1-5-bridge"
STACS = [("https://discovery.west.esgf.io/search", "cmip6"), ("https://discovery.east.esgf.io/search", "CMIP6")]
PAGE = 500


def split_list(text):
    return [x.strip() for x in (text or "").split(",") if x.strip()]


def parse_token(token):
    """'thetao:Omon@500' -> ('thetao', 'Omon', '500')"""
    level = ""
    if "@" in token:
        token, level = token.split("@", 1)
    var, _, table = token.partition(":")
    return var, table, level


def fetch(url, body=None, tries=4):
    data = json.dumps(body).encode() if body is not None else None
    for attempt in range(1, tries + 1):
        req = urllib.request.Request(url, data=data, headers={"Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=300) as resp:
                return json.load(resp)
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, ConnectionError) as err:
            if attempt == tries:
                raise
            print(f"  request failed ({err}); retrying in {10 * attempt}s", file=sys.stderr)
            time.sleep(10 * attempt)


def split_version(instance_id):
    """'CMIP6....gn.v20201228' -> ('CMIP6....gn', 20201228)"""
    master, _, ver = instance_id.rpartition(".")
    return (master, int(ver[1:])) if re.fullmatch(r"v\d{8}", ver) else (instance_id, 0)


def ornl_query(params):
    """All docs of one esg-search query, page by page."""
    docs, offset = [], 0
    while True:
        q = urllib.parse.urlencode(params + [("format", "application/solr+json"), ("limit", PAGE),
                                             ("offset", offset)])
        resp = fetch(f"{ORNL}?{q}")["response"]
        docs.extend(resp["docs"])
        offset += PAGE
        if offset >= resp["numFound"] or not resp["docs"]:
            return docs


def facets(args, var, table):
    p = [("project", "CMIP6"), ("variable_id", var), ("latest", "true")]   # (no "retracted" filter: the bridge rejects it)
    # several values must be ONE comma-separated parameter (a repeated parameter keeps only the last)
    for key, vals in (("experiment_id", args.experiment), ("frequency", args.frequency),
                      ("source_id", args.models), ("variant_label", args.variants)):
        if split_list(vals):
            p.append((key, ",".join(split_list(vals))))
    if table:
        p.append(("table_id", table))
    return p


def first(v):
    return v[0] if isinstance(v, list) else v


def add_file(files, name, sha, size, url):
    entry = files.setdefault(name, [sha or "-", int(size or 0), []])
    if entry[0] == "-" and sha:
        entry[0] = sha
    if not entry[1] and size:
        entry[1] = int(size)
    if url and url not in entry[2]:
        entry[2].append(url)


def from_ornl(args, var, table, datasets):
    """datasets: {instance_id: {"props": {...}, "files": {name: [sha, size, [urls]]}}}"""
    for d in ornl_query(facets(args, var, table) + [("type", "Dataset")]):
        if str(first(d.get("retracted"))).lower() == "true":
            continue
        iid = d.get("instance_id") or d["id"].split("|")[0]
        datasets.setdefault(iid, {"props": {k: first(d.get(k)) for k in
                                            ("source_id", "variant_label", "grid_label", "table_id",
                                             "frequency", "experiment_id", "variable_id")},
                                  "files": {}})
    n = 0
    for f in ornl_query(facets(args, var, table) + [("type", "File")]):
        iid = first(f.get("dataset_id", "")).split("|")[0]
        if iid not in datasets:
            continue
        ctype = (first(f.get("checksum_type")) or "").upper()
        sha = first(f.get("checksum")) if ctype == "SHA256" else None
        urls = [u.split("|")[0] for u in f.get("url", []) if u.endswith("|HTTPServer")]
        for u in urls or [None]:
            add_file(datasets[iid]["files"], first(f.get("title")), sha, first(f.get("size")), u)
        n += 1
    return n


def stac_filter(args, var, table):
    eq = lambda p, v: {"op": "=", "args": [{"property": p}, v]}
    inn = lambda p, v: {"op": "in", "args": [{"property": p}, v]}
    c = [eq("cmip6:variable_id", var), eq("latest", True), eq("retracted", False)]
    for prop, vals in (("cmip6:experiment_id", split_list(args.experiment)),
                       ("cmip6:frequency", split_list(args.frequency)),
                       ("cmip6:source_id", split_list(args.models)),
                       ("cmip6:variant_label", split_list(args.variants))):
        if vals:
            c.append(inn(prop, vals))
    if table:
        c.append(eq("cmip6:table_id", table))
    return {"op": "and", "args": c}


def from_stac(args, var, table, datasets):
    n = 0
    for url, coll in STACS:
        body = {"collections": [coll], "limit": 100, "filter-lang": "cql2-json", "filter": stac_filter(args, var, table)}
        while body is not None:
            try:
                res = fetch(url, body)
            except Exception as err:  # noqa: BLE001 - one catalogue down must not stop the search
                print(f"  WARNING: {url} failed ({err}) - continuing without it", file=sys.stderr)
                break
            for item in res.get("features", []):
                p = item["properties"]
                ds = datasets.setdefault(item["id"], {"props": {k: p.get("cmip6:" + k) for k in
                                                                ("source_id", "variant_label", "grid_label", "table_id",
                                                                 "frequency", "experiment_id", "variable_id")},
                                                      "files": {}})
                for a in item.get("assets", {}).values():
                    href = a.get("href", "")
                    name = href.split("?")[0].rstrip("/").split("/")[-1]
                    if a.get("protocol") != "https" or not name.endswith(".nc"):
                        continue
                    sha = a.get("file:checksum") or ""
                    sha = sha[4:] if len(sha) == 68 and sha.startswith("1220") else (sha if len(sha) == 64 else None)
                    add_file(ds["files"], name, sha, a.get("file:size"), href)
                n += 1
            nxt = [l for l in res.get("links", []) if l.get("rel") == "next"]
            body = nxt[0].get("body") if nxt and res.get("features") else None
    return n


def from_local(args, var, table, datasets):
    """Datasets on JASMIN for model/experiment combinations that no index lists for this variable."""
    if not args.local_archive:
        return 0
    have = {(d["props"]["source_id"], d["props"]["experiment_id"]) for d in datasets.values()
            if d["props"]["variable_id"] == var and (not table or d["props"]["table_id"] == table)}
    n = 0
    for model in split_list(args.models) or ["*"]:
        for exp in split_list(args.experiment) or ["*"]:
            if (model, exp) in have:
                continue
            pattern = f"{args.local_archive}/CMIP6/*/*/{model}/{exp}/*/{table or '*'}/{var}/*/latest"
            for latest in sorted(glob.glob(pattern)):
                # keep the /badc path (realpath would leave it for the storage path): latest -> vYYYYMMDD
                real = os.path.join(os.path.dirname(latest), os.path.basename(os.readlink(latest)))
                rel = real.split("/CMIP6/", 1)[1].split("/")   # activity inst model exp member table var grid version
                if split_list(args.variants) and rel[4] not in split_list(args.variants):
                    continue
                iid = "CMIP6." + ".".join(rel)
                ds = datasets.setdefault(iid, {"props": {"source_id": rel[2], "variant_label": rel[4],
                                                         "grid_label": rel[7], "table_id": rel[5],
                                                         "frequency": "mon" if rel[5].endswith("mon") else "?",
                                                         "experiment_id": rel[3], "variable_id": rel[6]},
                                               "files": {}, "local": True})
                for f in sorted(glob.glob(real + "/*.nc")):
                    add_file(ds["files"], os.path.basename(f), None, os.stat(f).st_size, "file://" + f)
                print(f"  JASMIN only (in no index): {iid}", file=sys.stderr)
                n += 1
    return n


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("variables", nargs="+")
    parser.add_argument("--out", required=True)
    parser.add_argument("--experiment", default="historical")
    parser.add_argument("--frequency", default="mon")
    parser.add_argument("--models", default="")
    parser.add_argument("--variants", default="")
    parser.add_argument("--local-archive", default="")
    parser.add_argument("--experiment-models", default="",
                        help="experiments kept only for some models, e.g. 'hist-1950=HadGEM3-GC31-HH'")
    args = parser.parse_args()
    tokens = [parse_token(t) for v in args.variables for t in v.replace(",", " ").split()]

    files_dir = os.path.join(os.path.dirname(os.path.abspath(args.out)), "files")
    os.makedirs(files_dir, exist_ok=True)
    rows, summary = [], []
    for var, table, level in tokens:
        print(f"Searching {var} {table or '(any table)'}: experiment={args.experiment}", file=sys.stderr)
        datasets = {}
        n_o = from_ornl(args, var, table, datasets)
        n_s = from_stac(args, var, table, datasets)
        n_l = from_local(args, var, table, datasets)
        print(f"  ORNL files: {n_o}, STAC datasets: {n_s}, JASMIN-only datasets: {n_l}", file=sys.stderr)
        # newest version of each dataset only
        newest = {}
        for iid in datasets:
            master, ver = split_version(iid)
            if master not in newest or ver > split_version(newest[master])[1]:
                newest[master] = iid
        only = {}
        for pair in args.experiment_models.split():
            exp, _, models = pair.partition("=")
            only[exp] = split_list(models)
        n_before = len(rows)
        for iid in sorted(newest.values()):
            d = datasets[iid]
            p, files = d["props"], d["files"]
            if p["experiment_id"] in only and p["source_id"] not in only[p["experiment_id"]]:
                continue   # e.g. HadGEM3-GC31-LL hist-1950: only HH should use the HighResMIP runs
            files = {k: v for k, v in files.items() if k.endswith(".nc") and v[2]}
            if not files:
                print(f"  WARNING: no download urls for {iid} - skipped", file=sys.stderr)
                continue
            with open(os.path.join(files_dir, iid + ".files"), "w") as fh:
                for name in sorted(files):
                    sha, size, urls = files[name]
                    urls = sorted(urls, key=lambda u: (not u.startswith("file://"), "ceda.ac.uk" not in u))
                    fh.write("\t".join([name, sha or "-", str(size)] + urls) + "\n")
            size_gb = sum(f[1] for f in files.values()) / 1e9
            rows.append([var, level or "-", iid, p["source_id"], p["variant_label"], p["grid_label"],
                         p["table_id"], p["frequency"] or "mon", str(len(files)), f"{size_gb:.2f}"])
        new = rows[n_before:]
        summary.append((f"{var}:{table}" + (f"@{level}" if level else ""), new))

    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w") as fh:
        for row in rows:
            fh.write("\t".join(row) + "\n")

    print("\nPer variable and model (datasets = members x grids, GB listed in the catalogues):")
    for label, new in summary:
        models = {}
        for r in new:
            m = models.setdefault((r[3], r[2].split(".")[4]), [0, 0.0])
            m[0] += 1; m[1] += float(r[9])
        print(f"  {label}: {len(new)} datasets, {sum(float(r[9]) for r in new):.1f} GB"
              + ("   <-- nothing found" if not new else ""))
        for (model, exp), (n, gb) in sorted(models.items()):
            print(f"      {model:<18} {exp:<13} {n:>4} datasets {gb:>9.1f} GB")
    total = sum(float(r[9]) for r in rows)
    print(f"\n{len(rows)} datasets (array tasks), {total:.1f} GB (files on JASMIN are linked, not downloaded) -> {args.out}")


if __name__ == "__main__":
    main()
