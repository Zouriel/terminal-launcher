#!/bin/bash
# Runs inside the architecture-specific build container (see build.sh).
# Installs a fresh, small Arch rootfs into /work/root and packs it.
set -euo pipefail
export LANG=C.UTF-8
# Belt and braces: build.sh removes inherited default ACLs from the bind mount;
# keep a conventional umask too for tools that create image files.
umask 022
arch=${TL_ROOTFS_ARCH:-aarch64}

# Keep the aarch64 rootfs's configured mirrors unchanged. The separate build
# list is deliberately ordered with independent mirrors so a slow target
# cannot stop pacstrap.
if [ "$arch" = aarch64 ]; then
cat > /work/image-mirrorlist <<'M'
Server = http://mirror.archlinuxarm.org/$arch/$repo
Server = http://fl.us.mirror.archlinuxarm.org/$arch/$repo
Server = http://tw.mirror.archlinuxarm.org/$arch/$repo
Server = http://mirrors.dotsrc.org/archlinuxarm/$arch/$repo
Server = http://ca.us.mirror.archlinuxarm.org/$arch/$repo
Server = http://de3.mirror.archlinuxarm.org/$arch/$repo
M
cat > /etc/pacman.d/mirrorlist <<'M'
Server = https://fl.us.mirror.archlinuxarm.org/$arch/$repo
Server = https://ca.us.mirror.archlinuxarm.org/$arch/$repo
Server = https://de3.mirror.archlinuxarm.org/$arch/$repo
Server = https://mirrors.dotsrc.org/archlinuxarm/$arch/$repo
# GeoIP is a useful final fallback, but does not presently offer a valid
# certificate for this hostname.
Server = http://mirror.archlinuxarm.org/$arch/$repo
M
else
    # Official Arch Linux mirrors; all support HTTPS and standard x86_64 paths.
    cat > /work/image-mirrorlist <<'M'
Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch
Server = https://mirror.rackspace.com/archlinux/$repo/os/$arch
Server = https://mirrors.kernel.org/archlinux/$repo/os/$arch
Server = https://arch.mirror.constant.com/$repo/os/$arch
Server = https://mirror.pseudoform.org/$repo/os/$arch
M
    cp /work/image-mirrorlist /etc/pacman.d/mirrorlist
fi
# Leave pacman's low-speed/download timeout enabled.  Five concurrent
# transfers is enough for throughput without multiplying a bad mirror stall.
sed -i -E '/^[[:space:]]*DisableDownloadTimeout[[:space:]]*$/d; s/^ParallelDownloads.*/ParallelDownloads = 5/' /etc/pacman.conf
pacman-key --init
if [ "$arch" = aarch64 ]; then
    pacman-key --populate archlinuxarm
    pacman -Sy --noconfirm --needed archlinuxarm-keyring arch-install-scripts
else
    pacman-key --populate archlinux
    pacman -Sy --noconfirm --needed archlinux-keyring arch-install-scripts
fi

root=/work/root
rm -rf "$root"
mkdir -p "$root" /work/pkg
# -c: use our cache, -G: no host keyring, -M: no host mirrorlist (set below).
packages=(base)
if [ "$arch" = aarch64 ]; then
    packages+=(archlinuxarm-keyring)
fi
packages+=(fish sudo nano less which openssh git curl wget tmux htop man-db man-pages unzip zip)
pacstrap -c -G -M -C /etc/pacman.conf "$root" "${packages[@]}" --cachedir /work/pkg

# base brings archlinux-keyring, but Arch Linux ARM's keyring is not a base
# dependency.  Keep both package keyring sets in the image; only the per-phone
# pacman GNUPG home below is intentionally omitted.
for keyring in archlinux.gpg archlinux-trusted archlinux-revoked; do
    test -f "$root/usr/share/pacman/keyrings/$keyring"
done
if [ "$arch" = aarch64 ]; then
    for keyring in archlinuxarm.gpg archlinuxarm-trusted archlinuxarm-revoked; do
        test -f "$root/usr/share/pacman/keyrings/$keyring"
    done
fi

# Locale, hostname, root's shell.
echo 'en_US.UTF-8 UTF-8' > "$root/etc/locale.gen"
chroot "$root" locale-gen >/dev/null
echo 'LANG=en_US.UTF-8' > "$root/etc/locale.conf"
echo 'localhost' > "$root/etc/hostname"
sed -i 's#^root:\([^:]*\):\([^:]*\):\([^:]*\):\([^:]*\):\([^:]*\):[^:]*$#root:\1:\2:\3:\4:\5:/usr/bin/fish#' "$root/etc/passwd"
grep '^root:' "$root/etc/passwd"

