"""Tests of tools/make_release.py (NAVRELEASE1): the package of the public release holds the files of the release list and what they include, no menu, no window, no comparison,
no job, no test; the release list is its navmeshng/files.lua; the manifest and the .nav files of --navs are in; the README, the addon.json and the sizes are there.
Runs on the real repository and on made-up folders in a temporary directory (stdlib, no game, nothing of the owner's game folder). Run: python -I tools/tests/test_make_release.py"""
import contextlib
import importlib.util
import io
import json
import os
import re
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("make_release", os.path.join(HERE, "..", "make_release.py"))
MR = importlib.util.module_from_spec(spec)
spec.loader.exec_module(MR)


def rd(path, mode="rb"):
    with open(path, mode) as f:
        return f.read()


def tree(root):
    got = {}
    for d, _, fs in os.walk(root):
        for f in fs:
            p = os.path.join(d, f)
            got[os.path.relpath(p, root).replace(os.sep, "/")] = p
    return got


class Release(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.mkdtemp(prefix="make_release_")
        cls.navs = os.path.join(cls.tmp, "navs")
        os.makedirs(cls.navs)
        with open(os.path.join(cls.navs, "gm_a.nav"), "wb") as f:
            f.write(b"\xef\xfe\xed\xfe" + bytes(range(256)))
        with open(os.path.join(cls.navs, "gm_b.nav"), "wb") as f:
            f.write(b"b" * 1000)
        with open(os.path.join(cls.navs, "readme.txt"), "w") as f:
            f.write("not a nav")
        cls.out = os.path.join(cls.tmp, "out")
        cls.buf = io.StringIO()
        with contextlib.redirect_stdout(cls.buf):
            MR.main(["--out", cls.out, "--navs", cls.navs, "--name", "NavMeshNG test"])
        cls.files = tree(cls.out)

    def test_the_list_files_are_there_and_nothing_forbidden(self):
        paths, notes, files, lists = MR.release_files(MR.REPO)
        for rel in paths:
            self.assertIn(rel[len("nav/"):], self.files, rel)
        for rel in self.files:
            for bad in MR.FORBIDDEN:
                self.assertNotIn(bad, "/" + rel, "%s is in the package but is forbidden (%s)" % (rel, bad))
        for kind in ("core", "shared", "client", "server"):
            self.assertTrue(lists[kind], kind)
        self.assertIn("navmeshng/sv_navboot.lua", lists["server"])
        self.assertEqual(lists["server"][-1], "navmeshng/sv_navboot.lua", "the boot flow loads last: it wraps the commands of the files before it")

    def test_includes_of_the_files_are_followed(self):
        # the generator includes its helper files itself: they must be in the package
        for rel in ("lua/navmeshng/navgen/sv_navgen.lua", "lua/navmeshng/navgen/sv_navgen_attrs.lua", "lua/navmeshng/navgen/sv_navgen_quality.lua", "lua/navmeshng/navgen/sv_navgen_largest.lua", "lua/navmeshng/navgen/sv_navlint.lua"):
            self.assertIn(rel, self.files)

    def test_every_include_of_a_shipped_file_resolves_inside_the_package(self):
        for rel, path in self.files.items():
            if not rel.endswith(".lua"):
                continue
            text = rd(path).decode("utf8", "replace")
            for inc in MR.INCLUDE.findall(text):
                if os.path.isfile(os.path.join(MR.REPO, "nav", "lua", *inc.split("/"))):
                    self.assertIn("lua/" + inc, self.files, "%s includes %s" % (rel, inc))

    def test_every_require_of_a_shipped_file_is_a_release_helper(self):
        _, _, files, _ = MR.release_files(MR.REPO)
        ok_global = {"NavRepair"}  # NavRepair is made by sv_navrepair.lua (shipped)
        for rel, path in self.files.items():
            if rel.endswith(".lua"):
                for name in re.findall(r'Require\("(\w+)"\)', rd(path).decode("utf8", "replace")):
                    self.assertTrue(name in files or name in ok_global, "%s asks for %s" % (rel, name))

    def test_the_release_list_is_the_package_files_lua(self):
        src = rd(os.path.join(MR.REPO, "nav", "lua", "navmeshng", "files_release.lua"))
        self.assertEqual(rd(self.files["lua/navmeshng/files.lua"]), src)
        self.assertNotIn("lua/navmeshng/files_release.lua", self.files)

    def test_the_manifest_the_autorun_and_the_navs(self):
        self.assertIn("lua/navmeshng_navshipped/manifest.lua", self.files)
        self.assertIn("lua/autorun/navmeshng_init.lua", self.files)
        self.assertEqual(rd(self.files["maps/gm_b.nav"]), b"b" * 1000)
        self.assertIn("maps/gm_a.nav", self.files)
        self.assertNotIn("maps/readme.txt", self.files)

    def test_addon_json_and_readme(self):
        j = json.loads(rd(self.files["addon.json"]).decode("utf8"))
        self.assertEqual(j["title"], "NavMeshNG test")
        self.assertIn("*.txt", j["ignore"])
        text = rd(self.files["README.txt"]).decode("utf8")
        for needle in ("gm_a", "gm_b", "garrysmod/maps/<map>.nav", "garrysmod/addons/", "ours_shipped", "foreign", "stale_map", "none", "navmeshng_navboot", "server console", "navmeshng_navbackup", "does not matter"):
            self.assertIn(needle, text)
        self.assertIn("navmeshng/sv_navboot.lua", text)

    def test_the_report_prints_the_total_and_every_file(self):
        out = self.buf.getvalue()
        self.assertRegex(out, r"total: .* in \d+ files \(lua .*, nav .* in 2 meshes\)")
        self.assertIn("lua/navmeshng/navgen/sv_navgen.lua", out)
        self.assertIn("maps/gm_a.nav", out)
        biggest = [l for l in out.split("\n") if l.strip() and not l.startswith(("note", "total"))][0]
        self.assertIn("sv_navgen", biggest)  # sorted by size, the generator first

    def test_a_forbidden_file_in_the_list_stops_the_build(self):
        repo = os.path.join(self.tmp, "repo")
        for rel in ("lua/navmeshng/files_release.lua", "lua/autorun/navmeshng_init.lua", "lua/navmeshng_navshipped/manifest.lua", "lua/navmeshng/core.lua", "lua/navmeshng/cl_menu.lua"):
            p = os.path.join(repo, *rel.split("/"))
            os.makedirs(os.path.dirname(p), exist_ok=True)
        real = rd(os.path.join(MR.REPO, "nav", "lua", "navmeshng", "files_release.lua")).decode("utf8")
        bad = real.replace('"navmeshng/bridge.lua",', '"navmeshng/cl_menu.lua",')
        with open(os.path.join(repo, "nav", "lua", "navmeshng", "files_release.lua"), "w", encoding="utf8", newline="\r\n") as f:
            f.write(bad)  # CRLF on purpose: a checkout with autocrlf
        for rel in ("lua/autorun/navmeshng_init.lua", "lua/navmeshng_navshipped/manifest.lua", "lua/navmeshng/core.lua", "lua/navmeshng/cl_menu.lua"):
            with open(os.path.join(repo, *rel.split("/")), "w") as f:
                f.write("-- x\n")
        with self.assertRaises(SystemExit) as cm:
            MR.release_files(repo)
        self.assertIn("forbidden", str(cm.exception))

    def test_a_manifest_given_by_the_farm_replaces_the_empty_one(self):
        m = os.path.join(self.tmp, "m.lua")
        with open(m, "w") as f:
            f.write('return {["gm_a"] = {hash = "ab", areas = 1, sha256 = "cd", gen = 12}}\n')
        out = os.path.join(self.tmp, "out2")
        with contextlib.redirect_stdout(io.StringIO()):
            MR.main(["--out", out, "--manifest", m])
        self.assertIn("gm_a", rd(os.path.join(out, "lua", "navmeshng_navshipped", "manifest.lua")).decode("utf8"))
        self.assertIn("no ready-made navmesh", rd(os.path.join(out, "README.txt")).decode("utf8"))


if __name__ == "__main__":
    unittest.main()
