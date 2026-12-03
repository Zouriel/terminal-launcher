import 'dart:ffi';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminal_launcher/core/bootstrap.dart';

void main() {
  test('selects the aarch64 rootfs for arm64 Android', () {
    expect(
      bootstrapAssetForAbi(Abi.androidArm64),
      (
        url: kBootstrapUrlAarch64,
        sha256: kBootstrapSha256Aarch64,
        approximateSizeMb: 156,
      ),
    );
  });

  test('selects the x86_64 rootfs for x64 Android', () {
    expect(
      bootstrapAssetForAbi(Abi.androidX64),
      (
        url: kBootstrapUrlX86_64,
        sha256: kBootstrapSha256X86_64,
        approximateSizeMb: 111,
      ),
    );
  });

  test('uses a complete rootfs override', () {
    expect(
      bootstrapAssetForAbi(
        Abi.androidX64,
        'https://example.invalid/rootfs.tar.xz',
        'a' * 64,
      ),
      (
        url: 'https://example.invalid/rootfs.tar.xz',
        sha256: 'a' * 64,
        approximateSizeMb: null,
      ),
    );
  });

  test('describes the selected asset download size when known', () {
    expect(
      kBootstrapSetupText(bootstrapAssetForAbi(Abi.androidArm64)),
      'getting the terminal ready (downloads about 156 MB once)…',
    );
    expect(
      kBootstrapSetupText(bootstrapAssetForAbi(Abi.androidX64)),
      'getting the terminal ready (downloads about 111 MB once)…',
    );
    expect(
      kBootstrapSetupText(
        bootstrapAssetForAbi(
          Abi.androidX64,
          'https://example.invalid/rootfs.tar.xz',
          'a' * 64,
        ),
      ),
      'getting the terminal ready (one-time download)…',
    );
  });

  test('rejects unsupported Android ABIs', () {
    expect(
      () => bootstrapAssetForAbi(Abi.androidArm),
      throwsA(
        isA<UnsupportedError>().having(
          (error) => error.message,
          'message',
          contains('Unsupported device ABI'),
        ),
      ),
    );
  });
}
