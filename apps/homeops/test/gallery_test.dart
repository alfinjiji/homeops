import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/gallery_screen.dart';
import 'package:homeops/features/media_viewer.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/format.dart';
import 'package:homeops/src/media_cache.dart';
import 'package:homeops/src/models_media.dart';
import 'package:homeops/src/sync/device_conditions.dart';
import 'package:homeops/src/sync/local_media.dart';
import 'package:homeops/src/sync/sync_controller.dart';
import 'package:homeops/src/sync/sync_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class _Api extends ApiClient {
  _Api(this.library)
    : super(baseUrl: 'http://t', tokenStore: MemoryTokenStore()) {
    userId = 'me';
  }

  final List<MediaItem> library;
  final calls = <String>[];

  /// How many items the first page holds; the rest come on the next.
  int pageSize = 100;
  bool down = false;

  /// No thumbnail, and an original that is not an image (a HEIC on the web).
  bool undrawable = false;

  @override
  Future<MediaPage> getMediaPage({
    String? cursor,
    String? folder,
    String? kind,
    bool mine = false,
    int limit = 60,
  }) async {
    calls.add('page cursor=$cursor kind=$kind mine=$mine folder=$folder');
    final from = cursor == null ? 0 : int.parse(cursor);
    final found = [
      for (final m in library)
        if (kind == null || m.kind == kind) m,
    ];
    final to = (from + pageSize).clamp(0, found.length);
    return MediaPage(found.sublist(from, to), to < found.length ? '$to' : null);
  }

  @override
  Future<MediaSummary> getMediaSummary() async =>
      MediaSummary(library.length, 2048, const []);

  @override
  Future<Uint8List> getMediaBytes(String id, {bool thumb = false}) async {
    calls.add('${thumb ? 'thumb' : 'file'} $id');
    if (!thumb && down) throw ApiNetworkException('down');
    if (undrawable) {
      if (thumb) throw const ApiException(404, 'not_found', 'no thumbnail');
      return Uint8List.fromList([1, 2, 3, 4]);
    }
    return _pixel;
  }

  @override
  Future<void> deleteMedia(String id) async {
    calls.add('delete $id');
    library.removeWhere((m) => m.id == id);
  }
}

