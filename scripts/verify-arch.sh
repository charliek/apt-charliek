#!/usr/bin/env bash
# verify-arch.sh — smoke-test the Arch pacman repo end-to-end inside an
# archlinux:latest container.
#
# Two modes:
#   --local             Mount $PWD into the container, serve the repo over
#                       file:///repo/arch-out/$arch, import ./pubkey.asc via
#                       pacman-key. Used after FIXTURE_MODE publish-arch.sh.
#   --url <base-url>    Configure pacman with Server = <url>/arch/$arch and
#                       fetch the pubkey from <url>/pubkey.asc.
#
# Both modes:
#   - Import pubkey into pacman-key + lsign it, configure [stridelabs] with
#     SigLevel = Required DatabaseRequired
#   - `pacman -Sy` (proves DB + signature verify cleanly)
#   - Probe tracked (non-optional) Arch packages via `pacman -Si`
#   - With `--pkg <name>` in `--local` mode: install and verify the package
#     actually runs (`pacman -S --noconfirm <name>`), proving package `.sig`
#     verification works too.

set -euo pipefail

mode=""
url=""
pkg_override=""
PACKAGES_FILE="${PACKAGES_FILE:-packages.yaml}"

usage() {
	echo "usage: $0 (--local | --url <base-url>) [--pkg <name>]" >&2
	exit 2
}

while [ $# -gt 0 ]; do
	case "$1" in
	--local)
		[ -z "$mode" ] || {
			echo "error: --local and --url are mutually exclusive" >&2
			usage
		}
		mode="local"
		shift
		;;
	--url)
		[ -z "$mode" ] || {
			echo "error: --local and --url are mutually exclusive" >&2
			usage
		}
		[ $# -ge 2 ] || {
			echo "error: --url requires a value" >&2
			usage
		}
		mode="url"
		url="${2%/}"
		shift 2
		;;
	--pkg)
		[ $# -ge 2 ] || {
			echo "error: --pkg requires a value" >&2
			usage
		}
		pkg_override="$2"
		shift 2
		;;
	*)
		usage
		;;
	esac
done

if [ -z "$mode" ]; then
	usage
fi

require() {
	command -v "$1" >/dev/null 2>&1 || {
		echo "error: required command '$1' not found on PATH" >&2
		exit 1
	}
}
require docker

repo_name="stridelabs"
prefix="arch"
if [ -f "$PACKAGES_FILE" ] && command -v yq >/dev/null 2>&1; then
	repo_name=$(yq -r '.arch.repo_name // "stridelabs"' "$PACKAGES_FILE")
	prefix=$(yq -r '.arch.prefix // "arch"' "$PACKAGES_FILE")
fi

pkgs=()
if [ -n "$pkg_override" ]; then
	pkgs=("$pkg_override")
elif [ -f "$PACKAGES_FILE" ]; then
	require yq
	mapfile -t pkgs < <(yq -r '.packages[] | select(has("arch") and ((.arch.optional // false) | not)) | .name' "$PACKAGES_FILE")
fi
if [ "${#pkgs[@]}" = "0" ]; then
	echo "    (no required Arch packages to probe; verifying repo metadata & signature only)"
fi

case "$mode" in
local)
	[ -f ./pubkey.asc ] || {
		echo "error: ./pubkey.asc missing — run scripts/publish-arch.sh first" >&2
		exit 1
	}
	[ -d ./arch-out ] || {
		echo "error: ./arch-out missing — run scripts/publish-arch.sh first" >&2
		exit 1
	}
	server_line="Server = file:///repo/arch-out/\$arch"
	key_fetch="cp /repo/pubkey.asc /tmp/stridelabs.asc"
	mount_args=(-v "$PWD:/repo:ro")
	;;
url)
	server_line="Server = ${url}/${prefix}/\$arch"
	key_fetch="curl -fsSL '${url}/pubkey.asc' -o /tmp/stridelabs.asc"
	mount_args=()
	;;
esac

probe_lines=""
for p in "${pkgs[@]}"; do
	probe_lines+="echo '== pacman -Si ${repo_name}/${p} ==' && pacman -Si '${repo_name}/${p}' && "
done
if [ "$mode" = "local" ] && [ -n "$pkg_override" ]; then
	probe_lines+="echo '== pacman -S --noconfirm ${pkg_override} ==' && pacman -S --noconfirm '${pkg_override}' && "
fi

container_script=$(
	cat <<EOF
set -euo pipefail
$key_fetch
pacman-key --init >/dev/null 2>&1
fpr=\$(gpg --show-keys --with-colons /tmp/stridelabs.asc | awk -F: '/^fpr:/ { print \$10; exit }')
echo "== importing key \$fpr =="
pacman-key --add /tmp/stridelabs.asc
pacman-key --lsign-key "\$fpr"
cat >>/etc/pacman.conf <<'CONF'

[${repo_name}]
SigLevel = Required DatabaseRequired
${server_line}
CONF
echo '== pacman -Sy =='
pacman -Sy --noconfirm
${probe_lines}true
echo '== verify-arch.sh: smoke test passed =='
EOF
)

echo "==> running Arch smoke test in archlinux:latest (mode=$mode)"
docker run --rm "${mount_args[@]}" archlinux:latest bash -c "$container_script"
