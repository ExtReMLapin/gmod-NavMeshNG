"""Tests of tools/farm.py (NAVFARM1): no game, no Steam, no network. The BSP, GMAD and VPK files are built here to the real formats, the MCP bridge is a small Python process that
speaks JSON-RPC on stdio, and the servers are a fake hub that writes the .nav a real job would. Run: python -I tools/tests/test_farm.py"""
import hashlib
import io
import json
import lzma
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, ".."))
import farm  # noqa: E402
import farm_ui  # noqa: E402


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# builders of the real file formats


def valve_lump(data):
    """The compressed form of a lump (Source's 'LZMA' wrapper)."""
    alone = lzma.compress(data, format=lzma.FORMAT_ALONE)
    props, stream = alone[:5], alone[13:]

    return b"LZMA" + struct.pack("<II", len(data), len(stream)) + props + stream


def make_bsp(path, entities="", static=(), pak=None, planes=b"\x01" * 64, compress=(), revision=7, version=20):
    lumps = {}
    lumps[farm.L_ENTITIES] = entities.encode()
    lumps[farm.L_PLANES] = planes
    lumps[farm.L_MODELS] = b"\x02" * 32

    if pak is not None:
        buf = io.BytesIO()

        with zipfile.ZipFile(buf, "w") as z:
            for n, d in pak.items():
                z.writestr(n, d)

        lumps[farm.L_PAK] = buf.getvalue()

    body, table, pos = bytearray(), {}, 8 + 64 * 16 + 4

    sp_blob = struct.pack("<i", len(static)) + b"".join(s.encode().ljust(128, b"\0") for s in static) if static else None

    for i in sorted(lumps):
        data = lumps[i]
        raw = valve_lump(data) if i in compress else data
        table[i] = (pos + len(body), len(raw), 0, len(data) if i in compress else 0)
        body += raw

    if sp_blob is not None:
        gofs = pos + len(body) + 4 + 16
        glump = struct.pack("<i", 1) + struct.pack("<4sHHii", b"prps", 0, 4, gofs, len(sp_blob))
        table[farm.L_GAME] = (pos + len(body), len(glump), 0, 0)
        body += glump + sp_blob

    head = bytearray(b"VBSP" + struct.pack("<i", version))

    for i in range(64):
        head += struct.pack("<iiii", *table.get(i, (0, 0, 0, 0)))

    head += struct.pack("<i", revision)

    with open(path, "wb") as f:
        f.write(bytes(head) + bytes(body))

    return path


def make_gma(path, files, required=(), name="test addon", crc_wrong=()):
    import zlib

    out = bytearray(b"GMAD" + bytes([3]) + struct.pack("<QQ", 1, 2))

    for r in required:
        out += r.encode() + b"\0"

    out += b"\0" + name.encode() + b"\0" + b"{}\0" + b"author\0" + struct.pack("<i", 1)

    for i, (p, d) in enumerate(files.items(), 1):
        crc = zlib.crc32(d) & 0xFFFFFFFF

        if p in crc_wrong:
            crc ^= 1

        out += struct.pack("<I", i) + p.encode() + b"\0" + struct.pack("<qI", len(d), crc)

    out += struct.pack("<I", 0)

    for d in files.values():
        out += d

    out += struct.pack("<I", 0)

    with open(path, "wb") as f:
        f.write(bytes(out))

    return path


def make_vpk(path, models, ver=2):
    """A VPK directory file holding `models` as entries (no data: the tree is all the farm reads)."""
    tree = bytearray()
    by = {}

    for m in models:
        d, n = m.rsplit("/", 1)
        stem, ext = n.rsplit(".", 1)
        by.setdefault(ext, {}).setdefault(d, []).append(stem)

    for ext, dirs in by.items():
        tree += ext.encode() + b"\0"

        for d, stems in dirs.items():
            tree += d.encode() + b"\0"

            for s in stems:
                tree += s.encode() + b"\0" + struct.pack("<IHHIIH", 0, 2, 0x7FFF, 0, 0, 0xFFFF) + b"xx"

            tree += b"\0"

        tree += b"\0"

    tree += b"\0"
    head = struct.pack("<III", 0x55AA1234, ver, len(tree)) + (struct.pack("<IIII", 0, 0, 0, 0) if ver == 2 else b"")

    with open(path, "wb") as f:
        f.write(head + bytes(tree))

    return path


