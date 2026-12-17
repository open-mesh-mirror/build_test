#! /usr/bin/python3
"""Check the global symbols of the built batman-adv object files.

unused     symbols which are defined but not used by any other object
namespace  symbols without batadv_ or __batadv_ prefix
kerneldoc  batadv symbols which are not in the list of documented symbols
"""

import argparse
import os
import subprocess
import sys

IGNORE = {
    'unused': {
        'cleanup_module',
        'init_module',
        'batadv_send_skb_prepare_unicast_4addr',
        'batadv_send_skb_packet',
        'batadv_gw_node_get',
        'batadv_get_real_netdev',
        'batadv_is_cfg80211_hardif',
        'batadv_forw_packet_is_rebroadcast',
        '__tracepoint_batadv_dbg',
        '__probestub_batadv_dbg',
        '__SCK__tp_func_batadv_dbg',
        '__SCT__tp_func_batadv_dbg',
        '__traceiter_batadv_dbg',
        'batadv_tt_global_entry_put',
        'batadv_tt_global_entry_release',
        'batadv_send_skb_unicast',
        'batadv_tt_global_hash_count',
        'batadv_tt_global_hash_find',
        '__batadv_br_ip_list_check',
        '__batadv_get_real_netdev',
        'batadv_hardif_get_wifi_flags',
    },
    'namespace': {
        '__tracepoint_batadv_dbg',
        '__probestub_batadv_dbg',
        '__SCK__tp_func_batadv_dbg',
        '__SCT__tp_func_batadv_dbg',
        '__traceiter_batadv_dbg',
        'cleanup_module',
        'init_module',
        '__batadv_br_ip_list_check',
    },
    'kerneldoc': {
        'batadv_broadcast_addr',
        'batadv_event_workqueue',
        'batadv_hardif_list',
        'batadv_hardif_generation',
        'batadv_hard_if_notifier',
        'batadv_link_ops',
        'batadv_netlink_family',
        'batadv_routing_algo',
        'batadv_version_name',
    },
}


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
    parser.add_argument('check', choices=sorted(IGNORE))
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

    found -= IGNORE[args.check]

    for symbol in sorted(found):
        print(symbol)

    return 1 if found else 0


if __name__ == '__main__':
    sys.exit(main())
