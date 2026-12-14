"""Tests of tools/restore_nav.py (NAVSAVE-1): the byte-exact restore of a .nav from data/navmeshng_navbackup, the backup and the list.
Everything runs on a made-up game folder in a temporary directory: the owner's garrysmod folder is never touched. Run: python -I tools/tests/test_restore_nav.py"""
import hashlib
import importlib.util
import io
import json
import os
import tempfile
import unittest
from contextlib import redirect_stdout, redirect_stderr

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("restore_nav", os.path.join(HERE, "..", "restore_nav.py"))
RN = importlib.util.module_from_spec(spec)
spec.loader.exec_module(RN)

ORIGINAL = bytes(range(256)) * 40 + b"\x00\x00NAV\x00"  # binary, with NUL bytes
SAVED = b"\xed\xfe\xed\xfe" + bytes(range(200)) * 7


def sha(b):
    return hashlib.sha256(b).hexdigest()


class Game:
    """A made-up garrysmod folder with a map file and the manifests Lua would have written."""

    def __init__(self, root):
        self.root = root
        os.makedirs(os.path.join(root, "maps"))
        os.makedirs(os.path.join(root, "data", "navmeshng_navbackup"))

    def nav(self, map_name="gm_test"):
        return os.path.join(self.root, "maps", map_name + ".nav")

    def put_nav(self, data, map_name="gm_test"):
        with open(self.nav(map_name), "wb") as f:
            f.write(data)

    def read_nav(self, map_name="gm_test"):
        with open(self.nav(map_name), "rb") as f:
            return f.read()

    def backups(self):
        return sorted(os.listdir(os.path.join(self.root, "data", "navmeshng_navbackup")))

    def make_backup(self, name="gm_test_20261126-100000", kind="replaced", original=ORIGINAL, saved=SAVED, origin="game folder", tamper=None):
        d = os.path.join(self.root, "data", "navmeshng_navbackup")
        m = {"format": 1, "kind": kind, "map": "gm_test", "stamp": name.split("_", 1)[1], "name": name, "date": "2026-11-26 10:00:00",
             "saved": {"size": len(saved), "sha256": sha(saved), "areas": 3}}
        if kind == "replaced":
            m.update({"origin": origin, "size": len(original), "sha256": sha(original), "backup": "navmeshng_navbackup/" + name + ".nav.dat"})
            with open(os.path.join(d, name + ".nav.dat"), "wb") as f:
                f.write(tamper if tamper is not None else original)
        with open(os.path.join(d, name + ".json"), "w") as f:
            json.dump(m, f)
        return name


def run(game, *args):
    out, err = io.StringIO(), io.StringIO()
    with redirect_stdout(out), redirect_stderr(err):
        code = RN.main(["--game", game.root] + list(args), running=lambda: [])
    return code, out.getvalue() + err.getvalue()


