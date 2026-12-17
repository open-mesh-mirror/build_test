#! /usr/bin/python3


import sys


def fix_file(f):
    lines = f.readlines()
    t = []
    accept = True

    for line in lines:
        if 'UGLY_HACK' in line:
            if 'UGLY_HACK_NEW' in line:
                accept = True
            elif 'UGLY_HACK_OLD' in line:
                accept = False
            elif 'UGLY_HACK_STOP' in line:
                accept = True

            continue

        if not accept:
            continue

        t.append(line)

    f.seek(0)
    f.truncate()

    f.write(''.join(t))



def main():
    for fname in sys.argv[1:]:
        with open(fname, "r+") as f:
            fix_file(f)


if __name__ == '__main__':
    main()
