"""Tests of tools/delta.py (A4 M2): the exit code means one thing only. 0 = no regression, 1 = a real regression (a class whose RATE per 1000
areas went up AND that has new spots), 2 = the tool could not run (missing file, bad JSON). Run: python -I tools/tests/test_delta.py"""
import json
import os
import subprocess
import sys
import tempfile
import unittest

DELTA = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "delta.py")


def mesh(areas, counts, lists):
    return {"areas": areas, "counts": counts, "lists": lists, "links": areas * 3}


def run(a, b, *extra):
    with tempfile.TemporaryDirectory() as d:
        paths = []
        for name, data in (("a.json", a), ("b.json", b)):
            p = os.path.join(d, name)
            if isinstance(data, str):
                with open(p, "w", encoding="utf-8", newline="") as f:
                    f.write(data)
            elif data is not None:
                with open(p, "w", encoding="utf-8", newline="") as f:
                    json.dump(data, f)
            paths.append(p)
        r = subprocess.run([sys.executable, "-I", DELTA, paths[0], paths[1], *extra], capture_output=True, text=True)
        return r.returncode, r.stdout, r.stderr


class DeltaExitCodes(unittest.TestCase):
    def test_missing_file_is_not_a_regression(self):
        code, _, err = run(None, mesh(10, {}, {}))
        self.assertEqual(code, 2, err)

    def test_bad_json_is_not_a_regression(self):
        code, _, err = run("{not json", mesh(10, {}, {}))
        self.assertEqual(code, 2, err)

    def test_bigger_mesh_with_the_same_rate_is_not_a_regression(self):
        # 100 areas with 5 slivers against 200 areas with 10 slivers: the same rate (50 per 1000), new spots because the mesh is bigger
        a = mesh(100, {"sliver": 5}, {"sliver": [[i, [i * 100, 0, 0]] for i in range(5)]})
        b = mesh(200, {"sliver": 10}, {"sliver": [[i, [i * 100 + 9000, 0, 0]] for i in range(10)]})
        code, out, err = run(a, b)
        self.assertEqual(code, 0, out + err)

    def test_a_higher_rate_with_new_spots_is_a_regression(self):
        a = mesh(100, {"sliver": 5}, {"sliver": [[i, [i * 100, 0, 0]] for i in range(5)]})
        b = mesh(100, {"sliver": 12}, {"sliver": [[i, [i * 100 + 9000, 0, 0]] for i in range(12)]})
        code, out, err = run(a, b)
        self.assertEqual(code, 1, out + err)
        self.assertIn("REGRESSIONS", out)

    def test_a_spot_that_moves_one_unit_across_a_grid_boundary_is_the_same_spot(self):
        # 24.9 and 25.1 round to different cells of a 50 u grid: the same offending spot must stay, not be counted fixed AND new
        a = mesh(100, {"sliver": 1}, {"sliver": [[1, [24.9, 0, 0]]]})
        b = mesh(100, {"sliver": 2}, {"sliver": [[1, [25.1, 0, 0]], [2, [5000, 0, 0]]]})
        code, out, err = run(a, b)
        row = [line for line in out.splitlines() if line.strip().startswith("sliver")][0].split()
        # columns: class A B change A/1000 B/1000 fixed new stay
        self.assertEqual(row[-3:], ["0", "1", "1"], out)
        self.assertEqual(code, 1, out + err)  # the second sliver is new and the rate went up


if __name__ == "__main__":
    unittest.main()
