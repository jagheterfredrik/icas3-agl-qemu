#!/usr/bin/env python3
"""Predefined rsi-mockup elements from carapp-sdk's emulator fixtures
(a copy is in mockup/fixtures/, MIT, from the ICAS3 Car-App SDK).

  tools/gen-mockup.py [FIXTURES_DIR]   (default mockup/fixtures)

For every service in overlay/usr/lib/qemu/rsi-mockup.list, writes the
fixtures' elements to build/overlay/lge/app_ro/sai/mockup/<service>/<resource>.json,
where rsi-mockup loads them (patch-rootfs.sh copies them in). Services with
their own directory under overlay/lge/app_ro/sai/mockup are left to it, and
resources without fixtures get elements generated from the spec. The fixtures'
short ids become UUIDs (the HMI's RSI client wants them), and references to
them ("/hvac/zones/z-fl") become reference objects ({id, name, uri}): the
emulator takes URI strings, the HMI only objects.
"""
import glob, json, os, shutil, sys, uuid

QEMU = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FIX = sys.argv[1] if len(sys.argv) > 1 else os.path.join(QEMU, 'mockup', 'fixtures')
LIST = os.path.join(QEMU, 'overlay', 'usr', 'lib', 'qemu', 'rsi-mockup.list')
OWN = os.path.join(QEMU, 'overlay', 'lge', 'app_ro', 'sai', 'mockup')
OUT = os.path.join(QEMU, 'build', 'overlay', 'lge', 'app_ro', 'sai', 'mockup')

listed = {}  # lower-case name -> name as listed
for line in open(LIST):
    line = line.split('#')[0].strip()
    if line:
        name = line.split(':')[0].lstrip('@')
        listed[name.lower()] = name

fixtures = {}  # listed name -> {resource: [elements]}
for f in sorted(glob.glob(os.path.join(FIX, '*.json'))):
    for svc, res in json.load(open(f)).get('services', {}).items():
        name = listed.get(svc.lower())
        if name and isinstance(res, dict) and not os.path.isdir(os.path.join(OWN, name)):
            fixtures.setdefault(name, {}).update(res)

uris = {}  # fixture uri (any case) -> reference object
for svc, resources in fixtures.items():
    for res, elems in resources.items():
        for e in elems:
            new = str(uuid.uuid5(uuid.NAMESPACE_URL, f'qemu-mockup/{svc}/{res}/{e["id"]}'))
            ref = {'id': new, 'name': e.get('name', ''), 'uri': f'/{svc}/{res}/{new}'}
            for s in (svc, svc.lower()):
                uris[f'/{s}/{res}/{e["id"]}'] = ref
            e['id'], e['uri'] = new, f'/{svc}/{res}/{new}'

def relink(v):
    if isinstance(v, str):
        return uris.get(v, v)
    if isinstance(v, list):
        return [relink(x) for x in v]
    if isinstance(v, dict):
        return {k: v[k] if k in ('id', 'uri') else relink(x) for k, x in v.items()}
    return v

shutil.rmtree(OUT, ignore_errors=True)
for svc, resources in sorted(fixtures.items()):
    os.makedirs(os.path.join(OUT, svc))
    for res, elems in resources.items():
        with open(os.path.join(OUT, svc, res + '.json'), 'w') as f:
            json.dump([relink(e) for e in elems], f, indent=1)
    print(f'  {svc}: {", ".join(sorted(resources))}')
