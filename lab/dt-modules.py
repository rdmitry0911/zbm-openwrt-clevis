#!/usr/bin/env python3
"""Modules of a kernel's tree that a device tree needs: every module whose
of: alias matches a compatible of the tree, with its dependencies.

  dt-modules.py MODDIR TREE.dts(preprocessed)|TREE.dtb [EXTRA_MODULE...]
Prints module paths (relative to MODDIR), dependencies first."""
import fnmatch, os, re, subprocess, sys

moddir, tree, extra = sys.argv[1], sys.argv[2], sys.argv[3:]
if tree in ('-', '/dev/null'):
    src = ''                       # no tree: the extra modules alone
elif tree.endswith('.dts'):
    src = open(tree).read()
else:
    src = subprocess.check_output(['dtc', '-I', 'dtb', '-O', 'dts', tree], text=True)

# every compatible of the tree (disabled nodes too: a board file may enable
# them, and a module more costs little)
compats = set()
for m in re.finditer(r'compatible\s*=\s*((?:"[^"]*"\s*,?\s*)+);', src):
    for c in re.findall(r'"([^"]*)"', m.group(1)):
        compats.add(c)

aliases = []
for line in open(os.path.join(moddir, 'modules.alias')):
    parts = line.split()
    if len(parts) == 3 and parts[1].startswith('of:'):
        aliases.append((parts[1], parts[2]))
deps = {}
for line in open(os.path.join(moddir, 'modules.dep')):
    k, _, v = line.partition(':')
    deps[k.strip()] = v.split()
byname = {os.path.basename(p).split('.ko')[0].replace('-', '_'): p for p in deps}

want = set()
for c in compats:
    for pat, mod in aliases:
        if fnmatch.fnmatchcase(f'of:NnameTtypeC{c}', pat) or fnmatch.fnmatchcase(f'of:NnameTtypeC{c}C', pat):
            want.add(mod.replace('-', '_'))
want |= {e.replace('-', '_') for e in extra}

order, seen = [], set()
def add(p):
    if p in seen:
        return
    seen.add(p)
    for d in deps.get(p, []):
        add(d)
    order.append(p)
missing = []
for n in sorted(want):
    p = byname.get(n)
    if p: add(p)
    else: missing.append(n)
print('\n'.join(order))
print(f'# {len(compats)} compatibles, {len(want)} modules wanted, {len(order)} with dependencies; not modules (built in or absent): {" ".join(missing)}', file=sys.stderr)
