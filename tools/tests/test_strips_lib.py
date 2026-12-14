"""Tests of tools/strips_lib.py (NAVSOTA1 R1, measuring tools; no game needed).
Run: python -I tools/tests/test_strips_lib.py
What is checked: the exact minimum rectangle partition against a brute force on random tiny masks; the largest-first and cut-and-merge prototypes keep every
cell covered exactly once; the strip census counts what a hand-made floor says; the readers of the cell dump and of a .nav file; the A* proxy."""
import os
import random
import struct
import sys
import unittest

import numpy as np

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
import strips_lib as S  # noqa: E402
import strips_census as C  # noqa: E402


def brute_min_partition(mask):
    """exact minimum number of rectangles covering the True cells exactly once (recursion on the first free cell; tiny masks only)"""
    h, w = len(mask), len(mask[0])
    memo = {}

    def solve(free):
        if not free:
            return 0
        if free in memo:
            return memo[free]
        y, x = min(free)
        best = 10 ** 9
        for ww in range(1, w - x + 1):
            if (y, x + ww - 1) not in free:
                break
            for hh in range(1, h - y + 1):
                cells = [(y + dy, x + dx) for dy in range(hh) for dx in range(ww)]
                if all(c in free for c in cells):
                    best = min(best, 1 + solve(free - frozenset(cells)))
                else:
                    break
        memo[free] = best
        return best

    return solve(frozenset((y, x) for y in range(h) for x in range(w) if mask[y][x]))


def dump_of(cells, rects, cell=13):
    """a synthetic dump dict (what read_dump returns): cells = [(ix, iy, z, dirs, rid)], rects = [(x0, y0, x1, y1, z, gx, gy, keep)]"""
    c = np.array(cells, dtype=[("ix", "i4"), ("iy", "i4"), ("z", "f4"), ("dirs", "u1"), ("rid", "i4")])
    r = np.array(rects, dtype=[("x0", "i4"), ("y0", "i4"), ("x1", "i4"), ("y1", "i4"), ("z", "f4"), ("gx", "f4"), ("gy", "f4"), ("keep", "u1")])
    return S.make_dump(cell, c, r)


def floor_dump(W, H, rect_list, z=0.0, bad=()):
    """a flat W x H floor (every cell linked in all four directions) cut into rect_list = [(x0, y0, x1, y1)] (cell indices); `bad` = cells left out"""
    cells = []
    rid = {}
    for k, (x0, y0, x1, y1) in enumerate(rect_list):
        for x in range(x0, x1 + 1):
            for y in range(y0, y1 + 1):
                rid[(x, y)] = k + 1
    for x in range(W):
        for y in range(H):
            if (x, y) in bad:
                continue
            d = 0
            for bit, (dx, dy) in zip((1, 2, 4, 8), ((1, 0), (-1, 0), (0, 1), (0, -1))):
                nx, ny = x + dx, y + dy
                if 0 <= nx < W and 0 <= ny < H and (nx, ny) not in bad:
                    d |= bit
            cells.append((x, y, z, d, rid[(x, y)]))
    rects = [(a, b, c, d, z, 0.0, 0.0, 1) for (a, b, c, d) in rect_list]
    return dump_of(cells, rects)


class MinPartition(unittest.TestCase):
    def test_single_rectangle(self):
        self.assertEqual(S.min_rect_partition(np.ones((3, 5), bool))["min"], 1)

    def test_l_shape(self):
        m = np.ones((4, 4), bool)
        m[2:, 2:] = False
        self.assertEqual(S.min_rect_partition(m)["min"], 2)

    def test_plus_shape(self):
        m = np.zeros((5, 5), bool)
        m[2, :] = True
        m[:, 2] = True
        self.assertEqual(S.min_rect_partition(m)["min"], 3)

    def test_ring_with_a_hole(self):
        m = np.ones((5, 5), bool)
        m[2, 2] = False
        self.assertEqual(S.min_rect_partition(m)["min"], 4)

    def test_random_masks_against_brute_force(self):
        rnd = random.Random(7)
        checked = 0
        for _ in range(250):
            h, w = rnd.randint(1, 5), rnd.randint(1, 5)
            m = [[rnd.random() < 0.7 for _ in range(w)] for _ in range(h)]
            if not any(any(r) for r in m):
                continue
            got = S.min_rect_partition(np.array(m, bool))["min"]
            self.assertEqual(got, brute_min_partition(m), msg="mask %r" % (m,))
            checked += 1
        self.assertGreater(checked, 150)