class TestRestore(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory()
        self.g = Game(self._t.name)

    def tearDown(self):
        self._t.cleanup()

    def test_dry_run_changes_nothing_and_says_what_it_would_do(self):
        name = self.g.make_backup()
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", name)
        self.assertEqual(code, 0)
        self.assertIn("would", text)
        self.assertIn("--yes", text)
        self.assertEqual(self.g.read_nav(), SAVED)
        self.assertEqual(self.g.backups(), [name + ".json", name + ".nav.dat"])

    def test_restore_gives_back_the_original_byte_for_byte_and_keeps_a_copy_of_what_it_replaced(self):
        name = self.g.make_backup()
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", name, "--yes")
        self.assertEqual(code, 0, text)
        self.assertEqual(self.g.read_nav(), ORIGINAL)
        self.assertEqual(sha(self.g.read_nav()), sha(ORIGINAL))
        # the file it replaced is now a backup of its own (a .nav.dat and a manifest), listed like the others
        extra = [b for b in self.g.backups() if b.startswith("gm_test_") and name not in b]
        self.assertEqual(len(extra), 2, self.g.backups())
        dat = [b for b in extra if b.endswith(".nav.dat")][0]
        with open(os.path.join(self.g.root, "data", "navmeshng_navbackup", dat), "rb") as f:
            self.assertEqual(f.read(), SAVED)

    def test_a_damaged_backup_is_refused_and_the_map_file_is_left_alone(self):
        name = self.g.make_backup(tamper=ORIGINAL + b"x")
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", name, "--yes")
        self.assertEqual(code, 1)
        self.assertIn("SHA256", text)
        self.assertEqual(self.g.read_nav(), SAVED)

    def test_a_missing_backup_file_or_manifest_is_refused(self):
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", "nope", "--yes")
        self.assertEqual(code, 1)
        self.assertIn("no backup named nope", text)
        name = self.g.make_backup()
        os.remove(os.path.join(self.g.root, "data", "navmeshng_navbackup", name + ".nav.dat"))
        code, text = run(self.g, "restore", name, "--yes")
        self.assertEqual(code, 1)
        self.assertEqual(self.g.read_nav(), SAVED)

    def test_already_identical_changes_nothing(self):
        name = self.g.make_backup()
        self.g.put_nav(ORIGINAL)
        before = self.g.backups()
        code, text = run(self.g, "restore", name, "--yes")
        self.assertEqual(code, 0)
        self.assertIn("already", text)
        self.assertEqual(self.g.backups(), before)

    def test_a_save_that_created_the_file_is_undone_by_deleting_it_only_if_it_is_still_what_was_saved(self):
        name = self.g.make_backup(name="gm_test_20261126-110000", kind="created")
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", name, "--yes")
        self.assertEqual(code, 0, text)
        self.assertFalse(os.path.exists(self.g.nav()))
        # a file that changed since (someone saved again) is NOT deleted without --force
        self.g.put_nav(SAVED + b"changed")
        code, text = run(self.g, "restore", name, "--yes")
        self.assertEqual(code, 1)
        self.assertTrue(os.path.exists(self.g.nav()))
        code, text = run(self.g, "restore", name, "--yes", "--force")
        self.assertEqual(code, 0)
        self.assertFalse(os.path.exists(self.g.nav()))

    def test_remove_for_an_addon_original_deletes_the_shadow_file_after_keeping_a_copy(self):
        name = self.g.make_backup(origin="addon")
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", name, "--yes", "--remove")
        self.assertEqual(code, 0, text)
        self.assertFalse(os.path.exists(self.g.nav()))
        self.assertTrue(any(b.endswith(".nav.dat") and name not in b for b in self.g.backups()))
        # --remove is only for an original that an addon ships
        name2 = self.g.make_backup(name="gm_test_20261126-120000", origin="game folder")
        self.g.put_nav(SAVED)
        code, text = run(self.g, "restore", name2, "--yes", "--remove")
        self.assertEqual(code, 1)
        self.assertEqual(self.g.read_nav(), SAVED)

    def test_a_running_game_is_named_and_nothing_is_done_without_yes(self):
        name = self.g.make_backup()
        self.g.put_nav(SAVED)
        out, err = io.StringIO(), io.StringIO()
        with redirect_stdout(out), redirect_stderr(err):
            code = RN.main(["--game", self.g.root, "restore", name], running=lambda: ["gmod.exe"])
        self.assertIn("gmod.exe", out.getvalue() + err.getvalue())
        self.assertEqual(self.g.read_nav(), SAVED)

    def test_a_folder_that_is_not_a_game_folder_is_refused(self):
        with tempfile.TemporaryDirectory() as empty:
            out, err = io.StringIO(), io.StringIO()
            with redirect_stdout(out), redirect_stderr(err):
                code = RN.main(["--game", empty, "list"], running=lambda: [])
            self.assertEqual(code, 2)

    def test_the_game_folder_may_be_given_as_the_folder_above(self):
        name = self.g.make_backup()
        parent = os.path.dirname(self.g.root)
        # the folder that CONTAINS garrysmod: here the made-up root is renamed in a wrapper
        with tempfile.TemporaryDirectory() as top:
            os.rename(self.g.root, os.path.join(top, "garrysmod"))
            out = io.StringIO()
            with redirect_stdout(out):
                code = RN.main(["--game", top, "list"], running=lambda: [])
            self.assertEqual(code, 0)
            self.assertIn(name, out.getvalue())
            os.rename(os.path.join(top, "garrysmod"), self.g.root)


class TestListAndBackup(unittest.TestCase):
    def setUp(self):
        self._t = tempfile.TemporaryDirectory()
        self.g = Game(self._t.name)

    def tearDown(self):
        self._t.cleanup()

    def test_list_names_each_backup_with_its_date_size_and_sha(self):
        a = self.g.make_backup(name="gm_test_20261126-100000")
        b = self.g.make_backup(name="gm_test_20261126-110000", kind="created")
        code, text = run(self.g, "list")
        self.assertEqual(code, 0)
        self.assertLess(text.index(b), text.index(a))  # newest first
        self.assertIn(sha(ORIGINAL)[:12], text)

    def test_backup_copies_the_file_byte_for_byte_with_a_manifest_the_lua_side_reads(self):
        self.g.put_nav(ORIGINAL)
        code, text = run(self.g, "backup", "gm_test")
        self.assertEqual(code, 0, text)
        files = self.g.backups()
        dat = [f for f in files if f.endswith(".nav.dat")][0]
        man = [f for f in files if f.endswith(".json")][0]
        d = os.path.join(self.g.root, "data", "navmeshng_navbackup")
        with open(os.path.join(d, dat), "rb") as f:
            self.assertEqual(f.read(), ORIGINAL)
        with open(os.path.join(d, man)) as f:
            m = json.load(f)
        self.assertEqual(m["map"], "gm_test")
        self.assertEqual(m["kind"], "replaced")
        self.assertEqual(m["sha256"], sha(ORIGINAL))
        self.assertEqual(m["size"], len(ORIGINAL))
        self.assertEqual(m["origin"], "game folder")
        self.assertEqual(m["backup"], "navmeshng_navbackup/" + dat)
        self.assertEqual(m["name"] + ".nav.dat", dat)
        self.assertEqual(self.g.read_nav(), ORIGINAL)

    def test_backup_of_a_map_with_no_file_is_refused(self):
        code, text = run(self.g, "backup", "gm_none")
        self.assertEqual(code, 1)
        self.assertEqual(self.g.backups(), [])


if __name__ == "__main__":
    unittest.main()
