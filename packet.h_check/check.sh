#! /bin/sh

cd "$(dirname "$0")" || exit 1
. ../testhelpers/header_check.sh

HEADER="batadv_packet.h"
HEADER_PATHS="include/uapi/linux/batadv_packet.h batadv_packet.h net/batman-adv/packet.h packet.h"

compare_header main batman-adv main batctl main
compare_header stable batman-adv stable batctl stable
