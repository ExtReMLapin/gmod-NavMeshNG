"""strips_lib.py: measuring tools for the thin-strip question of the navmesh generator (NAVSOTA1, step R1; MEASURE ONLY: nothing here changes the generator).

Input: the dump of tools/strips_plan_job.lua (every sampled cell with its rectangle, every rectangle) and, for the comparison with the engine, a Source .nav file.
Pure functions over numpy arrays; no game, no network. Tests: tools/tests/test_strips_lib.py. The command line is tools/strips_census.py.

Plain words. A CELL is one 13 u x 13 u square of sampled floor where the 26 u body fits. A RECT (a nav area before the engine sees it) is a block of cells. A STRIP is a rect whose
short side is 1 or 2 cells. The CUT of a rect is what stops it from growing: a wall, a hole, a curb (a step over 5 u), another rect, the cap of 96 cells.

What is in here:
  read_dump, read_nav, make_dump        the readers
  census                                R1 (a): short sides, groups of 3 or more parallel coplanar strips, what borders each group
  min_rect_partition                    R1 (b): the exact minimum number of rectangles that tile a cell mask (Ohtsuki 1982: N - L - H + C), the lower bound of S2
  bound_for_dump                        the same on a whole map: per component of linked cells
  largest_first                         R2 prototype: the largest free rectangle first (histogram and stack, rounds), with links, plane and cap
  cut_and_merge                         R3 prototype: parallel strips cut at the end of the shorter one and merged (Valve MergeEdit rule), the count never rises
  search_cost                           R1 (d) proxy: A* over the rect graph with the engine's centre-to-centre cost; nodes expanded and areas crossed
Research ids: S1, S2, S10, S11, R1-R5 (the offline method).
"""
import heapq
import struct

import numpy as np

try:
    from scipy import ndimage, sparse
    from scipy.sparse import csgraph
except ImportError:  # pragma: no cover
    ndimage = sparse = csgraph = None

STEP = 18.0       # the soldier's step height: a move up to this is walked
PLANE_TOL = 5.0   # NG.DEFAULTS.planeTol: the cells of a rect are within this of its plane
FLAT_TOL = 2.0    # MergeFlat: a plane within 2 u
CAP = 96          # NG.DEFAULTS.maxCells
DIRS = ((1, 0), (-1, 0), (0, 1), (0, -1))   # bit 1, 2, 4, 8 of `dirs`: +x -x +y -y

CELL_DT = np.dtype([("ix", "<i2"), ("iy", "<i2"), ("z", "<f4"), ("dirs", "u1"), ("rid", "<i4")])
RECT_DT = np.dtype([("x0", "<i2"), ("y0", "<i2"), ("x1", "<i2"), ("y1", "<i2"), ("z", "<f4"), ("gx", "<f4"), ("gy", "<f4"), ("keep", "u1")])


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# readers

def make_dump(cell, cells, rects):
    """the dict every function here takes. `cells`: a structured array or a dict of arrays with ix, iy, z, dirs, rid; `rects`: a structured array (RECT_DT fields)."""
    def col(k, dt):
        return np.array(cells[k], dtype=dt)

    r = np.array(rects, dtype=RECT_DT) if getattr(rects, "dtype", None) is None or rects.dtype.names is None else np.array(rects)
    r = r.astype([(n, RECT_DT[n]) for n in RECT_DT.names])
    return {"cell": int(cell), "ix": col("ix", np.int32), "iy": col("iy", np.int32), "z": col("z", np.float32), "dirs": col("dirs", np.uint8), "rid": col("rid", np.int32), "rects": r}


def read_dump(src):
    """read a dump written by strips_plan_job.lua (a path or the bytes)"""
    b = open(src, "rb").read() if isinstance(src, str) else bytes(src)

    if b[:4] != b"GSTR":
        raise ValueError("not a strips dump (magic %r)" % (b[:4],))

    ver, cell, n, nr, _ = struct.unpack_from("<5i", b, 4)

    if ver != 1:
        raise ValueError("dump version %d" % ver)

    off = 24
    cells = np.frombuffer(b, dtype=CELL_DT, count=n, offset=off)
    off += n * CELL_DT.itemsize
    rects = np.frombuffer(b, dtype=RECT_DT, count=nr, offset=off)

    return make_dump(cell, {k: cells[k] for k in CELL_DT.names}, np.array(rects))


def read_nav(src):
    """read a Source .nav (version 13 to 16): the footprint of every area. Returns n, x0, y0, x1, y1 (the corners as saved), zmin, zmax, zc (mean of the four corner heights), surface (u^2)."""
    b = open(src, "rb").read() if isinstance(src, str) else bytes(src)
    o = 0

    def u32():
        nonlocal o
        v = struct.unpack_from("<I", b, o)[0]
        o += 4
        return v

    def u16():
        nonlocal o
        v = struct.unpack_from("<H", b, o)[0]
        o += 2
        return v

    def u8():
        nonlocal o
        v = b[o]
        o += 1
        return v

    def fl(n):
        nonlocal o
        v = struct.unpack_from("<%df" % n, b, o)
        o += 4 * n
        return v

    if u32() != 0xFEEDFACE:
        raise ValueError("not a .nav file")

    ver = u32()

    if ver < 13 or ver > 16:
        raise ValueError("nav version %d not handled" % ver)

    if ver >= 10:
        u32()

    u32()  # bsp size

    if ver >= 14:
        u8()

    for _ in range(u16()):
        o += u16()

    if ver >= 12:
        u8()

    n = u32()
    cols = {k: np.zeros(n) for k in ("x0", "y0", "x1", "y1", "zmin", "zmax", "zc")}

    for i in range(n):
        u32()
        u32() if ver >= 13 else u16()
        x0, y0, z0, x1, y1, z1 = fl(6)
        zne, zsw = fl(2)

        for _d in range(4):
            k = u32()
            o += 4 * k

        k = u8()
        o += k * 17  # hiding spots: id, pos, flags

        if ver < 15:
            k = u8()
            o += k * 14  # approach areas

        for _e in range(u32()):  # encounter paths
            o += 10
            k = u8()
            o += k * 5

        o += 2  # place id

        for _l in range(2):
            k = u32()
            o += 4 * k

        o += 8  # earliest occupy times

        if ver >= 11:
            o += 16  # light intensity
            k = u32()
            o += k * 5  # visible areas
            o += 4  # inherit visibility from

        zs = (z0, z1, zne, zsw)
        cols["x0"][i], cols["y0"][i], cols["x1"][i], cols["y1"][i], cols["zmin"][i], cols["zmax"][i], cols["zc"][i] = x0, y0, x1, y1, min(zs), max(zs), sum(zs) / 4.0

    out = {"n": n, "version": ver}
    out.update(cols)
    out["surface"] = float(np.sum(np.abs(cols["x1"] - cols["x0"]) * np.abs(cols["y1"] - cols["y0"])))

    return out


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# the cell grid: who is my neighbour

