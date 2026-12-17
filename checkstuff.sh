#! /bin/bash

cd "$(dirname "$0")" || exit 1

TO=${TO:="$(whoami)"}
FROM=${FROM:="$(whoami)"}
REMOTE=${REMOTE:="git+ssh://git@git.open-mesh.org/batman-adv.git"}
JOBS=${JOBS:=$(nproc || echo 1)}
TESTBRANCHES="${TESTBRANCHES:="main stable"}"
SUBMIT_NET_NEXT_BRANCH=${SUBMIT_NET_NEXT_BRANCH:="main"}
SUBMIT_NET_BRANCH=${SUBMIT_NET_BRANCH:="stable"}

BUILD_RUNS=${BUILD_RUNS:=1}
CONFIGS_PER_RUN=${CONFIGS_PER_RUN:=4}
LINUX_VERSIONS_PER_RUN=${LINUX_VERSIONS_PER_RUN:=0}
MAX_BUILDTIME_PER_BRANCH=${MAX_BUILDTIME_PER_BRANCH:=725328000}

. linux-versions

WORKDIR="$(mktemp -d -p "$(pwd)")" || exit 1
trap 'rm -rf "${WORKDIR}"' EXIT
TMPNAME=${TMPNAME:="${WORKDIR}/tree"}
LOG="${WORKDIR}/log"
LOGFULL="${WORKDIR}/logfull"

SPARSE="$(pwd)/linux-build/sparse/sparse"
SMATCH="$(pwd)/linux-build/smatch/smatch"
BRACKET="$(pwd)/testhelpers/bracket_align.py"
LINUXNEXT="$(pwd)/linux-next"
CHECKPATCH="${LINUXNEXT}/scripts/checkpatch.pl"
KERNELDOC="${LINUXNEXT}/scripts/kernel-doc"
CHECK_SYMBOLS="$(pwd)/testhelpers/check_symbols.py"
IWYU_KERNEL_MAPPINGS="$(pwd)/testhelpers/kernel_mappings.iwyu"
FIX_INCLUDE_SORT="$(pwd)/testhelpers/fix_includes_sort.py"
UGLY_HACK_FILTER="$(pwd)/testhelpers/ugly_hack_filter.py"
SUPPRESSIONS="$(pwd)/suppressions"

MAIL_AGGREGATOR="$(pwd)/testhelpers/mail_aggregator.py"
DB="${WORKDIR}/error.db"
LINUX_HEADERS="$(pwd)/linux-build/linux"
GENERATE_CONFIG="$(pwd)/testhelpers/generate_config_params.py"
GENERATE_LINUX_VERSIONS="$(pwd)/testhelpers/generate_linux_versions.py"

MAKE="/usr/bin/make"

# Only valid for the current linux-build image, generate_linux_headers.sh
# clears it.
CCACHE_DIR="$(pwd)/ccache"
# Since linux 6.13, external modules are compiled from their own directory.
# With paths relative to base_dir, the random TMPNAME then still gives hits
# in later runs. The directory is also part of the debug info, don't hash it.
CCACHE_BASEDIR="$(pwd)"
CCACHE_NOHASHDIR=1
# avoids the extra preprocessor run on a cache miss
CCACHE_DEPEND=1
export CCACHE_DIR CCACHE_BASEDIR CCACHE_NOHASHDIR CCACHE_DEPEND

extra_flags='-Werror -D__CHECK_ENDIAN__ -DDEBUG'
export LANG=C.UTF-8

