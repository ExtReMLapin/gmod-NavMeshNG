"""Tests of tools/separation_lint.py: python -I -m unittest discover -s tools -p "test_separation_lint.py" """
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import separation_lint as L  # noqa: E402


class CheckText(unittest.TestCase):
    def test_soldier_word_in_code_fails(self):
        for line in ('local x = GSOL.Brain', 'GetConVar("gsol_ladders")', "x = GryNav.Host", "-- ok\nlocal g = grynav"):
            self.assertTrue(L.check_text(line, False), line)

    def test_soldier_word_in_comment_is_fine(self):
        text = "-- the soldier's gsol_ladders and GSOL.Brain\nlocal a = 1 -- GryNav\n--[[ grynav\nGSOL ]] local b = 2\n--[==[ gsol_x ]==]"
        self.assertEqual(L.check_text(text, False), [])

    def test_word_in_string_is_code(self):
        self.assertTrue(L.check_text('local s = "gsol_ladders" -- comment', False))
        self.assertEqual(L.check_text('local s = "a -- b" -- gsol_ladders', False), [])

    def test_line_number(self):
        self.assertEqual([n for n, _ in L.check_text("local a\n\nlocal b = GSOL", False)], [3])

    def test_bridge_may_name_the_soldier(self):
        self.assertEqual(L.check_text('return B.SoldierCvar("gsol_ladders") == 1', True), [])

    def test_bridge_may_not_ask_navmeshng_names(self):
        for call in ('B.SoldierCvar("navmeshng_ladders")', "h.Cvar('navmeshng_x')", 'Host.Cvar( "navmeshng_y" )'):
            self.assertTrue(L.check_text("return " + call, True), call)

    def test_bridge_comment_naming_navmeshng_is_fine(self):
        self.assertEqual(L.check_text('-- B.SoldierCvar("navmeshng_ladders")', True), [])


class CheckTree(unittest.TestCase):
    def test_tree(self):
        with tempfile.TemporaryDirectory() as root:
            os.makedirs(os.path.join(root, "lua", "navmeshng"))
            for name, text in (("bridge.lua", 'return B.SoldierCvar("gsol_a")'), ("good.lua", "-- gsol_a\nreturn 1"), ("bad.lua", "return GSOL")):
                with open(os.path.join(root, "lua", "navmeshng", name), "w") as f:
                    f.write(text)
            found = L.check_tree(root)
            self.assertEqual([(p, n) for p, n, _ in found], [("lua/navmeshng/bad.lua", 1)])

    def test_this_repository_is_clean(self):
        root = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
        self.assertEqual(L.check_tree(root), [])


if __name__ == "__main__":
    unittest.main()
