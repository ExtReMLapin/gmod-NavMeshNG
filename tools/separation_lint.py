"""NavMeshNG separation lint (NGFIX N1): this addon never names the soldier addon outside lua/navmeshng/bridge.lua.

Fails (exit 1) when
  * a .lua file of lua/ other than bridge.lua contains GSOL, gsol_, GryNav or grynav outside a comment
    (a comment may say "the soldier addon's gsol_ladders": the words are documentation, not code);
  * bridge.lua asks the host for a setting whose name starts with navmeshng_ (a setting of the soldier is gsol_*:
    the automatic rename of the split once turned them into navmeshng_* and the soldier's switches went silently off).

Usage: python -I tools/separation_lint.py [repo root]      (standard library only)
"""
import os
import re
import sys

SOLDIER_WORDS = re.compile(r"GSOL|gsol_|GryNav|grynav")
HOST_CVAR_CALL = re.compile(r"(?:SoldierCvar|Host\.Cvar|\bh\.Cvar)\s*\(\s*([\"'])(navmeshng_[A-Za-z0-9_]*)\1")


def code_of(text):
    """The text of a Lua file with its comments blanked out (same length, line breaks kept); strings stay."""
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        if c in "\"'":
            j = i + 1
            while j < n and text[j] != c and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            out.append(text[i:j + 1])
            i = j + 1
        elif text.startswith("--", i):
            m = re.match(r"--\[(=*)\[", text[i:])
            if m:
                end = text.find("]" + m.group(1) + "]", i)
                end = n if end < 0 else end + len(m.group(1)) + 2
            else:
                end = text.find("\n", i)
                end = n if end < 0 else end
            out.append(re.sub(r"[^\n]", " ", text[i:end]))
            i = end
        else:
            out.append(c)
            i += 1
    return "".join(out)


def check_text(text, is_bridge):
    """[(line number, message)] for one file."""
    problems = []
    code = code_of(text)
    if not is_bridge:
        for number, line in enumerate(code.split("\n"), 1):
            m = SOLDIER_WORDS.search(line)
            if m:
                problems.append((number, "names the soldier addon (%s) outside bridge.lua: %s" % (m.group(0), line.strip()[:100])))
    else:
        for number, line in enumerate(code.split("\n"), 1):
            m = HOST_CVAR_CALL.search(line)
            if m:
                problems.append((number, "asks the host for %s: a setting of the soldier is named gsol_*" % m.group(2)))
    return problems


def check_tree(root):
    """[(path, line, message)] for every .lua file under root/lua."""
    found = []
    for folder, _, names in os.walk(os.path.join(root, "lua")):
        for name in sorted(names):
            if not name.endswith(".lua"):
                continue
            path = os.path.join(folder, name)
            with open(path, encoding="utf-8", errors="replace") as f:
                text = f.read()
            for number, message in check_text(text, name == "bridge.lua"):
                found.append((os.path.relpath(path, root).replace("\\", "/"), number, message))
    return found


def main(argv):
    root = argv[1] if len(argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
    found = check_tree(root)
    for path, number, message in found:
        print("%s:%d: %s" % (path, number, message))
    print("separation_lint: %d problem(s)" % len(found))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
