import 'dart:convert';
import 'dart:ffi';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../tool/ci/vodozemac_library.dart';

void main() {
  group('the locked vodozemac version', () {
    test('is read from its pubspec.lock entry', () {
      const lock = '''
packages:
  vector_math:
    dependency: transitive
    source: hosted
    version: "2.2.0"
  vodozemac:
    dependency: "direct main"
    description:
      name: vodozemac
      url: "https://pub.dev"
    source: hosted
    version: "0.10.0"
  wakelock_plus:
    source: hosted
    version: "1.8.0"
''';

      expect(lockedVodozemacVersion(lock), '0.10.0');
    });

    test('is an error when the lock has no vodozemac', () {
      expect(
        () =>
            lockedVodozemacVersion('packages:\n  web:\n    version: "1.1.1"\n'),
        throwsStateError,
      );
    });
  });

  group('the release asset', () {
    test('is the universal dylib on either Mac', () {
      expect(
        vodozemacAsset(Abi.macosArm64),
        'libvodozemac_bindings_dart-macos.dylib',
      );
      expect(
        vodozemacAsset(Abi.macosX64),
        'libvodozemac_bindings_dart-macos.dylib',
      );
    });

    test('matches the Linux architecture', () {
      expect(
        vodozemacAsset(Abi.linuxX64),
        'libvodozemac_bindings_dart-linux-x64.so',
      );
      expect(
        vodozemacAsset(Abi.linuxArm64),
        'libvodozemac_bindings_dart-linux-arm64.so',
      );
    });

    test('is an error where the release ships none', () {
      expect(() => vodozemacAsset(Abi.androidArm64), throwsUnsupportedError);
    });

    test('is saved under the name the library loader looks for', () {
      expect(
        vodozemacLibraryFile('libvodozemac_bindings_dart-macos.dylib'),
        'libvodozemac_bindings_dart.dylib',
      );
      expect(
        vodozemacLibraryFile('libvodozemac_bindings_dart-linux-x64.so'),
        'libvodozemac_bindings_dart.so',
      );
    });
  });

  group('a download', () {
    const asset = 'libvodozemac_bindings_dart-macos.dylib';
    final bytes = utf8.encode('library');
    final sums =
        '${sha256.convert(utf8.encode('other'))}  '
        'libvodozemac_bindings_dart-linux-x64.so\n'
        '${sha256.convert(bytes)}  $asset\n';

    test('passes when it matches the release checksum', () {
      expect(() => checkVodozemacChecksum(bytes, sums, asset), returnsNormally);
    });

    test('fails when its bytes differ', () {
      expect(
        () => checkVodozemacChecksum(utf8.encode('tampered'), sums, asset),
        throwsStateError,
      );
    });

    test('fails when the release lists no checksum for it', () {
      expect(
        () => checkVodozemacChecksum(
          bytes,
          sums,
          'libvodozemac_bindings_dart-linux-arm64.so',
        ),
        throwsStateError,
      );
    });
  });

  test('each version gets its own folder, so a bump never loads an old '
      'library', () {
    expect(vodozemacLibraryDirectory('0.10.0'), '.dart_tool/vodozemac/0.10.0/');
  });
}
