#!/usr/bin/env bash
# collect-arch.sh — fetch the newest matching Arch .pkg.tar.zst for every
# Arch-enabled package in packages.yaml.
#
# Mirrors collect-debs.sh: scans recent (non-prerelease unless overridden)
# releases of <repo> newest-first and resolves to the newest release whose
# assets match <arch.glob>, sorting downloaded packages into
# $ARCH_STAGE_DIR/<arch>/.
#
# Packages without an `arch:` block in packages.yaml are skipped silently so
# apps can opt into the Arch repo (pkgs.stridelabs.ai) one at a time.
#
# Inputs (env):
#   PACKAGES_FILE   Path to packages.yaml. Default: ./packages.yaml.
#   ARCH_STAGE_DIR  Output root. Default: ./arch-stage.
#   PKG_FILTER      Optional package name; if set, only that package is fetched.
#   GH_TOKEN        Required by `gh` to authenticate against GitHub.
#
# Outputs:
#   $ARCH_STAGE_DIR/<arch>/<name>-<ver>-<rel>-<arch>.pkg.tar.zst files written.

set -euo pipefail

PACKAGES_FILE="${PACKAGES_FILE:-packages.yaml}"
ARCH_STAGE_DIR="${ARCH_STAGE_DIR:-arch-stage}"
PKG_FILTER="${PKG_FILTER:-}"

require() {
	command -v "$1" >/dev/null 2>&1 || {
		echo "error: required command '$1' not found on PATH" >&2
		exit 1
	}
}
require yq
require gh

if [ ! -f "$PACKAGES_FILE" ]; then
	echo "error: $PACKAGES_FILE not found" >&2
	exit 1
fi

mapfile -t configured_arches < <(yq -r '.arch.architectures[]' "$PACKAGES_FILE")
[ "${#configured_arches[@]}" -gt 0 ] || configured_arches=(x86_64 aarch64)

rm -rf "$ARCH_STAGE_DIR"
for a in "${configured_arches[@]}"; do
	mkdir -p "$ARCH_STAGE_DIR/$a"
done

count=$(yq '.packages | length // 0' "$PACKAGES_FILE")
if [ "$count" = "0" ] || [ -z "$count" ]; then
	echo "==> no packages tracked in $PACKAGES_FILE; nothing to collect"
	exit 0
fi

failures=0
fetched=0
skipped=0

tmpdir=""
cleanup() {
	if [ -n "$tmpdir" ]; then
		rm -rf "$tmpdir"
	fi
}
trap cleanup EXIT

is_configured_arch() {
	local candidate="$1"
	local a
	for a in "${configured_arches[@]}"; do
		[ "$a" = "$candidate" ] && return 0
	done
	return 1
}

