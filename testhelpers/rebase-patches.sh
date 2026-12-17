#! /bin/bash
# Rebase the kernel patches in patches/linux/ on all versions in
# linux-versions. A version only keeps its own patch directory when the
# patches of the closest older version do not give the same result.
#
# Usage: rebase-patches.sh                   rebase all versions
#        rebase-patches.sh --export VERSION  store the commits on top of
#                                            VERSION in LINUX_REPOSITORY as
#                                            its patches
set -e

cd "$(dirname "$0")/.."

LINUX_REPOSITORY=${LINUX_REPOSITORY:="$HOME/tmp/qemu-batman/linux-next/"}
PATCHDIR="$(pwd)/patches/linux"

. ./linux-versions
. ./testhelpers/linux_patches.sh

lgit()
{
	git -C "${LINUX_REPOSITORY}" "$@"
}

# patched_tree VERSION DIR
#
# Print the tree of VERSION with the patches of DIR applied. Fails when they
# do not apply.
patched_tree()
(
	tmp="$(mktemp -d)"
	trap 'rm -rf "${tmp}"' EXIT
	export GIT_INDEX_FILE="${tmp}/index"

	lgit read-tree "$1" &&
		lgit apply --cached "${PATCHDIR}/$2/"*.patch 2> /dev/null &&
		lgit write-tree
)

export_patches()
{
	local version="$1"

	rm -rf "${PATCHDIR:?}/${version}"
	lgit format-patch -q --output-directory "${PATCHDIR}/${version}/" --no-stat --full-index --no-renames --binary --diff-algorithm=histogram --no-signature --format=format:'From: %an <%ae>%nDate: %aD%nSubject: %B' "${version}"
}

# rebase_patches VERSION DIR
#
# Apply the patches of DIR on VERSION and store them as patches of VERSION
rebase_patches()
{
	local version="$1"
	local dir="$2"

	lgit checkout -q --detach "${version}"
	if ! lgit am -q -3 "${PATCHDIR}/${dir}/"*.patch; then
		echo "Patches of ${dir} do not apply on ${version}." >&2
		echo "Resolve the conflict with git am in ${LINUX_REPOSITORY} and run:" >&2
		echo "    $0 --export ${version}" >&2
		exit 1
	fi

	export_patches "${version}"
}

if [ "$1" = "--export" ]; then
	export_patches "$2"
	exit 0
fi

# shellcheck disable=SC2086 # LINUX_VERSIONS is a list
for version in $(printf '%s\n' ${LINUX_VERSIONS} | sort_versions); do
	older="$(older_patch_dir "${version}")"

	if [ -d "${PATCHDIR}/${version}" ]; then
		if [ -n "${older}" ] &&
		   own_tree="$(patched_tree "${version}" "${version}")" &&
		   older_tree="$(patched_tree "${version}" "${older}")" &&
		   [ "${own_tree}" = "${older_tree}" ]; then
			echo "${version}: patches of ${older} give the same result, removing own patches"
			rm -r "${PATCHDIR:?}/${version}"
		else
			echo "${version}: rebasing own patches"
			rebase_patches "${version}" "${version}"
		fi
	elif [ -z "${older}" ]; then
		echo "${version}: no patches"
	elif patched_tree "${version}" "${older}" > /dev/null; then
		echo "${version}: using patches of ${older}"
	else
		echo "${version}: patches of ${older} do not apply, creating own patches"
		rebase_patches "${version}" "${older}"
	fi
done