check_external()
{
	if [ ! -x "${CHECKPATCH}" ] || [ ! -x "${KERNELDOC}" ]; then
		echo "Required tool checkpatch and kernel-doc missing:"
		echo "    ./create_linux_next.sh"
		exit 1
	fi

	for linux_name in ${LINUX_VERSIONS} ${LINUX_DEFAULT_VERSION}; do
		if [ ! -d "${LINUX_HEADERS}/${linux_name}" ]; then
			echo "Required linux header for ${linux_name} missing:"
			echo "    ./generate_linux_headers.sh"
			echo "    mkdir -p linux-build"
			echo "    mount -o loop linux-build.img linux-build"
			exit 1
		fi
	done

	if [ ! -x "${SPARSE}" ]; then
		echo "Required tool sparse missing:"
		echo "    Please remove and rebuild linux-build.img"
		exit 1
	fi

	if [ ! -x "${SMATCH}" ]; then
		echo "Required tool smatch missing:"
		echo "    Please remove and rebuild linux-build.img"
		exit 1
	fi

	if ! command -v ccache > /dev/null; then
		echo "Required tool ccache missing"
		exit 1
	fi
}

report_setup_failure()
{
	local branch="$1"
	local step="$2"
	local logfile="$3"

	"${MAIL_AGGREGATOR}" "${DB}" add "${branch}" "setup failed: ${step}" "${logfile}" "${logfile}"
}

filter_suppressed()
{
	grep -v -f <(sed -e '/^#/d' -e '/^$/d' "${SUPPRESSIONS}/$1")
}

# report BRANCH NAME LOG [LONGLOG]
#
# Add a failed test when LOG is not empty
report()
{
	local branch="$1"
	local name="$2"
	local log="$3"
	local longlog="${4:-$3}"

	if [ -s "${log}" ]; then
		"${MAIL_AGGREGATOR}" "${DB}" add "${branch}" "${name}" "${log}" "${longlog}"
	fi
}

# Kernels before 6.13 print absolute paths for the files of external modules.
# Strip the directory of the build job, so equal findings give equal logs in
# all jobs.
strip_build_dir()
{
	DIR="$(pwd)/" awk '{
		while ((i = index($0, ENVIRON["DIR"])) > 0)
			$0 = substr($0, 1, i - 1) substr($0, i + length(ENVIRON["DIR"]))
		print
	}'
}

source_path()
{
	if [ -d "net/batman-adv" ]; then
		echo "./net/batman-adv"
	else
		echo "."
	fi
}

test_coccicheck()
{
	local branch="$1"
	local path

	path="$(source_path)"

	make -s -C "${LINUXNEXT}" DEBUG_FILE=/dev/zero coccicheck MODE=report KBUILD_EXTMOD="$(pwd)/${path}" | \
		filter_suppressed coccicheck > "${LOG}"
	report "${branch}" "coccicheck" "${LOG}"
}

build_path()
{
	if [ -d "build/net/batman-adv" ]; then
		echo "./build/net/batman-adv"
	elif [ -d "net/batman-adv" ]; then
		echo "./net/batman-adv"
	else
		echo "."
	fi
}

simplify_config_string()
{
	local config="$*"

	echo "cfg: ${config//CONFIG_BATMAN_ADV_/}"
}

