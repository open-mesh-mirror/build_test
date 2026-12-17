#! /bin/sh
# Create the linux-next checkout used by checkstuff.sh for checkpatch,
# kernel-doc, coccicheck and the net/net-next comparisons
set -e

cd "$(dirname "$0")" || exit 1

if [ -e linux-next ]; then
	echo "linux-next already exists. Please remove it first."
	exit 1
fi

# add_remote NAME URL [REMOTE_ADD_OPTIONS...]
add_remote()
{
	name="$1"
	url="$2"
	shift 2

	git -C linux-next remote add "$@" --no-tags "${name}" "${url}"
	git -C linux-next config "remote.${name}.promisor" true
	git -C linux-next config "remote.${name}.partialclonefilter" tree:0
	git -C linux-next fetch --depth=1 "${name}"
}

git clone --depth=1 --filter=tree:0 --no-tags --single-branch git://git.kernel.org/pub/scm/linux/kernel/git/next/linux-next.git linux-next

add_remote net-next https://git.kernel.org/pub/scm/linux/kernel/git/netdev/net-next.git -t main
add_remote net https://git.kernel.org/pub/scm/linux/kernel/git/netdev/net.git -t main
add_remote batadv https://git.open-mesh.org/batadv.git

git -C linux-next maintenance start