class LargestFirst(unittest.TestCase):
    def check_cover(self, mask, rects):
        cover = np.zeros(mask.shape, int)
        for x0, y0, x1, y1 in rects:
            cover[y0:y1 + 1, x0:x1 + 1] += 1
        self.assertTrue((cover == mask.astype(int)).all(), "every free cell covered exactly once")

    def test_open_floor_is_one_block(self):
        m = np.ones((10, 30), bool)
        z = np.zeros(m.shape)
        r = S.largest_first(m, z, np.ones(m.shape, bool), np.ones(m.shape, bool), cap=96, tol=5.0)
        self.assertEqual(len(r), 1)
        self.check_cover(m, r)

    def test_cap_splits_a_long_floor(self):
        m = np.ones((4, 200), bool)
        r = S.largest_first(m, np.zeros(m.shape), np.ones(m.shape, bool), np.ones(m.shape, bool), cap=96, tol=5.0)
        self.assertEqual(len(r), 3)  # 96 + 96 + 8
        self.check_cover(m, r)

    def test_l_shape_is_two_blocks(self):
        m = np.ones((12, 12), bool)
        m[6:, 6:] = False
        r = S.largest_first(m, np.zeros(m.shape), np.ones(m.shape, bool), np.ones(m.shape, bool), cap=96, tol=5.0)
        self.assertEqual(len(r), 2)
        self.check_cover(m, r)

    def test_a_step_cuts_the_block(self):
        m = np.ones((6, 20), bool)
        z = np.zeros(m.shape)
        z[:, 10:] = 12.0  # a 12 u step: no plane within 5 u spans both halves
        r = S.largest_first(m, z, np.ones(m.shape, bool), np.ones(m.shape, bool), cap=96, tol=5.0)
        self.assertEqual(len(r), 2)
        self.check_cover(m, r)

    def test_a_missing_link_cuts_the_block(self):
        m = np.ones((6, 20), bool)
        lx = np.ones(m.shape, bool)
        lx[:, 9] = False  # no walk from column 9 to 10
        r = S.largest_first(m, np.zeros(m.shape), lx, np.ones(m.shape, bool), cap=96, tol=5.0)
        self.assertEqual(len(r), 2)
        self.check_cover(m, r)

    def test_random_masks_cover_exactly_once(self):
        rnd = np.random.RandomState(3)
        for _ in range(30):
            m = rnd.rand(15, 18) < 0.8
            z = rnd.rand(15, 18) * 3
            r = S.largest_first(m, z, np.ones(m.shape, bool), np.ones(m.shape, bool), cap=96, tol=5.0)
            self.check_cover(m, r)


def exact_largest_first(mask, cap=96):
    """the exact 'largest free rectangle first': list every maximal rectangle again after EACH stamp (slow, tiny masks only)"""
    m = np.array(mask, bool)
    out = []
    ones = np.ones(m.shape, bool)
    while m.any():
        cands = S._candidates(m, ones, ones, cap)
        cands.sort(key=lambda t: (-t[0], t[1], t[3], t[2]))
        _a, _sq, x0, y0, x1, y1 = cands[0]
        m[y0:y1 + 1, x0:x1 + 1] = False
        out.append((x0, y0, x1, y1))
    return out


class RoundsVsExact(unittest.TestCase):
    def test_the_rounds_give_about_the_same_count_as_the_exact_greedy(self):
        rnd = np.random.RandomState(11)
        tot_r = tot_e = worst = 0
        for _ in range(40):
            m = rnd.rand(14, 16) < 0.85
            ones = np.ones(m.shape, bool)
            r = len(S.largest_first(m, np.zeros(m.shape), ones, ones, cap=96, tol=5.0))
            e = len(exact_largest_first(m))
            tot_r += r
            tot_e += e
            worst = max(worst, abs(r - e))
        self.assertLess(abs(tot_r - tot_e) / tot_e, 0.05, "rounds %d vs exact %d" % (tot_r, tot_e))
        self.assertLessEqual(worst, 3)

    def test_identical_on_a_floor_without_holes(self):
        m = np.ones((9, 25), bool)
        ones = np.ones(m.shape, bool)
        self.assertEqual(len(S.largest_first(m, np.zeros(m.shape), ones, ones, cap=96, tol=5.0)), len(exact_largest_first(m)))


