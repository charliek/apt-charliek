# charliek apt repo

Public Debian/Ubuntu apt repository for [charliek](https://github.com/charliek)'s open-source projects. Companion to [`charliek/homebrew-tap`](https://github.com/charliek/homebrew-tap) for macOS users.

## Install

Add the repo once:

```bash
sudo install -d -m 0755 /etc/apt/keyrings
curl -fsSL https://apt.stridelabs.ai/pubkey.gpg | \
  sudo tee /etc/apt/keyrings/apt-charliek.gpg > /dev/null
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/apt-charliek.gpg] https://apt.stridelabs.ai noble main" | \
  sudo tee /etc/apt/sources.list.d/apt-charliek.list
sudo apt update
```

Then install one or more packages:

```bash
sudo apt install prox
```

### Arch Linux / Omarchy (`pkgs.stridelabs.ai`)

Add the signed pacman repository once (packages opt in via `arch:` in `packages.yaml`). This step is the same on Omarchy and plain Arch:

```bash
curl -fsSL https://pkgs.stridelabs.ai/pubkey.asc | sudo pacman-key --add -
FPR=$(curl -fsSL https://pkgs.stridelabs.ai/pubkey.asc | gpg --show-keys --with-colons | awk -F: '/^fpr:/ { print $10; exit }')
sudo pacman-key --lsign-key "$FPR"
printf '[stridelabs]\nServer = https://pkgs.stridelabs.ai/arch/$arch\n' | \
  sudo tee /etc/pacman.d/stridelabs.conf >/dev/null
grep -qxF 'Include = /etc/pacman.d/stridelabs.conf' /etc/pacman.conf || \
  printf '\nInclude = /etc/pacman.d/stridelabs.conf\n' | sudo tee -a /etc/pacman.conf >/dev/null
```

The repository section lives in its own file and `pacman.conf` gets a single `Include` line, so running the block again changes nothing. The block doesn't sync: each install path below syncs with a full upgrade, because Arch doesn't support refreshing the package list (`-Sy`) and then installing on top of packages that weren't upgraded.

Then install packages. On **Omarchy**:

```bash
omarchy update && omarchy pkg add roost craze
```

Use `omarchy update` rather than `pacman -Syu`: Omarchy blocks a direct `pacman -Syu` that would upgrade packages. Answer yes when it asks to continue. Cancelling still exits successfully, so the `&&` doesn't stop `omarchy pkg add`, which installs without syncing. It fails with `target not found` on a first setup, but if an earlier sync cached the stridelabs database it installs from that without the system upgrade. If you cancelled, run `omarchy update` again. Later `omarchy update` runs keep the packages current.

On **plain Arch**:

```bash
sudo pacman -Syu roost craze
```

Later `sudo pacman -Syu` runs pick up new releases.

**Omarchy: keep the repository across channel changes.** Switching Omarchy channels, or running `omarchy refresh pacman`, replaces `/etc/pacman.conf` with Omarchy's template. That drops the `Include` line, and the packages stop getting updates without any error. Omarchy runs `pre-refresh-pacman` hooks right after it rewrites the file, so add one that puts the line back:

```bash
mkdir -p ~/.config/omarchy/hooks/pre-refresh-pacman.d
printf '%s\n' \
  '#!/bin/bash' \
  '# Re-add the stridelabs repository after Omarchy rewrites /etc/pacman.conf.' \
  "LINE='Include = /etc/pacman.d/stridelabs.conf'" \
  '[[ -r /etc/pacman.d/stridelabs.conf ]] || exit 0' \
  'grep -qxF "$LINE" /etc/pacman.conf || printf "\n%s\n" "$LINE" | sudo tee -a /etc/pacman.conf >/dev/null' \
  > ~/.config/omarchy/hooks/pre-refresh-pacman.d/stridelabs
```

Omarchy clears its cached `sudo` credentials before running hooks, so the hook asks for your password when it re-adds the line.

## Packages

| Package | Status | Description |
|---|---|---|
| [`prox`](https://github.com/charliek/prox) | ✓ published | Modern process manager for development with API-first design |
| [`shed-server`](https://github.com/charliek/shed) | ✓ published | Server component of [shed](https://github.com/charliek/shed) (the CLI ships via Homebrew on macOS) |
| [`envsecrets`](https://github.com/charliek/envsecrets) | ✓ published | CLI for managing encrypted environment files via GCS and age |
| [`roost`](https://github.com/charliek/roost) | ✓ published | Multi-project terminal multiplexer for AI coding agents (GTK desktop app + `roostctl` CLI; macOS ships as a DMG) |
| [`codelens`](https://github.com/charliek/codelens) | ✓ published | Analyze JVM codebases (Java & Kotlin) — classes, methods, handlers, and more (ships JDK 25+ server JAR alongside the Go CLI) |
| [`shed-desktop`](https://github.com/charliek/shed-desktop) | ◷ pending first release | GTK4/libadwaita Linux desktop client for [shed](https://github.com/charliek/shed) (ships the `shedctl` CLI too; macOS ships as a DMG) |
| [`craze`](https://github.com/charliek/craze) | ✓ published | Terminal UI that drives Cursor and Grok coding agents over ACP |
| [`strix`](https://github.com/charliek/strix) | ✓ published | Terminal UI for staging changes, viewing diffs and reviewing branches |
| [`parcel`](https://github.com/charliek/parcel) | ✓ published | CLI for Parcel: publish HTML pages to private, sandboxed links (agents use it too) |
| [`wren`](https://github.com/charliek/wren) | ✓ published | Desktop app for structured Markdown notes (iced GUI; macOS ships as a DMG) |
| [`cadence-desktop`](https://github.com/stridelabs-ai/cadence-desktop) | ✓ published | Menu bar and tray app for [Cadence](https://cadence.stridelabs.ai), training plans for runners (closed source, binaries only; amd64/x86_64 only; macOS ships as a DMG) |
| [`aluco`](https://github.com/stridelabs-ai/aluco) | ◷ pending first release | Desktop window and command for the skills that coding agents use: see, switch and update them |

Tracked packages live in [`packages.yaml`](packages.yaml). Status reflects whether the source project's release pipeline ships a `.deb` yet.

`roost` is a GUI application — after `sudo apt install roost`, launch it from your desktop's app menu (or run `roost`). It also installs the `roostctl` CLI for shell + AI-agent hook integration.

`wren` is a GUI application too — after `sudo apt install wren`, launch it from your desktop's app menu (or run `wren`).

`cadence-desktop` is a tray app (amd64/x86_64 only) — after `sudo apt install cadence-desktop` (or `omarchy update && omarchy pkg add cadence-desktop` on Omarchy, `sudo pacman -Syu cadence-desktop` on plain Arch), launch Cadence from your desktop's app menu (or run `cadence-desktop`); it lives in the panel's tray. On GNOME the tray needs the AppIndicator extension, which Ubuntu enables by default.

`aluco` is both — after `sudo apt install aluco` (or `omarchy update && omarchy pkg add aluco` on Omarchy, `sudo pacman -Syu aluco` on plain Arch), launch Aluco from your desktop's app menu or with `aluco app`. `aluco --help` lists what the command does.

## Supported platforms

- **apt** (`apt.stridelabs.ai`): Pop!_OS 24.04, Ubuntu 24.04+ (Debian 12 likely works for CLI-only packages but isn't tested); `amd64`, `arm64`
- **pacman** (`pkgs.stridelabs.ai`): Arch Linux and Omarchy; `x86_64`, `aarch64`. Only packages with an `arch:` block in `packages.yaml` are published there.
- **Out of scope**: Ubuntu 22.04 LTS and earlier, Fedora/openSUSE (no `rpm` channel today)

## Direct `.deb` download (no apt repo)

For one-off installs without configuring the apt repo, every release attaches `.deb` artifacts to the source project's GitHub Release. Pattern:

```bash
ARCH=$(dpkg --print-architecture)
VERSION=<version from the source repo's releases page>
curl -fLO "https://github.com/charliek/<project>/releases/download/v${VERSION}/<project>_${VERSION}_${ARCH}.deb"
sudo apt install -y "./<project>_${VERSION}_${ARCH}.deb"
```

`apt install ./...deb` resolves dependencies automatically; plain `sudo dpkg -i` would skip that step and leave the system in an inconsistent state if the package gains dependencies later.

See each project's README for the exact filename and a worked example (e.g. [prox's installation section](https://github.com/charliek/prox#installation)).

## How it works (briefly)

Source repos cut releases via GoReleaser, attach `.deb` artifacts to their GitHub Releases, and fire `repository_dispatch` at this repo. The publish workflow regenerates apt metadata, signs it with an ed25519 key, and uploads to a GCS bucket fronted by Cloudflare. Total tag-to-`apt update` time: ~3–5 minutes.

Full architecture, security model, and release-flow walkthrough: <https://charliek.github.io/apt-charliek/>.

## Adding a new package

Three-step contract for project owners — see the [Adding a Package guide](https://charliek.github.io/apt-charliek/guides/adding-a-package/) for full snippets:

1. Add an `nfpms:` block to your `.goreleaser.yaml`.
2. Add a final "Trigger apt-charliek publish" step to your release workflow (uses the `APT_DISPATCH_TOKEN` repo secret).
3. Append an entry to [`packages.yaml`](packages.yaml) here.

## Local development

```bash
git clone git@github.com:charliek/apt-charliek.git
cd apt-charliek
make check        # lint + docs --strict + fixture publish + ubuntu:noble smoke test
```

See the [Setup guide](https://charliek.github.io/apt-charliek/development/setup/) for the full local dev runbook (envsecrets, fixture rebuild, etc.).

## License

Scripts, workflows, and configuration are MIT-licensed. Distributed packages carry their own licenses — see each source repo.