class Grid:
    """neighbour search over cells: `neighbor(sel, dx, dy, maxdz)` gives, for the cells `sel`, the cell of column (ix + dx, iy + dy) whose floor is the closest to theirs within maxdz, else -1."""

    def __init__(self, ix, iy, z):
        self.ix, self.iy, self.z = ix, iy, z
        self.key = (ix.astype(np.int64) + 32768) * 65536 + (iy.astype(np.int64) + 32768)
        self.order = np.argsort(self.key, kind="stable")
        self.skey = self.key[self.order]

    def neighbor(self, sel, dx, dy, maxdz):
        sel = np.arange(len(self.ix)) if sel is None else sel
        nk = self.key[sel] + dx * 65536 + dy
        lo = np.searchsorted(self.skey, nk, "left")
        hi = np.searchsorted(self.skey, nk, "right")
        best = np.full(len(sel), -1, np.int64)
        bestd = np.full(len(sel), np.inf)
        z0 = self.z[sel]
        top = int((hi - lo).max()) if len(sel) else 0

        for k in range(top):
            pos = lo + k
            ok = pos < hi
            cand = self.order[np.minimum(pos, len(self.order) - 1)]
            d = np.abs(self.z[cand] - z0)
            upd = ok & (d < bestd) & (d <= maxdz)
            best[upd] = cand[upd]
            bestd[upd] = d[upd]

        return best


def _links(d, grid, sel, maxdz):
    """for the cells `sel`: the four neighbour cells (or -1) reached by an ACCEPTED move (the dirs bit), as an array (4, len(sel))"""
    out = np.full((4, len(sel)), -1, np.int64)

    for k, (dx, dy) in enumerate(DIRS):
        nb = grid.neighbor(sel, dx, dy, maxdz)
        bit = (d["dirs"][sel] & (1 << k)) != 0
        out[k] = np.where(bit, nb, -1)

    return out


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# R1 (a): the census

def _short_long(rects):
    w = rects["x1"].astype(int) - rects["x0"] + 1
    h = rects["y1"].astype(int) - rects["y0"] + 1
    return np.minimum(w, h), np.maximum(w, h), w, h


