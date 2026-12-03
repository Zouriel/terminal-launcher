import 'dart:ffi';

/// The Arch Linux system each terminal tab runs (built by
/// tool/rootfs/build.sh and published as a GitHub Release asset) and its SHA-256.
const kBootstrapUrlAarch64 =
    'https://github.com/Zouriel/terminal-launcher/releases/download/rootfs-20261203/arch-rootfs-aarch64-20261203.tar.xz';
const kBootstrapSha256Aarch64 =
    '74528e3c2828e633e2e142ea0b432562c07ff21b7912a39bec38d55666716b50';
const kBootstrapUrlX86_64 =
    'https://github.com/Zouriel/terminal-launcher/releases/download/rootfs-20261203/arch-rootfs-x86_64-20261203.tar.xz';
const kBootstrapSha256X86_64 =
    'b5b5b65e89527024ffd3ba38670a29b15d764fb258e691b26a9d7ca4002292a6';

/// Set both defines to use a forked rootfs release while retaining checksum
/// verification: --dart-define=TL_ROOTFS_URL=... --dart-define=TL_ROOTFS_SHA256=...
const _rootfsUrlOverride = String.fromEnvironment('TL_ROOTFS_URL');
const _rootfsSha256Override = String.fromEnvironment('TL_ROOTFS_SHA256');

typedef BootstrapAsset = ({String url, String sha256, int? approximateSizeMb});

BootstrapAsset bootstrapAssetForAbi(
  [
  Abi? abi,
  String? rootfsUrlOverride,
  String? rootfsSha256Override,
]) {
  final overrideUrl = rootfsUrlOverride ?? _rootfsUrlOverride;
  final overrideSha256 = rootfsSha256Override ?? _rootfsSha256Override;
  if (overrideUrl.isNotEmpty && overrideSha256.isNotEmpty) {
    return (url: overrideUrl, sha256: overrideSha256, approximateSizeMb: null);
  }

  switch (abi ?? Abi.current()) {
    case Abi.androidArm64:
      return (
        url: kBootstrapUrlAarch64,
        sha256: kBootstrapSha256Aarch64,
        approximateSizeMb: 156,
      );
    case Abi.androidX64:
      return (
        url: kBootstrapUrlX86_64,
        sha256: kBootstrapSha256X86_64,
        approximateSizeMb: 111,
      );
    default:
      throw UnsupportedError(
        'Unsupported device ABI for the Linux rootfs: ${abi ?? Abi.current()}',
      );
  }
}

/// Shown before the one-time download.
String kBootstrapSetupText(BootstrapAsset asset) {
  final sizeMb = asset.approximateSizeMb;
  return sizeMb == null
      ? 'getting the terminal ready (one-time download)…'
      : 'getting the terminal ready (downloads about $sizeMb MB once)…';
}