test_comments()
{
	local branch="$1"
	local path

	path="$(source_path)"

	grep -nE "^\s*\*.+\*/" "${path}"/*.c "${path}"/*.h &> "${LOG}"
	report "${branch}" "Multiline comment ending at a non-empty line" "${LOG}"

	grep -nE "/\*\*..*$" "${path}"/*.c "${path}"/*.h|grep -v -E '\*/$' &> "${LOG}"
	report "${branch}" "Comment starting with two asterisk non-empty line" "${LOG}"

	grep -nE "[^ ]\*/$" "${path}"/*.c "${path}"/*.h &> "${LOG}"
	report "${branch}" "Comment ending without space" "${LOG}"

	grep -nE "/\*$" "${path}"/*.c "${path}"/*.h &> "${LOG}"
	report "${branch}" "Multiline comment starting with empty line" "${LOG}"
}

test_checkpatch()
{
	local branch="$1"
	local path
	local i
	local fname
	local cp_extra_params

	path="$(source_path)"

	for i in "${path}"/* include/uapi/linux/*; do
		if [ ! -f "$i" ]; then
			continue
		fi

		fname="$(basename "$i")"
		cp_extra_params="--ignore DEPRECATED_TERM"

		if [ "${fname}" = "trace.h" ]; then
			continue
		fi

		if [ "${fname}" = "log.h" ] || [ "${fname}" = "multicast_forw.c" ]; then
			cp_extra_params="${cp_extra_params} --ignore MACRO_ARG_REUSE --ignore C_LOG_NO_NEWLINE"
		fi

		"${CHECKPATCH}" -q \
			${cp_extra_params} \
			--min-conf-desc-length=3 \
			--strict --file "$i" &> "${LOGFULL}"

		report "${branch}" "checkpatch $i" "${LOGFULL}"
	done
}

test_kerneldoc()
{
	local branch="$1"
	local path

	path="$(source_path)"

	("${KERNELDOC}" -Wall -v -none "${path}"/*.{c,h} include/uapi/linux/*.h 2>&1) | \
		grep -v '^Info: .* Scanning doc for ' &> "${LOGFULL}"
	report "${branch}" "kerneldoc" "${LOGFULL}"
}

test_brackets()
{
	local branch="$1"
	local path
	local i
	local fname

	path="$(source_path)"

	for i in "${path}"/*.c "${path}"/*.h include/uapi/linux/*; do
		fname=$(basename "$i")
		if [ "$fname" != "compat.c" ] && [ "$fname" != "compat.h" ] && [ "$fname" != "trace.h" ]; then
			"${BRACKET}" "$i" &> "${LOGFULL}"
			report "${branch}" "bracket_align $i" "${LOGFULL}"
		fi
	done
}

test_xmas_declaration()
{
	local branch="$1"
	local path

	path="$(source_path)"

	rxtree --single "${path}"/*.{c,h} | grep -v 'would change' &> "${LOGFULL}"
	report "${branch}" "reverse_xmas_tree" "${LOGFULL}"
}

test_sparse()
{
	local branch="$1"
	local linux_name="$2"
	local config="$3"

	(EXTRA_CFLAGS="$extra_flags" "${MAKE}" CHECK="${SPARSE} -Wsparse-all -Wno-declaration-after-statement -Wno-flexible-array-sizeof -Wno-flexible-array-nested -Wno-transparent-union -Wnopointer-arith -Wno-ptr-subtraction-blows -Wno-constexpr-not-const -Wno-flexible-array-array  $extra_flags" CC="ccache gcc" $config C=1 KERNELPATH="${LINUX_HEADERS}/${linux_name}" 3>&2 2>&1 1>&3 \
			|strip_build_dir \
			|filter_suppressed sparse \
			|tee "${LOG}") &> "${LOGFULL}"
	report "${branch}" "sparse ${linux_name} $(simplify_config_string "${config}")" "${LOG}" "${LOGFULL}"
}

test_unused_symbols()
{
	local branch="$1"
	local linux_name="$2"
	local config="$3"

	"${CHECK_SYMBOLS}" unused &> "${LOG}"
	report "${branch}" "unused_symbols ${linux_name} $(simplify_config_string "${config}")" "${LOG}"
}

test_wrong_namespace()
{
	local branch="$1"
	local linux_name="$2"
	local config="$3"

	"${CHECK_SYMBOLS}" namespace &> "${LOG}"
	report "${branch}" "wrong namespace symbols ${linux_name} $(simplify_config_string "${config}")" "${LOG}"
}

test_missing_kerneldoc_symbols()
{
	local branch="$1"
	local linux_name="$2"
	local config="$3"
	local path
	local documented

	path="$(source_path)"

	mapfile -t documented < <("${KERNELDOC}" -rst "${path}"/*.{c,h} include/uapi/linux/* 2>/dev/null|grep '^\.\. c:function::'|sed -e 's/[^(]* \([A-Za-z_][A-Za-z0-9_]*\) (.*/\1/')
	"${CHECK_SYMBOLS}" kerneldoc "${documented[@]}" &> "${LOG}"
	report "${branch}" "missing kerneldoc for non-static symbols ${linux_name} $(simplify_config_string "${config}")" "${LOG}"
}