def census(d, coplanar=FLAT_TOL, aspect=4.0):
    """R1 (a). Only the rects the generator KEEPS count. Returns a dict:
    rects, cells; short_hist {short side in cells: count}; short_1, short_le2; aspect_ge4, aspect_gt8; long_at_cap (long side 96);
    groups {"thin": ..., "elong": ...}: parallel groups of 3 or more areas that touch along their LONG side, are coplanar (within `coplanar` u at the seam) and are thin (short side <= 2 cells)
    or elongated (long / short >= aspect). For each: groups, areas, largest, border_* = number of groups with at least one cell side facing: void (no floor there, or floor of another
    level or a dropped piece: a wall, a hole or a ledge), curb (a floor 5 to 18 u higher or lower), open (another area on the same floor), unlinked (same floor, touching, no walk);
    only_open = groups with nothing but open or unlinked floor around them (the pure fusion candidates)."""
    rects = d["rects"]
    keep = rects["keep"] == 1
    short, long_, w, h = _short_long(rects)
    kidx = np.flatnonzero(keep)
    res = {"rects": int(keep.sum()), "cells": int(((d["rid"] > 0) & keep[np.maximum(d["rid"] - 1, 0)]).sum())}
    hist = {}

    for s in short[keep]:
        hist[int(min(s, 12))] = hist.get(int(min(s, 12)), 0) + 1

    res["short_hist"] = {k: hist[k] for k in sorted(hist)}
    res["short_1"] = int((short[keep] == 1).sum())
    res["short_le2"] = int((short[keep] <= 2).sum())
    res["aspect_ge4"] = int((long_[keep] >= aspect * short[keep]).sum())
    res["aspect_gt8"] = int((long_[keep] > 8 * short[keep]).sum())
    res["long_at_cap"] = int((long_[keep] >= CAP).sum())
    res["cells_per_rect_mean"] = float(res["cells"] / max(res["rects"], 1))
    res["groups"] = {}

    ok = (d["rid"] > 0)
    ok[ok] = keep[d["rid"][ok] - 1]
    cells = np.flatnonzero(ok)

    if len(cells) == 0:
        return res

    grid = Grid(d["ix"], d["iy"], d["z"])
    rid = d["rid"]
    pa, pb, axis_, plen = [], [], [], []

    for k, (dx, dy) in enumerate(DIRS[::2]):  # +x then +y
        bit = 1 << (2 * k)
        sel = cells[(d["dirs"][cells] & bit) != 0]
        nb = grid.neighbor(sel, dx, dy, coplanar)
        m = nb >= 0
        a, b = rid[sel[m]], rid[nb[m]]
        diff = (a != b) & (b > 0)
        a, b = a[diff], b[diff]
        keepb = keep[np.maximum(b - 1, 0)]
        a, b = a[keepb], b[keepb]
        pa.append(a)
        pb.append(b)
        axis_.append(np.full(len(a), k))
        plen.append(np.ones(len(a)))

    pa, pb, axis_, plen = np.concatenate(pa), np.concatenate(pb), np.concatenate(axis_), np.concatenate(plen)
    pair = {}

    if len(pa):
        key = (pa.astype(np.int64) * (len(rects) + 2) + pb) * 2 + axis_
        uk, cnt = np.unique(key, return_counts=True)
        pa_, rest = np.divmod(uk // 2, len(rects) + 2)
        pair = {"a": pa_, "b": rest, "axis": uk % 2, "len": cnt}

    res["pair_count"] = int(len(pair["a"])) if pair else 0

    for name, thin in (("thin", None), ("elong", None)):
        res["groups"][name] = _groups(d, grid, rects, keep, short, long_, w, h, pair, name, aspect)

    return res


def _groups(d, grid, rects, keep, short, long_, w, h, pair, kind, aspect):
    out = {"groups": 0, "areas": 0, "largest": 0, "border_void": 0, "border_curb": 0, "border_open": 0, "border_unlinked": 0, "only_open": 0, "cells_perimeter": {}}

    if not pair:
        return out

    if kind == "thin":
        member = keep & (short <= 2)
    else:
        member = keep & (long_ >= aspect * short)

    a, b, ax, ln = pair["a"], pair["b"], pair["axis"], pair["len"]
    ia, ib = a - 1, b - 1
    # parallel: contact across x (axis 0) = the shared edge runs along y: both areas must be longer in y than in x; contact across y: both longer in x
    along = np.where(ax == 0, (h[ia] > w[ia]) & (h[ib] > w[ib]), (w[ia] > h[ia]) & (w[ib] > h[ib]))
    ok = member[ia] & member[ib] & along
    ia, ib = ia[ok], ib[ok]

    if len(ia) == 0:
        return out

    n = len(rects)
    g = sparse.coo_matrix((np.ones(len(ia)), (ia, ib)), shape=(n, n))
    ncomp, lab = csgraph.connected_components(g, directed=False)
    size = np.bincount(lab[np.union1d(ia, ib)], minlength=ncomp)
    big = np.flatnonzero(size >= 3)

    if len(big) == 0:
        return out

    in_group = np.full(n, -1, np.int64)
    members = np.union1d(ia, ib)
    sel = members[np.isin(lab[members], big)]
    in_group[sel] = lab[sel]
    out["groups"] = int(len(big))
    out["areas"] = int(size[big].sum())
    out["largest"] = int(size[big].max())
    # the borders: for every cell of a group, the four sides
    rid = d["rid"]
    cells = np.flatnonzero((rid > 0) & (in_group[np.maximum(rid - 1, 0)] >= 0))
    cg = in_group[rid[cells] - 1]
    flag = {k: np.zeros(n, bool) for k in ("void", "curb", "open", "unlinked")}
    per = {k: 0 for k in flag}

    for k, (dx, dy) in enumerate(DIRS):
        near = grid.neighbor(cells, dx, dy, STEP)
        far = grid.neighbor(cells, dx, dy, 1e9)
        linked = (d["dirs"][cells] & (1 << k)) != 0
        nrid = np.where(near >= 0, rid[np.maximum(near, 0)], 0)
        nkeep = np.where(nrid > 0, keep[np.maximum(nrid - 1, 0)], False)
        nsame = np.where(nrid > 0, in_group[np.maximum(nrid - 1, 0)] == cg, False)
        dz = np.where(near >= 0, np.abs(d["z"][np.maximum(near, 0)] - d["z"][cells]), 0.0)
        skip = nsame
        void = (~skip) & ((near < 0) | (~nkeep))
        curb = (~skip) & (near >= 0) & nkeep & (dz > PLANE_TOL)
        flatn = (~skip) & (near >= 0) & nkeep & (dz <= PLANE_TOL)
        unl = flatn & ~linked
        opn = flatn & linked

        for name, m in (("void", void), ("curb", curb), ("open", opn), ("unlinked", unl)):
            flag[name][cg[m]] = True
            per[name] += int(m.sum())

    gl = np.unique(cg)
    out["border_void"] = int(flag["void"][gl].sum())
    out["border_curb"] = int(flag["curb"][gl].sum())
    out["border_open"] = int(flag["open"][gl].sum())
    out["border_unlinked"] = int(flag["unlinked"][gl].sum())
    out["only_open"] = int((~flag["void"][gl] & ~flag["curb"][gl]).sum())
    out["cells_perimeter"] = per

    return out


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# R1 (b): the exact minimum partition (Ohtsuki 1982; Lipski, Lodi, Luccio, Mugnai, Pagli 1979; Imai and Asano 1986): min = N - L - H + C

def min_rect_partition(mask):
    """the smallest number of rectangles that tile the True cells of `mask` exactly once.
    N = reflex vertices (an inside corner: three of the four cells around a vertex are filled), L = the largest set of chords (axis-parallel segments joining two reflex vertices through the
    inside) that do not touch each other = chords - maximum matching of the bipartite graph horizontal/vertical chords that touch, H = holes (8-connected background that does not reach
    the border), C = 4-connected components. Checked against a brute force on 250 random masks (tests)."""
    m = np.asarray(mask, bool)

    if not m.any():
        return {"min": 0, "N": 0, "L": 0, "H": 0, "C": 0, "hchords": 0, "vchords": 0, "matching": 0, "pinch": 0}

    lab, ncomp = ndimage.label(m)
    P = np.pad(m, 1)
    PL = np.pad(lab, 1)
    A, B, C, D = P[:-1, :-1], P[:-1, 1:], P[1:, :-1], P[1:, 1:]
    la, lb, lc, ld = PL[:-1, :-1], PL[:-1, 1:], PL[1:, :-1], PL[1:, 1:]
    cnt = A.astype(int) + B + C + D
    pin1 = A & D & ~B & ~C & (la == ld)
    pin2 = B & C & ~A & ~D & (lb == lc)
    reflex = cnt == 3        # vertex (i, j) of the (H+1) x (W+1) grid: cells (i-1, j-1) (i, j-1) (i-1, j) (i, j). A pinch (two cells that touch by a corner) is NOT reflex (brute-force checked)
    # holes: 8-connected background that does not touch the border of the padded mask
    bg, nbg = ndimage.label(~P, structure=np.ones((3, 3), int))
    border = np.unique(np.concatenate([bg[0, :], bg[-1, :], bg[:, 0], bg[:, -1]]))
    holes = nbg - len([b for b in border if b > 0])
    # chords. horizontal: on the grid line j (between cell rows j-1 and j) the columns i where both cells are filled form runs; a run [a, b) is a chord when vertex a and vertex b are reflex.
    # run over cell columns: cell column c (0-based in the unpadded mask) lies between vertices c and c+1; both cells (c, j-1) and (c, j) filled means P[j, c+1] & P[j+1, c+1]
    colboth = P[:-1, 1:-1] & P[1:, 1:-1]        # shape (H+1, W): row j, cell column c
    rowboth = P[1:-1, :-1] & P[1:-1, 1:]        # shape (H, W+1): cell row r, vertex column i: cells (i-1, r) and (i, r) both filled
    hch = _runs(colboth, reflex)                # list of (j, a, b): vertices a..b on row j
    vch = _runs(rowboth.T, reflex.T)            # list of (i, a, b): vertices a..b on column i
    nh, nv = len(hch), len(vch)
    matching = 0

    if nh and nv:
        vid = np.full(reflex.shape, -1, np.int64)

        for k, (i, a, b) in enumerate(vch):
            vid[a:b + 1, i] = k

        rows, cols = [], []

        for k, (j, a, b) in enumerate(hch):
            ids = vid[j, a:b + 1]
            ids = np.unique(ids[ids >= 0])
            rows.append(np.full(len(ids), k))
            cols.append(ids)

        rows, cols = np.concatenate(rows), np.concatenate(cols)

        if len(rows):
            g = sparse.csr_matrix((np.ones(len(rows)), (rows, cols)), shape=(nh, nv))
            match = csgraph.maximum_bipartite_matching(g, perm_type="column")
            matching = int((match >= 0).sum())

    Nn = int(reflex.sum())
    Ll = nh + nv - matching

    return {"min": Nn - Ll - holes + ncomp, "N": Nn, "L": Ll, "H": int(holes), "C": int(ncomp), "hchords": nh, "vchords": nv, "matching": matching, "pinch": int(pin1.sum() + pin2.sum())}


def _runs(both, reflex):
    """both: (lines, cells) True where the segment of that cell on that grid line is inside; reflex: (lines, cells + 1) vertex flags. Returns the maximal runs whose two end vertices are reflex."""
    out = []
    lines, n = both.shape
    pad = np.zeros((lines, 1), bool)
    padded = np.concatenate([pad, both, pad], axis=1).astype(np.int8)
    diff = np.diff(padded, axis=1)
    starts = np.argwhere(diff == 1)       # (line, start cell) -> vertex start
    ends = np.argwhere(diff == -1)        # (line, end cell exclusive) -> vertex end
    # argwhere is row-major sorted, so starts and ends pair up one to one
    for (l1, a), (l2, b) in zip(starts, ends):
        if reflex[l1, a] and reflex[l1, b]:
            out.append((int(l1), int(a), int(b)))

    return out


def components(d, max_dz=None, sel=None):
    """connected components of the kept cells joined by an accepted move (dirs bit) whose floors differ by at most max_dz (None = the step height). Returns (cell indices, labels)."""
    rects = d["rects"]
    rid = d["rid"]
    ok = rid > 0
    ok[ok] = rects["keep"][rid[ok] - 1] == 1
    cells = np.flatnonzero(ok) if sel is None else sel
    pos = np.full(len(rid), -1, np.int64)
    pos[cells] = np.arange(len(cells))
    grid = Grid(d["ix"][cells], d["iy"][cells], d["z"][cells])
    lim = STEP if max_dz is None else max_dz
    rows, cols = [], []

    for k, (dx, dy) in enumerate(DIRS[::2]):
        bit = 1 << (2 * k)
        s = np.flatnonzero((d["dirs"][cells] & bit) != 0)
        nb = grid.neighbor(s, dx, dy, lim)
        m = nb >= 0
        rows.append(s[m])
        cols.append(nb[m])

    rows, cols = np.concatenate(rows), np.concatenate(cols)
    g = sparse.coo_matrix((np.ones(len(rows)), (rows, cols)), shape=(len(cells), len(cells)))
    n, lab = csgraph.connected_components(g, directed=False)

    return cells, lab, n


def bound_for_dump(d, max_dz=None, progress=None, sel=None):
    """R1 (b) on a whole map: for each component of linked kept cells the minimum partition of its footprint; our count of rects in it. Returns
    {components, bound (no cap), bound_cap (a rect holds at most 96 x 96 cells: the larger of the partition minimum and the area bound, per component), ours, ratio, ratio_cap, overlap_components, cells}. With max_dz = 2, a component is a FLAT region (no step over 2 u inside it): then a rect that crosses two regions is counted
    once in each (the 'clipped' count)."""
    cells, lab, n = components(d, max_dz, sel=sel)
    ix, iy, rid = d["ix"][cells], d["iy"][cells], d["rid"][cells]
    order = np.argsort(lab, kind="stable")
    bounds = np.searchsorted(lab[order], np.arange(n + 1))
    total_bound, total_ours, overlap, total_cap = 0, 0, 0, 0
    big = []

    for c in range(n):
        idx = order[bounds[c]:bounds[c + 1]]
        x, y = ix[idx], iy[idx]
        x0, y0 = x.min(), y.min()
        mask = np.zeros((y.max() - y0 + 1, x.max() - x0 + 1), bool)
        mask[y - y0, x - x0] = True

        if mask.sum() < len(idx):
            overlap += 1

        r = min_rect_partition(mask)
        ours = len(np.unique(rid[idx]))
        total_bound += r["min"]
        total_cap += max(r["min"], -(-len(idx) // (CAP * CAP)))   # a rect holds at most CAP x CAP cells: the area bound
        total_ours += ours

        if len(idx) > 20000:
            big.append({"cells": int(len(idx)), "bound": r["min"], "ours": ours, "N": r["N"], "L": r["L"], "H": r["H"]})

        if progress and c % 2000 == 0:
            progress(c, n)

    return {"components": int(n), "bound": int(total_bound), "bound_cap": int(total_cap), "ours": int(total_ours), "ratio": total_ours / max(total_bound, 1), "ratio_cap": total_ours / max(total_cap, 1), "overlap_components": int(overlap), "cells": int(len(cells)), "big": big}


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# R2 prototype: the largest free rectangle first

def _fit_ok(Z, x0, y0, x1, y1, tol):
    sub = Z[y0:y1 + 1, x0:x1 + 1]

    if sub.max() - sub.min() <= 2 * tol:
        return True

    if sub.shape[0] < 2 and sub.shape[1] < 2:
        return True

    ys, xs = np.mgrid[y0:y1 + 1, x0:x1 + 1]
    A = np.c_[xs.ravel(), ys.ravel(), np.ones(xs.size)]
    coef = np.linalg.lstsq(A, sub.ravel(), rcond=None)[0]
    dev = sub.ravel() - A @ coef
    off = (dev.max() + dev.min()) / 2

    return dev.max() - off <= tol and dev.min() - off >= -tol


def _valid(Z, LX, LY, x0, y0, x1, y1, cap, tol):
    if x1 - x0 + 1 > cap or y1 - y0 + 1 > cap:
        return False

    if x1 > x0 and not LX[y0:y1 + 1, x0:x1].all():
        return False

    if y1 > y0 and not LY[y0:y1, x0:x1 + 1].all():
        return False

    return _fit_ok(Z, x0, y0, x1, y1, tol)


def _best_valid_part(Z, LX, LY, rect, cap, tol):
    """the rectangle itself when it is valid, else the largest valid piece of it found by halving the longer side"""
    stack = [rect]
    best, barea = None, 0

    while stack:
        x0, y0, x1, y1 = stack.pop()
        area = (x1 - x0 + 1) * (y1 - y0 + 1)

        if area <= barea:
            continue

        if _valid(Z, LX, LY, x0, y0, x1, y1, cap, tol):
            best, barea = (x0, y0, x1, y1), area
            continue

        w, h = x1 - x0 + 1, y1 - y0 + 1

        if w >= h and w > 1:
            mid = x0 + w // 2

            if w > 2 and (w % 2 == 0 or True):
                stack.append((x0, y0, mid - 1, y1))
                stack.append((mid, y0, x1, y1))
            else:
                stack.append((x0, y0, x0, y1))
                stack.append((x1, y0, x1, y1))
        elif h > 1:
            mid = y0 + h // 2
            stack.append((x0, y0, x1, mid - 1))
            stack.append((x0, mid, x1, y1))

    return best


def _candidates(M, LX, LY, cap):
    """the maximal free rectangles by histogram and stack, row by row. A bar stops at a missing link (LX between two columns, LY between two rows). Returns (area, squareness, x0, y0, x1, y1)."""
    H, W = M.shape
    heights = np.zeros(W, np.int32)
    out = []

    for y in range(H):
        row = M[y]

        if y > 0:
            cont = M[y - 1] & LY[y - 1]
            heights = np.where(row, np.where(cont, heights + 1, 1), 0).astype(np.int32)
        else:
            heights = np.where(row, 1, 0).astype(np.int32)

        if not row.any():
            continue

        if W > 1:
            brk = ~(row[:-1] & row[1:] & LX[y, :-1])
        else:
            brk = np.zeros(0, bool)

        cuts = np.flatnonzero(brk) + 1
        run_starts = np.concatenate([[0], cuts])
        run_ends = np.concatenate([cuts, [W]])

        for s, e in zip(run_starts, run_ends):
            if not row[s]:
                continue

            hs = heights[s:e].tolist()
            stack = []  # (start column, height)

            for i in range(len(hs) + 1):
                cur = hs[i] if i < len(hs) else 0
                start = i

                while stack and stack[-1][1] >= cur:
                    sx, sh = stack.pop()
                    x0, x1 = s + sx, s + i - 1
                    # emit only a rectangle that cannot be pushed one row down over its whole width
                    down = y + 1 < H and M[y + 1, x0:x1 + 1].all() and LY[y, x0:x1 + 1].all()

                    if not down and sh > 0:
                        wd, ht = x1 - x0 + 1, sh

                        if wd > cap:
                            x1 = x0 + cap - 1
                            wd = cap

                        if ht > cap:
                            ht = cap

                        out.append((wd * ht, abs(wd - ht), x0, y - ht + 1, x1, y))

                    start = sx

                stack.append((start, cur))

    return out


def largest_first(M, Z, LX, LY, cap=CAP, tol=PLANE_TOL, max_rounds=400):
    """R2 prototype. M: free cells (H, W) bool; Z: floor heights; LX[y, x] = a walk from (x, y) to (x + 1, y); LY[y, x] = a walk to (x, y + 1).
    Rounds: list every maximal free rectangle, take them from the largest down (ties: the squarer), keep each one whose cells are all still free, cut it to the largest piece that has
    a plane within `tol` (as NG's plane tolerance) and walks inside, stamp it; then list again on what is left. An approximation of the exact 'largest first' (the exact one lists again after every
    stamp): tests compare both. Returns [(x0, y0, x1, y1)]."""
    M = np.array(M, bool)
    Z = np.asarray(Z, float)
    LX = np.asarray(LX, bool)
    LY = np.asarray(LY, bool)
    out = []

    for _ in range(max_rounds):
        if not M.any():
            break

        cands = _candidates(M, LX, LY, cap)
        cands.sort(key=lambda t: (-t[0], t[1], t[3], t[2]))
        done = False

        for area, _sq, x0, y0, x1, y1 in cands:
            if not M[y0:y1 + 1, x0:x1 + 1].all():
                continue

            part = _best_valid_part(Z, LX, LY, (x0, y0, x1, y1), cap, tol)

            if part is None:
                part = (x0, y0, x0, y0)

            px0, py0, px1, py1 = part
            M[py0:py1 + 1, px0:px1 + 1] = False
            out.append(part)
            done = True

        if not done:
            break

    # whatever is left after the rounds (never in practice): single cells
    for y, x in zip(*np.nonzero(M)):
        out.append((int(x), int(y), int(x), int(y)))

    return out


def layers_of(d, cells):
    """split cells into grids a rectangle cover can work on: one grid per component of linked cells (the lake bed and a floor above it never share a grid), and inside a component one layer per
    floor of a column that holds two. Returns a list of dicts {x0, y0, M, Z, LX, LY, ci}: ci[y, x] = the cell index or -1."""
    ix, iy, z = d["ix"], d["iy"], d["z"]
    cells = np.asarray(cells)
    comp_cells, lab, ncomp = components(d, None, sel=cells)
    grid = Grid(ix, iy, z)
    nbs = [grid.neighbor(comp_cells, dx, dy, STEP) for dx, dy in DIRS]
    order_c = np.argsort(lab, kind="stable")
    bounds = np.searchsorted(lab[order_c], np.arange(ncomp + 1))
    out = []

    for c in range(ncomp):
        sel = order_c[bounds[c]:bounds[c + 1]]
        cs = comp_cells[sel]
        key = (ix[cs].astype(np.int64) + 32768) * 65536 + (iy[cs].astype(np.int64) + 32768)
        order = np.lexsort((z[cs], key))
        skey = key[order]
        first = np.concatenate([[True], skey[1:] != skey[:-1]])
        start = np.maximum.accumulate(np.where(first, np.arange(len(skey)), 0))
        rank = np.empty(len(cs), np.int64)
        rank[order] = np.arange(len(skey)) - start
        layer_of = {}
        x0, y0 = int(ix[cs].min()), int(iy[cs].min())
        W, H = int(ix[cs].max()) - x0 + 1, int(iy[cs].max()) - y0 + 1

        for L in range(int(rank.max()) + 1):
            m = np.flatnonzero(rank == L)
            cc = cs[m]
            M = np.zeros((H, W), bool)
            Z = np.zeros((H, W))
            ci = np.full((H, W), -1, np.int64)
            yy, xx = iy[cc] - y0, ix[cc] - x0
            M[yy, xx] = True
            Z[yy, xx] = z[cc]
            ci[yy, xx] = cc
            LX = np.zeros((H, W), bool)
            LY = np.zeros((H, W), bool)

            for k, arr in ((0, LX), (2, LY)):
                nb = nbs[k][sel[m]]
                ok = ((d["dirs"][cc] & (1 << k)) != 0) & (nb >= 0)
                nbl = np.where(ok, nb, 0)
                ok &= np.where(ok, np.isin(nbl, cc), False)  # the target must be in this layer
                arr[yy[ok], xx[ok]] = True

            out.append({"x0": x0, "y0": y0, "M": M, "Z": Z, "LX": LX, "LY": LY, "ci": ci})

    return out


def largest_first_dump(d, cap=CAP, tol=PLANE_TOL, progress=None):
    """R2 on a whole dump: the kept cells, layer by layer. Returns {rects, owner (cell -> new rect id, 0 = none), short_hist, short_le2, ...}."""
    rid = d["rid"]
    keep = d["rects"]["keep"] == 1
    ok = rid > 0
    ok[ok] = keep[rid[ok] - 1]
    cells = np.flatnonzero(ok)
    owner = np.zeros(len(rid), np.int32)
    n = 0
    boxes = []

    for L in layers_of(d, cells):
        rects = largest_first(L["M"], L["Z"], L["LX"], L["LY"], cap, tol)

        for (x0, y0, x1, y1) in rects:
            n += 1
            ci = L["ci"][y0:y1 + 1, x0:x1 + 1].ravel()
            owner[ci[ci >= 0]] = n
            boxes.append((x0 + L["x0"], y0 + L["y0"], x1 + L["x0"], y1 + L["y0"]))

        if progress:
            progress(n)

    return _result(owner, boxes)


def _result(owner, boxes):
    b = np.array(boxes, int).reshape(-1, 4)
    w, h = b[:, 2] - b[:, 0] + 1, b[:, 3] - b[:, 1] + 1
    short = np.minimum(w, h)
    hist = np.bincount(np.minimum(short, 12), minlength=13)

    return {"rects": int(len(b)), "owner": owner, "boxes": b, "short_hist": {k: int(hist[k]) for k in range(1, 13) if hist[k]}, "short_1": int((short == 1).sum()), "short_le2": int((short <= 2).sum()),
            "short_min": int(short.min()) if len(b) else 0, "aspect_gt8": int((np.maximum(w, h) > 8 * short).sum()), "long_at_cap": int((np.maximum(w, h) >= CAP).sum())}


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# R3 prototype: cut and merge

def cut_and_merge(d, flat=2 * FLAT_TOL, cap=CAP, max_passes=80):
    """R3 prototype on the rects the generator keeps. Repeat: the pairs of touching coplanar areas (the floor of the union within `flat` u, i.e. a plane within 2 u), the longest shared edge first;
    for a pair, the part of each that faces the other is cut out; the two facing parts have then the same extent on one axis and become ONE area (the rule of Valve's nav_merge, SDK nav_area.cpp
    MergeEdit); what is left of each becomes its own area. A move is taken when (1) the count falls (nothing is left over), or (2) the count stays the same (one piece is left over) and the sum of
    the squares of the short sides rises (the strips get wider). Never over `cap` cells a side. NOT modelled: door frames (NO_MERGE), the links of the pieces, the attributes (stairs).
    Returns {rects, owner, boxes, moves, passes, ...}."""
    rects = d["rects"]
    rid = d["rid"]
    keep = rects["keep"] == 1
    ok = rid > 0
    ok[ok] = keep[rid[ok] - 1]
    cells = np.flatnonzero(ok)
    ix, iy, z = d["ix"], d["iy"], d["z"]
    grid = Grid(ix, iy, z)
    owner = np.zeros(len(rid), np.int64)
    owner[cells] = rid[cells]
    nb = {}

    for k, (dx, dy) in enumerate(DIRS[::2]):
        sel = cells[(d["dirs"][cells] & (1 << (2 * k))) != 0]
        nbc = grid.neighbor(sel, dx, dy, flat)
        m = nbc >= 0
        nb[k] = (sel[m], nbc[m])

    order = np.argsort(owner[cells], kind="stable")
    sorted_owner = owner[cells][order]
    ids = np.unique(sorted_owner)
    starts = np.searchsorted(sorted_owner, ids)
    ends = np.searchsorted(sorted_owner, ids, side="right")
    members = {int(i): cells[order[s:e]] for i, s, e in zip(ids, starts, ends)}
    box = {i: [int(ix[m].min()), int(iy[m].min()), int(ix[m].max()), int(iy[m].max())] for i, m in members.items()}
    nxt = int(ids.max()) + 1
    moves = {"merge": 0, "neutral": 0}

    def side(b):
        return min(b[2] - b[0] + 1, b[3] - b[1] + 1)

    passes = 0

    for passes in range(1, max_passes + 1):
        pairs = {}

        for k in (0, 1):
            a, b = nb[k]
            oa, ob = owner[a], owner[b]
            m = oa != ob
            key = oa[m] * (nxt + 1) + ob[m]
            uk, cnt = np.unique(key, return_counts=True)

            for kk, c in zip(uk, cnt):
                pairs[(int(kk // (nxt + 1)), int(kk % (nxt + 1)), k)] = int(c)

        todo = sorted(pairs.items(), key=lambda t: -t[1])
        touched = set()
        changed = False

        for (a, b, k), shared in todo:
            if a in touched or b in touched or a not in box or b not in box:
                continue

            ba, bb = box[a], box[b]

            # a is the first one along the contact axis: contact across x (k = 0): a left, b right; across y (k = 1): a below, b above
            if k == 0:
                if ba[2] + 1 != bb[0]:
                    continue

                lo, hi = max(ba[1], bb[1]), min(ba[3], bb[3])
                span = lambda bx: (bx[1], bx[3])
            else:
                if ba[3] + 1 != bb[1]:
                    continue

                lo, hi = max(ba[0], bb[0]), min(ba[2], bb[2])
                span = lambda bx: (bx[0], bx[2])

            if hi < lo:
                continue

            sa, sb = span(ba), span(bb)
            rem = (sa[0] < lo) + (sa[1] > hi) + (sb[0] < lo) + (sb[1] > hi)

            if rem > 1:
                continue

            # merged box
            if k == 0:
                mb = [ba[0], lo, bb[2], hi]
            else:
                mb = [lo, ba[1], hi, bb[3]]

            if mb[2] - mb[0] + 1 > cap or mb[3] - mb[1] + 1 > cap:
                continue

            pa_in = _inside(members[a], ix, iy, mb, k, 0, ba)
            pb_in = _inside(members[b], ix, iy, mb, k, 1, bb)
            union = np.concatenate([pa_in, pb_in])

            if z[union].max() - z[union].min() > flat:
                continue

            ra, rb = np.setdiff1d(members[a], pa_in, assume_unique=True), np.setdiff1d(members[b], pb_in, assume_unique=True)
            before = side(ba) ** 2 + side(bb) ** 2
            after = side(mb) ** 2

            for r in (ra, rb):
                if len(r):
                    after += side([int(ix[r].min()), int(iy[r].min()), int(ix[r].max()), int(iy[r].max())]) ** 2

            count_after = 1 + (len(ra) > 0) + (len(rb) > 0)

            if count_after == 2 and not after > before:
                continue

            # do it
            for old in (a, b):
                del members[old], box[old]

            def new(cl):
                nonlocal nxt
                nid = nxt
                nxt += 1
                members[nid] = cl
                owner[cl] = nid
                box[nid] = [int(ix[cl].min()), int(iy[cl].min()), int(ix[cl].max()), int(iy[cl].max())]
                touched.add(nid)

            new(union)

            for r in (ra, rb):
                if len(r):
                    new(r)

            touched.update((a, b))
            moves["merge" if count_after == 1 else "neutral"] += 1
            changed = True

        if not changed:
            break

    boxes = [box[i] for i in sorted(box)]
    res = _result(owner.astype(np.int32), boxes)
    res["moves"] = moves
    res["passes"] = passes
    # owner ids are not 1..n: renumber
    uniq, inv = np.unique(owner[cells], return_inverse=True)
    own = np.zeros(len(rid), np.int32)
    own[cells] = inv + 1
    res["owner"] = own

    return res


def _inside(cellsel, ix, iy, mb, k, which, own_box):
    """the cells of a rect (its box own_box) that lie in the merged box mb along the cut axis"""
    if k == 0:
        m = (iy[cellsel] >= mb[1]) & (iy[cellsel] <= mb[3])
    else:
        m = (ix[cellsel] >= mb[0]) & (ix[cellsel] <= mb[2])

    return cellsel[m]


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# R1 (d) proxy: the search cost on the rect graph

def rect_graph(d, owner=None):
    """the graph of the areas: nodes = owner ids (rect ids of the dump by default; 0 = no area); an edge a -> b when a cell of a has an accepted move to a cell of b.
    Returns {ids, centre (n, 3), adj: list of lists of (node, length)}; the centre of an area is the middle of its box at the mean floor, as the engine's GetCenter."""
    own = d["rid"].copy() if owner is None else owner
    rects = d["rects"]

    if owner is None:
        keep = rects["keep"] == 1
        bad = (own > 0)
        bad[bad] = ~keep[own[bad] - 1]
        own = np.where(bad, 0, own)

    cells = np.flatnonzero(own > 0)
    ids, inv = np.unique(own[cells], return_inverse=True)
    node = np.full(len(own), -1, np.int64)
    node[cells] = inv
    n = len(ids)
    cell = d["cell"]
    ix, iy, z = d["ix"], d["iy"], d["z"]
    mn_x = np.full(n, 1 << 30)
    mx_x = np.full(n, -(1 << 30))
    mn_y, mx_y = mn_x.copy(), mx_x.copy()
    np.minimum.at(mn_x, inv, ix[cells])
    np.maximum.at(mx_x, inv, ix[cells])
    np.minimum.at(mn_y, inv, iy[cells])
    np.maximum.at(mx_y, inv, iy[cells])
    zs = np.zeros(n)
    cnt = np.bincount(inv, minlength=n)
    np.add.at(zs, inv, z[cells])
    centre = np.c_[(mn_x + mx_x) / 2.0 * cell, (mn_y + mx_y) / 2.0 * cell, zs / np.maximum(cnt, 1)]
    grid = Grid(ix[cells], iy[cells], z[cells])
    edges = set()

    for k, (dx, dy) in enumerate(DIRS):
        sel = np.flatnonzero((d["dirs"][cells] & (1 << k)) != 0)
        nbl = grid.neighbor(sel, dx, dy, STEP)
        m = nbl >= 0
        a, b = inv[sel[m]], inv[nbl[m]]
        diff = a != b
        key = np.unique(a[diff] * n + b[diff])
        edges.update(key.tolist())

    adj = [[] for _ in range(n)]

    for e in edges:
        a, b = divmod(e, n)
        adj[a].append((b, float(np.linalg.norm(centre[a] - centre[b]))))

    return {"ids": ids, "node": node, "centre": centre, "adj": adj}


def search_cost(d, pairs, owner=None, graph=None):
    """A* over the area graph for each (start, goal): a cell index, or (ix, iy) (the first cell of that column). Cost of a step = the distance between the two area centres (the engine's
    ShortestPathCost); the heuristic is the straight distance from a centre to the goal's centre. Returns lists: found, expanded (nodes taken off the open list), crossed (areas on the path),
    length (sum of centre distances)."""
    g = graph or rect_graph(d, owner)
    grid = Grid(d["ix"], d["iy"], d["z"])
    res = {"found": [], "expanded": [], "crossed": [], "length": []}

    def cell_of(p):
        if isinstance(p, tuple):
            k = (p[0] + 32768) * 65536 + (p[1] + 32768)
            i = np.searchsorted(grid.skey, k)

            return int(grid.order[i]) if i < len(grid.skey) and grid.skey[i] == k else -1

        return int(p)

    for s, t in pairs:
        cs, ct = cell_of(s), cell_of(t)
        ns = g["node"][cs] if cs >= 0 else -1
        nt = g["node"][ct] if ct >= 0 else -1

        if ns < 0 or nt < 0:
            for k in res:
                res[k].append(0)

            continue

        centre = g["centre"]
        goal = centre[nt]
        best = {int(ns): 0.0}
        prev = {}
        heap = [(float(np.linalg.norm(centre[ns] - goal)), 0.0, int(ns))]
        closed = set()
        expanded = 0
        found = False

        while heap:
            _f, gc, u = heapq.heappop(heap)

            if u in closed:
                continue

            closed.add(u)
            expanded += 1

            if u == nt:
                found = True
                break

            for v, ln in g["adj"][u]:
                nc = gc + ln

                if v not in best or nc < best[v]:
                    best[v] = nc
                    prev[v] = u
                    heapq.heappush(heap, (nc + float(np.linalg.norm(centre[v] - goal)), nc, v))

        res["found"].append(1 if found else 0)
        res["expanded"].append(expanded)

        if found:
            path = [int(nt)]

            while path[-1] != int(ns):
                path.append(prev[path[-1]])

            res["crossed"].append(len(path))
            res["length"].append(best[int(nt)])
        else:
            res["crossed"].append(0)
            res["length"].append(0.0)

    return res


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# coverage and regions (R1 c)

def cover_by_nav(d, nav, zpad=40.0):
    """for each cell of the dump: is it on a floor that an area of the .nav `nav` (read_nav) also covers (its x, y inside the area's box, the floor within zpad u of the area's corners)?"""
    cell = d["cell"]
    ix, iy, z = d["ix"], d["iy"], d["z"]
    g = Grid(ix, iy, z)
    covered = np.zeros(len(ix), bool)

    for i in range(nav["n"]):
        x0, x1 = sorted((nav["x0"][i], nav["x1"][i]))
        y0, y1 = sorted((nav["y0"][i], nav["y1"][i]))
        ax0, ax1 = int(np.ceil(x0 / cell)), int(np.floor(x1 / cell))
        ay0, ay1 = int(np.ceil(y0 / cell)), int(np.floor(y1 / cell))

        if ax1 < ax0 or ay1 < ay0:
            continue

        xs, ys = np.meshgrid(np.arange(ax0, ax1 + 1), np.arange(ay0, ay1 + 1))
        k = ((xs.ravel() + 32768) * 65536 + (ys.ravel() + 32768)).astype(np.int64)
        lo, hi = np.searchsorted(g.skey, k, "left"), np.searchsorted(g.skey, k, "right")

        for off in range(int((hi - lo).max()) if len(k) else 0):
            pos = lo + off
            ok = pos < hi
            c = g.order[np.minimum(pos, len(g.order) - 1)]
            m = ok & (z[c] >= nav["zmin"][i] - zpad) & (z[c] <= nav["zmax"][i] + zpad)
            covered[c[m]] = True

    return covered


def shape_table(d, owner, region, names):
    """one row per region (a cell array of region numbers, -1 = not in the mesh; an area belongs to the region most of its cells are in): areas, cells, m2, areas per 1000 m2, 1-cell and <= 2-cell
    short sides, aspect over 8, and the share of the floor (cells) lying in areas whose short side is <= 2 cells. `owner`: cell -> area id (0 = none)."""
    own = np.where(region >= 0, owner, 0)
    c = np.flatnonzero(own > 0)
    n = int(own.max()) + 1
    big = 1 << 30
    mnx, mxx, mny, mxy = np.full(n, big), np.full(n, -big), np.full(n, big), np.full(n, -big)
    np.minimum.at(mnx, own[c], d["ix"][c])
    np.maximum.at(mxx, own[c], d["ix"][c])
    np.minimum.at(mny, own[c], d["iy"][c])
    np.maximum.at(mxy, own[c], d["iy"][c])
    w, h = mxx - mnx + 1, mxy - mny + 1
    short, long_ = np.minimum(w, h), np.maximum(w, h)
    cnt = np.bincount(own[c], minlength=n)
    nreg = len(names)
    rc = np.zeros((n, nreg), np.int64)

    for r in range(nreg):
        m = c[region[c] == r]
        rc[:, r] = np.bincount(own[m], minlength=n)

    best = rc.argmax(1)
    sq = d["cell"] ** 2 / 1550.0031   # m2 per cell
    rows = {}

    for r in list(range(nreg)) + [-1]:
        sel = (cnt > 0) if r == -1 else ((cnt > 0) & (best == r))
        cells = int(cnt[sel].sum())
        a = int(sel.sum())
        rows["all" if r == -1 else names[r]] = {"areas": a, "cells": cells, "m2": round(cells * sq, 1), "per1000m2": round(a / max(cells * sq / 1000.0, 1e-9), 1),
                                                "short_1": int((short[sel] == 1).sum()), "short_le2": int((short[sel] <= 2).sum()), "aspect_gt8": int((long_[sel] > 8 * short[sel]).sum()),
                                                "floor_in_short_le2": round(float(cnt[sel & (short <= 2)].sum() / max(cells, 1)), 4), "median_short": float(np.median(short[sel])) if a else 0.0}

    return rows


# ---------------------------------------------------------------------------------------------------------------------------------------------------------------
# R4: virtual blocks (a sidecar grouping of strips; the mesh itself is not changed)

def virtual_blocks(d, max_dz=2.0):
    """union-find over the kept areas: two areas touch along a full side of BOTH (equal extent on the shared axis, side by side) and their mean floors differ by at most max_dz u.
    Returns {areas, blocks, largest, singletons, members: list of block sizes}. Door frames, attributes and links are not modelled (the dump does not hold them)."""
    r = d["rects"]
    keep = np.flatnonzero(r["keep"] == 1)
    n = len(keep)
    idx = {int(k): i for i, k in enumerate(keep)}
    rid = d["rid"]
    ok = rid > 0
    ok[ok] = r["keep"][rid[ok] - 1] == 1
    zsum = np.bincount(rid[ok], weights=d["z"][ok], minlength=len(r) + 1)
    cnt = np.bincount(rid[ok], minlength=len(r) + 1)
    zm = zsum / np.maximum(cnt, 1)
    parent = list(range(n))

    def find(a):
        while parent[a] != a:
            parent[a] = parent[parent[a]]
            a = parent[a]

        return a

    # a side is (axis, fixed extents, the coordinate just past the edge): the area at the other side must start exactly there
    top, right = {}, {}

    for k in keep:
        x0, y0, x1, y1 = int(r["x0"][k]), int(r["y0"][k]), int(r["x1"][k]), int(r["y1"][k])
        top.setdefault((x0, x1, y0), []).append(int(k))      # looked up by the area below it: (x0, x1, y1 + 1)
        right.setdefault((y0, y1, x0), []).append(int(k))

    for k in keep:
        x0, y0, x1, y1 = int(r["x0"][k]), int(r["y0"][k]), int(r["x1"][k]), int(r["y1"][k])

        for key, table in (((x0, x1, y1 + 1), top), ((y0, y1, x1 + 1), right)):
            for o in table.get(key, ()):
                if abs(zm[k + 1] - zm[o + 1]) <= max_dz:   # zm is indexed by area id = rect index + 1
                    a, b = find(idx[int(k)]), find(idx[o])

                    if a != b:
                        parent[a] = b

    roots = np.array([find(i) for i in range(n)])
    sizes = np.bincount(np.unique(roots, return_inverse=True)[1]) if n else np.array([], int)

    return {"areas": int(n), "blocks": int(len(sizes)), "largest": int(sizes.max()) if n else 0, "singletons": int((sizes == 1).sum()), "members": sorted(sizes.tolist(), reverse=True)[:20]}
