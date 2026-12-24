import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final scripts = Directory('tool/release').absolute.path;
  late Directory root;
  late String origin;
  late String work;
  late File ghLog;
  late Map<String, String> env;

  String git(String dir, List<String> args) {
    final result = Process.runSync('git', args, workingDirectory: dir);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    return (result.stdout as String).trim();
  }

  void write(String path, String text) => File('$work/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(text);

  void commit(String subject) {
    git(work, ['add', '--all']);
    git(work, ['commit', '--allow-empty', '--quiet', '--message', subject]);
  }

  void push([List<String> refs = const ['master']]) =>
      git(work, ['push', '--quiet', 'origin', ...refs]);

  String remote(String ref, String path) => git(origin, ['show', '$ref:$path']);

  String head(String ref) => git(origin, ['rev-parse', ref]);

  Future<ProcessResult> script(
    String name, [
    Map<String, String> extra = const {},
  ]) => Process.run(
    'bash',
    ['$scripts/$name'],
    workingDirectory: work,
    environment: {...env, ...extra},
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('release_scripts');
    origin = '${root.path}/origin.git';
    work = '${root.path}/work';
    ghLog = File('${root.path}/gh.log');
    Directory(work).createSync();
    git(root.path, ['init', '--quiet', '--bare', origin]);
    git(work, ['init', '--quiet', '--initial-branch', 'master']);
    git(work, ['remote', 'add', 'origin', origin]);
    git(work, ['config', 'user.email', 'bot@example.com']);
    git(work, ['config', 'user.name', 'Bot']);
    git(work, ['config', 'commit.gpgsign', 'false']);
    final gh = File('${root.path}/bin/gh')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\necho "\$*" >> "${ghLog.path}"\n');
    Process.runSync('chmod', ['+x', gh.path]);
    env = {'PATH': '${gh.parent.path}:${Platform.environment['PATH']}'};
    write('pubspec.yaml', 'name: zuno\nversion: 1.3.0+3\n');
    write('docs/release-notes/next.txt', '');
    write('.github/workflows/release.yml', 'name: release\n');
    commit('chore: start');
    git(work, ['tag', 'v1.3.0']);
    push(['master', 'v1.3.0']);
  });

  tearDown(() => root.deleteSync(recursive: true));

  group('cut.sh', () {
    String rcBranches() => git(origin, ['branch', '--list', 'rc/*']);

    String releaseNotes(String ref) =>
        git(origin, ['ls-tree', '--name-only', ref, 'docs/release-notes/']);

    Future<void> cutFix() async {
      write('docs/release-notes/next.txt', 'Fixed\n• Calls ring.\n');
      commit('fix: crash');
      push();
      final cut = await script('cut.sh');
      expect(cut.exitCode, 0, reason: '${cut.stderr}');
    }

    void onRc(String branch, void Function() change) {
      git(work, ['fetch', '--quiet', 'origin']);
      git(work, ['switch', '--quiet', '--detach', 'origin/$branch']);
      change();
      push(['HEAD:refs/heads/$branch']);
      git(work, ['switch', '--quiet', 'master']);
    }

    void refuseRcUpdates() {
      const none = '0000000000000000000000000000000000000000';
      File('$origin/hooks/pre-receive')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '#!/bin/sh\n'
          'while read old new ref; do\n'
          '  case "\$ref" in refs/heads/rc/*)\n'
          '    [ "\$old" != $none ] && [ "\$new" != $none ] && '
          '{ echo "refusing to update \$ref" >&2; exit 1; } ;;\n'
          '  esac\n'
          'done\n'
          'exit 0\n',
        );
      Process.runSync('chmod', ['+x', '$origin/hooks/pre-receive']);
    }

    void prePush(String body) {
      File('$work/.git/hooks/pre-push')
        ..createSync(recursive: true)
        ..writeAsStringSync('#!/bin/sh\n$body\n');
      Process.runSync('chmod', ['+x', '$work/.git/hooks/pre-push']);
    }

    test('cuts a minor release onto master and rc and checks it without shipping it', () async {
      write('docs/release-notes/next.txt', 'New\n• Maps in chats.\n');
      commit('feat: maps');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        git(origin, ['log', '-1', '--format=%s', 'master']),
        'chore: release 1.4.0',
      );
      expect(
        remote('master', 'pubspec.yaml'),
        'name: zuno\nversion: 1.4.0+1004000',
      );
      expect(
        remote('master', 'docs/release-notes/1.4.0.txt'),
        'New\n• Maps in chats.',
      );
      expect(remote('master', 'docs/release-notes/next.txt'), '');
      expect(head('rc/1.4.0'), head('master'));
      expect(ghLog.readAsStringSync(), 'workflow run ci.yml --ref rc/1.4.0\n');
    });

    test('a re-run reuses the cut and checks it again', () async {
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();
      await script('cut.sh');
      final cut = head('master');

      final rerun = await script('cut.sh');

      expect(rerun.exitCode, 0, reason: '${rerun.stderr}');
      expect(head('master'), cut);
      expect(head('rc/1.4.0'), cut);
      expect(
        ghLog.readAsStringSync(),
        'workflow run ci.yml --ref rc/1.4.0\n' * 2,
      );
    });

    test('a week with only chores cuts nothing', () async {
      commit('chore: tidy');
      push();
      final before = head('master');

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('nothing to cut'));
      expect(head('master'), before);
      expect(ghLog.existsSync(), isFalse);
    });

    test(
      'a week with only dependency bumps cuts a patch with the standard notes',
      () async {
        commit('chore(deps): bump x');
        push();

        final result = await script('cut.sh');

        expect(result.exitCode, 0, reason: '${result.stderr}');
        expect(
          git(origin, ['log', '-1', '--format=%s', 'master']),
          'chore: release 1.3.1',
        );
        expect(
          remote('master', 'docs/release-notes/1.3.1.txt'),
          'Fixed\n• Security and stability updates.',
        );
        expect(head('rc/1.3.1'), head('master'));
      },
    );

    test('a re-run of a bumps-only cut changes nothing', () async {
      commit('chore(deps): bump x');
      push();
      await script('cut.sh');
      final cut = head('master');

      final rerun = await script('cut.sh');

      expect(rerun.exitCode, 0, reason: '${rerun.stderr}');
      expect(head('master'), cut);
      expect(
        remote('master', 'docs/release-notes/1.3.1.txt'),
        'Fixed\n• Security and stability updates.',
      );
    });

    test(
      'a feat after a waiting bumps-only cut still needs its notes',
      () async {
        commit('chore(deps): bump x');
        push();
        await script('cut.sh');
        commit('feat: maps');
        push();
        final before = head('master');

        final result = await script('cut.sh');

        expect(result.exitCode, isNot(0));
        expect(result.stderr, contains('empty'));
        expect(head('master'), before);
        expect(rcBranches().trim(), 'rc/1.3.1');
      },
    );

    test('a dev-only bump cuts nothing', () async {
      commit('chore(deps-dev): bump x');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('nothing to cut'));
      expect(rcBranches(), '');
    });

    test('a fix beside a bump still needs its notes', () async {
      commit('chore(deps): bump x');
      commit('fix: crash');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('empty'));
      expect(rcBranches(), '');
    });

    test(
      'empty release notes stop the cut before anything is pushed',
      () async {
        commit('fix: crash');
        push();
        final before = head('master');

        final result = await script('cut.sh');

        expect(result.exitCode, isNot(0));
        expect(result.stderr, contains('empty'));
        expect(head('master'), before);
        expect(rcBranches(), '');
        expect(ghLog.existsSync(), isFalse);
      },
    );

    test('a waiting rc at an older master commit is absorbed', () async {
      write('docs/release-notes/next.txt', 'Fixed\n• Calls ring.\n');
      commit('fix: crash');
      push(['master', 'master:refs/heads/rc/1.3.1']);
      commit('fix: another');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        remote('master', 'docs/release-notes/1.3.1.txt'),
        'Fixed\n• Calls ring.',
      );
      expect(head('rc/1.3.1'), head('master'));
    });

    test('a re-run folds new notes into the cut and moves rc', () async {
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();
      await script('cut.sh');
      refuseRcUpdates();
      write('docs/release-notes/next.txt', 'Fixed\n• Calls ring.\n');
      commit('fix: later');

      final rerun = await script('cut.sh');

      expect(rerun.exitCode, 0, reason: '${rerun.stderr}');
      expect(
        remote('master', 'docs/release-notes/1.4.0.txt'),
        'New\n• Maps.\n\nFixed\n• Calls ring.',
      );
      expect(remote('master', 'docs/release-notes/next.txt'), '');
      expect(head('rc/1.4.0'), head('master'));
    });

    test("absorbs last week's waiting cut into a higher version", () async {
      await cutFix();
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        remote('master', 'docs/release-notes/1.4.0.txt'),
        'New\n• Maps.\n\nFixed\n• Calls ring.',
      );
      expect(releaseNotes('master'), isNot(contains('1.3.1.txt')));
      expect(rcBranches(), 'rc/1.4.0');
      expect(head('rc/1.4.0'), head('master'));
      expect(result.stdout, contains('Absorbed rc/1.3.1 into rc/1.4.0.'));
      expect(
        ghLog.readAsStringSync(),
        'workflow run ci.yml --ref rc/1.3.1\n'
        'workflow run ci.yml --ref rc/1.4.0\n',
      );
    });

    test('absorbs a waiting cut of the same version', () async {
      await cutFix();
      refuseRcUpdates();
      write('docs/release-notes/next.txt', 'Fixed\n• +2 more bugs.\n');
      commit('fix: hang');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        remote('master', 'docs/release-notes/1.3.1.txt'),
        'Fixed\n• Calls ring.\n• +2 more bugs.',
      );
      expect(head('rc/1.3.1'), head('master'));
    });

    test('absorbs a waiting rc carrying a picked fix', () async {
      await cutFix();
      write('lib/a.txt', 'fixed\n');
      commit('fix: hang');
      push();
      final fix = git(work, ['rev-parse', 'HEAD']);
      onRc('rc/1.3.1', () => git(work, ['cherry-pick', '-x', fix]));

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(head('rc/1.3.1'), head('master'));
      expect(remote('rc/1.3.1', 'lib/a.txt'), 'fixed');
    });

    test('a foreign commit on a waiting rc stops the cut', () async {
      await cutFix();
      late String foreign;
      onRc('rc/1.3.1', () {
        write('lib/b.txt', 'only here\n');
        commit('fix: rc only');
        foreign = git(work, ['rev-parse', 'HEAD']);
      });
      commit('fix: another');
      push();
      final before = head('master');

      final result = await script('cut.sh');

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('rc/1.3.1 has commits master lacks'));
      expect(result.stderr, contains(foreign));
      expect(head('master'), before);
      expect(head('rc/1.3.1'), foreign);
    });

    test('a merge commit on a waiting rc stops the cut', () async {
      await cutFix();
      commit('fix: hang');
      push();
      final fix = git(work, ['rev-parse', 'HEAD']);
      onRc(
        'rc/1.3.1',
        () => git(work, [
          'merge',
          '--quiet',
          '--no-ff',
          '--message',
          'Merge fix',
          fix,
        ]),
      );
      final before = head('master');

      final result = await script('cut.sh');

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('rc/1.3.1 has commits master lacks'));
      expect(head('master'), before);
    });

    test('notes edited by hand on a waiting rc stop the cut', () async {
      await cutFix();
      onRc('rc/1.3.1', () {
        write('docs/release-notes/1.3.1.txt', 'Fixed\n• +2 more bugs.\n');
        commit('docs: two bugs');
      });
      commit('fix: another');
      push();
      final before = head('master');

      final result = await script('cut.sh');

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('rc/1.3.1 has commits master lacks'));
      expect(head('master'), before);
    });

    test('absorbs a failed hotfix and drops its notes', () async {
      write('lib/a.txt', 'fixed\n');
      commit('fix: crash');
      push();
      final hotfix = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': 'Fixed\n• Calls ring.',
      });
      expect(hotfix.exitCode, 0, reason: '${hotfix.stderr}');
      git(work, ['switch', '--quiet', 'master']);
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();

      final result = await script('cut.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(remote('master', 'docs/release-notes/1.4.0.txt'), 'New\n• Maps.');
      expect(rcBranches(), 'rc/1.4.0');
    });

    test(
      'merged notes over 500 characters stop the cut before anything moves',
      () async {
        write('docs/release-notes/next.txt', 'New\n• ${'a' * 300}\n');
        commit('feat: maps');
        push();
        await script('cut.sh');
        write('docs/release-notes/next.txt', 'New\n• ${'b' * 300}\n');
        commit('feat: calls');
        push();
        final master = head('master');
        final rc = head('rc/1.4.0');

        final result = await script('cut.sh');

        expect(result.exitCode, isNot(0));
        expect(result.stderr, contains('Play allows 500'));
        expect(head('master'), master);
        expect(head('rc/1.4.0'), rc);
      },
    );

    test('a pick pushed mid-cut keeps the branch and fails the cut', () async {
      await cutFix();
      final moved = git(work, ['rev-parse', 'master~1']);
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();
      prePush(
        '[ -e "$work/.moved" ] && exit 0\n'
        'touch "$work/.moved"\n'
        'git --git-dir="$origin" update-ref refs/heads/rc/1.3.1 $moved',
      );
      final before = head('master');

      final result = await script('cut.sh');

      expect(result.exitCode, isNot(0));
      expect(head('rc/1.3.1'), moved);
      expect(head('master'), before);
    });

    test('a pick pushed mid-cut onto a same-version rc keeps it', () async {
      await cutFix();
      final moved = git(work, ['rev-parse', 'master~1']);
      write('docs/release-notes/next.txt', 'Fixed\n• +2 more bugs.\n');
      commit('fix: hang');
      push();
      prePush(
        '[ -e "$work/.moved" ] && exit 0\n'
        'touch "$work/.moved"\n'
        'git --git-dir="$origin" update-ref refs/heads/rc/1.3.1 $moved',
      );
      final before = head('master');

      final result = await script('cut.sh');

      expect(result.exitCode, isNot(0));
      expect(head('rc/1.3.1'), moved);
      expect(head('master'), before);
    });

    test('a re-run after a partial cut finishes it', () async {
      await cutFix();
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();
      prePush(
        'grep -q refs/heads/rc/1.4.0 || exit 0\n'
        '[ -e "$work/.refused" ] && exit 0\n'
        'touch "$work/.refused"\n'
        'exit 1',
      );
      final partial = await script('cut.sh');
      expect(partial.exitCode, isNot(0));
      final cut = head('master');
      expect(rcBranches(), '');

      final rerun = await script('cut.sh');

      expect(rerun.exitCode, 0, reason: '${rerun.stderr}');
      expect(head('master'), cut);
      expect(rcBranches(), 'rc/1.4.0');
      expect(head('rc/1.4.0'), cut);
    });

    test('leaves rc/dry-run and tagged rc branches alone', () async {
      push(['master:refs/heads/rc/dry-run', 'master:refs/heads/rc/1.3.0']);
      final start = head('master');

      await cutFix();

      expect(head('rc/dry-run'), start);
      expect(head('rc/1.3.0'), start);
      expect(head('rc/1.3.1'), head('master'));
    });
  });

  group('ship.sh', () {
    test('ships the release the cut left waiting', () async {
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();
      await script('cut.sh');

      final result = await script('ship.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(
        ghLog.readAsStringSync(),
        'workflow run ci.yml --ref rc/1.4.0\n'
        'workflow run release.yml --ref rc/1.4.0\n',
      );
    });

    test('ships nothing when no release is waiting', () async {
      push(['master:refs/heads/rc/1.3.0', 'master:refs/heads/rc/dry-run']);

      final result = await script('ship.sh');

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stdout, contains('nothing to ship'));
      expect(ghLog.existsSync(), isFalse);
    });

    test('two waiting releases stop the ship', () async {
      push(['master:refs/heads/rc/1.3.1', 'master:refs/heads/rc/1.4.0']);

      final result = await script('ship.sh');

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('rc/1.3.1 rc/1.4.0'));
      expect(ghLog.existsSync(), isFalse);
    });
  });

  group('hotfix.sh', () {
    test('refuses while a cut release waits to ship', () async {
      write('docs/release-notes/next.txt', 'New\n• Maps.\n');
      commit('feat: maps');
      push();
      await script('cut.sh');
      write('lib/a.txt', 'fixed\n');
      commit('fix: crash');
      push();

      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('rc/1.4.0 is waiting to ship'));
      expect(git(origin, ['branch', '--list', 'rc/1.3.1']), '');
      expect(ghLog.readAsStringSync(), 'workflow run ci.yml --ref rc/1.4.0\n');
    });

    test('cherry-picks onto rc/1.3.1 from v1.3.0 and dispatches', () async {
      write('lib/a.txt', 'fixed\n');
      commit('fix: crash');
      push();
      final fix = git(work, ['rev-parse', 'HEAD']);

      final result = await script('hotfix.sh', {
        'COMMITS': fix,
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(remote('rc/1.3.1', 'lib/a.txt'), 'fixed');
      expect(
        remote('rc/1.3.1', 'pubspec.yaml'),
        'name: zuno\nversion: 1.3.1+1003001',
      );
      expect(
        remote('rc/1.3.1', 'docs/release-notes/1.3.1.txt'),
        'Fixed\n• Calls ring.',
      );
      expect(
        git(origin, ['log', '-1', '--format=%s', 'rc/1.3.1']),
        'chore: release 1.3.1',
      );
      git(origin, ['merge-base', '--is-ancestor', 'v1.3.0', 'rc/1.3.1']);
      expect(remote('master', 'pubspec.yaml'), 'name: zuno\nversion: 1.3.0+3');
      expect(
        ghLog.readAsStringSync(),
        'workflow run release.yml --ref rc/1.3.1\n',
      );
    });

    test('a fix that also added a notes line still cherry-picks', () async {
      write('docs/release-notes/next.txt', 'Maps.\n');
      commit('feat: maps');
      write('docs/release-notes/next.txt', 'Maps.\nNo more crash on launch.\n');
      write('lib/b.txt', 'fixed\n');
      commit('fix: crash');
      push();
      final fix = git(work, ['rev-parse', 'HEAD']);

      final result = await script('hotfix.sh', {
        'COMMITS': fix,
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(remote('rc/1.3.1', 'lib/b.txt'), 'fixed');
      expect(remote('rc/1.3.1', 'docs/release-notes/next.txt'), '');
      expect(
        git(origin, ['log', '-1', '--format=%s', 'rc/1.3.1~1']),
        'fix: crash',
      );
      expect(
        git(origin, ['log', '-1', '--format=%B', 'rc/1.3.1~1']),
        contains('(cherry picked from commit $fix)'),
      );
    });

    test('refuses a commit that is not on master', () async {
      git(work, ['switch', '--quiet', '--create', 'side']);
      write('lib/c.txt', 'side\n');
      commit('fix: unmerged');
      final side = git(work, ['rev-parse', 'HEAD']);
      git(work, ['switch', '--quiet', 'master']);

      final result = await script('hotfix.sh', {
        'COMMITS': side,
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('not on master'));
      expect(git(origin, ['branch', '--list', 'rc/*']), '');
      expect(ghLog.existsSync(), isFalse);
    });

    test('refuses a merge commit', () async {
      git(work, ['switch', '--quiet', '--create', 'side']);
      write('lib/a.txt', 'fixed\n');
      commit('fix: crash');
      git(work, ['switch', '--quiet', 'master']);
      git(work, ['merge', '--quiet', '--no-ff', 'side', '--message', 'Merge']);
      push();

      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('is a merge commit'));
      expect(git(origin, ['branch', '--list', 'rc/*']), '');
      expect(ghLog.existsSync(), isFalse);
    });

    test('a pick that fails without a conflict stops the hotfix', () async {
      write('lib/a.txt', 'fixed\n');
      commit('fix: crash');
      final first = git(work, ['rev-parse', 'HEAD']);
      write('lib/b.txt', 'fixed\n');
      commit('fix: hang');
      final second = git(work, ['rev-parse', 'HEAD']);
      push();
      git(work, ['switch', '--quiet', '--detach', 'v1.3.0']);
      write('lib/b.txt', 'stray\n');

      final result = await script('hotfix.sh', {
        'COMMITS': '$first $second',
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('$second could not be cherry-picked'));
      expect(git(origin, ['branch', '--list', 'rc/*']), '');
      expect(ghLog.existsSync(), isFalse);
    });

    test('a fix the base tag already has stops the hotfix', () async {
      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'v1.3.0']),
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('Nothing to hotfix'));
      expect(git(origin, ['branch', '--list', 'rc/*']), '');
      expect(ghLog.existsSync(), isFalse);
    });

    test('a conflicting fix aborts with nothing pushed', () async {
      write('lib/a.txt', 'one\n');
      commit('chore: add a');
      write('lib/a.txt', 'two\n');
      commit('fix: change a');
      push();

      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('does not apply cleanly'));
      expect(git(origin, ['branch', '--list', 'rc/*']), '');
      expect(ghLog.existsSync(), isFalse);
    });

    test('refuses a base tag from before the pipeline', () async {
      git(work, ['rm', '--quiet', '.github/workflows/release.yml']);
      commit('chore: drop pipeline');
      git(work, ['tag', 'v1.3.9']);
      push(['master', 'v1.3.9']);

      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': 'Fixed\n• Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('predates the release pipeline'));
    });

    test('blank notes stop the hotfix', () async {
      commit('fix: crash');
      push();

      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': ' ',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('empty'));
      expect(ghLog.existsSync(), isFalse);
    });

    test('notes on one line stop the hotfix', () async {
      commit('fix: crash');
      push();

      final result = await script('hotfix.sh', {
        'COMMITS': git(work, ['rev-parse', 'HEAD']),
        'NOTES': 'Fixed • Calls ring.',
      });

      expect(result.exitCode, isNot(0));
      expect(result.stderr, contains('is not a bullet under New or Fixed'));
      expect(ghLog.existsSync(), isFalse);
    });
  });
}
