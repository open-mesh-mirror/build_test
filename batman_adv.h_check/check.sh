#! /bin/sh

cd "$(dirname "$0")" || exit 1
. ../testhelpers/header_check.sh

HEADER="batman_adv.h"
HEADER_PATHS="include/uapi/linux/batman_adv.h batman_adv.h"

compare_header main batman-adv main batctl main
compare_header stable batman-adv stable batctl stable
compare_header alfred.main batman-adv main alfred main
