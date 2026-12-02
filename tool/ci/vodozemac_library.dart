import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

const _releases = 'https://github.com/famedly/dart-vodozemac/releases/download';

Future<void> main() async {
  final (:version, :asset, :library) = _local();
  if (library.existsSync()) return;
  final release = '$_releases/v$version';
  final http = HttpClient();
  try {
    final (sums, bytes) = await (
      _get(http, '$release/SHA256SUMS'),
      _get(http, '$release/$asset'),
    ).wait;
    checkVodozemacChecksum(bytes, utf8.decode(sums), asset);
    library.parent.createSync(recursive: true);
    File('${library.path}.part')
      ..writeAsBytesSync(bytes)
      ..renameSync(library.path);
    stdout.writeln('vodozemac $version: ${library.parent.path}');
  } finally {
    http.close();
  }
}

String fetchedVodozemacLibrary() {
  final library = _local().library;
  if (!library.existsSync()) {
    throw StateError(
      'No vodozemac library: run `dart tool/ci/vodozemac_library.dart`',
    );
  }
  return '${library.parent.path}/';
}

({String version, String asset, File library}) _local() {
  final version = lockedVodozemacVersion(
    File('pubspec.lock').readAsStringSync(),
  );
  final asset = vodozemacAsset(Abi.current());
  return (
    version: version,
    asset: asset,
    library: File(
      '${vodozemacLibraryDirectory(version)}${vodozemacLibraryFile(asset)}',
    ),
  );
}

Future<Uint8List> _get(HttpClient http, String url) async {
  final response = await (await http.getUrl(Uri.parse(url))).close();
  if (response.statusCode != HttpStatus.ok) {
    throw HttpException('${response.statusCode} for $url');
  }
  final bytes = BytesBuilder(copy: false);
  await response.forEach(bytes.add);
  return bytes.takeBytes();
}

String lockedVodozemacVersion(String lock) {
  final entry = RegExp(
    r'^  vodozemac:\n(?:    .*\n)*?    version: "([^"]+)"',
    multiLine: true,
  ).firstMatch(lock);
  if (entry == null) throw StateError('pubspec.lock has no vodozemac');
  return entry.group(1)!;
}

String vodozemacAsset(Abi abi) => switch (abi) {
  Abi.macosArm64 || Abi.macosX64 => 'libvodozemac_bindings_dart-macos.dylib',
  Abi.linuxX64 => 'libvodozemac_bindings_dart-linux-x64.so',
  Abi.linuxArm64 => 'libvodozemac_bindings_dart-linux-arm64.so',
  _ => throw UnsupportedError('No prebuilt vodozemac for $abi'),
};

String vodozemacLibraryFile(String asset) =>
    'libvodozemac_bindings_dart.${asset.split('.').last}';

String vodozemacLibraryDirectory(String version) =>
    '.dart_tool/vodozemac/$version/';

void checkVodozemacChecksum(List<int> bytes, String sums, String asset) {
  final expected = [
    for (final line in sums.split('\n'))
      if (line.trim().split(RegExp(r'\s+')) case [final sum, final name]
          when name == asset)
        sum,
  ];
  if (expected.isEmpty) throw StateError('SHA256SUMS lists no $asset');
  if (sha256.convert(bytes).toString() != expected.single) {
    throw StateError('$asset does not match its release checksum');
  }
}
