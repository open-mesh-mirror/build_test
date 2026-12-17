# shellcheck shell=sh
#
# Compare a uapi header of batman-adv with the copies in the userspace tools
# and mail the differences. Sourced by */check.sh after they changed into
# their own directory, which also holds the generated files.

TO="linux-merge@lists.open-mesh.org"
REPOSITORIES="/srv/git/repositories"

# show_header REPOSITORY BRANCH PATH...
#
# Print the first PATH which exists in BRANCH.
show_header()
{
	repository="$1"
	branch="$2"
	shift 2

	for path in "$@"; do
		if git --git-dir="${REPOSITORIES}/${repository}.git/" cat-file -p "${branch}:${path}" 2> /dev/null; then
			return
		fi
	done
}

generate_email_header()
{
	cat <<-EOT
	From: postmaster@open-mesh.org
	To: $1
	Subject: Noticed difference in ${HEADER} in $2
	MIME-Version: 1.0
	Content-Type: text/plain; charset=UTF-8

	EOT
}

# compare_header NAME REPOSITORY_A BRANCH_A REPOSITORY_B BRANCH_B
#
# Uses HEADER and HEADER_PATHS of the calling script.
compare_header()
{
	name="$1"
	file_a="$2_$3.${HEADER}"
	file_b="$4_$5.${HEADER}"

	# shellcheck disable=SC2086 # HEADER_PATHS is a list
	show_header "$2" "$3" ${HEADER_PATHS} > "${file_a}"
	# shellcheck disable=SC2086 # HEADER_PATHS is a list
	show_header "$4" "$5" ${HEADER_PATHS} > "${file_b}"

	diff -ruN "${file_a}" "${file_b}" > "${name}.diff"

	if [ -s "${name}.diff" ]; then
		{
			generate_email_header "$TO" "${name}.diff"
			cat "${name}.diff"
		} | /usr/sbin/sendmail -t
	fi
}
