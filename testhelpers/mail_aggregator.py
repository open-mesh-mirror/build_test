#! /usr/bin/python3
"""Collect test results in an SQLite database and mail a summary."""

import argparse
import os
import re
import sqlite3
import subprocess
import sys
from contextlib import closing
from email.message import EmailMessage

SENDMAIL = '/usr/sbin/sendmail'


def connect(dbfile):
    # the parallel build jobs of checkstuff.sh write at the same time
    return closing(sqlite3.connect(dbfile, timeout=600))


def read_log(fname):
    with open(fname, encoding='utf-8', errors='replace') as f:
        return f.read()


def underline(title):
    return '-' * min(len(title), 75)


def create(args):
    if os.path.exists(args.db):
        os.unlink(args.db)

    with connect(args.db) as con, con:
        con.execute('CREATE TABLE logs (branch, name, log, longlog)')
        con.execute('CREATE TABLE buildtests (branch, version, config)')
        con.execute('CREATE UNIQUE INDEX buildtests_unique '
                    'ON buildtests(branch, version, config)')

    return 0


def add(args):
    log = read_log(args.log)
    longlog = read_log(args.longlog)

    with connect(args.db) as con, con:
        con.execute('INSERT INTO logs VALUES (?, ?, ?, ?)',
                    (args.branch, args.name, log, longlog))

    return 0


def add_buildtests(args):
    """Register a build test; fails when it was already registered."""
    try:
        with connect(args.db) as con, con:
            con.execute('INSERT INTO buildtests VALUES (?, ?, ?)',
                        (args.branch, args.version, args.config))
    except sqlite3.IntegrityError:
        return 1

    return 0


def send(args):
    with connect(args.db) as con:
        names = con.execute('SELECT branch, name FROM logs '
                            'ORDER BY name').fetchall()
        logs = con.execute('SELECT branch, name, log FROM logs '
                           'GROUP BY log ORDER BY name').fetchall()
        failcount = dict(con.execute('SELECT branch, COUNT(*) FROM logs '
                                     'GROUP BY branch'))
        buildcount = dict(con.execute('SELECT branch, COUNT(*) '
                                      'FROM buildtests GROUP BY branch'))
        versioncount = dict(con.execute('SELECT branch, '
                                        'COUNT(DISTINCT version) '
                                        'FROM buildtests GROUP BY branch'))
        configcount = dict(con.execute('SELECT branch, '
                                       'COUNT(DISTINCT config) '
                                       'FROM buildtests GROUP BY branch'))

    if not names:
        return 0

    branches = sorted(set(failcount) | set(buildcount) |
                      set(versioncount) | set(configcount))

    log_list = []
    for branch, name, log in logs:
        title = f'{branch}: {name}'
        full_log = re.sub(r'^', '    ', log, flags=re.MULTILINE).rstrip()
        log_list.append(f'{title}\n{underline(title)}\n\n{full_log}')

    mail = []
    mail.append('Name of failed tests\n')
    mail.append('====================\n')
    mail.append('\n')

    for b in branches:
        name_list = [f' * {name}' for branch, name in names if branch == b]
        if not name_list:
            continue

        mail.append(f'{b}\n{underline(b)}\n\n' + '\n'.join(name_list) +
                    '\n\n')

    mail.append('\n')
    mail.append('Output of different failed tests\n')
    mail.append('================================\n')
    mail.append('\n')
    mail.append('\n\n'.join(log_list) + '\n')
    mail.append('\n\n')
    mail.append('Statistics\n')
    mail.append('==========\n')

    for b in branches:
        mail.append(f'\n{b}\n{underline(b)}\n\n')
        mail.append(f'Failed tests:          {failcount.get(b, 0):8d}\n')
        mail.append(f'Started build tests:   {buildcount.get(b, 0):8d}\n')
        mail.append(f'Tested Linux versions: {versioncount.get(b, 0):8d}\n')
        mail.append(f'Tested configs:        {configcount.get(b, 0):8d}\n')

    mail.append('\n')

    msg = EmailMessage()
    msg['Subject'] = args.subject
    msg['From'] = args.mail_from
    msg['To'] = args.mail_to
    # 8bit keeps compiler output readable in the raw mail
    msg.set_content(''.join(mail), cte='8bit')

    subprocess.run([SENDMAIL, '-t'], input=msg.as_bytes(), check=True)

    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('db', help='SQLite database file')
    commands = parser.add_subparsers(dest='command', required=True)

    p = commands.add_parser('create', help='create a new, empty database')
    p.set_defaults(func=create)

    p = commands.add_parser('add', help='add the log of a failed test')
    p.add_argument('branch')
    p.add_argument('name')
    p.add_argument('log', help='file with the short log')
    p.add_argument('longlog', help='file with the full log')
    p.set_defaults(func=add)

    p = commands.add_parser('add_buildtests',
                            help='register a build test, fails if known')
    p.add_argument('branch')
    p.add_argument('version')
    p.add_argument('config')
    p.set_defaults(func=add_buildtests)

    p = commands.add_parser('send', help='mail the collected results')
    p.add_argument('mail_from', metavar='from')
    p.add_argument('mail_to', metavar='to')
    p.add_argument('subject')
    p.set_defaults(func=send)

    args = parser.parse_args()
    return args.func(args)


if __name__ == '__main__':
    sys.exit(main())
