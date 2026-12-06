#!/usr/bin/env bash
# publish-arch.sh — build Arch pacman repo metadata, sign packages + db, upload to GCS.
#
# Pipeline:
#   1. Set up an isolated GPG keyring; import APT_SIGNING_KEY (or, in
#      FIXTURE_MODE, generate an ephemeral ed25519 key).
#   2. Export pubkey to ./pubkey.asc and ./pubkey.gpg.
#   3. For each configured architecture (x86_64, aarch64):
#      - Copy staged *.pkg.tar.zst from $ARCH_STAGE_DIR/<arch>/ into
#        $ARCH_OUT_DIR/<arch>/.
#      - Detached-sign every *.pkg.tar.zst → *.pkg.tar.zst.sig (binary OpenPGP).
#      - Build a fresh <repo_name>.db.tar.gz and <repo_name>.files.tar.gz via
#        `repo-add` (native if on PATH, otherwise inside archlinux:latest).
#      - Detached-sign <repo_name>.db.tar.gz and <repo_name>.files.tar.gz.
#      - Materialize concrete <repo_name>.db, <repo_name>.db.sig,
#        <repo_name>.files, and <repo_name>.files.sig (GCS does not store
#        symlinks, and pacman requests <repo_name>.db + <repo_name>.db.sig).
#   4. (real mode) Upload *.pkg.tar.zst{,.sig} first (additive — old package
#      versions stay in GCS so in-flight installs never 404), then pubkey.{asc,gpg},
#      then *.files*, then *.db* last (atomic flip), and stamp
#      Cache-Control: no-cache on *.db* and *.files*.
#
# Inputs (env):
#   PACKAGES_FILE         Default ./packages.yaml.
#   ARCH_BUCKET           gs:// URL. Default from packages.yaml (.arch.bucket).
#   ARCH_PREFIX           Object prefix in bucket. Default from packages.yaml (.arch.prefix, "arch").
#   ARCH_REPO_NAME        Pacman repo/db name. Default from packages.yaml (.arch.repo_name, "stridelabs").
#   ARCH_STAGE_DIR        Input dir containing <arch>/*.pkg.tar.zst. Default ./arch-stage.
#   ARCH_OUT_DIR          Output dir written by this script. Default ./arch-out.
#   APT_SIGNING_KEY       Armored secret key. Required unless FIXTURE_MODE=1.
#   APT_SIGNING_KEY_FPR   Fingerprint. Required unless FIXTURE_MODE=1.
#   FIXTURE_MODE          "1" to skip GCS upload and use an ephemeral key.

set -euo pipefail

PACKAGES_FILE="${PACKAGES_FILE:-packages.yaml}"
ARCH_STAGE_DIR="${ARCH_STAGE_DIR:-arch-stage}"
ARCH_OUT_DIR="${ARCH_OUT_DIR:-arch-out}"
FIXTURE_MODE="${FIXTURE_MODE:-0}"

require() {
	command -v "$1" >/dev/null 2>&1 || {
		echo "error: required command '$1' not found on PATH" >&2
		exit 1
	}
}
require gpg
require yq
if ! command -v repo-add >/dev/null 2>&1; then
	require docker
fi
if [ "$FIXTURE_MODE" != "1" ]; then
	require gcloud
fi

if [ ! -f "$PACKAGES_FILE" ]; then
	echo "error: $PACKAGES_FILE not found" >&2
	exit 1
fi

ARCH_REPO_NAME="${ARCH_REPO_NAME:-$(yq -r '.arch.repo_name // "stridelabs"' "$PACKAGES_FILE")}"
ARCH_BUCKET="${ARCH_BUCKET:-$(yq -r '.arch.bucket // "gs://pkgs.stridelabs.ai"' "$PACKAGES_FILE")}"
ARCH_PREFIX="${ARCH_PREFIX:-$(yq -r '.arch.prefix // "arch"' "$PACKAGES_FILE")}"
mapfile -t arches < <(yq -r '.arch.architectures[]' "$PACKAGES_FILE")
[ "${#arches[@]}" -gt 0 ] || arches=(x86_64 aarch64)

# ---- 1. GPG keyring setup -------------------------------------------------

GNUPGHOME=$(mktemp -d)
export GNUPGHOME
chmod 700 "$GNUPGHOME"
trap 'rm -rf "$GNUPGHOME"' EXIT

if [ "$FIXTURE_MODE" = "1" ]; then
	echo "==> FIXTURE_MODE: generating ephemeral signing key"
	gpg --batch --pinentry-mode loopback --passphrase '' \
		--quick-generate-key \
		'apt-charliek arch fixture <fixture@example.invalid>' \
		ed25519 sign 0
	APT_SIGNING_KEY_FPR=$(gpg --list-secret-keys --with-colons |
		awk -F: '/^fpr:/ { print $10; exit }')
	echo "    fixture fingerprint: $APT_SIGNING_KEY_FPR"
else
	if [ -z "${APT_SIGNING_KEY:-}" ] || [ -z "${APT_SIGNING_KEY_FPR:-}" ]; then
		echo "error: APT_SIGNING_KEY and APT_SIGNING_KEY_FPR must be set" >&2
		exit 1
	fi
	echo "==> importing signing key (fpr: $APT_SIGNING_KEY_FPR)"
	echo "$APT_SIGNING_KEY" | gpg --batch --import 2>/dev/null
fi