class Census(unittest.TestCase):
    def test_counts_of_a_strip_floor(self):
        # 12 x 6 floor: three 12 x 1 strips (rows 0..2) and one 12 x 3 block (rows 3..5)
        d = floor_dump(12, 6, [(0, 0, 11, 0), (0, 1, 11, 1), (0, 2, 11, 2), (0, 3, 11, 5)])
        c = S.census(d)
        self.assertEqual(c["rects"], 4)
        self.assertEqual(c["short_1"], 3)
        self.assertEqual(c["short_le2"], 3)
        self.assertEqual(c["short_hist"][1], 3)
        self.assertEqual(c["short_hist"][3], 1)

    def test_a_stack_of_parallel_strips_is_one_group(self):
        d = floor_dump(12, 6, [(0, 0, 11, 0), (0, 1, 11, 1), (0, 2, 11, 2), (0, 3, 11, 5)])
        c = S.census(d)
        self.assertEqual(c["groups"]["thin"]["groups"], 1)
        self.assertEqual(c["groups"]["thin"]["areas"], 3)
        self.assertEqual(c["groups"]["thin"]["largest"], 3)

    def test_two_strips_are_not_a_group_of_three(self):
        d = floor_dump(12, 5, [(0, 0, 11, 0), (0, 1, 11, 1), (0, 2, 11, 4)])
        c = S.census(d)
        self.assertEqual(c["groups"]["thin"]["groups"], 0)

    def test_border_of_a_group_open_floor_only(self):
        # the group touches only the big block and the map's edge (no cell there: void)
        d = floor_dump(12, 6, [(0, 0, 11, 0), (0, 1, 11, 1), (0, 2, 11, 2), (0, 3, 11, 5)])
        c = S.census(d)
        g = c["groups"]["thin"]
        self.assertEqual(g["border_void"], 1)  # the edge of the floor
        self.assertEqual(g["border_curb"], 0)
        self.assertEqual(g["border_open"], 1)  # the block above them

    def test_a_curb_next_to_the_group(self):
        d = floor_dump(12, 6, [(0, 0, 11, 0), (0, 1, 11, 1), (0, 2, 11, 2), (0, 3, 11, 5)])
        z = d["z"].copy()
        z[(d["iy"] >= 3)] = 9.0  # a 9 u curb between the strips and the block
        d = S.make_dump(d["cell"], {k: (z if k == "z" else d[k]) for k in ("ix", "iy", "z", "dirs", "rid")}, d["rects"])
        c = S.census(d)
        self.assertEqual(c["groups"]["thin"]["border_curb"], 1)

    def test_dropped_rects_are_ignored(self):
        d = floor_dump(8, 3, [(0, 0, 7, 0), (0, 1, 7, 1), (0, 2, 7, 2)])
        d["rects"]["keep"][2] = 0
        c = S.census(d)
        self.assertEqual(c["rects"], 2)


