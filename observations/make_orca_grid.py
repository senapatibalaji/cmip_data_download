"""Builds a CDO-usable description of the ORAS5 ORCA025 grid WITH cell corners, so that the ORAS5 data
can be regridded conservatively (cdo remapcon/gencon need cell corners; the ORAS5 files from CDS only
have the cell centres nav_lon/nav_lat).

    python -I make_orca_grid.py <one ORAS5 file> <output grid file .nc>

- The 2 wrap-around columns are dropped, as is the top row, which repeats rows south of it (north fold).
  This keeps columns 2..1441 and rows 1..1020, the same box as  cdo selindexbox,2,1441,1,1020 .
- A corner is the mean of the 4 surrounding cell centres, averaged as 3D unit vectors so that it is
  right across the date line and near the poles. The outer edges are extrapolated by one row.
"""
import sys
import numpy as np
import netCDF4 as nc

src, out = sys.argv[1], sys.argv[2]
with nc.Dataset(src) as d:
    lon = np.asarray(d['nav_lon'][:], dtype='f8')[:1020, 1:1441]
    lat = np.asarray(d['nav_lat'][:], dtype='f8')[:1020, 1:1441]
ny, nx = lat.shape


def xyz(lo, la):
    lo, la = np.radians(lo), np.radians(la)
    return np.stack([np.cos(la) * np.cos(lo), np.cos(la) * np.sin(lo), np.sin(la)], axis=-1)


p = xyz(lon, lat)
p = np.concatenate([p[:, -1:], p, p[:, :1]], axis=1)       # periodic in x
p = np.concatenate([2 * p[:1] - p[1:2], p, 2 * p[-1:] - p[-2:-1]], axis=0)   # extrapolated edge rows
# corner (j+1/2, i+1/2) for every j in -1..ny-1, i in -1..nx-1
c = p[:-1, :-1] + p[1:, :-1] + p[:-1, 1:] + p[1:, 1:]
c /= np.linalg.norm(c, axis=-1, keepdims=True)
clon = np.degrees(np.arctan2(c[..., 1], c[..., 0]))
clat = np.degrees(np.arcsin(np.clip(c[..., 2], -1, 1)))
# counter-clockwise: SW, SE, NE, NW
blon = np.stack([clon[:-1, :-1], clon[:-1, 1:], clon[1:, 1:], clon[1:, :-1]], axis=-1)
blat = np.stack([clat[:-1, :-1], clat[:-1, 1:], clat[1:, 1:], clat[1:, :-1]], axis=-1)

with nc.Dataset(out, 'w') as g:
    g.createDimension('y', ny); g.createDimension('x', nx); g.createDimension('nv', 4)
    v = g.createVariable('lon', 'f8', ('y', 'x')); v[:] = lon
    v.standard_name = 'longitude'; v.units = 'degrees_east'; v.bounds = 'lon_bnds'
    v = g.createVariable('lat', 'f8', ('y', 'x')); v[:] = lat
    v.standard_name = 'latitude'; v.units = 'degrees_north'; v.bounds = 'lat_bnds'
    g.createVariable('lon_bnds', 'f8', ('y', 'x', 'nv'))[:] = blon
    g.createVariable('lat_bnds', 'f8', ('y', 'x', 'nv'))[:] = blat
    v = g.createVariable('mask', 'i1', ('y', 'x')); v[:] = 1; v.coordinates = 'lat lon'
    g.title = 'ORAS5 ORCA025 grid (cols 2-1441, rows 1-1020) with cell corners built from the centres'
print(f'{out}: {ny} x {nx} cells with corners')
