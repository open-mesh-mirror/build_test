# shellcheck shell=sh
#
# Lookup of the kernel patches in patches/linux/. Must be used from the top
# directory of the test suite.

# sort kernel versions, -rcX before the release
sort_versions()
{
	sed 's/-rc/~rc/' | sort -V | sed 's/~rc/-rc/'
}

# Print the patch directory of the closest version older than VERSION
older_patch_dir()
{
	version="$1"
	patchdir=""

	for dir in $( (cd patches/linux && printf '%s\n' *; echo "${version}") | sort_versions | uniq); do
		[ "${dir}" = "${version}" ] && break
		[ -d "patches/linux/${dir}" ] && patchdir="${dir}"
	done

	echo "${patchdir}"
}

# Print the patch directory for VERSION: its own one, otherwise the one of
# the closest older version
patch_dir()
{
	if [ -d "patches/linux/$1" ]; then
		echo "$1"
	else
		older_patch_dir "$1"
	fi
}