sign_file() {
	local file="$1"
	gpg --batch --yes --pinentry-mode loopback \
		--default-key "$APT_SIGNING_KEY_FPR" \
		--output "${file}.sig" \
		--detach-sign --no-armor "$file"
}

run_repo_add() {
	local dir="$1"
	shift
	local abs_dir
	abs_dir=$(cd "$dir" && pwd)
	if command -v repo-add >/dev/null 2>&1; then
		(cd "$abs_dir" && repo-add "$@")
	else
		docker run --rm \
			-u "$(id -u):$(id -g)" \
			-v "$abs_dir:/work" \
			-w /work \
			archlinux:latest \
			repo-add "$@"
	fi
}

# ---- 2. Export pubkey -----------------------------------------------------

echo "==> exporting pubkey"
gpg --armor --export "$APT_SIGNING_KEY_FPR" >./pubkey.asc
gpg --export "$APT_SIGNING_KEY_FPR" >./pubkey.gpg

# ---- 3. Build + sign per-arch databases -----------------------------------

rm -rf "$ARCH_OUT_DIR"

for arch in "${arches[@]}"; do
	out_dir="$ARCH_OUT_DIR/$arch"
	stage_dir="$ARCH_STAGE_DIR/$arch"
	mkdir -p "$out_dir"

	pkgs=()
	if [ -d "$stage_dir" ]; then
		shopt -s nullglob
		for pkg in "$stage_dir"/*.pkg.tar.zst; do
			base=$(basename "$pkg")
			cp -f "$pkg" "$out_dir/$base"
			sign_file "$out_dir/$base"
			pkgs+=("$base")
		done
		shopt -u nullglob
	fi

	echo "==> repo-add $ARCH_REPO_NAME.db.tar.gz ($arch: ${#pkgs[@]} package(s))"
	if [ "${#pkgs[@]}" -gt 0 ]; then
		run_repo_add "$out_dir" "${ARCH_REPO_NAME}.db.tar.gz" "${pkgs[@]}"
	else
		run_repo_add "$out_dir" "${ARCH_REPO_NAME}.db.tar.gz"
	fi

	# Sign the tar.gz archives, then replace repo-add's symlinks with concrete
	# files so GCS serves both .db and .db.tar.gz (plus matching .sig files).
	sign_file "$out_dir/${ARCH_REPO_NAME}.db.tar.gz"
	sign_file "$out_dir/${ARCH_REPO_NAME}.files.tar.gz"

	rm -f "$out_dir/${ARCH_REPO_NAME}.db" "$out_dir/${ARCH_REPO_NAME}.files"
	cp "$out_dir/${ARCH_REPO_NAME}.db.tar.gz" "$out_dir/${ARCH_REPO_NAME}.db"
	cp "$out_dir/${ARCH_REPO_NAME}.db.tar.gz.sig" "$out_dir/${ARCH_REPO_NAME}.db.sig"
	cp "$out_dir/${ARCH_REPO_NAME}.files.tar.gz" "$out_dir/${ARCH_REPO_NAME}.files"
	cp "$out_dir/${ARCH_REPO_NAME}.files.tar.gz.sig" "$out_dir/${ARCH_REPO_NAME}.files.sig"
done

# ---- 4. Upload to GCS (skipped in fixture mode) ---------------------------

if [ "$FIXTURE_MODE" = "1" ]; then
	echo "==> FIXTURE_MODE: skipping GCS upload"
	echo "==> done. inspect $ARCH_OUT_DIR/ and pubkey.asc locally."
	exit 0
fi

echo "==> uploading pubkey.{gpg,asc} to $ARCH_BUCKET"
gcloud storage cp ./pubkey.gpg "$ARCH_BUCKET/pubkey.gpg"
gcloud storage cp ./pubkey.asc "$ARCH_BUCKET/pubkey.asc"

for arch in "${arches[@]}"; do
	out_dir="$ARCH_OUT_DIR/$arch"
	dest="$ARCH_BUCKET/$ARCH_PREFIX/$arch"

	# 1. Additive package upload first so db metadata never references missing objects.
	shopt -s nullglob
	pkg_files=("$out_dir"/*.pkg.tar.zst "$out_dir"/*.pkg.tar.zst.sig)
	shopt -u nullglob
	if [ "${#pkg_files[@]}" -gt 0 ]; then
		echo "==> uploading ${#pkg_files[@]} package/sig files to $dest/"
		gcloud storage cp "${pkg_files[@]}" "$dest/"
	fi

	# 2. Files database next, then main repo db + sig last (atomic flip).
	echo "==> uploading $ARCH_REPO_NAME.{files,db}* to $dest/ (atomic flip)"
	gcloud storage cp \
		--cache-control="no-cache" \
		"$out_dir/${ARCH_REPO_NAME}.files.tar.gz" \
		"$out_dir/${ARCH_REPO_NAME}.files.tar.gz.sig" \
		"$out_dir/${ARCH_REPO_NAME}.files" \
		"$out_dir/${ARCH_REPO_NAME}.files.sig" \
		"$dest/"
	gcloud storage cp \
		--cache-control="no-cache" \
		"$out_dir/${ARCH_REPO_NAME}.db.tar.gz" \
		"$out_dir/${ARCH_REPO_NAME}.db.tar.gz.sig" \
		"$out_dir/${ARCH_REPO_NAME}.db" \
		"$out_dir/${ARCH_REPO_NAME}.db.sig" \
		"$dest/"
done

echo "==> done. published Arch repo '$ARCH_REPO_NAME' at $ARCH_BUCKET/$ARCH_PREFIX/"
