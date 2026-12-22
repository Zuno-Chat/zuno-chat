import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gal/gal.dart';
import 'package:gal/gal_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/media/attachments/attachment_cache.dart';
import 'package:zuno/core/matrix/media/attachments/blurhash_image.dart';
import 'package:zuno/core/matrix/media/attachments/cover_image.dart';

import 'fake_http.dart';
import 'fake_matrix.dart';

const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');

final onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

const testBlurhash = 'LEHV6nWB2yk8pyo0adR*.7kCMdnj';

const photoWithBlurhash = {
  'w': 400,
  'h': 300,
  'xyz.amorgan.blurhash': testBlurhash,
};

final blurhashStandIn = find.byWidgetPredicate(
  (widget) => widget is Image && widget.image is BlurhashImage,
);

void expectThumbnailsShownAt(
  WidgetTester tester,
  List<double> widths, {
  Finder? within,
}) {
  final images = find.byWidgetPredicate(
    (widget) => widget is Image && widget.image is CoverDecode,
  );
  final pixelRatio = tester.view.devicePixelRatio;
  expect(
    [
      for (final image in tester.widgetList<Image>(
        within == null ? images : find.descendant(of: within, matching: images),
      ))
        (image.image as CoverDecode).side,
    ],
    [for (final width in widths) (width * pixelRatio).round()],
  );
}

class AttachmentServer {
  AttachmentServer._(this.root);

  final Directory root;
  final downloads = <Uri>[];
  Uint8List served = onePixelPng;
  final missing = <String>{};
  FutureOr<http.Response?> Function(http.Request request)? respond;
  late final Client client;
  late final Room room;
  Completer<void>? _hold;

  void holdDownloads() => _hold = Completer<void>();

  void releaseDownloads() {
    _hold?.complete();
    _hold = null;
  }

  static String mediaId(String eventId) => eventId.substring(1);

  void goneFromServer(Event event) => missing.add(mediaId(event.eventId));

  Directory get cacheDirectory => Directory('${root.path}/cache');

  Directory get temporaryDirectory => Directory('${root.path}/temp');

  Event attachment({
    String eventId = r'$attachment',
    String msgtype = MessageTypes.Image,
    String body = 'photo.png',
    String? filename,
    String mimetype = 'image/png',
    String? thumbnailId,
    Map<String, Object?> info = const {},
    Map<String, Object?> extra = const {},
    DateTime? sentAt,
  }) => buildTestEvent(
    room,
    eventId: eventId,
    senderId: '@bob:example.org',
    status: EventStatus.synced,
    originServerTs: sentAt,
    content: {
      'msgtype': msgtype,
      'body': body,
      'filename': ?filename,
      'url': 'mxc://example.org/${mediaId(eventId)}',
      'info': {
        'mimetype': mimetype,
        if (thumbnailId != null)
          'thumbnail_url': 'mxc://example.org/$thumbnailId',
        ...info,
      },
      ...extra,
    },
  );

  Event video({
    String eventId = r'$clip',
    String? thumbnailId,
    DateTime? sentAt,
  }) => attachment(
    eventId: eventId,
    msgtype: MessageTypes.Video,
    body: 'clip.mp4',
    mimetype: 'video/mp4',
    thumbnailId: thumbnailId,
    sentAt: sentAt,
  );
}

Map<String, Object?> encryptedFileContent({
  String url = 'mxc://example.org/secret',
  String key = 'original-key',
}) => {
  'url': url,
  'key': {
    'kty': 'oct',
    'key_ops': ['encrypt', 'decrypt'],
    'alg': 'A256CTR',
    'k': key,
    'ext': true,
  },
  'iv': 'iv',
  'hashes': {'sha256': 'hash'},
  'v': 'v2',
};