class _NoMedia implements LocalMediaSource {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Wifi implements DeviceConditions {
  @override
  Future<DeviceState> read() async => const DeviceState(NetworkKind.wifi, true);
  @override
  Stream<void> get changes => const Stream.empty();
}

MediaItem _item(String id, {String owner = 'me', String kind = 'photo'}) =>
    MediaItem(
      id: id,
      ownerId: owner,
      ownerName: 'Sam',
      filename: '$id.jpg',
      mime: kind == 'video' ? 'video/mp4' : 'image/jpeg',
      kind: kind,
      sizeBytes: 1024,
      takenAt: DateTime.utc(2025, 5, 1, 12),
      visibility: 'shared',
    );

Future<void> _pump(
  WidgetTester t,
  _Api api, {
  Size size = const Size(400, 800),
}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final sync = SyncController(
    api: api,
    source: _NoMedia(),
    conditions: _Wifi(),
  );
  await t.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: GalleryScreen(api: api, sync: sync, onOpenSync: () {}),
      ),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _open(WidgetTester t, String id) async {
  await t.tap(find.byKey(ValueKey('media-$id')));
  // Double-tap recognition holds a single tap back briefly.
  await t.pumpAndSettle();
}

void main() {
  test('days are named the way people say them', () {
    final now = DateTime(2026, 12, 21, 9);
    expect(dayLabel(DateTime(2026, 12, 21), now), 'Today');
    expect(dayLabel(DateTime(2026, 12, 20, 23), now), 'Yesterday');
    expect(dayLabel(DateTime(2026, 12, 16), now), 'Wednesday');
    expect(dayLabel(DateTime(2026, 11, 3), now), '3 November');
    expect(dayLabel(DateTime(2025, 2, 3), now), '3 February 2025');
  });

  test('originals are dropped beyond the limit, thumbnails are kept', () async {
    final api = _Api([]);
    final cache = MediaCache(api, maxOriginals: 2);
    for (final id in ['a', 'b', 'c', 'c', 'a']) {
      await cache.original(id);
      await cache.thumb(id);
    }
    expect(api.calls.where((c) => c.startsWith('file')), [
      'file a',
      'file b',
      'file c',
      'file a',
    ]);
    expect(api.calls.where((c) => c.startsWith('thumb')), [
      'thumb a',
      'thumb b',
      'thumb c',
    ]);
  });

  testWidgets('filters ask the server and can be cleared', (t) async {
    final api = _Api([_item('a')]);
    await _pump(t, api);
    await t.tap(find.text('Videos'));
    await t.pumpAndSettle();
    expect(api.calls.last, contains('kind=video'));
    expect(find.text('Nothing here'), findsOneWidget);
    await t.tap(find.text('Show everything'));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('media-a')), findsOneWidget);
    await t.ensureVisible(find.text('Mine'));
    await t.pumpAndSettle();
    await t.tap(find.text('Mine'));
    await t.pumpAndSettle();
    expect(
      api.calls.lastWhere((c) => c.startsWith('page')),
      contains('mine=true'),
    );
  });

  testWidgets('arrow keys and swipes move between photos, Escape closes', (
    t,
  ) async {
    final api = _Api([_item('a'), _item('b'), _item('c')]);
    await _pump(t, api);
    await _open(t, 'a');
    expect(find.text('1 of 3'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    await t.drag(find.byType(PageView), const Offset(-350, 0));
    await t.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);
    // The original is what is shown, not only the thumbnail.
    expect(api.calls, contains('file c'));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(PageView), findsNothing);
  });

  testWidgets('deleting moves on to the next photo and closes after the last', (
    t,
  ) async {
    final api = _Api([_item('a'), _item('b')]);
    await _pump(t, api);
    await _open(t, 'a');
    Future<void> delete() async {
      await t.tap(find.text('Delete'));
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Delete'));
      await t.pumpAndSettle();
    }

    await delete();
    expect(api.calls, contains('delete a'));
    expect(find.byType(PageView), findsOneWidget);
    await delete();
    expect(api.calls, contains('delete b'));
    expect(find.byType(PageView), findsNothing);
    expect(find.text('No photos yet'), findsOneWidget);
  });

  testWidgets('someone else’s photo offers no private or delete actions', (
    t,
  ) async {
    final api = _Api([_item('a', owner: 'sam')]);
    await _pump(t, api);
    await _open(t, 'a');
    expect(find.text('Info'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.text('Delete'), findsNothing);
    expect(find.byKey(const ValueKey('toggle-private')), findsNothing);
    await t.tap(find.text('Info'));
    await t.pumpAndSettle();
    expect(find.text('a.jpg'), findsOneWidget);
    expect(find.text('Sam'), findsOneWidget);
  });

  testWidgets('a photo that cannot be fetched offers a retry', (t) async {
    final api = _Api([_item('a')])..down = true;
    await _pump(t, api);
    await _open(t, 'a');
    expect(find.text('Retry'), findsOneWidget);
    api.down = false;
    await t.tap(find.text('Retry'));
    await t.pumpAndSettle();
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('a file opened from the storage list reports its deletion', (
    t,
  ) async {
    final api = _Api([_item('a')]);
    final changes = <MediaItem?>[];
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showMediaDetail(
              context,
              api,
              api.library.first,
              onChanged: changes.add,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Delete'));
    await t.pumpAndSettle();
    expect(changes, [null]);
    expect(find.text('open'), findsOneWidget);
  });

  test(
    'a file is streamed with the sign-in token, and errors are reported',
    () async {
      final seen = <String>[];
      final api = ApiClient(
        baseUrl: 'http://t',
        tokenStore: MemoryTokenStore()..write('tok', 'ref'),
        httpClient: MockClient.streaming((request, _) async {
          seen.add('${request.url.path} ${request.headers['authorization']}');
          if (request.url.path.endsWith('/gone/file')) {
            return http.StreamedResponse(
              Stream.value(
                utf8.encode('{"code":"not_found","message":"missing"}'),
              ),
              404,
            );
          }
          return http.StreamedResponse(
            Stream.fromIterable([
              [1, 2],
              [3],
            ]),
            200,
          );
        }),
      );
      final bytes = await api.streamMediaFile('a').expand((c) => c).toList();
      expect(bytes, [1, 2, 3]);
      expect(seen.single, '/media/a/file Bearer tok');
      await expectLater(
        api.streamMediaFile('gone').drain<void>(),
        throwsA(isA<ApiException>()),
      );
    },
  );

  testWidgets(
    'a photo this device cannot draw shows a file card, not a spinner',
    (t) async {
      final api = _Api([_item('a')])..undrawable = true;
      await _pump(t, api);
      await t.tap(find.byKey(const ValueKey('media-a')));
      // Decoding happens outside the test clock.
      for (var i = 0; i < 10; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await t.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.textContaining('No preview for this file type'),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
    },
  );

  testWidgets('the next page loads when the first does not fill the screen', (
    t,
  ) async {
    final api = _Api([for (var i = 0; i < 6; i++) _item('p$i')])..pageSize = 3;
    await _pump(t, api);
    expect(find.byKey(const ValueKey('media-p5')), findsOneWidget);
  });
}
