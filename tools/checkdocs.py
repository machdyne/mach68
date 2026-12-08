#!/usr/bin/env python3
# mach68 (from mach65) -- the documents name files; this checks that they exist.
# A name counts if it is in backticks and begins with one of the
# repository's directories. Names with <, *, { or ... in them are
# patterns and are skipped, as is everything under build/.
import glob, os, re, sys
TOP = ("rtl/", "model/", "sim/", "tools/", "shell/", "boards/", "roms/", "docs/", "third_party/")
bad = 0
for doc in ["README.md"] + sorted(glob.glob("docs/*.md")):   # (shell/ext READMEs are mach65's, in its layout: docs/reuse.md)
    for name in re.findall(r"`([^`\s]+)`", open(doc).read()):
        if not name.startswith(TOP) or re.search(r"[<*{]|\.\.\.", name): continue
        if not os.path.exists(name.rstrip("/")):
            print("%s: %s is not there" % (doc, name)); bad += 1
print("docs: %s" % ("every file named exists" if not bad else "%d names wrong" % bad))
sys.exit(1 if bad else 0)