class Tmp(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp(prefix="farm_test_")

    def tearDown(self):
        shutil.rmtree(self.tmp, ignore_errors=True)

    def p(self, *a):
        return os.path.join(self.tmp, *a)


# ----------------------------------------------------------------------------------------------------------------------------------------------------


class TestFiles(Tmp):
    def test_atomic_write_leaves_no_partial_file(self):
        target = self.p("a", "x.json")
        farm.atomic_write(target, "one")
        farm.atomic_write(target, "two")
        self.assertEqual(open(target).read(), "two")
        self.assertEqual(os.listdir(self.p("a")), ["x.json"])

    def test_ledger_survives_a_restart_and_keeps_final_states(self):
        led = farm.Ledger(self.p("l.json"))
        led.update("1", status="done")
        led.update("2", status="skipped", reason="too big")
        led.update("3", status="failed", attempts=2, error="boom")
        led.update("4", status="running")
        led2 = farm.Ledger(self.p("l.json"))
        self.assertFalse(led2.should_run("1", 2))
        self.assertFalse(led2.should_run("2", 2))
        self.assertFalse(led2.should_run("3", 2), "a failed map that used its attempts is not tried again")
        self.assertTrue(led2.should_run("3", 3), "...unless the new run allows more")
        self.assertEqual(led2.recover_interrupted(), 1)
        self.assertEqual(led2.status("4"), "pending")
        self.assertTrue(led2.should_run("4", 2))
        self.assertTrue(led2.should_run("new", 2))


class TestGma(Tmp):
    def test_roundtrip_listing_and_extraction(self):
        bsp = b"VBSP" + b"\x00" * 100
        p = make_gma(self.p("a.gma"), {"maps/gm_x.bsp": bsp, "maps/gm_x.nav": b"nav", "models/a/b.mdl": b"m", "lua/autorun/x.lua": b"print(1)"}, required=["cstrike"])
        g = farm.Gma(p)
        self.assertEqual(g.version, 3)
        self.assertEqual(g.required, ["cstrike"])
        self.assertEqual([e["path"] for e in g.find(r"^maps/[^/]+\.bsp$")], ["maps/gm_x.bsp"])
        self.assertEqual([e["path"] for e in g.find(r"^maps/[^/]+\.nav$")], ["maps/gm_x.nav"])
        dst = self.p("out", "x.bsp")
        self.assertTrue(g.extract(g.find(r"\.bsp$")[0], dst))
        self.assertEqual(open(dst, "rb").read(), bsp)
        self.assertFalse(os.path.exists(dst + ".part"))

    def test_a_wrong_file_table_crc_is_reported_not_fatal(self):
        p = make_gma(self.p("a.gma"), {"maps/m.bsp": b"data"}, crc_wrong=("maps/m.bsp",))
        g = farm.Gma(p)
        self.assertFalse(g.extract(g.files[0], self.p("m.bsp")), "measured on a real Workshop addon: some tools write a wrong crc")
        self.assertEqual(open(self.p("m.bsp"), "rb").read(), b"data")

    def test_not_a_gma(self):
        open(self.p("x.gma"), "wb").write(b"NOPE" * 10)
        with self.assertRaises(farm.GmaError):
            farm.Gma(self.p("x.gma"))

    def test_lzma_wrapped_workshop_download_is_unwrapped(self):
        plain = make_gma(self.p("a.gma"), {"maps/m.bsp": b"x" * 1000})
        open(self.p("legacy.bin"), "wb").write(lzma.compress(open(plain, "rb").read(), format=lzma.FORMAT_ALONE))
        out = farm.unwrap_workshop_file(self.p("legacy.bin"))
        self.assertEqual(farm.Gma(out).files[0]["path"], "maps/m.bsp")
        self.assertEqual(farm.unwrap_workshop_file(plain), plain, "a plain gma is used as it is")

    def test_a_truncated_body_leaves_no_part_file(self):
        p = make_gma(self.p("a.gma"), {"maps/m.bsp": b"data" * 100})
        raw = open(p, "rb").read()
        open(p, "wb").write(raw[:-300])
        g = farm.Gma(p)
        with self.assertRaises(farm.GmaError):
            g.extract(g.files[0], self.p("m.bsp"))
        self.assertEqual(os.listdir(self.tmp), ["a.gma"])


REAL_CONSTRUCT_HASH = "64c977695315d34ef24b5d32a680db0e37fffbabbab38e3e1ed46bd914db30c3"  # NavMeshNG.NavSnap.MapHash on the test server, farm_job.lua `map_hash`, 2026-12-13


class TestBsp(Tmp):
    ENT = '{\n"classname" "worldspawn"\n}\n{\n"classname" "prop_physics"\n"model" "models/Props/Known.mdl"\n}\n{\n"classname" "func_door"\n"model" "*12"\n}\n{\n"classname" "prop_dynamic"\n"model" "models/custom/missing.mdl"\n}\n'

    def content(self):
        return farm.ContentIndex({"models/props/known.mdl", "models/props/static_ok.mdl"}, [])

    def test_counts_error_models_with_pak_and_base_game(self):
        b = make_bsp(self.p("m.bsp"), self.ENT, static=["models/props/static_ok.mdl", "models/custom/in_pak.mdl", "models/custom/gone1.mdl"], pak={"models/custom/in_pak.mdl": b"x"})
        r = farm.prefilter(b, self.content())
        self.assertTrue(r["ok"], r)
        m = r["models"]
        self.assertEqual((m["entity"], m["static"], m["unique"]), (2, 3, 5), "brush models (*12) are not models; case is ignored")
        self.assertEqual(m["in_pak"], 1)
        self.assertEqual(m["error"], 2)
        self.assertEqual(sorted(m["error_sample"]), ["models/custom/gone1.mdl", "models/custom/missing.mdl"])

    def test_threshold_skips_with_a_reason(self):
        b = make_bsp(self.p("m.bsp"), self.ENT, static=["models/a%d.mdl" % i for i in range(10)])
        r = farm.prefilter(b, self.content(), max_error_models=5)
        self.assertFalse(r["ok"])
        self.assertIn("too many error models: 11 (limit 5", r["reason"])
        self.assertTrue(farm.prefilter(b, self.content(), max_error_models=11)["ok"])
        r = farm.prefilter(b, self.content(), max_error_share=0.5)
        self.assertIn("error models are", r["reason"])

    def test_models_only_in_the_workshop_addon_count_as_errors_and_are_counted_apart(self):
        b = make_bsp(self.p("m.bsp"), '{\n"model" "models/custom/missing.mdl"\n}\n')
        r = farm.prefilter(b, self.content(), gma_models={"models/custom/missing.mdl"})
        self.assertEqual((r["models"]["error"], r["models"]["gma_only"]), (1, 1))

    def test_lzma_compressed_lumps_are_read(self):
        b = make_bsp(self.p("m.bsp"), self.ENT, compress=(farm.L_ENTITIES,))
        self.assertEqual(farm.prefilter(b, self.content())["models"]["entity"], 2)

    def test_geometry_hash_is_the_one_of_NavMeshNG_NavSnap_MapHash(self):
        """The same algorithm as lua/navmeshng/sv_navsnap.lua (NS.HashFrom): header (version, revision) and the geometry lumps 1 3 5 12 13 14 17 18 19 26 33, each by length, version and
        the SHA-256 of its bytes (1 MB chunks), then the SHA-256 of the parts joined with ';'. Written out here part by part, from the Lua text, not from farm.py."""
        path = make_bsp(self.p("a.bsp"), self.ENT, planes=b"\x05" * 40)
        raw = open(path, "rb").read()
        parts = ["gns1", "v20", "rev7"]

        for n in (1, 3, 5, 12, 13, 14, 17, 18, 19, 26, 33):
            ofs, ln, ver = struct.unpack_from("<iii", raw, 8 + n * 16)
            parts.append("%d:%d:%d" % (n, ln, ver))

            if ln:
                parts.append(hashlib.sha256(raw[ofs:ofs + ln]).hexdigest())

        want = hashlib.sha256(";".join(parts).encode()).hexdigest()
        self.assertEqual(farm.Bsp(path).geometry_hash(), want)
        self.assertEqual(len(want), 64)

    def test_geometry_hash_ignores_pak_entities_lighting_and_offsets_but_not_geometry_or_revision(self):
        a = make_bsp(self.p("a.bsp"), self.ENT, pak={"x": b"1"})
        b = make_bsp(self.p("b.bsp"), "{}", pak={"y": b"2" * 50})
        c = make_bsp(self.p("c.bsp"), self.ENT, planes=b"\x09" * 64)
        d = make_bsp(self.p("d.bsp"), self.ENT, pak={"x": b"1"}, revision=9)
        ha, hb, hc, hd = (farm.Bsp(x).geometry_hash() for x in (a, b, c, d))
        self.assertEqual(ha, hb, "repacked / re-spawned (offsets and sizes of the other lumps move): the same map")
        self.assertNotEqual(ha, hc, "another geometry is another map")
        self.assertNotEqual(ha, hd, "another map revision is another map (NavSnap hashes it)")

    @unittest.skipUnless(os.path.exists(os.path.join(farm.DEFAULT_SERVER_DIR, "garrysmod", "maps", "gm_construct.bsp")), "the test server's gm_construct.bsp is not here")
    def test_geometry_hash_of_the_real_gm_construct_is_what_the_game_computes(self):
        # the value NavMeshNG.NavSnap.MapHash gave on the test server (job tools/farm_job.lua, `map_hash`, 2026-12-13)
        self.assertEqual(farm.Bsp(os.path.join(farm.DEFAULT_SERVER_DIR, "garrysmod", "maps", "gm_construct.bsp")).geometry_hash(), REAL_CONSTRUCT_HASH)

    def test_bad_files_are_skipped_with_a_reason_not_a_crash(self):
        open(self.p("short.bsp"), "wb").write(b"VBSP")
        open(self.p("magic.bsp"), "wb").write(b"XXXX" + b"\0" * 2000)
        good = make_bsp(self.p("g.bsp"), "")
        raw = bytearray(open(good, "rb").read())
        struct.pack_into("<iiii", raw, 8 + 16 * 1, 5000000, 100, 0, 0)  # the planes lump outside the file
        open(self.p("out.bsp"), "wb").write(bytes(raw))

        for n, word in (("short", "too short"), ("magic", "not a VBSP"), ("out", "outside the file"), ("missing", "bad bsp")):
            r = farm.prefilter(self.p(n + ".bsp"), self.content())
            self.assertFalse(r["ok"])
            self.assertIn(word, r["reason"])


class TestVpk(Tmp):
    def test_models_of_a_v1_and_a_v2_directory(self):
        names = ["models/props/a.mdl", "models/props/b.mdl", "models/zed/c.mdl"]

        for v in (1, 2):
            got = farm.vpk_models(make_vpk(self.p("t%d_dir.vpk" % v), names + ["materials/x.vmt"], ver=v))
            self.assertEqual(got, set(names))

    def test_content_index_finds_vpks_in_gameinfo_and_caches(self):
        gm = self.p("srv", "garrysmod")
        os.makedirs(gm)
        os.makedirs(self.p("srv", "sourceengine"))
        make_vpk(self.p("srv", "sourceengine", "hl2_misc_dir.vpk"), ["models/hl2/a.mdl"])
        os.makedirs(self.p("srv", "garrysmod", "addons", "legacy", "models", "mine"))
        open(self.p("srv", "garrysmod", "addons", "legacy", "models", "mine", "m.mdl"), "wb").write(b"x")
        open(os.path.join(gm, "gameinfo.txt"), "w").write('"GameInfo"\n{\n\tFileSystem\n\t{\n\t\tSearchPaths\n\t\t{\n\t\t\tgame+mod\t\t\tsourceengine/hl2_misc_dir.vpk\n\t\t\tgame\t\t\t\t|gameinfo_path|.\n\t\t}\n\t}\n}\n')
        cache = self.p("c.txt")
        idx = farm.ContentIndex.build(self.p("srv"), cache)
        self.assertEqual(idx.models, {"models/hl2/a.mdl", "models/mine/m.mdl"})
        os.remove(self.p("srv", "sourceengine", "hl2_misc_dir.vpk"))  # the cache must answer without the file only if its signature matches: it does not
        make_vpk(self.p("srv", "sourceengine", "hl2_misc_dir.vpk"), ["models/hl2/other.mdl"])
        idx2 = farm.ContentIndex.build(self.p("srv"), cache)
        self.assertIn("models/hl2/other.mdl", idx2.models, "a changed vpk invalidates the cache")


class TestList(unittest.TestCase):
    @staticmethod
    def page(items):
        inner = json.dumps({"x": {"publishedfiledetails": items}})

        return '<html><script type="application/json" id="valve-ssr-data" nonce="n">%s</script></html>' % json.dumps({"route": "/workshop/browse", "loaderData": [inner]})

    def item(self, i, size=1000):
        return {"publishedfileid": str(i), "title": "Map %d" % i, "file_size": str(size), "lifetime_subscriptions": 10 - i, "tags": [{"tag": "Map"}]}

    def test_parse_browse(self):
        items = farm.parse_browse(self.page([self.item(1), self.item(2, 5)]))
        self.assertEqual([i["id"] for i in items], ["1", "2"])
        self.assertEqual(items[1]["file_size"], 5)
        self.assertEqual(items[0]["tags"], ["Map"])

    def test_a_page_that_cannot_be_parsed_says_so(self):
        with self.assertRaises(farm.ListError):
            farm.parse_browse("<html>please sign in</html>")

    def test_list_walks_pages_dedupes_and_saves_with_its_date(self):
        pages = {1: [self.item(1), self.item(2)], 2: [self.item(2), self.item(3)], 3: []}
        seen = []

        def fetch(url):
            n = int(url.rsplit("p=", 1)[1].split("&")[0])
            seen.append(url)

            return self.page(pages[n])

        d = tempfile.mkdtemp()

        try:
            doc = farm.list_workshop(3, out_dir=d, fetch=fetch, pause=0)
            self.assertEqual([m["id"] for m in doc["maps"]], ["1", "2", "3"])
            self.assertEqual([m["rank"] for m in doc["maps"]], [1, 2, 3])
            self.assertIn("browsesort=totaluniquesubscribers", seen[0])
            saved = json.load(open(os.path.join(d, "maps_%s.json" % time.strftime("%Y-%m-%d"))))
            self.assertEqual(saved["count"], 3)
        finally:
            shutil.rmtree(d)

    def sub_item(self, i, subs):
        return {"publishedfileid": str(i), "title": "Map %d" % i, "file_size": "1000", "subscriptions": subs // 2, "lifetime_subscriptions": subs, "tags": [{"tag": "Map"}]}

    def test_two_queries_are_merged_by_rank_and_stop_at_the_minimum_of_subscribers(self):
        # owner, 2026-12-13: the "most popular" list is the union of "trend over 365 days" and "most subscribed over 7 days", down to maps with 1000 subscribers and not below
        pages = {("trend", 1): [self.sub_item(1, 5000), self.sub_item(2, 800), self.sub_item(3, 3000)], ("trend", 2): [self.sub_item(4, 500), self.sub_item(5, 900)],
                 ("totaluniquesubscribers", 1): [self.sub_item(3, 3000), self.sub_item(6, 2000)], ("totaluniquesubscribers", 2): [self.sub_item(7, 999)]}
        seen = []

        def fetch(url):
            sort = re.search(r"browsesort=(\w+)", url).group(1)
            page = int(re.search(r"[?&]p=(\d+)", url).group(1))
            seen.append(url)

            return self.page(pages.get((sort, page), []))

        doc = farm.list_workshop(10, queries=[("trend", 365), ("totaluniquesubscribers", 7)], min_subs=1000, fetch=fetch, pause=0)
        self.assertEqual([m["id"] for m in doc["maps"]], ["1", "3", "6"])
        self.assertEqual([m["rank"] for m in doc["maps"]], [1, 2, 3])
        self.assertTrue(all("section=readytouseitems" in u for u in seen))
        self.assertTrue(any("browsesort=trend" in u and "days=365" in u for u in seen))
        self.assertTrue(any("browsesort=totaluniquesubscribers" in u and "days=7" in u for u in seen))
        self.assertEqual(len(seen), 4, "each query stops after the first page where nothing reaches the minimum: %s" % seen)

    def test_the_count_limits_a_merged_list(self):
        pages = {("trend", 1): [self.sub_item(i, 5000) for i in (1, 2, 3, 4)], ("totaluniquesubscribers", 1): [self.sub_item(i, 5000) for i in (11, 12, 13, 14)]}
        fetch = lambda url: self.page(pages.get((re.search(r"browsesort=(\w+)", url).group(1), int(re.search(r"[?&]p=(\d+)", url).group(1))), []))
        doc = farm.list_workshop(5, queries=[("trend", 365), ("totaluniquesubscribers", 7)], min_subs=1000, fetch=fetch, pause=0)
        self.assertEqual([m["id"] for m in doc["maps"]], ["1", "11", "2", "12", "3"])

    def test_an_empty_first_page_is_an_error(self):
        with self.assertRaises(farm.ListError):
            farm.list_workshop(5, fetch=lambda url: self.page([]), pause=0)


class TestMergeResources(Tmp):
    def tree(self, files):
        t = self.p("tree")

        for rel, data in files.items():
            os.makedirs(os.path.dirname(os.path.join(t, *rel.split("/"))), exist_ok=True)
            open(os.path.join(t, *rel.split("/")), "wb").write(data)

        return t

    def test_safe_rel_refuses_absolute_and_climbing_paths(self):
        self.assertEqual(farm.safe_rel("models\\a/b.mdl"), "models/a/b.mdl")

        for bad in ("../x", "a/../../x", "/etc/x", "C:/x", "", "..", "a/b:c"):
            self.assertIsNone(farm.safe_rel(bad), bad)

    def test_merge_adds_skips_and_reports_with_one_pass_idempotent(self):
        t = self.tree({"models/a.mdl": b"1234", "models/same.mdl": b"abcd", "models/conf.mdl": b"longer", "sound/s.wav": b"w", "maps/gm_x.bsp": b"B", "maps/gm_x.nav": b"NAV", "maps/gm_x.txt": b"t",
                       "lua/autorun/a.lua": b"1", "materials/m.lua": b"1", "bin/z.dll": b"MZ", "cfg/gm_x.cfg": b"quit", "addon.json": b"{}"})
        gm = self.p("gm")
        os.makedirs(os.path.join(gm, "models"))
        open(os.path.join(gm, "models", "same.mdl"), "wb").write(b"wxyz")
        open(os.path.join(gm, "models", "conf.mdl"), "wb").write(b"x")
        r = farm.merge_resources(t, gm, nav_dir=self.p("aside"))
        self.assertEqual(sorted(r["added"]), ["maps/gm_x.txt", "models/a.mdl", "sound/s.wav"])
        self.assertEqual((r["conflicts"], r["same"]), (["models/conf.mdl"], 1))
        self.assertEqual(r["excluded"], {"lua": 2, "binary": 1, "cfg": 1, "addon.json": 1})
        self.assertFalse(os.path.exists(os.path.join(gm, "maps", "gm_x.bsp")))
        self.assertFalse(os.path.exists(os.path.join(gm, "maps", "gm_x.nav")))
        self.assertEqual([(n["file"], n["bytes"]) for n in r["nav"]], [("maps/gm_x.nav", 3)])
        self.assertEqual(open(os.path.join(gm, "models", "conf.mdl"), "rb").read(), b"x")
        r2 = farm.merge_resources(t, gm)
        self.assertEqual((r2["added"], r2["same"]), ([], 3 + 1), "a second merge of the same map adds nothing")
        self.assertEqual(sorted(f for f in os.listdir(os.path.join(gm, "models"))), ["a.mdl", "conf.mdl", "same.mdl"], "no temporary file is left")


class TestSteamSource(Tmp):
    def source(self, behaviour, **kw):
        work = self.p("steam")
        calls = []

        def runner(cmd, **k):
            calls.append(cmd)
            behaviour(work)

            return subprocess.CompletedProcess(cmd, 0, "Success. Downloaded item", "")

        return farm.SteamSource("steamcmd", work, runner=runner, **kw), calls, work

    def put(self, work, wid, files, **kw):
        d = os.path.join(work, "steamapps", "workshop", "content", "4000", wid)
        os.makedirs(d)
        make_gma(os.path.join(d, "x.gma"), files, **kw)

    def test_fetch_extracts_the_bsp_and_cleans_the_steam_cache(self):
        bsp = make_bsp(self.p("m.bsp"), "")
        data = open(bsp, "rb").read()
        src, calls, work = self.source(lambda w: self.put(w, "77", {"maps/gm_foo.bsp": data, "maps/gm_foo.nav": b"n", "models/a.mdl": b"m"}))
        info = src.fetch({"id": "77", "file_size": 1000}, self.p("q"))
        self.assertEqual(info["name"], "gm_foo")
        self.assertEqual(open(info["bsp"], "rb").read(), data)
        self.assertTrue(info["had_nav"])
        self.assertEqual(info["gma_models"], {"models/a.mdl"})
        self.assertIn("+workshop_download_item", calls[0])
        self.assertEqual(calls[0][calls[0].index("+workshop_download_item") + 1:][:2], ["4000", "77"])
        self.assertIn("anonymous", calls[0])
        self.assertFalse(os.path.exists(os.path.join(work, "steamapps", "workshop", "content", "4000", "77")), "the download is deleted at once")

    def tool_source(self, behaviour, returncodes=None, **kw):
        """A source whose extractors are fakes: each extracts with the test's own reader into `-out` (what the real tools do with every file of the addon). returncodes {"fastgmad": 1}."""
        work = self.p("steam")
        exes = {"fastgmad": self.p("fastgmad.exe"), "gmad.exe": self.p("gmad.exe")}
        rc = returncodes or {}
        calls = []

        for e in exes.values():
            open(e, "wb").close()

        def runner(cmd, **k):
            calls.append(cmd)

            for label, exe in exes.items():
                if cmd[0] == exe:
                    if rc.get(label, 0) == 0:
                        g = farm.Gma(cmd[cmd.index("-file") + 1])

                        for e in g.files:
                            g.extract(e, os.path.join(cmd[cmd.index("-out") + 1], *e["path"].split("/")))

                    return subprocess.CompletedProcess(cmd, rc.get(label, 0), "Done!", "" if rc.get(label, 0) == 0 else "Error: bad file in %s" % label)

            behaviour(work)

            return subprocess.CompletedProcess(cmd, 0, "Success. Downloaded item", "")

        return farm.SteamSource("steamcmd", work, runner=runner, gmad=exes["gmad.exe"], fastgmad=exes["fastgmad"], **kw), calls, exes

    def test_the_gma_is_extracted_by_fastgmad_first(self):
        data = open(make_bsp(self.p("m.bsp"), ""), "rb").read()
        src, calls, exes = self.tool_source(lambda w: self.put(w, "77", {"maps/gm_foo.bsp": data, "maps/gm_foo.nav": b"n", "models/a.mdl": b"m", "materials/x.vmt": b"v"}))
        info = src.fetch({"id": "77", "file_size": 1000}, self.p("q"))
        g = [c for c in calls if c[0] in exes.values()]
        self.assertEqual([c[0] for c in g], [exes["fastgmad"]], "fastgmad answered: gmad.exe was not asked")
        self.assertEqual(g[0][1], "extract")
        self.assertTrue(g[0][g[0].index("-file") + 1].endswith(".gma"))
        self.assertIn("-noprogress", g[0])
        self.assertEqual((info["name"], info["had_nav"], info["gma_models"], info["gma"]["extractor"]), ("gm_foo", True, {"models/a.mdl"}, "fastgmad"))
        self.assertEqual(open(info["bsp"], "rb").read(), data)
        self.assertEqual(sorted(os.listdir(os.path.join(self.p("q"), "77"))), ["addon.gma", "gm_foo.bsp", "tree"], "the .gma, the bsp and the extracted tree wait in the queue folder for the worker, which merges the resources; all of it goes when the map is done")
        self.assertTrue(os.path.exists(os.path.join(info["tree"], "materials", "x.vmt")))
        self.assertFalse(os.path.exists(os.path.join(info["tree"], "maps", "gm_foo.bsp")), "the bsp was moved out of the tree")

    def test_each_extractor_that_fails_hands_over_to_the_next_down_to_the_python_reader(self):
        data = open(make_bsp(self.p("m.bsp"), ""), "rb").read()
        src, calls, exes = self.tool_source(lambda w: self.put(w, "77", {"maps/gm_foo.bsp": data}), returncodes={"fastgmad": 1})
        info = src.fetch({"id": "77", "file_size": 1000}, self.p("q"))
        self.assertEqual(info["gma"]["extractor"], "gmad.exe", "fastgmad failed, the game's gmad.exe took over")
        src, calls, exes = self.tool_source(lambda w: self.put(w, "78", {"maps/gm_foo.bsp": data}), returncodes={"fastgmad": 1, "gmad.exe": 1})
        info = src.fetch({"id": "78", "file_size": 1000}, self.p("q"))
        self.assertEqual(info["gma"]["extractor"], "python (fastgmad failed: Error: bad file in fastgmad, gmad.exe failed: Error: bad file in gmad.exe)")
        self.assertEqual(open(info["bsp"], "rb").read(), data)
        src, calls, work = self.source(lambda w: self.put(w, "79", {"maps/gm_foo.bsp": data}), gmad=self.p("nowhere", "gmad.exe"), fastgmad=self.p("nowhere", "f.exe"))
        info = src.fetch({"id": "79", "file_size": 1000}, self.p("q"))
        self.assertEqual(info["gma"]["extractor"], "python (no fastgmad, no gmad.exe)")

    def test_the_extractors_are_found_by_flag_then_environment(self):
        exe = self.p("g.exe")
        open(exe, "wb").close()

        for find, env in ((farm.find_gmad, "GMAD_EXE"), (farm.find_fastgmad, "FASTGMAD_EXE")):
            self.assertEqual(find(exe), exe)
            old = os.environ.get(env)
            os.environ[env] = exe

            try:
                self.assertEqual(find(self.p("missing.exe")), exe)
                del os.environ[env]
                self.assertIsNone(find(self.p("missing.exe")))
            finally:
                if old is not None:
                    os.environ[env] = old

    def test_too_big_is_skipped_before_any_download(self):
        src, calls, _ = self.source(lambda w: None, max_size_mb=10)
        with self.assertRaises(farm.Skip) as cm:
            src.fetch({"id": "1", "file_size": 50_000_000}, self.p("q"))
        self.assertIn("too big", str(cm.exception))
        self.assertEqual(calls, [])

    def test_a_failed_download_and_an_addon_with_no_map_are_skipped_with_reasons(self):
        src, _, _ = self.source(lambda w: None)
        with self.assertRaises(farm.Skip) as cm:
            src.fetch({"id": "2", "file_size": 1}, self.p("q"))
        self.assertIn("steamcmd", str(cm.exception))
        src, _, work = self.source(lambda w: self.put(w, "3", {"lua/x.lua": b"1"}))
        with self.assertRaises(farm.Skip) as cm:
            src.fetch({"id": "3", "file_size": 1}, self.p("q"))
        self.assertIn("no maps/*.bsp", str(cm.exception))
        self.assertFalse(os.path.exists(os.path.join(work, "steamapps", "workshop", "content", "4000", "3")))


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# the MCP bridge

FAKE_BRIDGE = r'''
import json, sys, time, threading
lock = threading.Lock()
def out(o):
    with lock:
        sys.stdout.write(json.dumps(o) + "\n"); sys.stdout.flush()
def handle(m):
    id_, method, p = m.get("id"), m.get("method"), m.get("params", {})
    if method == "initialize":
        out({"jsonrpc": "2.0", "id": id_, "result": {"capabilities": {}, "instructions": "fake"}})
    elif method == "tools/list":
        out({"jsonrpc": "2.0", "id": id_, "result": {"tools": [{"name": "echo", "inputSchema": {"required": ["x"], "properties": {"x": {}}}}]}})
    elif method == "tools/call":
        n, a = p["name"], p["arguments"]
        if n == "slow":
            time.sleep(a["s"])
        if n == "fail":
            body = {"error": {"code": a.get("code", "boom"), "message": "failed on purpose", "details": {"k": 1}}}
            out({"jsonrpc": "2.0", "id": id_, "result": {"content": [{"type": "text", "text": json.dumps(body)}], "structuredContent": body, "isError": True}})
        elif n == "textonly":
            out({"jsonrpc": "2.0", "id": id_, "result": {"content": [{"type": "text", "text": json.dumps({"a": 1})}], "isError": False}})
        else:
            body = {"tool": n, "args": a}
            out({"jsonrpc": "2.0", "id": id_, "result": {"content": [{"type": "text", "text": json.dumps(body)}], "structuredContent": body, "isError": False}})
for line in sys.stdin:
    m = json.loads(line)
    if "id" in m:
        threading.Thread(target=handle, args=(m,), daemon=True).start()
'''


class TestBridge(Tmp):
    def setUp(self):
        Tmp.setUp(self)
        open(self.p("fake.py"), "w").write(FAKE_BRIDGE)
        self.b = farm.Bridge(argv=[sys.executable, "-I", self.p("fake.py")]).start()

    def tearDown(self):
        self.b.close()
        Tmp.tearDown(self)

    def test_list_call_and_errors(self):
        self.assertEqual(self.b.tools()[0]["name"], "echo")
        self.assertEqual(self.b.call("echo", {"x": 1})["args"], {"x": 1})
        self.assertEqual(self.b.call("textonly"), {"a": 1})

        with self.assertRaises(farm.BridgeError) as cm:
            self.b.call("fail", {"code": "client_crashed"})

        self.assertEqual((cm.exception.code, cm.exception.details), ("client_crashed", {"k": 1}))

    def test_two_threads_share_one_bridge(self):
        t0 = time.time()
        res = {}

        def go(k, s):
            res[k] = (self.b.call("slow", {"s": s})["tool"], time.time() - t0)

        th = [threading.Thread(target=go, args=("a", 1.0)), threading.Thread(target=go, args=("b", 0.1))]
        [t.start() for t in th]
        [t.join() for t in th]
        self.assertLess(res["b"][1], 0.8, "the fast call is not queued behind the slow one")
        self.assertGreater(res["a"][1], 0.9)

    def test_timeout_and_dead_bridge(self):
        with self.assertRaises(farm.BridgeError) as cm:
            self.b.call("slow", {"s": 3}, timeout=0.3)

        self.assertEqual(cm.exception.code, "client_timeout")
        self.b.proc.kill()
        self.b.proc.wait()

        with self.assertRaises(farm.BridgeError) as cm:
            self.b.call("echo", {"x": 1}, timeout=5)

        self.assertEqual(cm.exception.code, "bridge_dead")
        self.assertFalse(self.b.alive())

    def test_hub_restarts_a_dead_bridge_and_counts_generations(self):
        hub = farm.Hub(factory=lambda: farm.Bridge(argv=[sys.executable, "-I", self.p("fake.py")]).start(), backoff=0)
        hub.call("echo", {"x": 1})
        self.assertEqual(hub.generation, 1)
        hub.bridge.proc.kill()
        hub.bridge.proc.wait()
        time.sleep(0.2)
        hub.call("echo", {"x": 2})
        self.assertEqual(hub.generation, 2)
        hub.close()


class FlakyBridge:
    def __init__(self, fail_code, times):
        self.fail_code, self.times, self.calls = fail_code, times, 0

    def alive(self):
        return True

    def close(self):
        pass

    def call(self, tool, args=None, timeout=1):
        self.calls += 1

        if self.calls <= self.times:
            raise farm.BridgeError(tool, self.fail_code, "x")

        return {"ok": True}


class TestHubRetry(unittest.TestCase):
    def test_a_read_is_asked_again_after_relay_lost_but_a_launch_is_not(self):
        b = FlakyBridge("relay_lost", 2)
        hub = farm.Hub(factory=lambda: b, backoff=0)
        self.assertEqual(hub.call("lua_job_status", {}), {"ok": True})
        self.assertEqual(b.calls, 3)
        b2 = FlakyBridge("relay_lost", 3)
        hub2 = farm.Hub(factory=lambda: b2, backoff=0)

        for tool in ("instances_launch", "map_load", "lua_job"):
            with self.assertRaises(farm.BridgeError) as cm:
                hub2.call(tool, {})

            self.assertEqual(cm.exception.code, "relay_lost")

        self.assertEqual(b2.calls, 3, "each of the three was tried once, none repeated")

    def test_refusals_before_anything_ran_are_retried(self):
        for code in ("map_load_in_progress", "port_conflict", "coordinator_changing", "low_memory"):
            b = FlakyBridge(code, 1)
            self.assertEqual(farm.Hub(factory=lambda: b, backoff=0).call("map_load", {}), {"ok": True})
            self.assertEqual(b.calls, 2)

    def test_other_errors_are_raised_at_once(self):
        b = FlakyBridge("client_crashed", 5)
        with self.assertRaises(farm.BridgeError):
            farm.Hub(factory=lambda: b, backoff=0).call("lua_job_status", {})

        self.assertEqual(b.calls, 1)

    def test_find_bridge_exe_takes_0_3_10_over_0_3_9(self):
        home = tempfile.mkdtemp()
        old = os.environ.get("USERPROFILE"), os.environ.get("HOME")

        try:
            for v in ("0.3.9", "0.3.10", "0.3.8"):
                d = os.path.join(home, ".claude", "plugins", "cache", "gmod-mcp", "gmod-mcp", v, "bin")
                os.makedirs(d)
                open(os.path.join(d, "gmod-mcp-bridge" + (".exe" if os.name == "nt" else "")), "w").write("x")

            os.environ["USERPROFILE"] = os.environ["HOME"] = home
            self.assertIn(os.sep + "0.3.10" + os.sep, farm.find_bridge_exe())
        finally:
            for k, v in zip(("USERPROFILE", "HOME"), old):
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v

            shutil.rmtree(home)


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# verdicts, report, manifest


def good_result(**kw):
    r = {"ok": True, "areas": 1000, "links": 4000, "biggest_share": 0.9, "isolated": 3, "spawns": 4, "spawns_with_area": 4, "reach_share": 0.8, "gen_seconds": 30, "gen_version": 12,
         "lua_mb_peak": 400, "lint": {"pairs": 2000, "defects": 10, "tiny_share": 0.3}, "nav": {"bytes": 50000, "sha256": "ab" * 32}}
    r.update(kw)

    return r


TH = {"min_areas": 20, "min_biggest": 0.5, "min_reach": 0.25, "max_isolated": 0.10, "max_defect_share": 0.05}


class TestVerdictAndReport(unittest.TestCase):
    def test_a_good_mesh_ships(self):
        self.assertEqual(farm.shipping_verdict(good_result(), TH), [])

    def test_spawns_in_a_sealed_room_do_not_block_a_good_mesh(self):
        # Hell's Prison (workshop 208512978, 2026-12-13): the 4 spawns stand in a closed cell (26 x 231 u, no link) and a trigger_teleport sends the player out; the mesh is
        # fine (biggest piece 66 %) and works in the game, but the reach from the spawns is 0 %: that number says nothing when the spawns are not on the main piece
        sealed = good_result(reach_share=0.0, biggest_share=0.66, spawn_in_main=False)
        self.assertEqual(farm.shipping_verdict(sealed, TH), [])
        # a spawn ON the main piece that still reaches little is a real defect (one-way links): still refused
        real = good_result(reach_share=0.07, biggest_share=0.65, spawn_in_main=True)
        self.assertTrue(any("reachable from the spawns" in w for w in farm.shipping_verdict(real, TH)))
        # and the main piece itself must still be big enough, sealed spawns or not
        small = good_result(reach_share=0.0, biggest_share=0.2, spawn_in_main=False)
        self.assertTrue(any("biggest connected piece" in w for w in farm.shipping_verdict(small, TH)))

    def test_each_check_names_its_numbers(self):
        cases = [(dict(areas=5), "only 5 areas"), (dict(biggest_share=0.2), "biggest connected piece holds 20 %"), (dict(isolated=300), "300 isolated"),
                 (dict(reach_share=0.1), "reachable from the spawns"), (dict(spawns_with_area=0), "no spawn has an area"), (dict(spawns=0, spawns_with_area=0), "no spawn point"),
                 (dict(lint={"pairs": 100, "defects": 50}), "defects in 100 touching pairs"), (dict(nav={}), "no .nav"), (dict(ok=False, error="timeout"), "generation failed: timeout")]

        for kw, word in cases:
            why = farm.shipping_verdict(good_result(**kw), TH)
            self.assertTrue(any(word in w for w in why), (kw, why))

    def test_report_has_a_running_total_of_shipped_nav_bytes_only(self):
        recs = [{"id": "a", "map_name": "a", "status": "done", "result": good_result(), "nav": {"bytes": 100_000}, "not_shipped": False},
                {"id": "b", "map_name": "b", "status": "done", "result": good_result(), "nav": {"bytes": 50_000}, "not_shipped": True, "not_shipped_reasons": ["bad"]},
                {"id": "c", "map_name": "c", "status": "done", "result": good_result(reach_share=0.0), "nav": {"bytes": 200_000}, "not_shipped": False},
                {"id": "d", "map_name": "d", "status": "skipped", "reason": "prefilter: too many error models: 90 (limit 40)"},
                {"id": "e", "map_name": "e", "status": "failed", "error": "server lost: x"}]
        txt = farm.build_report(recs)
        rows = {l.split("|")[1].strip(): [c.strip() for c in l.split("|")[2:-1]] for l in txt.splitlines() if l.startswith("| ") and not l.startswith("| map") and not l.startswith("|---")}
        self.assertEqual(rows["a"][-3:-1], ["98", "98"])  # .nav KB, running total KB
        self.assertEqual(rows["b"][-3:-1], ["49", ""], "a mesh that is not shipped is not in the total")
        self.assertEqual(rows["c"][-3:-1], ["195", "293"])
        self.assertIn("2 maps shipped".replace("2 maps shipped", "over 2 maps"), txt)
        self.assertIn("1 skipped, 1 failed", txt)
        self.assertIn("too many error models", txt)
        self.assertEqual(rows["c"][-7 + 1 - 1 + 0] if False else rows["c"][9], "0", "a reach share of 0 is shown as 0, not as a dash")

    def test_manifest_has_the_exact_format_of_NavMeshNG_NavSnap_ManifestText(self):
        """lua/navmeshng/sv_navsnap.lua NS.ManifestText: a header comment, `return {`, one line per map sorted by name `\t[%q] = {hash = %q, areas = %d, sha256 = %q, gen = %d},`, `}`."""
        d = tempfile.mkdtemp()

        try:
            led = farm.Ledger(os.path.join(d, "l.json"))
            led.update("2", status="done", map_name="gm_b", not_shipped=False, nav={"bytes": 10, "sha256": "bb" * 32}, result={"areas": 7, "gen_version": 12}, manifest_entry={},
                       prefilter={"geometry_hash": "4a" * 32})
            led.update("1", status="done", map_name="gm_a", not_shipped=False, nav={"bytes": 10, "sha256": "aa" * 32}, result={"areas": 5, "gen_version": 12}, prefilter={"geometry_hash": "11" * 32},
                       manifest_entry={"hash": "9f" * 32, "areas": 5, "sha256": "aa" * 32, "gen": 13}, title='A "quoted" map')
            led.update("3", status="done", map_name="gm_c", not_shipped=True, nav={"bytes": 10, "sha256": "cc" * 32}, result={"areas": 5})
            led.update("4", status="failed", map_name="gm_d")
            self.assertEqual(farm.write_manifest(led, d), 2)
            txt = open(os.path.join(d, "manifest.lua")).read()
            lines = txt.splitlines()
            self.assertEqual(lines[1], "return {")
            self.assertEqual(lines[2], '\t["gm_a"] = {hash = "%s", areas = 5, sha256 = "%s", gen = 13},' % ("9f" * 32, "aa" * 32), "the game's own entry wins (its hash, its gen)")
            self.assertEqual(lines[3], '\t["gm_b"] = {hash = "%s", areas = 7, sha256 = "%s", gen = 12},' % ("4a" * 32, "bb" * 32), "no game entry: the farm's own hash of the bsp, the result's area count and GEN_VERSION")
            self.assertNotIn("gm_c", txt)
            self.assertNotIn("gm_d", txt)
            self.assertEqual(lines[-1], "}")
            self.assertNotIn("title", txt, "NavSnap's parser keeps hash, areas, sha256, gen only")
        finally:
            shutil.rmtree(d)

    def test_a_missing_hash_or_gen_leaves_the_map_out_of_the_manifest_instead_of_writing_a_line_NavSnap_drops(self):
        d = tempfile.mkdtemp()

        try:
            led = farm.Ledger(os.path.join(d, "l.json"))
            led.update("1", status="done", map_name="gm_a", not_shipped=False, nav={"bytes": 10, "sha256": "aa" * 32}, result={"areas": 5}, manifest_entry={})
            self.assertEqual(farm.write_manifest(led, d), 0)
        finally:
            shutil.rmtree(d)

    def test_a_map_whose_manifest_entry_was_refused_is_not_shipped(self):
        why = farm.shipping_verdict(good_result(manifest_entry={"ok": False, "error": "the map's hash could not be computed: x"}), TH)
        self.assertTrue(any("manifest entry" in w and "hash could not be computed" in w for w in why), why)
        self.assertEqual(farm.shipping_verdict(good_result(manifest_entry={"ok": True, "stub": True, "entry": {}}), TH), [], "the stub of a run without the game is not a refusal")

    def test_the_manifest_entry_must_describe_the_file_the_farm_collected(self):
        res = good_result(manifest_entry={"ok": True, "entry": {"hash": "9f" * 32, "areas": 1000, "sha256": "cd" * 32, "gen": 12}})
        why = farm.shipping_verdict(res, TH)
        self.assertTrue(any("sha256" in w for w in why), why)


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# the whole pipeline on fakes


class FakeSys:
    def __init__(self, free=20000):
        self.free, self.alive, self.killed, self.mem = free, set(), [], {}

    def free_ram_mb(self):
        return self.free

    def proc_mem_mb(self, pid):
        return self.mem.get(pid, 800)

    def pid_alive(self, pid):
        return pid in self.alive

    def kill(self, pid):
        self.killed.append(pid)
        self.alive.discard(pid)

    def disk_free_gb(self, path):
        return 500.0

    def fixed_disks(self):
        return []


class FakeHub:
    """Stands for the bridge and the servers. `plan[name]` says what happens to a map: ok | crash | hang | jobfail | nonav | relay_launch | relay_job."""

    def __init__(self, sys_, server_dir, plan=None):
        self.sys, self.server_dir, self.plan = sys_, server_dir, plan or {}
        self.generation = 1
        self.launch_lock = threading.Lock()
        self.lock = threading.Lock()
        self.pids = iter(range(1000, 9000))
        self.servers = {}  # instance -> {"pid", "map", "owner"}
        self.log = []
        self.jobs = {}
        self.crashed_once = set()
        self.relay_done = set()
        self.incomplete_pids = []
        self.convars = {}  # name -> {"value", "default"}: what every server of the fake has (the real servers share the archived config)
        self.no_navboot = True  # navmeshng_navboot is added by another agent: a server without it answers not_found

    def real(self, mapname):
        return mapname.split("_", 1)[1]

    def new_server(self, args):
        pid = next(self.pids)
        inst = "srcds-%d" % pid
        self.servers[inst] = {"pid": pid, "map": args.get("map"), "owner": args["owner"]}
        self.sys.alive.add(pid)

        return {"instance": inst, "pid": pid, "port": 27000 + pid % 100}

    def call(self, tool, args=None, timeout=1):
        args = args or {}

        with self.lock:
            self.log.append((tool, args.get("map") or args.get("instance")))
            h = getattr(self, "t_" + tool, None)

            if h is None:
                return {}

            return h(args)

    def t_instances_list(self, a):
        return {"instances": [{"id": i, "pid": s["pid"], "owner": s["owner"], "state": "running", "loading": False, "port": 1} for i, s in self.servers.items() if s["pid"] in self.sys.alive]}

    def t_instances_launch(self, a):
        name = a["map"]
        assert os.path.exists(os.path.join(self.server_dir, "garrysmod", "maps", name + ".bsp")), "the bsp copy must be in the server's maps/ before the launch"
        assert a["bench"] and a["kind"] == "srcds" and a["owner"] and a["lua_mount"]
        s = self.new_server(a)
        s["map"] = name

        if self.plan.get(self.real(name)) == "relay_launch" and name not in self.relay_done:
            self.relay_done.add(name)
            raise farm.BridgeError("instances_launch", "relay_lost", "the coordinator moved")

        if self.plan.get(self.real(name)) == "launch_incomplete" and name not in self.relay_done:
            self.relay_done.add(name)
            self.incomplete_pids.append(s["pid"])
            raise farm.BridgeError("instances_launch", "launch_incomplete", "the servers were started, but not everything you asked for worked: lua_mount not active (the main thread did not respond in time)")

        return {"instances": [{"instance": "srcds-%d" % s["pid"], "pid": s["pid"], "port": 1}]}

    def t_instances_close(self, a):
        for pid in a.get("pids", []):
            self.sys.alive.discard(pid)

        return {"closed": []}

    def t_map_load(self, a):
        s = self.servers[a["instance"]]
        s["map"] = a["map"]

        return {"map": a["map"]}

    def t_status(self, a):
        s = self.servers[a["instance"]]

        return {"map": s["map"], "loading": False}

    def t_convar_get(self, a):
        if a["name"] == "navmeshng_navboot" and self.no_navboot:
            raise farm.BridgeError("convar_get", "not_found", "unknown convar: navmeshng_navboot")

        c = self.convars.setdefault(a["name"], {"value": "1", "default": "1"})

        return {"value": c["value"], "default": c["default"], "archived": True}

    def t_convar_set(self, a):
        if a["name"] == "navmeshng_navboot" and self.no_navboot:
            raise farm.BridgeError("convar_set", "not_found", "unknown convar: navmeshng_navboot")

        self.convars.setdefault(a["name"], {"value": "1", "default": "1"})["value"] = str(a["value"])

        return {"value": str(a["value"])}

    def t_bots_add(self, a):
        return {"added": [1]}

    def t_errors_since(self, a):
        return {"groups": []}

    def t_lua_job_cancel(self, a):
        return {}

    def t_lua_job(self, a):
        inst = a["instance"]
        s = self.servers[inst]
        name = s["map"]
        real = self.real(name)
        assert a["clock"] == "game" and a["async"] and os.path.basename(a["path"]) == "farm_job.lua"
        jid = "server-g2-%d" % (len(self.jobs) + 1)
        self.jobs[jid] = {"inst": inst, "name": name, "real": real, "polls": 0}
        plan = self.plan.get(real, "ok")

        if plan not in ("nonav", "jobfail", "hang"):
            nav = os.path.join(self.server_dir, "garrysmod", "maps", name + ".nav")

            with open(nav, "wb") as f:
                f.write(b"NAVDATA-" + real.encode() * 50)

            os.makedirs(os.path.join(self.server_dir, "garrysmod", "data", "navmeshng_navbackup"), exist_ok=True)

            with open(os.path.join(self.server_dir, "garrysmod", "data", "navmeshng_navbackup", name + "_20260101-000000.json"), "w") as f:
                f.write("{}")

        if plan == "relay_job" and name not in self.relay_done:
            self.relay_done.add(name)
            raise farm.BridgeError("lua_job", "relay_lost", "the coordinator moved")

        return {"job_id": jid}

    def t_lua_job_status(self, a):
        if "id" not in a:
            return {"jobs": [{"id": j, "state": "running"} for j, v in self.jobs.items() if v["inst"] == a["instance"]]}

        j = self.jobs[a["id"]]
        j["polls"] += 1
        plan = self.plan.get(j["real"], "ok")

        if plan == "crash" and j["name"] not in self.crashed_once and j["polls"] >= 1:
            self.crashed_once.add(j["name"])
            self.sys.alive.discard(self.servers[j["inst"]]["pid"])

            raise farm.BridgeError("lua_job_status", "client_crashed", "srcds crashed")

        if plan == "crash_always" and j["polls"] >= 1:
            self.sys.alive.discard(self.servers[j["inst"]]["pid"])

            raise farm.BridgeError("lua_job_status", "client_crashed", "srcds crashed")

        if plan == "busy" and j["polls"] <= 2:
            raise farm.BridgeError("lua_job_status", "main_thread_timeout", "the main thread did not respond in time (map loading, freeze)")

        if plan == "hang":
            return {"state": "running"}

        if j["polls"] < 2:
            return {"state": "running"}

        name = j["name"]

        if plan == "jobfail":
            return {"values": [{"ok": False, "stage": "generate", "error": "memory cap: Lua holds 3600 MB"}]}

        nav = os.path.join(self.server_dir, "garrysmod", "maps", name + ".nav")
        res = good_result(label=j["real"], gen_version=12)

        if os.path.exists(nav):
            with open(nav, "rb") as f:
                res["nav"] = {"path": "maps/%s.nav" % name, "bytes": os.path.getsize(nav), "sha256": hashlib.sha256(f.read()).hexdigest()}
        else:
            res["nav"] = {"path": "maps/%s.nav" % name, "bytes": 10, "sha256": "00"}

        bsp = farm.Bsp(os.path.join(self.server_dir, "garrysmod", "maps", name + ".bsp")).geometry_hash() if os.path.exists(os.path.join(self.server_dir, "garrysmod", "maps", name + ".bsp")) else "0" * 64
        res["map_hash"] = ("ff" * 32) if getattr(self, "wrong_hash", False) else bsp
        res["manifest_entry"] = {"ok": True, "stub": False, "entry": {"hash": res["map_hash"], "areas": 1000, "sha256": res["nav"]["sha256"], "gen": 12}}

        return {"values": [res]}


class TestPipeline(Tmp):
    REFERENCE = b"reference nav bytes"

    def setUp(self):
        Tmp.setUp(self)
        self.src = self.p("src")
        self.server = self.p("server")
        os.makedirs(self.src)
        os.makedirs(os.path.join(self.server, "garrysmod", "maps"))
        self.ref = os.path.join(self.server, "garrysmod", "maps", "gm_construct.nav")
        open(self.ref, "wb").write(self.REFERENCE)
        self.sys = FakeSys()

        for n in ("aaa", "bbb", "ccc"):
            make_bsp(os.path.join(self.src, n + ".bsp"), '{\n"model" "models/props/known.mdl"\n}\n', planes=n.encode() * 20)

    def run_farm(self, plan=None, extra=(), maps=None, out=None, hub=None, source=None):
        out = out or self.p("out")
        argv = ["run", "--source", "local:" + self.src, "--out", out, "--data", self.p("data"), "--server-dir", self.server, "--workers", "2", "--poll", "1", "--no-mount", "--launch-gap", "0",
                "--status-every", "3600", "--owner", "testfarm"] + list(extra)
        a = farm.parser().parse_args(argv)
        hub = hub or FakeHub(self.sys, self.server, plan)
        c = farm.build_ctx(a, self.sys, hub)
        c.content = farm.ContentIndex({"models/props/known.mdl"}, [])
        c.job_path = os.path.join(out, "mount", "tools", "navmesh", "farm_job.lua")
        rc = farm.run_farm(a, ctx=c, hub=hub, sys_=self.sys, source=source)

        return rc, hub, c, farm.Ledger(os.path.join(out, "farm_ledger.json"))

    def maps_left(self):
        return sorted(f for f in os.listdir(os.path.join(self.server, "garrysmod", "maps")))

    def test_three_maps_two_workers_produce_navs_manifest_report_and_leave_the_server_clean(self):
        rc, hub, c, led = self.run_farm()
        self.assertEqual(rc, 0)

        for n in ("aaa", "bbb", "ccc"):
            rec = led.get(n)
            self.assertEqual(rec["status"], "done", rec)
            self.assertFalse(rec["not_shipped"], rec)
            nav = os.path.join(self.p("out"), "maps", n + ".nav")
            self.assertEqual(open(nav, "rb").read(), b"NAVDATA-" + n.encode() * 50)
            self.assertEqual(rec["nav"]["sha256"], hashlib.sha256(open(nav, "rb").read()).hexdigest())
            self.assertEqual(rec["nav"]["bytes"], os.path.getsize(nav))
            self.assertIn("geometry_hash", rec["prefilter"])

        self.assertEqual(self.maps_left(), ["gm_construct.nav"], "no farm file stays in the server's maps/ (bsp copies, navs): the reference file is untouched")
        self.assertFalse(os.listdir(os.path.join(self.server, "garrysmod", "data", "navmeshng_navbackup")), "the writer's per-map leftovers are removed")
        self.assertEqual(open(self.ref, "rb").read(), self.REFERENCE)
        self.assertTrue(led.data["reference_navs"]["unchanged"])
        self.assertEqual(os.listdir(self.p("data", "queue")), [], "the queue folder is emptied")
        self.assertEqual(len(c.own_pids & self.sys.alive), 0, "every server of the farm is closed")
        txt = open(os.path.join(self.p("out"), "manifest.lua")).read()
        self.assertEqual(txt.count("sha256"), 3)
        rep = [f for f in os.listdir(self.p("out")) if f.startswith("report_")]
        self.assertEqual(len(rep), 1)
        names = {h["map"] for h in [{"map": m} for t, m in hub.log if t == "instances_launch"]}
        self.assertTrue(all(n.startswith("farm1_") or n.startswith("farm2_") for n in names), "each worker has its own map file name")

    def test_every_server_gets_navboot_0_through_a_guarded_call_and_a_missing_convar_is_ignored(self):
        rc, hub, c, led = self.run_farm(extra=["--workers", "1", "--recycle-after", "9"])
        self.assertEqual(rc, 0)
        self.assertGreaterEqual(len([1 for t, m in hub.log if t == "convar_get"]), 3 * 6, "every release option is read for every map")
        self.assertEqual(led.get("aaa")["server_prep"]["navboot"], "missing")
        hub.no_navboot = False
        rc, hub, c, led = self.run_farm(extra=["--workers", "1", "--recycle-after", "9"], out=self.p("out2"), hub=hub)
        self.assertEqual(hub.convars["navmeshng_navboot"]["value"], "0")
        self.assertEqual(led.get("aaa")["server_prep"]["navboot"], "0")

    def test_a_stale_archived_option_is_reverted_and_read_back_before_the_job(self):
        hub = FakeHub(self.sys, self.server)
        hub.convars["navmeshng_navgen_water"] = {"value": "0", "default": "1"}  # another agent's test left it archived at 0
        rc, hub, c, led = self.run_farm(hub=hub, extra=["--workers", "1"])
        self.assertEqual(rc, 0)
        prep = led.get("aaa")["server_prep"]
        self.assertEqual(prep["options"]["navmeshng_navgen_water"], "1")
        self.assertEqual(prep["reverted"], [{"name": "navmeshng_navgen_water", "was": "0", "now": "1"}])
        self.assertEqual(hub.convars["navmeshng_navgen_water"]["value"], "1")
        self.assertEqual(led.get("bbb")["server_prep"]["reverted"], [], "reverted once: the next map finds it right")

    def test_an_option_given_on_the_command_line_wins_over_the_default(self):
        rc, hub, c, led = self.run_farm(extra=["--workers", "1", "--option", "navmeshng_navgen_decomp=largest"])
        self.assertEqual(led.get("aaa")["server_prep"]["options"]["navmeshng_navgen_decomp"], "largest")

    def test_an_option_that_will_not_take_its_value_fails_the_map_instead_of_shipping_a_wrong_mesh(self):
        class Stubborn(FakeHub):
            def t_convar_set(self, a):
                if a["name"] == "navmeshng_navgen_water":
                    return {"value": "0"}

                return FakeHub.t_convar_set(self, a)

        hub = Stubborn(self.sys, self.server)
        hub.convars["navmeshng_navgen_water"] = {"value": "0", "default": "1"}
        rc, hub, c, led = self.run_farm(hub=hub, extra=["--workers", "1", "--max-attempts", "1"])
        self.assertEqual(led.get("aaa")["status"], "failed")
        self.assertIn("navmeshng_navgen_water", led.get("aaa")["error"])

    def test_the_hash_the_game_wrote_is_compared_with_the_farm_s_own_hash_of_the_bsp(self):
        rc, hub, c, led = self.run_farm(extra=["--workers", "1"])
        rec = led.get("aaa")
        self.assertEqual(rec["hash_check"], "match", rec)
        hub.wrong_hash = True
        rc, hub, c, led = self.run_farm(extra=["--workers", "1"], out=self.p("out2"), hub=hub)
        rec = led.get("aaa")
        self.assertTrue(rec["hash_check"].startswith("MISMATCH"), rec["hash_check"])
        self.assertIn("hash", rec["warning"])
        self.assertTrue(rec["not_shipped"], "a hash that the farm cannot reproduce is a mesh that cannot be trusted")

    def tree_source(self, files, nav=None):
        """A local source whose maps come with an extracted addon tree, as the Steam source makes them (fastgmad's output)."""
        src = farm.LocalSource(self.src)

        def fetch(entry, dest_dir):
            info = farm.LocalSource.fetch(src, entry, dest_dir)
            tree = os.path.join(dest_dir, farm.safe_name(entry["id"]), "tree")

            for rel, data in dict(files, **({"maps/%s.nav" % entry["name"]: nav} if nav else {})).items():
                os.makedirs(os.path.dirname(os.path.join(tree, *rel.split("/"))), exist_ok=True)
                open(os.path.join(tree, *rel.split("/")), "wb").write(data)

            info["tree"] = tree
            info["gma_models"] = {"models/props/addon_only.mdl"}

            return info

        src.fetch = fetch

        return src

    def test_the_resources_of_a_map_are_merged_into_the_server_folder_without_overwriting_and_listed(self):
        gm = os.path.join(self.server, "garrysmod")
        os.makedirs(os.path.join(gm, "models", "props"))
        open(os.path.join(gm, "models", "props", "mine.mdl"), "wb").write(b"server's own")
        files = {"models/props/addon_only.mdl": b"m" * 10, "models/props/mine.mdl": b"another size!!", "materials/x.vmt": b"v", "lua/autorun/evil.lua": b"print(1)",
                 "gamemodes/g/init.lua": b"x", "cfg/aaa.cfg": b"quit", "bin/win64/x.dll": b"MZ", "addon.json": b"{}"}
        rc, hub, c, led = self.run_farm(source=self.tree_source(files), extra=["--workers", "1", "--maps", "aaa"])
        self.assertEqual(rc, 0)
        rec = led.get("aaa")
        res = rec["resources"]
        self.assertEqual(rec["status"], "done", rec)
        self.assertEqual(sorted(open(os.path.join(self.p("out"), res["list"])).read().split()), ["materials/x.vmt", "models/props/addon_only.mdl"], "the list of the files this map added")
        self.assertEqual((res["added"], res["conflicts"], res["conflict_files"]), (2, 1, ["models/props/mine.mdl"]))
        self.assertEqual(res["excluded"], {"lua": 2, "cfg": 1, "binary": 1, "addon.json": 1})
        self.assertEqual(open(os.path.join(gm, "models", "props", "mine.mdl"), "rb").read(), b"server's own", "an existing file is never overwritten")
        self.assertTrue(os.path.exists(os.path.join(gm, "materials", "x.vmt")))
        self.assertFalse(os.path.exists(os.path.join(gm, "lua", "autorun", "evil.lua")), "a Workshop map's Lua does not run in the farm servers")
        self.assertFalse(os.path.exists(os.path.join(gm, "cfg", "aaa.cfg")))
        self.assertFalse(rec["map_ships_nav"])
        self.assertEqual(os.listdir(os.path.join(self.p("data"), "queue")), [], "the tree is deleted from the queue after the map")
        self.assertEqual(rec["prefilter"]["models"]["error"], 0, "the models the addon brings are not errors once merged")

    def test_a_map_that_ships_its_own_nav_has_it_put_aside_and_not_merged(self):
        rc, hub, c, led = self.run_farm(source=self.tree_source({"materials/x.vmt": b"v"}, nav=b"MAPPER NAV" * 30), extra=["--workers", "1", "--maps", "aaa"])
        rec = led.get("aaa")
        self.assertTrue(rec["map_ships_nav"])
        nav = rec["map_nav"][0]
        self.assertEqual((nav["file"], nav["bytes"], nav["sha256"]), ("maps/aaa.nav", 300, hashlib.sha256(b"MAPPER NAV" * 30).hexdigest()))
        self.assertEqual(open(nav["aside"], "rb").read(), b"MAPPER NAV" * 30)
        self.assertFalse(os.path.exists(os.path.join(self.server, "garrysmod", "maps", "aaa.nav")), "never merged: it would shadow the generated mesh")
        self.assertEqual(self.maps_left(), ["gm_construct.nav"])

    def test_allow_map_lua_and_overwrite_resources_flip_the_defaults(self):
        gm = os.path.join(self.server, "garrysmod")
        os.makedirs(os.path.join(gm, "materials"))
        open(os.path.join(gm, "materials", "x.vmt"), "wb").write(b"old")
        rc, hub, c, led = self.run_farm(source=self.tree_source({"materials/x.vmt": b"new!", "lua/autorun/a.lua": b"1"}), extra=["--workers", "1", "--maps", "aaa", "--allow-map-lua", "--overwrite-resources"])
        res = led.get("aaa")["resources"]
        self.assertEqual((res["replaced"], res["conflicts"]), (1, 0))
        self.assertEqual(open(os.path.join(gm, "materials", "x.vmt"), "rb").read(), b"new!")
        self.assertTrue(os.path.exists(os.path.join(gm, "lua", "autorun", "a.lua")))

    def test_a_server_stays_up_for_many_maps_and_is_recycled_only_after_the_count_or_the_memory(self):
        rc, hub, c, led = self.run_farm(extra=["--workers", "1"])
        self.assertEqual([t for t, _ in hub.log if t in ("instances_launch", "map_load")], ["instances_launch", "map_load", "map_load"], "the default count is 25: no relaunch between maps")
        class Fat(FakeSys):
            def proc_mem_mb(self, pid):
                return 5000

        self.sys = Fat()
        rc, hub, c, led = self.run_farm(extra=["--workers", "1", "--recycle-rss-mb", "4000"], out=self.p("out2"))
        self.assertEqual([t for t, _ in hub.log if t == "instances_launch"].__len__(), 3, "a server over --recycle-rss-mb is closed after its map and a fresh one launched")


    def test_a_server_is_reused_with_map_load_until_recycle_after(self):
        rc, hub, c, led = self.run_farm(extra=["--workers", "1", "--recycle-after", "2"])
        kinds = [t for t, _ in hub.log if t in ("instances_launch", "map_load")]
        self.assertEqual(kinds, ["instances_launch", "map_load", "instances_launch"], kinds)
        rc, hub, c, led = self.run_farm(extra=["--workers", "1", "--recycle-after", "1"], out=self.p("out2"))
        self.assertEqual([t for t, _ in hub.log if t == "map_load"], [])

    def test_resume_skips_what_is_done(self):
        self.run_farm()
        rc, hub, c, led = self.run_farm()
        self.assertEqual(rc, 0)
        self.assertEqual([t for t, _ in hub.log if t == "instances_launch"], [], "nothing was launched: everything was done")

    def test_prefilter_skip_is_recorded_with_its_reason_and_the_list_goes_on(self):
        make_bsp(os.path.join(self.src, "bad.bsp"), "".join('{\n"model" "models/gone%d.mdl"\n}\n' % i for i in range(60)))
        rc, hub, c, led = self.run_farm()
        rec = led.get("bad")
        self.assertEqual(rec["status"], "skipped")
        self.assertIn("too many error models: 60", rec["reason"])
        self.assertEqual(led.get("aaa")["status"], "done")
        self.assertNotIn("bad", [m for t, m in hub.log if t == "instances_launch"])
        self.assertEqual(rc, 0, "a skip is not a failure")

    def test_a_crashed_server_fails_the_map_and_the_worker_goes_on_with_a_fresh_server(self):
        rc, hub, c, led = self.run_farm(plan={"aaa": "crash_always"}, extra=["--max-attempts", "1", "--workers", "1", "--recycle-after", "9"])
        self.assertEqual(rc, 1)
        rec = led.get("aaa")
        self.assertEqual(rec["status"], "failed")
        self.assertIn("server lost", rec["error"])
        self.assertEqual(led.get("bbb")["status"], "done")
        self.assertEqual(led.get("ccc")["status"], "done")
        self.assertEqual([t for t, _ in hub.log if t == "instances_launch"].__len__(), 2, "the dead server was replaced by ONE new launch, then reused with map_load")
        self.assertEqual(len([1 for t, _ in hub.log if t == "map_load"]), 1)

    def test_a_crash_is_tried_again_when_attempts_allow(self):
        rc, hub, c, led = self.run_farm(plan={"aaa": "crash"}, extra=["--workers", "1"])
        self.assertEqual(rc, 0)
        rec = led.get("aaa")
        self.assertEqual((rec["status"], rec["attempts"]), ("done", 2))

    def test_a_failed_map_is_tried_again_by_the_next_run(self):
        self.run_farm(plan={"aaa": "crash_always"}, extra=["--max-attempts", "1"])
        self.assertEqual(farm.Ledger(self.p("out", "farm_ledger.json")).status("aaa"), "failed")
        rc, hub, c, led = self.run_farm(extra=["--max-attempts", "3"])
        self.assertEqual(led.get("aaa")["status"], "done")
        self.assertEqual(led.get("aaa")["attempts"], 2)
        self.assertEqual(rc, 0)

    def test_a_server_that_hangs_is_killed_by_its_pid_only(self):
        other = 424242
        self.sys.alive.add(other)
        rc, hub, c, led = self.run_farm(plan={"aaa": "hang"}, extra=["--max-attempts", "1", "--map-timeout", "2", "--workers", "1"])
        rec = led.get("aaa")
        self.assertEqual(rec["status"], "failed")
        self.assertIn("no end after 2 s", rec["error"])
        self.assertTrue(self.sys.killed, "the hung server was killed")
        self.assertNotIn(other, self.sys.killed, "never a process that is not the farm's")
        self.assertTrue(other in self.sys.alive)

    def test_memory_cap_kills_the_server(self):
        class Fat(FakeSys):
            def proc_mem_mb(self, pid):
                return 9000

        self.sys = Fat()
        rc, hub, c, led = self.run_farm(extra=["--max-attempts", "1", "--mem-cap-mb", "5000", "--workers", "1"])
        self.assertIn("over the cap (5000 MB)", led.get("aaa")["error"])

    def test_a_job_that_reports_failure_is_failed_with_its_stage_and_the_server_is_recycled(self):
        rc, hub, c, led = self.run_farm(plan={"aaa": "jobfail"}, extra=["--workers", "1", "--recycle-after", "9"])
        rec = led.get("aaa")
        self.assertEqual(rec["status"], "failed")
        self.assertIn("generate: memory cap", rec["error"])
        self.assertEqual(len([1 for t, _ in hub.log if t == "instances_launch"]), 2, "a fresh server after a failed generation")
        self.assertFalse(os.path.exists(os.path.join(self.p("out"), "maps", "aaa.nav")))

    def test_a_nav_the_job_did_not_write_fails_the_map(self):
        rc, hub, c, led = self.run_farm(plan={"aaa": "nonav"}, extra=["--workers", "1", "--max-attempts", "1"])
        self.assertEqual(led.get("aaa")["status"], "failed")
        self.assertIn("not there", led.get("aaa")["error"])

    def test_a_busy_main_thread_is_waited_for_not_a_failure(self):
        # the first night run (2026-12-13): three huge maps answered main_thread_timeout while the server was busy and were marked failed
        rc, hub, c, led = self.run_farm(plan={"aaa": "busy"}, extra=["--workers", "1", "--max-attempts", "1"])
        self.assertEqual(rc, 0)
        self.assertEqual(led.get("aaa")["status"], "done")

    def test_a_launch_that_started_the_server_but_not_the_mount_is_closed_and_tried_again(self):
        # gm_boreas (workshop 1572373847, 444 MB), 2026-12-13: "launch_incomplete ... lua_mount not active (the main thread did not respond in time)" made the map FAILED at once and left
        # a server running; the server of that launch is closed by its pid and the map goes again on a fresh one
        rc, hub, c, led = self.run_farm(plan={"aaa": "launch_incomplete"}, extra=["--workers", "1", "--max-attempts", "2"])
        self.assertEqual(rc, 0)
        self.assertEqual(led.get("aaa")["status"], "done")
        self.assertTrue(hub.incomplete_pids)
        self.assertNotIn(hub.incomplete_pids[0], hub.sys.alive)

    def test_the_relay_lost_on_launch_and_on_the_job_start_is_checked_not_repeated(self):
        rc, hub, c, led = self.run_farm(plan={"aaa": "relay_launch", "bbb": "relay_job"}, extra=["--workers", "1", "--recycle-after", "1"])
        self.assertEqual(rc, 0)
        self.assertEqual(led.get("aaa")["status"], "done")
        self.assertEqual(led.get("bbb")["status"], "done")
        self.assertEqual(len([1 for t, m in hub.log if t == "instances_launch" and m == "farm1_aaa"]), 1, "the launch was not repeated: the server that appeared was adopted")
        self.assertEqual(len(hub.jobs), 3, "the job that the lost answer hid was found in the job list, no second one started")

    def test_a_changed_reference_nav_is_reported(self):
        class Evil(FakeHub):
            def t_lua_job(self, a):
                r = FakeHub.t_lua_job(self, a)
                open(self.ref_path, "wb").write(b"changed")

                return r

        hub = Evil(self.sys, self.server, {})
        hub.ref_path = self.ref
        rc, hub, c, led = self.run_farm(hub=hub, extra=["--workers", "1"])
        self.assertEqual(rc, 1)
        self.assertFalse(led.data["reference_navs"]["unchanged"])

    def test_a_reference_nav_that_another_agents_test_restores_a_moment_later_is_not_a_change(self):
        class Borrowed(FakeHub):
            def t_lua_job_status(self, a):
                r = FakeHub.t_lua_job_status(self, a)

                if "values" in r and not self.touched:
                    self.touched = True
                    open(self.ref_path, "wb").write(b"another agent's test saved a mesh here")
                    threading.Timer(2.5, lambda: open(self.ref_path, "wb").write(TestPipeline.REFERENCE)).start()

                return r

        hub = Borrowed(self.sys, self.server, {})
        hub.ref_path, hub.touched = self.ref, False
        rc, hub, c2, led = self.run_farm(hub=hub, extra=["--workers", "1", "--maps", "aaa", "--reference-wait", "2"])
        self.assertEqual(rc, 0, "restored within the wait: not a change")
        self.assertEqual(led.data["reference_navs"]["rechecks"], 1)
        self.assertTrue(led.data["reference_navs"]["unchanged"])

    def test_a_refused_launch_stops_the_farm_without_blaming_the_maps(self):
        class Refusing(FakeHub):
            def t_instances_launch(self, a):
                raise farm.BridgeError("instances_launch", "invalid_params", "bench: unknown argument")

        rc, hub, c, led = self.run_farm(hub=Refusing(self.sys, self.server), extra=["--workers", "1"])
        self.assertEqual(rc, 2)
        self.assertNotEqual(led.get("aaa")["status"], "failed")
        self.assertEqual(self.maps_left(), ["gm_construct.nav"])

    def test_two_workshop_items_with_one_map_name_do_not_overwrite_each_other(self):
        w = farm.Worker(1, farm.Ctx(names={}, names_lock=threading.Lock()))
        self.assertEqual(w.final_name("gm_x", "111"), "gm_x")
        self.assertEqual(w.final_name("gm_x", "111"), "gm_x")
        self.assertEqual(w.final_name("gm_x", "222"), "gm_x__222")

    def test_default_workers_follow_free_memory_and_the_8_client_cap(self):
        self.assertEqual(farm.default_workers(FakeSys(free=2100), cap=8), 1)
        self.assertLessEqual(farm.default_workers(FakeSys(free=64000), cap=8), 8)
        self.assertEqual(farm.default_workers(FakeSys(free=64000), cap=8, others=7), 1)


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# NAVFARM2: where the files live (the fixed disk with the most free space)


class DiskSys(FakeSys):
    """A machine with several fixed disks: [(root, free_gb)]."""

    def __init__(self, disks, **kw):
        FakeSys.__init__(self, **kw)
        self.disks = disks

    def fixed_disks(self):
        return [{"root": r, "free_gb": f, "total_gb": f * 2} for r, f in self.disks]


class TestDiskChoice(Tmp):
    def disks(self):
        return [("D:\\", 213.0), ("G:\\", 194.0), ("E:\\", 45.0), ("F:\\", 71.0), ("C:\\", 1.0)]

    def test_the_disk_with_the_most_free_space_is_chosen_and_the_choice_is_explained(self):
        r = farm.pick_work_dir(DiskSys(self.disks()), exists=lambda p: False)
        self.assertEqual(r["path"], os.path.join("D:\\", "farm_work"))
        self.assertEqual(r["free_gb"], 213.0)
        self.assertIn("D:", r["why"])
        self.assertIn("213", r["why"])
        self.assertIn("G:", r["why"], "the runner-up is named with its numbers")
        self.assertIn("194", r["why"])

    def test_a_disk_that_fills_up_changes_the_choice_and_an_empty_machine_has_a_fallback(self):
        r = farm.pick_work_dir(DiskSys([("D:\\", 100.0), ("G:\\", 194.0)]), exists=lambda p: False)
        self.assertTrue(r["path"].startswith("G:"))
        r = farm.pick_work_dir(DiskSys([]), fallback=self.p("fb"))
        self.assertEqual(r["path"], os.path.join(self.p("fb"), "farm_work"))

    def test_an_explicit_work_dir_wins_and_is_still_reported(self):
        r = farm.pick_work_dir(DiskSys(self.disks()), explicit=self.p("mine"))
        self.assertEqual(r["path"], self.p("mine"))
        self.assertIn("--work-dir", r["why"])

    def test_a_run_that_can_resume_stays_on_the_disk_that_holds_its_ledger(self):
        a, b = self.p("diskA"), self.p("diskB")
        os.makedirs(os.path.join(a, "farm_work", "farm_out"))
        os.makedirs(os.path.join(b, "farm_work"))
        open(os.path.join(a, "farm_work", "farm_out", "farm_ledger.json"), "w").write("{}")
        r = farm.pick_work_dir(DiskSys([(a + os.sep, 50.0), (b + os.sep, 90.0)]))
        self.assertEqual(r["path"], os.path.join(a + os.sep, "farm_work"), "resume: the ledger is there")
        self.assertIn("resum", r["why"])
        r = farm.pick_work_dir(DiskSys([(a + os.sep, 5.0), (b + os.sep, 90.0)]), min_free_gb=10)
        self.assertEqual(r["path"], os.path.join(b + os.sep, "farm_work"), "a nearly full disk is not resumed on")

    def test_the_srcds_folder_off_the_biggest_disk_gives_a_warning_with_the_numbers_not_an_error(self):
        s = DiskSys(self.disks())
        self.assertIsNone(farm.server_disk_warning(s, "D:\\gmod-srcds\\server"))
        w = farm.server_disk_warning(s, "E:\\gmod-srcds\\server")
        self.assertIn("E:", w)
        self.assertIn("45", w)
        self.assertIn("D:", w)
        self.assertIn("213", w)
        self.assertIsNone(farm.server_disk_warning(s, "Z:\\unknown"), "a disk the farm cannot see gives no warning")

    def test_the_default_folders_follow_the_work_dir_and_an_explicit_flag_still_wins(self):
        a = farm.parser().parse_args(["run", "--source", "local:x", "--work-dir", self.p("w")])
        farm.resolve_paths(a, DiskSys(self.disks()))
        self.assertEqual(a.out, os.path.join(self.p("w"), "farm_out"))
        self.assertEqual(a.data, os.path.join(self.p("w"), "farm_data"))
        a = farm.parser().parse_args(["run", "--source", "local:x", "--work-dir", self.p("w"), "--out", self.p("o")])
        farm.resolve_paths(a, DiskSys(self.disks()))
        self.assertEqual(a.out, self.p("o"))
        self.assertEqual(a.data, os.path.join(self.p("w"), "farm_data"))


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# NAVFARM2: the merge planned in the pre-unzip stage, applied by the worker, safe when several workers merge at once


class TestAtomicMerge(Tmp):
    def tree(self, name, files):
        t = self.p(name)

        for rel, data in files.items():
            os.makedirs(os.path.dirname(os.path.join(t, *rel.split("/"))), exist_ok=True)
            open(os.path.join(t, *rel.split("/")), "wb").write(data)

        return t

    def test_the_plan_lists_what_would_be_copied_without_copying_and_apply_does_what_merge_resources_does(self):
        t = self.tree("t", {"models/a.mdl": b"1234", "maps/gm_x.bsp": b"B", "maps/gm_x.nav": b"NAV", "lua/a.lua": b"1", "cfg/x.cfg": b"q", "sound/s.wav": b"w"})
        gm = self.p("gm")
        plan = farm.plan_merge(t)
        self.assertEqual(sorted(f["rel"] for f in plan["files"]), ["models/a.mdl", "sound/s.wav"])
        self.assertEqual(plan["bytes"], 5)
        self.assertEqual(plan["excluded"], {"lua": 1, "cfg": 1})
        self.assertEqual([(n["file"], n["bytes"], len(n["sha256"])) for n in plan["nav"]], [("maps/gm_x.nav", 3, 64)], "the nav's hash is computed in the plan, not by the worker")
        self.assertFalse(os.path.exists(gm), "planning copies nothing")
        r = farm.apply_merge(plan, gm, nav_dir=self.p("aside"))
        self.assertEqual(sorted(r["added"]), ["models/a.mdl", "sound/s.wav"])
        self.assertTrue(os.path.exists(r["nav"][0]["aside"]))
        r2 = farm.merge_resources(t, self.p("gm2"), nav_dir=self.p("aside2"))
        self.assertEqual(sorted(r2["added"]), sorted(r["added"]))

    def test_many_workers_merging_the_same_files_at_once_leave_each_file_whole_with_no_temporary_file(self):
        big = os.urandom(300000)
        files = {"models/m%d.mdl" % i: big + bytes([i]) for i in range(30)}
        t1, t2, t3 = (self.tree("t%d" % k, files) for k in (1, 2, 3))
        gm = self.p("gm")
        res, errs = [], []

        def go(t):
            try:
                res.append(farm.merge_resources(t, gm))
            except Exception as e:  # noqa: BLE001
                errs.append(e)

        ths = [threading.Thread(target=go, args=(t,)) for t in (t1, t2, t3, t1, t2, t3)]

        for th in ths:
            th.start()

        for th in ths:
            th.join()

        self.assertEqual(errs, [])
        self.assertEqual(sum(len(r["added"]) for r in res), 30, "each file is added exactly once, by the worker that got there first")
        self.assertEqual(sum(r["same"] for r in res), 30 * 5)
        self.assertEqual(sum(len(r["conflicts"]) for r in res), 0)

        for i in range(30):
            self.assertEqual(open(os.path.join(gm, "models", "m%d.mdl" % i), "rb").read(), big + bytes([i]))

        self.assertEqual(sorted(os.listdir(os.path.join(gm, "models"))), sorted("m%d.mdl" % i for i in range(30)), "no .farmpart file is left")

    def test_a_conflict_between_two_addons_is_kept_listed_and_never_replaced_even_with_concurrent_workers(self):
        a = self.tree("a", {"models/x.mdl": b"AAAA", "models/ok.mdl": b"1"})
        b = self.tree("b", {"models/x.mdl": b"BBBBBBBB", "models/ok2.mdl": b"2"})
        gm = self.p("gm")
        res = {}
        ths = [threading.Thread(target=lambda k, t: res.__setitem__(k, farm.merge_resources(t, gm)), args=(k, t)) for k, t in (("a", a), ("b", b))]

        for th in ths:
            th.start()

        for th in ths:
            th.join()

        winner = open(os.path.join(gm, "models", "x.mdl"), "rb").read()
        loser = "a" if winner == b"BBBBBBBB" else "b"
        self.assertEqual(res[loser]["conflicts"], ["models/x.mdl"], "the second addon's different file is a conflict, kept aside in the list")
        self.assertEqual(os.listdir(os.path.join(gm, "models")).count("x.mdl"), 1)
        r = farm.merge_resources(b if winner == b"AAAA" else a, gm, overwrite=True)
        self.assertEqual(r["replaced"], ["models/x.mdl"], "--overwrite-resources still replaces")


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# NAVFARM2: the console (bars per worker, the global bar, the plain fallback with the ##progress lines)


class Clock:
    def __init__(self):
        self.t = 1000.0

    def __call__(self):
        return self.t


class TestConsole(unittest.TestCase):
    def make(self, cls=farm_ui.PlainUI, n=2, total=5, counts=None, ready=0, free=194.2, prefetch=12, **kw):
        self.clock = Clock()
        self.buf = io.StringIO()
        self.counts = counts if counts is not None else {"shipped": 0, "not_shipped": 0, "skipped": 0, "failed": 0}
        self.ready = ready

        return cls(n, total, counts_fn=lambda: self.counts, ready_fn=lambda: self.ready, free_fn=lambda: free, prefetch=prefetch, clock=self.clock, out=self.buf, **kw)

    def test_the_job_progress_is_read_from_an_object_a_list_or_a_text_and_nothing_else_is_trusted(self):
        pp = farm_ui.parse_job_progress
        r = pp({"state": "running", "progress": {"done": 41, "total": 100, "msg": "generate|sampling|12345|0"}})
        self.assertEqual((r["stage"], r["sub"], r["pct"], r["cells"], r["areas"]), ("generate", "sampling", 41, 12345, 0))
        r = pp({"state": "running", "progress": {"done": 41, "message": "generate|links|9000|12", "seq": 1, "total": 100}})  # the shape the real bridge answers (measured)
        self.assertEqual((r["stage"], r["sub"], r["pct"], r["cells"], r["areas"]), ("generate", "links", 41, 9000, 12))
        self.assertEqual(pp({"progress": [5, 10, "checks||"]})["pct"], 50)
        self.assertEqual(pp({"progress": "save"})["stage"], "save")
        self.assertIsNone(pp({"state": "running"}))
        self.assertIsNone(pp({"progress": {"done": "x", "total": 0}}))
        self.assertEqual(pp({"progress": {"done": 400, "total": 100, "msg": ""}})["pct"], 100, "clamped")
        self.assertEqual([farm_ui.stage_phase(x) for x in ("generate", "checks", "lint", "save", "manifest", None)], ["generating", "checking", "checking", "saving", "saving", "generating"])

    def test_a_worker_row_shows_the_map_the_phase_the_generation_progress_the_areas_and_the_seconds(self):
        ui = self.make(ready=0, prefetch=12)
        ui.downloader("downloading", "3536905594")
        d, f, p = ui.worker_row(1)
        self.assertEqual((f, p), (0, "waiting on the downloader (downloading 3536905594, ready 0/12)"))
        ui.worker(1, map="gm_lakeview", phase="merging")
        self.clock.t += 3
        d, f, p = ui.worker_row(1)
        self.assertIn("gm_lakeview", d)
        self.assertEqual(p, "merging | 3s")
        ui.worker(1, phase="generating", sub="sampling", pct=50, cells=4000)
        self.clock.t += 7
        d, f, p = ui.worker_row(1)
        self.assertEqual(p, "generating sampling  50% | 4000 cells | 10s")
        self.assertEqual(f, 8 + 40)
        ui.worker(1, sub="areas", pct=100, areas=11140)
        self.assertIn("11140 areas", ui.worker_row(1)[2])
        ui.worker(1, phase="saving")
        self.assertEqual(ui.worker_row(1)[1], 96)
        ui.worker(1, map=None, phase="waiting")
        ui.downloader("done")
        self.assertEqual(ui.worker_row(1)[2], "idle (the list is finished)")

    def test_a_new_map_restarts_the_clock_and_the_progress(self):
        ui = self.make()
        ui.worker(1, map="a", phase="generating", pct=90, areas=10)
        self.clock.t += 50
        ui.worker(1, map="b", phase="loading")
        d, f, p = ui.worker_row(1)
        self.assertEqual((f, p), (5, "loading | 0s"))

    def test_the_global_row_counts_maps_and_names_the_downloader_the_queue_and_the_free_disk(self):
        ui = self.make(total=8, counts={"shipped": 3, "not_shipped": 1, "skipped": 2, "failed": 1}, ready=4)
        ui.downloader("downloading", "77")
        d, n, t, p = ui.global_row()
        self.assertEqual((d, n, t), ("navmeshed", 7, 8))
        self.assertEqual(p, "shipped 3, not-shipped 1, skipped 2, failed 1 | downloading 77 | ready 4/12 | free 194.2 GB")

    def test_the_plain_renderer_prints_a_line_when_a_phase_changes_and_at_most_one_per_interval_otherwise(self):
        ui = self.make(min_interval=10.0, global_interval=60.0)
        ui.worker(1, map="aaa", phase="loading")
        ui.tick()
        first = self.buf.getvalue().splitlines()
        self.assertTrue(any("aaa" in l and "loading" in l for l in first), first)
        n0 = len(first)
        self.clock.t += 2
        ui.tick()
        self.assertEqual(len(self.buf.getvalue().splitlines()), n0, "the elapsed seconds alone do not print inside the interval")
        ui.worker(1, phase="generating", sub="rectangles", pct=10)
        ui.tick()
        self.assertIn("generating rectangles", self.buf.getvalue().splitlines()[-1], "a phase change prints at once")
        n1 = len(self.buf.getvalue().splitlines())
        self.clock.t += 3
        ui.worker(1, pct=30)
        ui.tick()
        self.assertEqual(len(self.buf.getvalue().splitlines()), n1)
        self.clock.t += 20
        ui.tick()
        self.assertIn(" 30%", self.buf.getvalue().splitlines()[-1], "after the interval the new progress is printed")
        self.assertTrue(all(l.startswith("[farm] ") for l in self.buf.getvalue().splitlines()))

    def test_every_finished_map_prints_the_progress_line_the_band_parses(self):
        ui = self.make(total=4)
        self.counts.update({"shipped": 1})
        ui.finished()
        self.counts.update({"shipped": 2, "failed": 1})
        ui.finished()
        lines = [l for l in self.buf.getvalue().splitlines() if l.startswith("##progress")]
        self.assertEqual(len(lines), 3, "one line per finished map, also when two ended between two looks")
        self.assertEqual([l.split()[1] for l in lines], ["step=1/4", "step=2/4", "step=3/4"])
        self.assertTrue(all(' label="navmeshed" ' in l for l in lines))
        self.assertEqual(lines[-1], '##progress step=3/4 label="navmeshed" ok=2 fail=1')

    def test_the_mode_falls_back_to_plain_without_a_terminal_or_with_the_flag_and_tqdm_is_used_when_forced(self):
        ui, mode, why = farm_ui.make_ui("auto", 2, 3, out=io.StringIO())
        self.assertEqual(mode, "plain")
        self.assertIn("not a terminal", why)
        ui, mode, why = farm_ui.make_ui("plain", 2, 3, out=io.StringIO())
        self.assertEqual(mode, "plain")

        try:
            import tqdm  # noqa: F401
        except ImportError:
            return

        ui, mode, why = farm_ui.make_ui("tqdm", 2, 3, out=io.StringIO())
        self.assertEqual(mode, "tqdm")
        ui.stop()

    def test_the_tqdm_renderer_draws_one_bar_per_worker_and_the_global_bar(self):
        try:
            import tqdm
        except ImportError:
            self.skipTest("tqdm is not installed")

        ui = self.make(farm_ui.TqdmUI, n=2, total=3, counts={"shipped": 1, "not_shipped": 0, "skipped": 0, "failed": 0}, tqdm_mod=tqdm)
        ui.worker(1, map="gm_construct", phase="generating", sub="links", pct=60, areas=2606)
        ui.worker(2, map="gm_lakeview", phase="loading")
        ui.tick()
        ui.stop()
        txt = self.buf.getvalue()

        for want in ("w1", "gm_construct", "generating links  60%", "2606 areas", "w2", "gm_lakeview", "loading", "navmeshed: 1/3", "shipped 1, not-shipped 0, skipped 0, failed 0"):
            self.assertIn(want, txt)


# ----------------------------------------------------------------------------------------------------------------------------------------------------
# NAVFARM2: the downloader goes ahead (prefetch), the pre-unzip stage prepares maps, the workers never wait when a ready map exists


class GateHub(FakeHub):
    """A fake hub whose job for `gate_map` keeps running until `gate` is set (a slow worker)."""

    def __init__(self, *a, gate_map=None, **kw):
        FakeHub.__init__(self, *a, **kw)
        self.gate_map, self.gate = gate_map, threading.Event()

    def call(self, tool, args=None, timeout=1):
        if tool == "lua_job_status":
            time.sleep(0.01)

        return FakeHub.call(self, tool, args, timeout)

    def t_lua_job_status(self, a):
        if "id" in a and self.jobs[a["id"]]["real"] == self.gate_map and not self.gate.is_set():
            return {"state": "running", "progress": {"done": 40, "total": 100, "msg": "generate|links|9000|0"}}

        return FakeHub.t_lua_job_status(self, a)


class StagedSource(farm.LocalSource):
    """A local source with a download stage (counted, optionally slow) and an unzip stage that builds the addon tree."""

    def __init__(self, folder, delay=0.0, unzip_delay=0.0):
        farm.LocalSource.__init__(self, folder)
        self.delay, self.unzip_delay = delay, unzip_delay
        self.downloads, self.unzips = [], []
        self.lock = threading.Lock()

    def download(self, entry, dest_dir):
        time.sleep(self.delay)
        info = farm.LocalSource.fetch(self, entry, dest_dir)

        with self.lock:
            self.downloads.append(entry["id"])

        return info

    def unzip(self, staged):
        time.sleep(self.unzip_delay)
        tree = os.path.join(os.path.dirname(staged["bsp"]), "tree")
        os.makedirs(os.path.join(tree, "materials"), exist_ok=True)
        open(os.path.join(tree, "materials", staged["name"] + ".vmt"), "wb").write(b"v" * 20)
        staged["tree"] = tree
        staged["gma_models"] = set()

        with self.lock:
            self.unzips.append(staged["name"])

        return staged


class TestPrefetch(Tmp):
    REFERENCE = TestPipeline.REFERENCE
    setUp = TestPipeline.setUp
    run_farm = TestPipeline.run_farm
    maps_left = TestPipeline.maps_left

    def settle(self, cond, what, timeout=10.0):
        t0 = time.time()

        while time.time() - t0 < timeout:
            if cond():
                return

            time.sleep(0.02)

        self.fail("did not happen in %s s: %s" % (timeout, what))

    def more_maps(self, n):
        for k in range(n):
            make_bsp(os.path.join(self.src, "m%02d.bsp" % k), '{\n"model" "models/props/known.mdl"\n}\n', planes=bytes([k + 1]) * 20)

    def pipeline(self, source, extra):
        argv = ["run", "--source", "local:" + self.src, "--out", self.p("out"), "--data", self.p("data"), "--server-dir", self.server, "--no-mount", "--owner", "testfarm"] + list(extra)
        a = farm.parser().parse_args(argv)
        c = farm.build_ctx(a, self.sys, None)
        c.content = farm.ContentIndex({"models/props/known.mdl"}, [])
        todo = source.list()

        return a, c, todo

    def test_the_downloader_stops_at_the_prefetch_bound_and_goes_on_when_a_worker_takes_a_map(self):
        self.more_maps(7)
        src = StagedSource(self.src)
        a, c, todo = self.pipeline(src, ["--prefetch", "3", "--unzip-threads", "2"])
        self.assertEqual((a.prefetch, a.unzip_threads), (3, 2))
        threads = farm.start_pipeline(c, todo, src)
        self.settle(lambda: c.ready.qsize() == 3, "three maps ready")
        time.sleep(0.4)
        self.assertEqual(len(src.downloads), 3, "no download beyond the window while nobody takes a map: %s" % src.downloads)
        self.assertEqual(len(src.unzips), 3)
        got = farm.take_ready(c, 1.0)
        self.assertIsNotNone(got)
        self.settle(lambda: len(src.downloads) == 4, "taking one map opens one place in the window")
        time.sleep(0.3)
        self.assertEqual(len(src.downloads), 4)
        c.stop.set()

        for t in threads:
            t.join(5)

        self.assertFalse(any(t.is_alive() for t in threads))

    def test_the_ready_maps_come_in_list_order_whatever_the_unzip_threads_finish_first(self):
        self.more_maps(5)

        class Skewed(StagedSource):
            def unzip(self, staged):
                time.sleep(0.3 if staged["name"] == "aaa" else 0.0)

                return StagedSource.unzip(self, staged)

        src = Skewed(self.src)
        a, c, todo = self.pipeline(src, ["--prefetch", "20", "--unzip-threads", "3"])
        threads = farm.start_pipeline(c, todo, src)
        self.settle(lambda: c.fetch_done.is_set(), "pipeline done")
        names = []

        while True:
            it = farm.take_ready(c, 0.2)

            if it is None:
                break

            names.append(it["name"])

        self.assertEqual(names, [t["name"] for t in todo], "the lowest list position is taken first (deterministic)")

    def test_a_slow_worker_does_not_hold_up_the_pre_unzip_stage_and_the_next_map_is_taken_at_once(self):
        src = StagedSource(self.src)
        hub = GateHub(self.sys, self.server, gate_map="aaa")
        holder = {}

        def go():
            holder["r"] = self.run_farm(extra=["--workers", "1", "--prefetch", "12", "--unzip-threads", "2"], hub=hub, source=src)

        th = threading.Thread(target=go)
        th.start()

        def status(n):
            try:
                return farm.Ledger(os.path.join(self.p("out"), "farm_ledger.json")).status(n)
            except (OSError, ValueError):
                return None

        self.settle(lambda: status("aaa") == "running", "aaa running")
        self.settle(lambda: status("bbb") == "fetched" and status("ccc") == "fetched", "the next maps are downloaded, unzipped and pre-checked while the worker is busy")
        self.assertEqual(status("aaa"), "running", "the worker is still on the first map")
        q = os.path.join(self.p("data"), "queue")

        for n in ("bbb", "ccc"):
            self.assertTrue(os.path.isdir(os.path.join(q, n, "tree")), "the unzipped folder of %s is ready" % n)

        self.assertIn("geometry_hash", farm.Ledger(os.path.join(self.p("out"), "farm_ledger.json")).get("bbb")["prefilter"], "the map hash and the pre-filter were done ahead")
        hub.gate.set()
        th.join(30)
        rc, hub, c, led = holder["r"]
        self.assertEqual(rc, 0)

        for n in ("bbb", "ccc"):
            self.assertLess(led.get(n)["timings"]["wait_s"], 0.5, "%s: a ready map is taken without waiting" % n)

        self.assertEqual(os.listdir(q), [], "staged folders are deleted when their map is done")

    def test_the_worker_that_finds_the_queue_empty_waits_and_says_it_waits_on_the_downloader(self):
        events = []

        class Rec(farm_ui.NullUI):
            def worker(self, idx, **kw):
                events.append((idx, kw))

        src = StagedSource(self.src, delay=0.4)
        a, c, todo = self.pipeline(src, ["--prefetch", "5", "--unzip-threads", "1"])
        c.ui = Rec()
        threads = farm.start_pipeline(c, todo, src)
        w = farm.Worker(1, c)
        item = None
        t0 = time.time()

        while item is None and time.time() - t0 < 10:
            item = w.next_item()

        self.assertIsNotNone(item)
        self.assertGreater(item["wait_s"], 0.3, "the first map took the downloader 0.4 s: the worker waited")
        self.assertTrue(any(kw.get("phase") == "waiting" for _i, kw in events), events)
        c.stop.set()

        for t in threads:
            t.join(5)

    def test_only_one_download_runs_at_a_time(self):
        self.more_maps(6)
        active, peak = [0], [0]
        lock = threading.Lock()

        class Counting(StagedSource):
            def download(self, entry, dest_dir):
                with lock:
                    active[0] += 1
                    peak[0] = max(peak[0], active[0])

                try:
                    return StagedSource.download(self, entry, dest_dir)
                finally:
                    with lock:
                        active[0] -= 1

        src = Counting(self.src, delay=0.05)
        a, c, todo = self.pipeline(src, ["--prefetch", "20", "--unzip-threads", "3"])
        threads = farm.start_pipeline(c, todo, src)
        self.settle(lambda: c.fetch_done.is_set(), "pipeline done")
        self.assertEqual(peak[0], 1, "ONE downloader (owner rule: one steamcmd at a time)")


class TestConsoleInTheFarm(Tmp):
    REFERENCE = TestPipeline.REFERENCE
    setUp = TestPipeline.setUp
    run_farm = TestPipeline.run_farm
    maps_left = TestPipeline.maps_left

    def test_the_progress_the_job_reports_drives_the_worker_bars_and_every_map_prints_a_progress_line(self):
        buf, uis = io.StringIO(), []
        real = farm_ui.make_ui

        class Rec(farm_ui.PlainUI):
            def __init__(self, *a, **kw):
                farm_ui.PlainUI.__init__(self, *a, **kw)
                self.events = []

            def worker(self, idx, **kw):
                self.events.append((idx, dict(kw)))
                farm_ui.PlainUI.worker(self, idx, **kw)

        def fake_make_ui(mode, n, total, out=None, **kw):
            ui = Rec(n, total, out=buf, **kw)
            uis.append(ui)

            return ui, "plain", "test"

        farm_ui.make_ui = fake_make_ui
        hub = GateHub(self.sys, self.server, gate_map="aaa")
        holder = {}
        th = threading.Thread(target=lambda: holder.__setitem__("r", self.run_farm(extra=["--workers", "1"], hub=hub)))

        try:
            th.start()
            t0 = time.time()

            while time.time() - t0 < 10 and not (uis and any(kw.get("sub") == "links" for _i, kw in uis[0].events)):
                time.sleep(0.05)

            self.assertTrue(uis and any(kw.get("sub") == "links" and kw.get("pct") == 40 and kw.get("cells") == 9000 and kw.get("phase") == "generating" for _i, kw in uis[0].events), "the job's progress reached the bar")
            self.assertIn("generating links  40%", "\n".join(uis[0].lines()))
            hub.gate.set()
            th.join(30)
        finally:
            farm_ui.make_ui = real

        rc, hub, c, led = holder["r"]
        self.assertEqual(rc, 0)
        phases = [kw.get("phase") for _i, kw in uis[0].events if kw.get("phase")]

        for want in ("merging", "loading", "generating", "saving", "waiting"):
            self.assertIn(want, phases)

        prog = [l for l in buf.getvalue().splitlines() if l.startswith("##progress")]
        self.assertEqual([l.split()[1] for l in prog], ["step=1/3", "step=2/3", "step=3/3"])
        self.assertEqual(prog[-1], '##progress step=3/3 label="navmeshed" ok=3 fail=0')


if __name__ == "__main__":
    unittest.main(verbosity=1)