test_smatch()
{
	local branch="$1"
	local linux_name="$2"
	local config="$3"
	local path

	# --succeed: a smatch error must not stop make before all files are checked
	if ! EXTRA_CFLAGS="$extra_flags" "${MAKE}" CHECK="${SMATCH} -p=kernel --two-passes --file-output --succeed $extra_flags" CC="ccache gcc" $config C=1 KERNELPATH="${LINUX_HEADERS}/${linux_name}" -j"${JOBS}" > /dev/null 2> "${LOGFULL}"; then
		"${MAIL_AGGREGATOR}" "${DB}" add "${branch}" "smatch build failed ${linux_name} $(simplify_config_string "${config}")" "${LOGFULL}" "${LOGFULL}"
	fi

	path="$(build_path)"
	cat "${path}"/*.smatch | strip_build_dir | filter_suppressed smatch > "${LOG}"
	report "${branch}" "smatch ${linux_name} $config" "${LOG}"
}

test_main_include()
{
	local branch="$1"
	local spath
	local i

	spath="$(source_path)"
	for i in "${spath}"/*.[ch]; do
		case "$(basename "$i")" in
		main.h|types.h|version.h|version.c|trace.c)
			continue
			;;
		esac

		grep -L '#[[:space:]]*include[[:space:]]*"main.h"' "$i"
	done|sed 's/^/missing include for "main.h" in /' > "${LOG}"
	report "${branch}" "main.h include missing" "${LOG}"
}

# Extract the files of a batadv branch to ${TMPNAME}/batadv and the same
# files of upstream_rev in linux-next to ${TMPNAME}/upstream
compare_upstream_extract()
{
	local branch="$1"
	local upstream_rev="$2"

	rm -rf "${TMPNAME}"
	mkdir "${TMPNAME}"

	git archive --remote="${REMOTE}" --format=tar --prefix="batadv/" "$branch" -- net/batman-adv/ Documentation/networking/batman-adv.rst | tar -x -C "${TMPNAME}"
	git archive --remote="linux-next/.git/" --format=tar --prefix="upstream/" "${upstream_rev}" -- net/batman-adv/ Documentation/networking/batman-adv.rst | tar -x -C "${TMPNAME}"

	# compare against stripped down MAINTAINERS when available
	git archive --remote="${REMOTE}" --format=tar --prefix="batadv/" "$branch" -- MAINTAINERS | tar -x -C "${TMPNAME}"
	git archive --remote="linux-next/.git/" --format=tar --prefix="upstream/" "${upstream_rev}" -- MAINTAINERS | tar -x -C "${TMPNAME}"
	if [ -r "${TMPNAME}/batadv/MAINTAINERS" ]; then
		awk '/^BATMAN ADVANCED$/{f=1};/^$/{f=0};f' "${TMPNAME}/upstream/MAINTAINERS" > "${TMPNAME}/upstream/MAINTAINERS.2"
		mv "${TMPNAME}/upstream/MAINTAINERS.2" "${TMPNAME}/upstream/MAINTAINERS"
	else
		rm -f "${TMPNAME}/upstream/MAINTAINERS"
	fi

	# Filter out usage of compat hacks
	"${UGLY_HACK_FILTER}" "${TMPNAME}/batadv/net/batman-adv/"*.c "${TMPNAME}/batadv/net/batman-adv/"*.h

	# compare against batman_adv.h
	git archive --remote="${REMOTE}" --format=tar --prefix="batadv/" "$branch" -- include/uapi/linux/batman_adv.h include/uapi/linux/batadv_packet.h | tar -x -C "${TMPNAME}"
	git archive --remote="linux-next/.git/" --format=tar --prefix="upstream/" "${upstream_rev}" -- include/uapi/linux/batman_adv.h include/uapi/linux/batadv_packet.h | tar -x -C "${TMPNAME}"
}

compare_upstream_report()
{
	local branch="$1"
	local upstream_name="$2"

	(cd "${TMPNAME}" && diff -ruN batadv upstream) | diffstat -w 71 -q -p1 > "${LOG}"
	report "${branch}" "difference between ${upstream_name} and batadv ${branch}" "${LOG}"
}

test_compare_net()
{
	local branch="$1"

	compare_upstream_extract "${branch}" "net/main"

	# only allow YEAR.RELEASE version numbers and not YEAR.RELEASE.MINOR in net.git
	sed -i 's/^#define BATADV_SOURCE_VERSION "\([0-9][0-9]*\)\.\([0-9][0-9]*\)\(\.[0-9][0-9]*\)*"/#define BATADV_SOURCE_VERSION "\1.\2"/' "${TMPNAME}/batadv/net/batman-adv/main.h"

	compare_upstream_report "${branch}" "net"
}

test_compare_net_next()
{
	local branch="$1"
	local netnext_rev
	local net_rev
	local netmerge_base
	local upstream_rev
	local upstream_name

	netnext_rev="$(git -C "linux-next" rev-parse net-next/main)"
	net_rev="$(git -C "linux-next" rev-parse net/main)"
	netmerge_base="$(git -C "linux-next" merge-base "${net_rev}" "${netnext_rev}")"

	# use net instead of net-next in case it net-next is currently frozen and everything is added to net
	if [ "${netmerge_base}" = "${netnext_rev}" ]; then
		upstream_rev="net/main"
		upstream_name="net"
	else
		upstream_rev="net-next/main"
		upstream_name="net-next"
	fi

	compare_upstream_extract "${branch}" "${upstream_rev}"

	# drop version number for now
	sed -i 's/^#define BATADV_SOURCE_VERSION "[^"]*"/#define BATADV_SOURCE_VERSION ""/' "${TMPNAME}/upstream/net/batman-adv/main.h"
	sed -i 's/^#define BATADV_SOURCE_VERSION "[^"]*"/#define BATADV_SOURCE_VERSION ""/' "${TMPNAME}/batadv/net/batman-adv/main.h"

	compare_upstream_report "${branch}" "${upstream_name}"
}

test_check_ugly_hack()
{
	local branch="$1"
	local upstream_name="$2"

	git -C "linux-next/.git/" grep 'UGLY_HACK' "batadv/${upstream_name}" > "${LOG}"
	report "${branch}" "UGLY_HACK in ${upstream_name}" "${LOG}"
}

test_headers()
{
	local branch="$1"

	rm -rf "${TMPNAME}"
	if ! git clone -b "$branch" "${REMOTE}" "${TMPNAME}" 2> "${LOG}"; then
		report_setup_failure "${branch}" "git clone for headers" "${LOG}"
		rm -rf "${TMPNAME}"
		return
	fi

	(
		cd "${TMPNAME}" || exit
		spath="$(source_path)"

		MAKE_CONFIG="CONFIG_BATMAN_ADV_DEBUG=y CONFIG_BATMAN_ADV_TRACING=y CONFIG_BATMAN_ADV_BLA=y CONFIG_BATMAN_ADV_DAT=y CONFIG_BATMAN_ADV_MCAST=y CONFIG_BATMAN_ADV_BATMAN_V=y KBUILD_SRC=${LINUX_HEADERS}/${LINUX_DEFAULT_VERSION}"

		# don't touch main.h and files which are required by linux/wait.h, packet.h
		sed -i 's/#include "main.h"/#include "main.h" \/\/ IWYU pragma: keep/' "${spath}"/*c "${spath}"/*.h
		sed -i 's/#include <generated/utsrelease.h>/#include <generated/utsrelease.h> \/\/ IWYU pragma: keep/' "${spath}"/version.c
		sed -i 's/\/\* for linux\/wait.h \*\//\/\* for linux\/wait.h \*\/ \/\/ IWYU pragma: keep/' "${spath}"/*c "${spath}"/*.h
		sed -i 's/#include <linux\/atomic.h>/#include <linux\/atomic.h> \/\/ IWYU pragma: keep/' "${spath}"/log.h "${spath}"/main.h
		echo '#include "main.h" // IWYU pragma: keep' > net/batman-adv/types.c
		echo '#include "types.h"' >> net/batman-adv/types.c
		echo 'batman-adv-y += types.o' >> net/batman-adv/Makefile

		make KERNELPATH="${LINUX_HEADERS}/${LINUX_DEFAULT_VERSION}" $MAKE_CONFIG clean
		make KERNELPATH="${LINUX_HEADERS}/${LINUX_DEFAULT_VERSION}" -j1 -k CC="iwyu -ferror-limit=1073741824 -Xiwyu --no_fwd_decls -Xiwyu --prefix_header_includes=keep -Xiwyu --no_default_mappings -Xiwyu --transitive_includes_only -Xiwyu --verbose=1 -Xiwyu --mapping_file=$IWYU_KERNEL_MAPPINGS" $MAKE_CONFIG 2> iwyu.log

		bpath="$(build_path)"

		git add -f "${bpath}" "${spath}"

		sed -i '/\/\/ for const_test_bit$/d' iwyu.log
		sed -i '/^#include ".*net\/batman-adv\/main\.h"$/d' iwyu.log
		# for log.c x86 REQUIRED_MASK
		sed -i '/^#include <asm\/cpufeatures\.h>.*$/d' iwyu.log
		"${FIX_INCLUDE_SORT}" --nosafe_headers --separate_project_includes="$(pwd)/${bpath}" < iwyu.log

		# remove extra noise
		git checkout -f -- compat-include
		git checkout -f -- net/batman-adv/Makefile
		git checkout -f -- net/batman-adv/types.h
		git checkout -f -- net/batman-adv/trace.h
		sed -i '/^#include <linux\/minmax.h>$/,+1d' net/batman-adv/trace.h

		"${FIX_INCLUDE_SORT}" --reorder --sort_only "${bpath}"/*.c "${bpath}"/*.h
		git diff > "${LOG}"
	)
	report "${branch}" "headers" "${LOG}"
	rm -rf "${TMPNAME}"
}

# build_job BRANCH LINUX_NAME CONFIG DIR
#
# Run the build tests for one linux version and config in DIR. The make calls
# are serial, so the order of the warnings stays the same. Several jobs run in
# parallel instead.
build_job()
{
	local branch="$1"
	local linux_name="$2"
	local config="$3"
	local dir="$4"
	local LOG="${dir}.log"
	local LOGFULL="${dir}.logfull"

	mkdir "${dir}"
	tar -xf "${TMPNAME}.tar" -C "${dir}"
	cd "${dir}" || return

	test_sparse "${branch}" "${linux_name}" "${config}"
	test_unused_symbols "${branch}" "${linux_name}" "${config}"
	test_wrong_namespace "${branch}" "${linux_name}" "${config}"

	if [ "$branch" != "${SUBMIT_NET_BRANCH}" ]; then
		test_missing_kerneldoc_symbols "${branch}" "${linux_name}" "${config}"
	fi

	if [ "${LINUX_DEFAULT_VERSION}" = "${linux_name}" ]; then
		"${MAKE}" $config KERNELPATH="${LINUX_HEADERS}/${linux_name}" clean > /dev/null
		test_smatch "${branch}" "${linux_name}" "${config}"
	fi

	rm -rf "${dir}" "${LOG}" "${LOGFULL}"
}

test_builds()
{
	local branch="$1"
	local linux_test_versions
	local c
	local config
	local linux_name
	local job=0

	linux_test_versions="$("${GENERATE_LINUX_VERSIONS}" "${LINUX_VERSIONS_PER_RUN}" ${LINUX_VERSIONS})"
	for c in `"${GENERATE_CONFIG}" "${CONFIGS_PER_RUN}" BLA DAT DEBUG TRACING MCAST BATMAN_V`; do
		config="`echo $c|sed 's/\+/ /g'`"

		for linux_name in ${linux_test_versions}; do
			"${MAIL_AGGREGATOR}" "${DB}" add_buildtests "${branch}" "${linux_name}" "${c}" || continue

			while [ "$(jobs -pr | wc -l)" -ge "${JOBS}" ]; do
				wait -n
			done

			build_job "${branch}" "${linux_name}" "${config}" "${WORKDIR}/build-${job}" &
			job=$((job + 1))
		done
	done
	wait
}

testbranch()
{
	local branch="$1"

	if ! git archive --remote="${REMOTE}" --format=tar "$branch" > "${TMPNAME}.tar" 2> "${LOG}"; then
		report_setup_failure "${branch}" "git archive" "${LOG}"
		rm -f "${TMPNAME}.tar"
		return
	fi

	(
		# external repo tests
		if [ "$branch" == "${SUBMIT_NET_NEXT_BRANCH}" ]; then
			test_compare_net_next "${branch}"
			test_check_ugly_hack "${branch}" "batadv/net-next"
		fi

		if [ "$branch" == "${SUBMIT_NET_BRANCH}" ]; then
			test_compare_net "${branch}"
			test_check_ugly_hack "${branch}" "batadv/net"
		fi

		if [ "$branch" != "${SUBMIT_NET_BRANCH}" ]; then
			test_headers "$branch"
		fi
	)

	(
		# static pretest
		rm -rf "${TMPNAME}"
		mkdir "${TMPNAME}"
		tar -xf "${TMPNAME}.tar" -C "${TMPNAME}"
		"${UGLY_HACK_FILTER}" "${TMPNAME}/net/batman-adv/"*.c "${TMPNAME}/net/batman-adv/"*.h
		cd "${TMPNAME}" || exit 1

		if [ "$branch" != "${SUBMIT_NET_BRANCH}" ]; then
			test_coccicheck "${branch}"
		fi
		test_comments "${branch}"

		if [ "$branch" != "${SUBMIT_NET_BRANCH}" ]; then
			test_checkpatch "${branch}"

			test_kerneldoc "${branch}"
			test_main_include "${branch}"
			test_xmas_declaration "${branch}"
		fi
		test_brackets "${branch}"
	)

	(
		# build tests
		start_time="$(date +%s)"
		end_time="$((${start_time} + ${MAX_BUILDTIME_PER_BRANCH}))"
		for i in $(seq 1 "${BUILD_RUNS}"); do
			test_builds "${branch}"

			now="$(date +%s)"
			if [ "${now}" -gt "${end_time}" ]; then
				break
			fi
		done
	)
	rm -rf "${TMPNAME}" "${TMPNAME}.tar"
}

check_external

"${MAIL_AGGREGATOR}" "${DB}" create

# Other runs may use linux-next at the same time. Only update it when no
# other run holds the lock. The shared lock keeps it unchanged until this run
# is finished.
exec {linux_next_lock}< "${LINUXNEXT}"
if flock -n -x "${linux_next_lock}"; then
	if ! git --git-dir=linux-next/.git/ --work-tree=linux-next remote update --prune &> "${LOG}"; then
		report_setup_failure "linux-next" "remote update" "${LOG}"
	fi
	git --git-dir=linux-next/.git/ --work-tree=linux-next reset --hard origin/master
else
	echo "linux-next is used by another run, it is not updated"
fi
flock -s "${linux_next_lock}"

for branch in $TESTBRANCHES; do
	testbranch $branch
done
"${MAIL_AGGREGATOR}" "${DB}" send "${FROM}" "${TO}" "Build check errors found: `date '+%Y-%m-%d'`"
