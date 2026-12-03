#!/usr/bin/env bash
# Builds the Arch rootfs images the launcher downloads on first use.
# Runs on any x86_64 Linux with Docker: aarch64 runs through QEMU (registered
# with tonistiigi/binfmt); x86_64 is built natively. Usage:
#   tool/rootfs/build.sh [--arch aarch64|x86_64] [work-dir]
# Output: <work-dir>/arch-rootfs-<arch>.tar.xz and its .sha256.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
arch=aarch64
if [ "${1:-}" = --arch ]; then
    case "${2:-}" in
        aarch64|x86_64) arch=$2 ;;
        *) echo 'usage: build.sh [--arch aarch64|x86_64] [work-dir]' >&2; exit 2 ;;
    esac
    shift 2
fi
[ "$#" -le 1 ] || { echo 'usage: build.sh [--arch aarch64|x86_64] [work-dir]' >&2; exit 2; }
work=$(mkdir -p "${1:-$PWD/rootfs-work}" && cd "${1:-$PWD/rootfs-work}" && pwd)
output="arch-rootfs-$arch.tar.xz"

# The work directory is bind-mounted into the build container.  A default ACL
# inherited from its parent takes precedence over the container's umask, and
# can silently make every file pacstrap creates group-inaccessible.  Clear
# inherited/default ACLs before anything in a container writes here.
if command -v setfacl >/dev/null 2>&1; then
    # A previous interrupted build leaves root-owned files here, so run as
    # root in Docker rather than relying on the host user owning every path.
    if ! docker run --rm -v "$work:/work" alpine:3.22 sh -ec '
        apk add -q acl
        setfacl -R -b -k /work
        bad=$(find /work -type d -exec sh -c '\''getfacl -cp "$1" | grep -q "^default:" && printf "%s\\n" "$1"'\'' _ {} \; | head -n 1)
        if [ -n "$bad" ]; then
            printf "default ACL remains on work directory: %s\\n" "$bad" >&2
            exit 1
        fi
    '; then
        echo 'refusing to build: could not clear and verify default ACLs in the work directory' >&2
        exit 1
    fi
fi

# A recent Arch Linux ARM userland to build from (proot-distro's, ~140 MB);
# the image itself is installed fresh from the Arch Linux ARM repos.
base_url=https://github.com/termux/proot-distro/releases/download/v4.34.2/archlinux-aarch64-pd-v4.34.2.tar.xz
base_sha=dabc2382ddcb725969cf7b9e2f3b102ec862ea6e0294198a30c71e9a4b837f81

cd "$work"
if [ "$arch" = aarch64 ]; then
    [ -f base.tar.xz ] || curl -fL --retry 5 -o base.tar.xz "$base_url"
    echo "$base_sha  base.tar.xz" | sha256sum -c -

    docker run --privileged --rm tonistiigi/binfmt --install arm64 >/dev/null
    if ! docker image inspect tl-alarm-base >/dev/null 2>&1; then
        # The tarball keeps everything under archlinux-aarch64/; strip that so it
        # becomes /, keeping owners and modes.
        bsdtar -cf - -s ',^archlinux-aarch64/,,' -s ',^archlinux-aarch64$,.,' @base.tar.xz \
            | docker import --platform linux/arm64 - tl-alarm-base
    fi
    build_image=tl-alarm-base
    platform=linux/arm64
else
    # Official Arch Linux image, built on the host architecture without QEMU.
    build_image=archlinux:base
    platform=linux/amd64
fi

# pacstrap tries each mirror for an individual failed download.  Retry the
# whole clean install too, since a transient mirror/network failure can occur
# while synchronizing a repository database.
build_attempt=1
while ! docker run --rm --privileged --platform "$platform" \
    -v "$work:/work" -v "$here:/src:ro" \
    -v "$here/../../android/app/src/main/assets/rootfs-overlay:/overlay:ro" \
    -e TL_ROOTFS_ARCH="$arch" \
    "$build_image" /bin/bash /src/inside.sh; do
    if [ "$build_attempt" -ge 3 ]; then
        echo "rootfs build failed after $build_attempt attempts" >&2
        exit 1
    fi
    build_attempt=$((build_attempt + 1))
    echo "rootfs build attempt $build_attempt/3" >&2
done

# Pack natively (as root, to read root-only files and keep owners).
docker run --rm -v "$work:/work" alpine:3.22 sh -c \
    "apk add -q xz libarchive-tools && cd /work/root && bsdtar --numeric-owner -cf - . | xz -T0 -9 > /work/$output"
(cd "$work" && sha256sum "$output" > "$output.sha256")
for keyring in archlinux.gpg archlinux-trusted archlinux-revoked; do
    bsdtar -tf "$work/$output" | grep -qx "./usr/share/pacman/keyrings/$keyring"
done
if [ "$arch" = aarch64 ]; then
    for keyring in archlinuxarm.gpg archlinuxarm-trusted archlinuxarm-revoked; do
        bsdtar -tf "$work/$output" | grep -qx "./usr/share/pacman/keyrings/$keyring"
    done
fi
ls -l "$work/$output"
cat "$work/$output.sha256"
echo BUILD_OK