class CutAndMerge(unittest.TestCase):
    def test_equal_extent_strips_merge(self):
        d = floor_dump(10, 4, [(0, 0, 9, 0), (0, 1, 9, 1), (0, 2, 9, 2), (0, 3, 9, 3)])
        r = S.cut_and_merge(d)
        self.assertEqual(r["rects"], 1)

    def test_count_never_rises_and_cells_stay_covered(self):
        rnd = random.Random(5)
        for _ in range(8):
            rects = []
            y = 0
            while y < 8:
                h = rnd.randint(1, 2)
                x = 0
                while x < 14:
                    w = rnd.randint(2, 7)
                    rects.append((x, y, min(x + w - 1, 13), min(y + h - 1, 7)))
                    x += w
                y += h
            d = floor_dump(14, 8, rects)
            r = S.cut_and_merge(d)
            self.assertLessEqual(r["rects"], len(rects))
            owner = r["owner"]
            self.assertTrue((owner > 0).all())
            self.assertEqual(len(np.unique(owner)), r["rects"])

    def test_a_step_blocks_the_merge(self):
        d = floor_dump(10, 2, [(0, 0, 9, 0), (0, 1, 9, 1)])
        z = d["z"].copy()
        z[d["iy"] == 1] = 6.0
        d = S.make_dump(d["cell"], {k: (z if k == "z" else d[k]) for k in ("ix", "iy", "z", "dirs", "rid")}, d["rects"])
        self.assertEqual(S.cut_and_merge(d)["rects"], 2)

    def test_end_aligned_pair_does_not_increase_count(self):
        # a 6-long strip beside a 10-long strip: cutting the long one gives 2 areas again, with the shorter strip made wider
        d = floor_dump(10, 2, [(0, 0, 9, 0), (0, 1, 5, 1), (6, 1, 9, 1)])
        r = S.cut_and_merge(d)
        self.assertLessEqual(r["rects"], 3)


class Readers(unittest.TestCase):
    def test_read_dump_roundtrip(self):
        b = b"GSTR" + struct.pack("<5i", 1, 13, 2, 1, 0)
        b += struct.pack("<hhfBi", 3, -4, 12.5, 15, 1) + struct.pack("<hhfBi", 4, -4, 12.5, 15, 1)
        b += struct.pack("<hhhhfffB", 3, -4, 4, -4, 12.5, 0.0, 0.25, 1)
        d = S.read_dump(b)
        self.assertEqual(d["cell"], 13)
        self.assertEqual(list(d["ix"]), [3, 4])
        self.assertEqual(list(d["iy"]), [-4, -4])
        self.assertAlmostEqual(float(d["z"][0]), 12.5)
        self.assertEqual(list(d["rid"]), [1, 1])
        self.assertEqual(int(d["rects"]["x1"][0]), 4)
        self.assertAlmostEqual(float(d["rects"]["gy"][0]), 0.25, places=5)

    def test_read_dump_refuses_a_foreign_file(self):
        with self.assertRaises(ValueError):
            S.read_dump(b"NOPE" + b"\0" * 40)

    def test_read_nav_v16(self):
        def area(aid, x0, y0, x1, y1, z):
            b = struct.pack("<II", aid, 0) + struct.pack("<6f", x0, y0, z, x1, y1, z) + struct.pack("<2f", z, z)
            b += struct.pack("<4I", 0, 0, 0, 0)  # no connection
            b += struct.pack("<B", 0)  # hiding spots
            b += struct.pack("<I", 0)  # encounter paths
            b += struct.pack("<H", 0)  # place id
            b += struct.pack("<2I", 0, 0)  # ladders
            b += struct.pack("<2f", 0, 0) + struct.pack("<4f", 0, 0, 0, 0)  # occupy times, light
            b += struct.pack("<I", 0) + struct.pack("<I", 0)  # visible areas, inherit
            return b

        b = struct.pack("<IIII", 0xFEEDFACE, 16, 0, 1234) + struct.pack("<B", 1) + struct.pack("<H", 0) + struct.pack("<B", 0) + struct.pack("<I", 2)
        b += area(1, 0, 0, 100, 50, 10) + area(2, 100, 0, 150, 50, 12) + struct.pack("<I", 0)
        nav = S.read_nav(b)
        self.assertEqual(nav["n"], 2)
        self.assertEqual(float(nav["x1"][1]), 150.0)
        self.assertAlmostEqual(float(nav["surface"]), 100 * 50 + 50 * 50)