# pacman as it must run under proot: no Landlock sandbox, no free-space check
# (proot's mounts confuse it), more parallel downloads.
cp /etc/pacman.conf "$root/etc/pacman.conf"
sed -i -e 's/^CheckSpace/#CheckSpace/' "$root/etc/pacman.conf"
grep -q '^DisableSandboxFilesystem' "$root/etc/pacman.conf" || sed -i '/^\[options\]/a DisableSandboxFilesystem\nDisableSandboxSyscalls' "$root/etc/pacman.conf"
cp /work/image-mirrorlist "$root/etc/pacman.d/mirrorlist"

# Never ship a pacman keyring: each phone makes its own on first start.
rm -rf "$root/etc/pacman.d/gnupg"

# The launcher's files: fish setup, phone/xdg-open, the login script. The app
# also rewrites these from its assets at every start, so they stay current.
cp -a --no-preserve=ownership /overlay/. "$root/"
chmod 755 "$root/usr/local/bin/"* "$root/usr/local/libexec/tl-login"
mkdir -p "$root/etc/terminal-launcher" && chmod 700 "$root/etc/terminal-launcher"
# The app writes DNS at each start (Android has no /etc/resolv.conf).
rm -f "$root/etc/resolv.conf"; echo 'nameserver 1.1.1.1' > "$root/etc/resolv.conf"

# Smaller download: no package cache, no docs beyond man pages.
rm -rf "$root/var/cache/pacman/pkg/"* "$root/usr/share/doc/"* "$root/var/lib/pacman/sync/"*
# Current official Arch pacman downloads as the unprivileged `alpm` user.
# pacstrap leaves these empty directories root-only, so make just its download
# destinations traversable and writable before shipping the x86_64 image.
if [ "$arch" = x86_64 ]; then
    chown alpm:alpm "$root/var/lib/pacman/sync" "$root/var/cache/pacman/pkg"
    chmod 755 "$root/var/cache/pacman" "$root/var/cache/pacman/pkg" "$root/var/lib/pacman/sync"
fi

# The shipped image has a public-directory policy, apart from the explicit
# private homes below.  A current Arch base creates these systemd state
# directories private; make their packaging mode conform without changing
# special bits on other directories.  This is not a workaround for inherited
# ACLs: build.sh prevents those before pacstrap writes the image.
find "$root/usr" "$root/etc" -type d -exec chmod g+rx,o+rx {} +
for dir in \
    "$root/var/lib/portables" "$root/var/lib/machines" "$root/var/lib/private" \
    "$root/var/log/audit" "$root/var/log/private" \
    "$root/var/cache/ldconfig" "$root/var/cache/private" \
    "$root/var/db/sudo"; do
    [ -d "$dir" ] && find "$dir" -type d -exec chmod g+rx,o+rx {} +
done

# Catch inherited-default-ACL damage (for example, directories becoming 0705)
# without papering over it with a chmod sweep.  Runtime mount points, intended
# private directories, and pacman's alpm-owned download directories are the
# only exceptions.
find_args=("$root" \( -type d \()
for excluded in \
    "$root/proc" "$root/sys" "$root/dev" "$root/run" "$root/tmp" \
    "$root/root" "$root/etc/terminal-launcher" "$root/etc/pacman.d/gnupg"; do
    find_args+=( -path "$excluded" -o -path "$excluded/*" -o )
done
if [ "$arch" = x86_64 ]; then
    for excluded in "$root/var/lib/pacman/sync" "$root/var/cache/pacman/pkg"; do
        find_args+=( -path "$excluded" -o -path "$excluded/*" -o )
    done
fi
find_args+=( -false \) -prune -o -type d \( ! -perm -005 -o ! -perm -050 \) -print \) )
mapfile -t bad_dirs < <(find "${find_args[@]}" | head -n 20)
if [ "${#bad_dirs[@]}" -ne 0 ]; then
    printf 'rootfs directory mode sanity check failed (missing g+rx or o+rx); first 20 offenders:\n' >&2
    printf '%s\n' "${bad_dirs[@]}" >&2
    exit 1
fi
du -sh "$root"
# Packed by build.sh in a native (x86) container: xz under QEMU is very slow.