AttachmentServer installAttachmentServer({
  DatabaseApi? database,
  bool encrypting = false,
}) {
  TestWidgetsFlutterBinding.ensureInitialized();
  final server = AttachmentServer._(
    Directory.systemTemp.createTempSync('zuno_attachments'),
  );
  server.cacheDirectory.createSync();
  server.temporaryDirectory.createSync();

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(
    _pathProvider,
    (call) async => switch (call.method) {
      'getApplicationCacheDirectory' => server.cacheDirectory.path,
      'getTemporaryDirectory' => server.temporaryDirectory.path,
      _ => null,
    },
  );

  server.client = buildTestClient(
    userId: '@me:example.org',
    database: database ?? MediaCapableFakeDatabaseApi(),
    encrypting: encrypting,
    httpClient: FakeHttpClient((request) async {
      if (request.url.path.endsWith('/versions')) {
        return http.Response(
          jsonEncode({
            'versions': ['v1.11'],
          }),
          200,
        );
      }
      final custom = await server.respond?.call(request);
      if (custom != null) return custom;
      server.downloads.add(request.url);
      await server._hold?.future;
      if (server.missing.any((id) => request.url.path.endsWith('/$id'))) {
        return http.Response(
          jsonEncode({'errcode': 'M_NOT_FOUND', 'error': 'gone'}),
          404,
        );
      }
      return http.Response.bytes(server.served, 200);
    }),
  );
  server.client.homeserver = Uri.parse('https://example.org');
  server.client.bearerToken = 'token';
  server.room = buildTestRoom(server.client);

  AttachmentCache.instance.clear();
  addTearDown(() async {
    AttachmentCache.instance.clear();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    await DiskAttachmentCache.instance.clear();
    messenger.setMockMethodCallHandler(_pathProvider, null);
    if (server.root.existsSync()) server.root.deleteSync(recursive: true);
  });
  return server;
}

final class FakePickedFile extends PlatformFile {
  FakePickedFile(this.name, this.bytes, {String? path, this.readError})
    : uri = Uri.file(path ?? '/picked/$name');

  @override
  final String name;
  final Uint8List bytes;
  final Object? readError;

  @override
  final Uri uri;

  @override
  XFile get xFile => XFile.fromData(bytes, path: uri.toFilePath());

  @override
  int? lengthSync() => bytes.length;

  @override
  Future<int?> length() async => bytes.length;

  @override
  Future<Uint8List> readAsBytes() async {
    final error = readError;
    if (error != null) throw error;
    return bytes;
  }

  @override
  Stream<Uint8List> readAsByteStream() {
    final error = readError;
    return error != null ? Stream.error(error) : Stream.value(bytes);
  }
}

class FakeFilePicker extends FilePickerPlatform {
  Uri? answer = Uri.parse('content://downloads/1');
  final saved = <({String fileName, Uint8List bytes, String mimeType})>[];
  Object? saveError;
  List<PlatformFile> picked = [];
  Object? pickError;
  Completer<void>? copying;
  int picks = 0;

  Future<void> _pick(Function(FilePickerStatus)? onFileLoading) async {
    picks++;
    final copying = this.copying;
    if (copying != null) {
      onFileLoading?.call(FilePickerStatus.picking);
      await copying.future;
    }
    final error = pickError;
    if (error != null) throw error;
  }

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    await _pick(onFileLoading);
    return picked.firstOrNull;
  }

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    await _pick(onFileLoading);
    return picked;
  }

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileSaving,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    final error = saveError;
    if (error != null) throw error;
    saved.add((fileName: fileName, bytes: bytes, mimeType: mimeType));
    return answer;
  }
}

FakeFilePicker installFakeFilePicker() {
  final picker = FakeFilePicker();
  final original = FilePickerPlatform.instance;
  FilePickerPlatform.instance = picker;
  addTearDown(() => FilePickerPlatform.instance = original);
  return picker;
}

class FakeImagePicker extends ImagePickerPlatform {
  final calls = <String>[];
  List<XFile> answer = [];
  Object? error;

