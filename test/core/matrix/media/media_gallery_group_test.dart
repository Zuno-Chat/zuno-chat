import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart';
import 'package:zuno/core/matrix/media/media_gallery_group.dart';

import '../../../helpers/fake_matrix.dart';

void main() {
  late Room room;

  setUp(() {
    room = buildTestRoom(buildTestClient(userId: '@me:example.org'));
  });

  Event media(
    String eventId, {
    String msgtype = MessageTypes.Image,
    String? groupId,
    int index = 0,
    int count = 2,
    String sender = '@me:example.org',
  }) => buildTestEvent(
    room,
    eventId: eventId,
    senderId: sender,
    originServerTs: DateTime(2026, 12, 3, 12),
    content: {
      'msgtype': msgtype,
      'body': eventId,
      if (groupId != null)
        ...galleryGroupContent(id: groupId, index: index, count: count),
    },
  );

  group('galleryGroupOf', () {
    test('round-trips what galleryGroupContent wrote', () {
      final ref = galleryGroupOf(media('a', groupId: 'g1', index: 1, count: 3));
      expect(ref, isNotNull);
      expect(ref!.id, 'g1');
      expect(ref.index, 1);
      expect(ref.count, 3);
    });

    test('is null for a plain media message', () {
      expect(galleryGroupOf(media('a')), isNull);
    });

    test('is null for a malformed group key rather than throwing', () {
      final event = buildTestEvent(
        room,
        eventId: 'a',
        senderId: '@me:example.org',
        content: {
          'msgtype': MessageTypes.Image,
          'body': 'a',
          galleryGroupKey: {'id': 'g1', 'index': 'first', 'count': 2},
        },
      );
      expect(galleryGroupOf(event), isNull);
    });

    test('is null for an out-of-range index or a count below two', () {
      expect(
        galleryGroupOf(media('a', groupId: 'g1', index: 5, count: 3)),
        isNull,
      );
      expect(
        galleryGroupOf(media('b', groupId: 'g1', index: 0, count: 1)),
        isNull,
      );
    });
  });

  group('ownGalleryId', () {
    test('is the gallery id of your own media', () {
      expect(ownGalleryId(media('a', groupId: 'g1'), '@me:example.org'), 'g1');
    });

    test(
      "is null for someone else's media and for media outside a gallery",
      () {
        expect(
          ownGalleryId(
            media('a', groupId: 'g1', sender: '@mal:evil.org'),
            '@me:example.org',
          ),
          isNull,
        );
        expect(ownGalleryId(media('b'), '@me:example.org'), isNull);
        expect(ownGalleryId(media('c', groupId: 'g1'), null), isNull);
      },
    );
  });

  group('groupGalleries', () {
    test('folds a multi-file send into one anchored tile', () {
      final newest = media('b', groupId: 'g1', index: 1);
      final oldest = media('a', groupId: 'g1', index: 0);
      final result = groupGalleries([newest, oldest]);

      expect(result.messages.map((e) => e.eventId), ['b']);
      expect(result.galleries.keys, ['b']);
      expect(result.galleries['b']!.map((e) => e.eventId), ['a', 'b']);
    });

    test('the item the server got last is the gallery on every phone, shown '
        'where its newest item sits', () {
      Event at(String id, int index, int minute) => buildTestEvent(
        room,
        eventId: id,
        senderId: '@me:example.org',
        originServerTs: DateTime(2026, 12, 3, 12, minute),
        content: {
          'msgtype': MessageTypes.Image,
          'body': id,
          ...galleryGroupContent(id: 'g1', index: index, count: 2),
        },
      );
      final text = buildTestEvent(
        room,
        eventId: 'text',
        senderId: '@you:example.org',
        content: {'msgtype': MessageTypes.Text, 'body': 'hi'},
      );

      final onSender = groupGalleries([at('b', 1, 1), text, at('a', 0, 2)]);
      final elsewhere = groupGalleries([at('a', 0, 2), at('b', 1, 1), text]);

      expect(onSender.messages.map((e) => e.eventId), ['a', 'text']);
      expect(onSender.galleries.keys, ['a']);
      expect(elsewhere.galleries.keys, ['a']);
      expect(onSender.galleries['a']!.map((e) => e.eventId), ['a', 'b']);
    });

    test('leaves a single media message standalone', () {
      final result = groupGalleries([media('b'), media('a')]);
      expect(result.galleries, isEmpty);
      expect(result.messages.map((e) => e.eventId), ['b', 'a']);
    });

    test('does not group a lone survivor of a redacted pair', () {
      final redacted = redactedTestEvent(
        media('b', groupId: 'g1', index: 1),
        senderId: '@me:example.org',
      );
      final result = groupGalleries([redacted, media('a', groupId: 'g1')]);

      expect(result.galleries, isEmpty);
      expect(result.messages.map((e) => e.eventId), ['b', 'a']);
    });

    test('keeps a one-item group while its other items are still on their '
        'way or failed to send', () {
      final result = groupGalleries(
        [media('a', groupId: 'g1', index: 0)],
        ownUserId: '@me:example.org',
        ownUnfinishedGalleryIds: {'g1'},
      );

      expect(result.galleries.keys, ['a']);
      expect(result.galleries['a']!.map((e) => e.eventId), ['a']);
    });

    test('another sender cannot join a gallery by reusing its id', () {
      final result = groupGalleries([
        media('x', groupId: 'g1', index: 2, count: 3, sender: '@mal:evil.org'),
        media('b', groupId: 'g1', index: 1, count: 3),
        media('a', groupId: 'g1', index: 0, count: 3),
      ]);

      expect(result.messages.map((e) => e.eventId), ['x', 'b']);
      expect(result.galleries.keys, ['b']);
      expect(result.galleries['b']!.map((e) => e.eventId), ['a', 'b']);
    });

    test('two senders with the same id each keep their own gallery', () {
      final result = groupGalleries([
        media('y', groupId: 'g1', index: 1, sender: '@mal:evil.org'),
        media('x', groupId: 'g1', index: 0, sender: '@mal:evil.org'),
        media('b', groupId: 'g1', index: 1),
        media('a', groupId: 'g1', index: 0),
      ]);

      expect(result.messages.map((e) => e.eventId), ['y', 'b']);
      expect(result.galleries['y']!.map((e) => e.eventId), ['x', 'y']);
      expect(result.galleries['b']!.map((e) => e.eventId), ['a', 'b']);
    });

    test('a failed send keeps only your own one-item group, not one from '
        'someone else with the same id', () {
      final result = groupGalleries(
        [media('x', groupId: 'g1', index: 1, sender: '@mal:evil.org')],
        ownUserId: '@me:example.org',
        ownUnfinishedGalleryIds: {'g1'},
      );

      expect(result.galleries, isEmpty);
      expect(result.messages.map((e) => e.eventId), ['x']);
    });

    test('keeps unrelated messages between two galleries in place', () {
      final result = groupGalleries([
        media('d', groupId: 'g2', index: 1),
        media('c', groupId: 'g2', index: 0),
        buildTestEvent(
          room,
          eventId: 'text',
          senderId: '@you:example.org',
          content: {'msgtype': MessageTypes.Text, 'body': 'hi'},
        ),
        media('b', groupId: 'g1', index: 1),
        media('a', groupId: 'g1', index: 0),
      ]);

      expect(result.messages.map((e) => e.eventId), ['d', 'text', 'b']);
      expect(result.galleries['d']!.map((e) => e.eventId), ['c', 'd']);
      expect(result.galleries['b']!.map((e) => e.eventId), ['a', 'b']);
    });

    test('groups mixed photos and videos sent together', () {
      final result = groupGalleries([
        media('v', msgtype: MessageTypes.Video, groupId: 'g1', index: 1),
        media('i', groupId: 'g1', index: 0),
      ]);
      expect(result.galleries['v']!.map((e) => e.eventId), ['i', 'v']);
    });
  });

  group('inGalleryOrder', () {
    test('brings a gallery together at its newest item, in the order it was '
        'picked', () {
      final ordered = inGalleryOrder([
        media('b', groupId: 'g1', index: 0, count: 3),
        media('other', sender: '@you:example.org'),
        media('c', groupId: 'g1', index: 2, count: 3),
        media('a', groupId: 'g1', index: 1, count: 3),
      ]);

      expect(ordered.map((e) => e.eventId), ['c', 'a', 'b', 'other']);
    });

    test('leaves media outside a gallery where it is', () {
      final ordered = inGalleryOrder([media('b'), media('a')]);

      expect(ordered.map((e) => e.eventId), ['b', 'a']);
    });
  });

  group('galleryTileLayout', () {
    test('shows every thumbnail up to four', () {
      expect(galleryTileLayout(2).visible, 2);
      expect(galleryTileLayout(2).overflow, 0);
      expect(galleryTileLayout(4).visible, 4);
      expect(galleryTileLayout(4).overflow, 0);
    });

    test('collapses the rest into a "+N" on the fourth', () {
      expect(galleryTileLayout(7).visible, 4);
      expect(galleryTileLayout(7).overflow, 3);
    });
  });
}
