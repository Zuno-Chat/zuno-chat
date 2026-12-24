import 'package:flutter_test/flutter_test.dart';

import '../../../tool/release/release.dart';

void main() {
  group('Version', () {
    test('parses tags and rc branches', () {
      expect(Version.fromTag('v1.4.0'), const Version(1, 4, 0));
      expect(Version.fromBranch('rc/1.10.2'), const Version(1, 10, 2));
    });

    test('rejects anything that is not exactly X.Y.Z', () {
      for (final tag in [
        'v1.4',
        'v1.4.0-rc1',
        '1.4.0',
        'release-1.4.0',
        'v1.4.0.1',
      ]) {
        expect(Version.fromTag(tag), isNull, reason: tag);
      }
      expect(Version.fromBranch('rc/dry-run'), isNull);
      expect(Version.fromBranch('master'), isNull);
    });

    test('derives the build number from the version', () {
      expect(const Version(1, 4, 1).buildNumber, 1004001);
      expect(const Version(1, 3, 0).buildNumber, 1003000);
      expect(const Version(2, 0, 0).buildNumber, 2000000);
    });

    test('refuses a build number once a part outgrows its digits', () {
      expect(() => const Version(1, 1000, 0).buildNumber, throwsStateError);
      expect(() => const Version(1, 0, 1000).buildNumber, throwsStateError);
      expect(() => const Version(2100, 0, 0).buildNumber, throwsStateError);
    });

    test('formats tag, branch and pubspec version', () {
      const version = Version(1, 4, 1);
      expect(version.tag, 'v1.4.1');
      expect(version.branch, 'rc/1.4.1');
      expect(version.pubspecVersion, '1.4.1+1004001');
    });
  });

  group('highestRelease', () {
    test('compares numerically, not as text', () {
      expect(
        highestRelease(['v1.9.0', 'v1.10.0', 'v1.2.5']),
        const Version(1, 10, 0),
      );
    });

    test('ignores tags that are not releases', () {
      expect(
        highestRelease(['v2.0.0-rc1', 'v1.3.0', 'nightly', '3.0.0']),
        const Version(1, 3, 0),
      );
    });

    test('is null with no release tags', () {
      expect(highestRelease(['nightly']), isNull);
    });
  });

  group('commitTypes', () {
    test('reads every type in a combined subject', () {
      expect(commitTypes('chore: minimum Android 8.0; fix: cache test raced'), {
        'chore',
        'fix',
      });
    });

    test('accepts scopes, breaking marks and capitals', () {
      expect(commitTypes('feat(chat): reactions'), {'feat'});
      expect(commitTypes('fix!: drop legacy store'), {'fix'});
      expect(commitTypes('Fix: crash on launch'), {'fix'});
    });

    test('ignores a type-like word inside the text', () {
      expect(commitTypes('chore: rename the fix: label'), {'chore'});
      expect(commitTypes('Merge branch rc/1.4.1'), isEmpty);
    });
  });

  group('nextRelease', () {
    const latest = Version(1, 4, 2);

    test('a feat makes a minor release and resets the patch', () {
      expect(
        nextRelease(latest, ['fix: a', 'feat: b']),
        const Version(1, 5, 0),
      );
    });

    test('only fixes make a patch release', () {
      expect(
        nextRelease(latest, ['fix: a', 'chore: b']),
        const Version(1, 4, 3),
      );
    });

    test('a combined subject counts its feat', () {
      expect(
        nextRelease(latest, ['chore: tidy; feat: maps']),
        const Version(1, 5, 0),
      );
    });

    test('nothing user-facing means no release', () {
      expect(
        nextRelease(latest, ['chore: release 1.4.2', 'docs: x', 'test: y']),
        isNull,
      );
      expect(nextRelease(latest, []), isNull);
    });

    test('a dependency bump makes a patch release', () {
      expect(
        nextRelease(latest, ['chore(deps): bump x']),
        const Version(1, 4, 3),
      );
      expect(
        nextRelease(latest, ['chore: tidy; chore(deps): bump x']),
        const Version(1, 4, 3),
      );
      expect(
        nextRelease(latest, ['chore(deps): bump x', 'feat: maps']),
        const Version(1, 5, 0),
      );
    });

    test('a dev-only bump means no release', () {
      expect(
        nextRelease(latest, ['chore(deps-dev): bump x', 'chore(ci): y']),
        isNull,
      );
    });
  });

  group('releaseNotes', () {
    test('bumps alone get the standard notes', () {
      expect(releaseNotes('', ['chore(deps): bump x']), dependencyNotes);
      expect(dependencyNotes, 'Fixed\n• Security and stability updates.');
    });

    test('written notes are kept', () {
      expect(
        releaseNotes('Fixed\n• Calls ring.', ['chore(deps): bump x']),
        'Fixed\n• Calls ring.',
      );
    });

    test('a feat or fix never gets the standard notes', () {
      expect(releaseNotes('', ['chore(deps): bump x', 'fix: crash']), '');
      expect(releaseNotes('', ['feat: maps']), '');
    });

    test("a waiting cut's standard notes are not notes for a feat or fix", () {
      expect(
        releaseNotes(dependencyNotes, ['chore(deps): x', 'feat: maps']),
        '',
      );
      expect(
        releaseNotes(dependencyNotes, ['chore(deps): x']),
        dependencyNotes,
      );
    });
  });

  group('waitingReleases', () {
    test('an rc above the highest tag is waiting to ship', () {
      expect(
        waitingReleases(
          ['rc/1.3.1', 'rc/dry-run', 'rc/1.4.0', 'master'],
          ['v1.3.0', 'v1.3.1'],
        ),
        [const Version(1, 4, 0)],
      );
    });

    test('a shipped or overtaken rc is not waiting', () {
      expect(waitingReleases(['rc/1.3.0', 'rc/1.2.5'], ['v1.3.0']), isEmpty);
      expect(waitingReleases(['rc/dry-run'], ['v1.3.0']), isEmpty);
    });

    test('lists several waiting releases lowest first', () {
      expect(waitingReleases(['rc/1.5.0', 'rc/1.4.1'], ['v1.4.0']), [
        const Version(1, 4, 1),
        const Version(1, 5, 0),
      ]);
    });
  });

  group('unshipped', () {
    test('keeps the versions above the highest tag, lowest first', () {
      expect(
        unshipped(
          const [
            Version(1, 7, 1),
            Version(1, 7, 0),
            Version(1, 8, 0),
            Version(1, 6, 0),
          ],
          ['v1.6.0', 'v1.7.0'],
        ),
        const [Version(1, 7, 1), Version(1, 8, 0)],
      );
    });

    test('keeps every version when nothing is tagged', () {
      expect(unshipped(const [Version(1, 1, 0), Version(1, 0, 0)], []), const [
        Version(1, 0, 0),
        Version(1, 1, 0),
      ]);
    });
  });

  group('mergeNotes', () {
    test('joins bullets oldest first and adds up the uncounted fixes', () {
      expect(
        mergeNotes([
          (path: '1.7.1.txt', text: 'Fixed\n• Calls ring.\n• +1 more bug.\n'),
          (
            path: 'next.txt',
            text: 'New\n• Photos.\n\nFixed\n• Maps load.\n• +2 more bugs.\n',
          ),
        ]),
        'New\n• Photos.\n\nFixed\n• Calls ring.\n• Maps load.\n• +3 more bugs.',
      );
      expect(
        mergeNotes([
          (path: '1.7.1.txt', text: 'New\n• Maps.\n'),
          (path: 'next.txt', text: 'New\n• Photos.\n'),
        ]),
        'New\n• Maps.\n• Photos.',
      );
    });

    test('drops a bullet both carry', () {
      expect(
        mergeNotes([
          (path: '1.7.1.txt', text: 'New\n• Maps.\n\nFixed\n• Calls ring.\n'),
          (path: 'next.txt', text: 'New\n• Maps.\n\nFixed\n• Calls ring.\n'),
        ]),
        'New\n• Maps.\n\nFixed\n• Calls ring.',
      );
    });

    test('leaves out an empty section and counts one bug singular', () {
      expect(
        mergeNotes([(path: 'next.txt', text: 'Fixed\n• +1 more bug.')]),
        'Fixed\n• +1 more bug.',
      );
      expect(
        mergeNotes([(path: 'next.txt', text: 'New\n• Maps.')]),
        'New\n• Maps.',
      );
      expect(
        mergeNotes([
          (path: '1.7.1.txt', text: ''),
          (path: 'next.txt', text: ''),
        ]),
        '',
      );
    });

    test('accepts CRLF, trailing spaces and either plural', () {
      expect(
        mergeNotes([
          (
            path: 'next.txt',
            text: 'New\r\n• Maps.  \r\n\r\nFixed\r\n• +1 more bugs.\r\n',
          ),
        ]),
        'New\n• Maps.\n\nFixed\n• +1 more bug.',
      );
      expect(
        mergeNotes([(path: 'next.txt', text: 'Fixed\n• +2 more bug.')]),
        'Fixed\n• +2 more bugs.',
      );
      expect(
        mergeNotes([(path: 'next.txt', text: 'Fixed\n• +2 more bugs')]),
        'Fixed\n• +2 more bugs.',
      );
    });

    test('refuses a line that is not a bullet under New or Fixed', () {
      for (final (:text, :line) in [
        (text: 'Maps in chats.\n', line: 'Maps in chats.'),
        (text: '• Maps in chats.\n', line: '• Maps in chats.'),
        (text: 'New\n• +2 more bugs.\n', line: '• +2 more bugs.'),
        (text: 'Fixed 2 bugs.\n', line: 'Fixed 2 bugs.'),
      ]) {
        expect(
          () => mergeNotes([(path: 'next.txt', text: text)]),
          throwsA(
            isA<FormatException>().having(
              (error) => error.message,
              'message',
              startsWith('next.txt: "$line"'),
            ),
          ),
          reason: text,
        );
      }
    });
  });

  group('isReleaseCommit', () {
    test('is a chore: release commit touching only the pubspec and notes', () {
      expect(
        isReleaseCommit('chore: release 1.3.1', [
          'pubspec.yaml',
          'docs/release-notes/1.3.1.txt',
        ]),
        isTrue,
      );
      expect(
        isReleaseCommit('chore: release 1.4.0', [
          'docs/release-notes/next.txt',
        ]),
        isTrue,
      );
    });

    test('a hand edit of the notes is not a release commit', () {
      expect(
        isReleaseCommit('docs: two bugs', ['docs/release-notes/1.3.1.txt']),
        isFalse,
      );
      expect(
        isReleaseCommit('chore: release 1.3.1 and more', ['pubspec.yaml']),
        isFalse,
      );
    });

    test('anything else, or no file at all, is not a release commit', () {
      const subject = 'chore: release 1.3.1';
      expect(isReleaseCommit(subject, ['lib/a.dart', 'pubspec.yaml']), isFalse);
      expect(
        isReleaseCommit(subject, ['docs/release-notes-old/1.0.0.txt']),
        isFalse,
      );
      expect(isReleaseCommit(subject, []), isFalse);
    });
  });

  group('cherryPickSources', () {
    test('reads every cherry-pick trailer as a full commit hash', () {
      const a = '1111111111111111111111111111111111111111';
      const b = '2222222222222222222222222222222222222222';
      expect(
        cherryPickSources(
          'fix: crash\n\n(cherry picked from commit $a)\n'
          'chore: release 1.4.1\n'
          'fix: other\n\n(cherry picked from commit $b)\n',
        ),
        {a, b},
      );
    });

    test('ignores messages without a trailer', () {
      expect(cherryPickSources('fix: crash\n\nnot cherry picked\n'), isEmpty);
    });
  });

  group('notesProblem', () {
    test('accepts notes up to 500 characters', () {
      expect(
        notesProblem('1.3.1.txt', 'Fixed\n• Calls ring on the lock screen.\n'),
        isNull,
      );
      expect(notesProblem('1.3.1.txt', 'Fixed\n• ${'a' * 492}'), isNull);
    });

    test('rejects empty or whitespace-only notes', () {
      expect(
        notesProblem('1.3.1.txt', ''),
        '1.3.1.txt: the release notes are empty',
      );
      expect(notesProblem('1.3.1.txt', ' \r\n\n'), contains('empty'));
    });

    test('rejects notes over 500 characters', () {
      expect(
        notesProblem('1.3.1.txt', 'Fixed\n• ${'a' * 493}'),
        startsWith('1.3.1.txt: the release notes are 501 characters'),
      );
    });

    test('rejects a line that is not a bullet under New or Fixed', () {
      expect(
        notesProblem('1.3.1.txt', 'Fixed • Calls ring.'),
        '1.3.1.txt: "Fixed • Calls ring." is not a bullet under New or Fixed',
      );
      expect(notesProblem('1.3.1.txt', 'Fixed 1 bug.\n'), isNotNull);
    });

    test('counts characters, not code units or CRLF bytes', () {
      expect(notesProblem('1.3.1.txt', 'Fixed\n• ${'🎉' * 492}\r\n'), isNull);
      expect(
        notesProblem(
          '1.3.1.txt',
          'Fixed\r\n${List.filled(123, '• a').join('\r\n')}',
        ),
        isNull,
      );
    });
  });

  group('pubspec version', () {
    const pubspec =
        'name: zuno\nversion: 1.3.0+3\n\ndependencies:\n'
        '  foo:\n    version: ^1.0.0\n';

    test('reads the top-level version', () {
      expect(pubspecVersion(pubspec), '1.3.0+3');
    });

    test('rewrites only the top-level version line', () {
      expect(
        withPubspecVersion(pubspec, const Version(1, 4, 0)),
        'name: zuno\nversion: 1.4.0+1004000\n\ndependencies:\n'
        '  foo:\n    version: ^1.0.0\n',
      );
    });

    test('rewrites a version without a build number or with a comment', () {
      expect(
        withPubspecVersion('version: 1.3.0 # old\n', const Version(1, 3, 1)),
        'version: 1.3.1+1003001\n',
      );
    });

    test('refuses a pubspec with no version line', () {
      expect(
        () => withPubspecVersion('name: zuno\n', const Version(1, 4, 0)),
        throwsFormatException,
      );
    });
  });

  group('releaseProblem', () {
    const tags = ['v1.3.0', 'v1.4.0'];
    String pubspecFor(String version) => 'name: zuno\nversion: $version\n';

    test('passes a new version above the latest with a matching pubspec', () {
      expect(
        releaseProblem(
          version: const Version(1, 4, 1),
          tags: tags,
          pubspec: pubspecFor('1.4.1+1004001'),
        ),
        isNull,
      );
    });

    test('blocks a version that already has a tag', () {
      expect(
        releaseProblem(
          version: const Version(1, 4, 0),
          tags: tags,
          pubspec: pubspecFor('1.4.0+1004000'),
        ),
        contains('already exists'),
      );
    });

    test('blocks a version at or below the latest release', () {
      expect(
        releaseProblem(
          version: const Version(1, 3, 1),
          tags: tags,
          pubspec: pubspecFor('1.3.1+1003001'),
        ),
        contains('not above'),
      );
    });

    test('blocks a pubspec that does not match the branch', () {
      expect(
        releaseProblem(
          version: const Version(1, 4, 1),
          tags: tags,
          pubspec: pubspecFor('1.4.0+1004000'),
        ),
        contains('expected 1.4.1+1004001'),
      );
    });
  });
}