  Future<T> _answer<T>(String call, T value) async {
    calls.add(call);
    final error = this.error;
    if (error != null) throw error;
    return value;
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) => _answer('image:${source.name}', answer.firstOrNull);

  @override
  Future<List<XFile>> getMedia({required MediaOptions options}) =>
      _answer('media', answer);

  @override
  Future<XFile?> getVideo({
    required ImageSource source,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    Duration? maxDuration,
  }) => _answer('video:${source.name}', answer.firstOrNull);
}

FakeImagePicker installFakeImagePicker() {
  final picker = FakeImagePicker();
  final original = ImagePickerPlatform.instance;
  ImagePickerPlatform.instance = picker;
  addTearDown(() => ImagePickerPlatform.instance = original);
  return picker;
}

final class _FakeGal extends GalPlatform {
  _FakeGal(this._fakes);

  final DeviceFakes _fakes;

  void _refuseIfAsked() {
    final type = _fakes.galleryRefuses;
    if (type == null) return;
    throw GalException.fromPlatformException(
      PlatformException(code: type.code),
      StackTrace.current,
    );
  }

  @override
  Future<void> putImageBytes(
    Uint8List bytes, {
    String? album,
    required String name,
  }) async {
    _refuseIfAsked();
    _fakes.gallery.add((
      method: 'putImageBytes',
      path: null,
      bytes: bytes,
      name: name,
    ));
  }

  @override
  Future<void> putVideo(String path, {String? album}) async {
    _refuseIfAsked();
    _fakes.gallery.add((
      method: 'putVideo',
      path: path,
      bytes: null,
      name: null,
    ));
    _fakes.galleryFilesPresent.add(File(path).existsSync());
  }
}

class DeviceFakes {
  DeviceFakes._(this.picker);

  final gallery =
      <({String method, String? path, Uint8List? bytes, String? name})>[];
  final galleryFilesPresent = <bool>[];
  final sharePlus = <Map<Object?, Object?>>[];
  final nativeShares = <Map<Object?, Object?>>[];
  final exported = <({String path, String mimeType, Uint8List bytes})>[];
  final FakeFilePicker picker;
  GalExceptionType? galleryRefuses;
  bool exportAnswer = true;
  PlatformException? nativeShareError;

  List<Map<Object?, Object?>> get shared => [...sharePlus, ...nativeShares];
}

DeviceFakes installDeviceFakes() {
  final fakes = DeviceFakes._(installFakeFilePicker());
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  const shareOut = MethodChannel('zuno/share_out');
  const files = MethodChannel('zuno/files');
  final originalGal = GalPlatform.instance;
  GalPlatform.instance = _FakeGal(fakes);
  messenger.setMockMethodCallHandler(share, (call) async {
    fakes.sharePlus.add(call.arguments as Map<Object?, Object?>);
    return 'dev.fluttercommunity.plus/share/success';
  });
  messenger.setMockMethodCallHandler(shareOut, (call) async {
    final error = fakes.nativeShareError;
    if (error != null) throw error;
    if (call.method != 'shareFiles') throw MissingPluginException();
    fakes.nativeShares.add(call.arguments as Map<Object?, Object?>);
    return null;
  });
  messenger.setMockMethodCallHandler(files, (call) async {
    if (call.method != 'exportFile') throw MissingPluginException();
    final args = call.arguments as Map<Object?, Object?>;
    final path = args['path']! as String;
    fakes.exported.add((
      path: path,
      mimeType: args['mimeType']! as String,
      bytes: File(path).readAsBytesSync(),
    ));
    return fakes.exportAnswer;
  });
  addTearDown(() {
    GalPlatform.instance = originalGal;
    messenger.setMockMethodCallHandler(share, null);
    messenger.setMockMethodCallHandler(shareOut, null);
    messenger.setMockMethodCallHandler(files, null);
  });
  return fakes;
}