for i in $(seq 0 $((count - 1))); do
	has_arch=$(yq -r ".packages[$i] | has(\"arch\")" "$PACKAGES_FILE")
	if [ "$has_arch" != "true" ]; then
		continue
	fi

	name=$(yq -r ".packages[$i].name" "$PACKAGES_FILE")
	repo=$(yq -r ".packages[$i].repo" "$PACKAGES_FILE")
	# Default to <name>-[0-9]*.pkg.tar.zst so `shed` never matches `shed-server`.
	glob=$(yq -r ".packages[$i].arch.glob // \"${name}-[0-9]*.pkg.tar.zst\"" "$PACKAGES_FILE")
	include_pre=$(yq -r ".packages[$i].include_prerelease // false" "$PACKAGES_FILE")
	optional=$(yq -r ".packages[$i].arch.optional // false" "$PACKAGES_FILE")

	if [ -n "$PKG_FILTER" ] && [ "$PKG_FILTER" != "$name" ]; then
		continue
	fi

	echo "==> $name ($repo) [arch]"

	if [ "$include_pre" = "true" ]; then
		jq_filter='[.[]] | sort_by(.publishedAt) | reverse | .[].tagName'
	else
		jq_filter='[.[] | select(.isPrerelease|not)] | sort_by(.publishedAt) | reverse | .[].tagName'
	fi

	tags_raw=$(gh release list --repo "$repo" --limit 30 \
		--json tagName,isPrerelease,publishedAt \
		--jq "$jq_filter")

	if [ -z "$tags_raw" ]; then
		echo "    no releases on $repo yet; skipping (not a failure)"
		skipped=$((skipped + 1))
		continue
	fi

	mapfile -t candidate_tags <<<"$tags_raw"

	resolved_tag=""
	walked_past=()
	for cand in "${candidate_tags[@]}"; do
		[ -z "$cand" ] && continue
		if ! asset_names=$(gh release view "$cand" --repo "$repo" \
			--json assets --jq '.assets[].name' 2>/dev/null); then
			echo "    FAIL: could not query assets for ${cand} on ${repo} (network/auth/rate limit?)" >&2
			failures=$((failures + 1))
			continue 2
		fi
		cand_match=""
		while IFS= read -r asset; do
			[ -z "$asset" ] && continue
			# shellcheck disable=SC2254 # $glob is a shell pattern by design
			case "$asset" in
			$glob)
				cand_match="$asset"
				break
				;;
			esac
		done <<<"$asset_names"
		if [ -n "$cand_match" ]; then
			resolved_tag="$cand"
			break
		fi
		walked_past+=("$cand")
	done

	if [ -z "$resolved_tag" ]; then
		if [ "$optional" = "true" ]; then
			echo "    no release in the last ${#candidate_tags[@]} has an asset matching '$glob'; skipping (optional)"
			skipped=$((skipped + 1))
			continue
		fi
		echo "    FAIL: no release in the last ${#candidate_tags[@]} on $repo has an asset matching '$glob'" >&2
		echo "          fix the source repo's archlinux nfpm config and re-cut a release" >&2
		failures=$((failures + 1))
		continue
	fi

	if [ "${#walked_past[@]}" -gt 0 ]; then
		echo "    latest release ${walked_past[0]} has no matching asset; using $resolved_tag (walked past ${#walked_past[@]}: ${walked_past[*]})"
	else
		echo "    resolved tag: $resolved_tag"
	fi

	tmpdir=$(mktemp -d)

	if ! gh release download "$resolved_tag" --repo "$repo" \
		--pattern "$glob" --dir "$tmpdir" --clobber 2>/dev/null; then
		rm -rf "$tmpdir"
		tmpdir=""
		echo "    FAIL: could not download '$glob' from $resolved_tag on $repo" >&2
		failures=$((failures + 1))
		continue
	fi

	matched=$(find "$tmpdir" -maxdepth 1 -name '*.pkg.tar.zst' | wc -l)
	if [ "$matched" = "0" ]; then
		rm -rf "$tmpdir"
		tmpdir=""
		echo "    FAIL: $resolved_tag matched '$glob' but downloaded no .pkg.tar.zst" >&2
		failures=$((failures + 1))
		continue
	fi

	for pkg in "$tmpdir"/*.pkg.tar.zst; do
		base=$(basename "$pkg")
		stem="${base%.pkg.tar.zst}"
		pkg_arch="${stem##*-}"
		if [ "$pkg_arch" = "any" ]; then
			for a in "${configured_arches[@]}"; do
				cp -f "$pkg" "$ARCH_STAGE_DIR/$a/$base"
				echo "    + $ARCH_STAGE_DIR/$a/$base"
				fetched=$((fetched + 1))
			done
		elif is_configured_arch "$pkg_arch"; then
			mv -f "$pkg" "$ARCH_STAGE_DIR/$pkg_arch/$base"
			echo "    + $ARCH_STAGE_DIR/$pkg_arch/$base"
			fetched=$((fetched + 1))
		else
			echo "    FAIL: $base has unexpected arch '$pkg_arch' (expected one of: ${configured_arches[*]} any)" >&2
			failures=$((failures + 1))
		fi
	done
	rm -rf "$tmpdir"
	tmpdir=""
done

echo
echo "==> arch collect summary: fetched=$fetched skipped=$skipped failed=$failures"

if [ "$failures" -gt 0 ]; then
	exit 1
fi
