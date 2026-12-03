# Rootfs releases

A root filesystem (rootfs) is the Arch Linux archive Terminal Launcher installs on first setup. There are two images: `aarch64` for ARM phones and `x86_64` for Android emulators and x86 Chromebooks. This guide is for maintainers preparing a release.

## Quick start

1. Use an x86_64 Linux host with Docker and permission to run privileged containers.
2. Build both archives in a temporary directory. The default architecture is `aarch64` for compatibility with the original command.

   ```sh
   tool/rootfs/build.sh --arch aarch64 /tmp/terminal-launcher-rootfs
   tool/rootfs/build.sh --arch x86_64 /tmp/terminal-launcher-rootfs
   cd /tmp/terminal-launcher-rootfs
   sha256sum -c arch-rootfs-aarch64.tar.xz.sha256
   sha256sum -c arch-rootfs-x86_64.tar.xz.sha256
   ```

3. Inspect both archives. Create one GitHub Release for the date, tagged `rootfs-YYYYMMDD`, and upload these release assets:

   - `arch-rootfs-aarch64-YYYYMMDD.tar.xz`
   - `arch-rootfs-x86_64-YYYYMMDD.tar.xz`

   Keep the matching SHA-256 values from the `.sha256` files. Release assets are immutable in practice: do not replace an asset once users may have downloaded it.

The build directory is bind-mounted into Docker. `build.sh` clears inherited
default POSIX ACLs before the container writes to it: such ACLs override the
container's `umask` and can otherwise turn package directories into `0705`.
The build also rejects any unexpected image directory missing group or other
read/execute access, rather than repairing modes with a broad chmod sweep.

## Update the app

Set the aarch64 and x86_64 URL and SHA-256 constants in [`lib/core/bootstrap.dart`](../lib/core/bootstrap.dart) to the immutable release-asset URLs and verified hashes. Then test fresh installation on both an ARM Android device and an x86_64 emulator or Chromebook.

Each URL, archive name, ABI, and checksum must agree.