class Tables(unittest.TestCase):
    def test_shape_table_counts_areas_by_region(self):
        # a 10 x 4 floor: three 1-cell-wide strips (region 0) and one 10 x 1 ... split by region of the cell
        d = floor_dump(10, 4, [(0, 0, 9, 0), (0, 1, 9, 1), (0, 2, 9, 3)])
        owner = d["rid"].copy()
        region = np.where(d["iy"] <= 1, 0, 1)
        t = S.shape_table(d, owner, region, ["a", "b"])
        self.assertEqual(t["a"]["areas"], 2)
        self.assertEqual(t["a"]["short_1"], 2)
        self.assertEqual(t["b"]["areas"], 1)
        self.assertEqual(t["b"]["short_le2"], 1)  # 10 x 2
        self.assertEqual(t["all"]["areas"], 3)
        self.assertAlmostEqual(t["all"]["floor_in_short_le2"], 1.0)
        self.assertAlmostEqual(t["a"]["m2"], 20 * 169 / 1550.0031, places=0)

    def test_cells_from_positions_takes_the_nearest_floor(self):
        cells = [(2, 3, 0.0, 15, 1), (2, 3, 320.0, 15, 1)]
        d = dump_of(cells, [(2, 3, 2, 3, 0.0, 0.0, 0.0, 1)])
        got = C.cells_from_positions(d, [(26.0, 39.0, 300.0), (26.0, 39.0, 5.0), (400.0, 400.0, 0.0)])
        self.assertEqual(got, [1, 0, -1])

    def test_cover_by_nav_marks_cells_under_an_area_at_the_same_height(self):
        cells = [(0, 0, 10.0, 15, 1), (1, 0, 10.0, 15, 1), (1, 0, 330.0, 15, 1), (5, 5, 10.0, 15, 1)]
        d = dump_of(cells, [(0, 0, 5, 5, 10.0, 0.0, 0.0, 1)])
        nav = {"n": 1, "x0": np.array([0.0]), "y0": np.array([0.0]), "x1": np.array([30.0]), "y1": np.array([20.0]), "zmin": np.array([10.0]), "zmax": np.array([12.0])}
        self.assertEqual(list(S.cover_by_nav(d, nav)), [True, True, False, False])


class VirtualBlocks(unittest.TestCase):
    def test_equal_width_strips_form_one_block(self):
        d = floor_dump(10, 6, [(0, y, 9, y) for y in range(6)])
        b = S.virtual_blocks(d)
        self.assertEqual(b["areas"], 6)
        self.assertEqual(b["blocks"], 1)
        self.assertEqual(b["largest"], 6)

    def test_different_widths_do_not_join(self):
        d = floor_dump(10, 2, [(0, 0, 9, 0), (0, 1, 4, 1), (5, 1, 9, 1)])
        b = S.virtual_blocks(d)
        self.assertEqual(b["blocks"], 2)  # the long strip has no neighbour of the same extent; the two halves above it share a full side

    def test_a_step_keeps_them_apart(self):
        cells = [(x, y, 0.0 if y == 0 else 8.0, 15, y + 1) for x in range(6) for y in range(2)]
        d = dump_of(cells, [(0, 0, 5, 0, 0.0, 0, 0, 1), (0, 1, 5, 1, 8.0, 0, 0, 1)])
        self.assertEqual(S.virtual_blocks(d, max_dz=2.0)["blocks"], 2)
        self.assertEqual(S.virtual_blocks(d, max_dz=10.0)["blocks"], 1)

    def test_dropped_rects_are_ignored(self):
        d = floor_dump(10, 3, [(0, 0, 9, 0), (0, 1, 9, 1), (0, 2, 9, 2)])
        d["rects"]["keep"][1] = 0
        d["rid"][d["rid"] == 2] = 0
        b = S.virtual_blocks(d)
        self.assertEqual((b["areas"], b["blocks"]), (2, 2))


class AStar(unittest.TestCase):
    def test_a_strip_floor_costs_more_nodes_than_a_block_floor(self):
        strips = floor_dump(40, 12, [(0, y, 39, y) for y in range(12)])
        block = floor_dump(40, 12, [(0, 0, 39, 11)])
        pairs = [((0, 0), (39, 11))]
        a = S.search_cost(strips, pairs)
        b = S.search_cost(block, pairs)
        self.assertGreater(a["expanded"][0], b["expanded"][0])
        self.assertEqual(b["crossed"][0], 1)
        self.assertEqual(a["crossed"][0], 12)

    def test_no_path(self):
        d = floor_dump(10, 3, [(0, 0, 3, 2), (6, 0, 9, 2)], bad=[(4, y) for y in range(3)] + [(5, y) for y in range(3)])
        r = S.search_cost(d, [((0, 0), (9, 0))])
        self.assertEqual(r["found"][0], 0)


if __name__ == "__main__":
    unittest.main()
