#! /usr/bin/python3
"""Check the global symbols of the built batman-adv object files.

unused     symbols which are defined but not used by any other object
namespace  symbols without batadv_ or __batadv_ prefix
kerneldoc  batadv symbols which are not in the list of documented symbols

Known symbols are listed in suppressions/symbols-<check>.
"""

import argparse
import os
import subprocess
import sys

SUPPRESSIONS = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                            '..', 'suppressions')
CHECKS = ('kerneldoc', 'namespace', 'unused')


def read_suppressions(check):
    fname = os.path.join(SUPPRESSIONS, f'symbols-{check}')
    with open(fname) as f:
        return {line.strip() for line in f
                if line.strip() and not line.startswith('#')}


def build_path():
    for path in ('build/net/batman-adv', 'net/batman-adv'):
        if os.path.isdir(path):
            return path

    return '.'


def object_files(path):
    skip = {'batman-adv.o', 'batman-adv.mod.o'}

    return sorted(os.path.join(path, f) for f in os.listdir(path)
                  if f.endswith('.o') and f not in skip)


def nm_symbols(objs, flag):
    out = subprocess.run(['nm', '-g', flag, *objs], check=True,
                         capture_output=True, text=True).stdout

    # skip the "file.o:" headers and empty lines between objects
    return {line.split()[-1] for line in out.splitlines()
            if len(line.split()) >= 2}


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('check', choices=CHECKS)
    parser.add_argument('documented', nargs='*',
                        help='documented symbols (kerneldoc only)')
    args = parser.parse_args()

    objs = object_files(build_path())
    if not objs:
        return 0

    defined = nm_symbols(objs, '--defined-only')

    if args.check == 'unused':
        found = defined - nm_symbols(objs, '--undefined-only')
    elif args.check == 'namespace':
        found = {s for s in defined
                 if not s.startswith(('batadv_', '__batadv_'))}
    else:
        found = {s for s in defined if s.startswith('batadv')}
        found -= set(args.documented)

    found -= read_suppressions(args.check)

    for symbol in sorted(found):
        print(symbol)

    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
