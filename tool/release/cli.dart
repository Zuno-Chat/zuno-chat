import 'dart:convert';
import 'dart:io';

import 'release.dart';

void main(List<String> args) {
  try {
    final output = run(args, Directory.current.path);
    if (output != null) stdout.writeln(output);
  } on ReleaseFailure catch (failure) {
    _fail(failure.message);
  } on FormatException catch (error) {
    _fail(error.message);
  } on StateError catch (error) {
    _fail(error.message);
  }
}

void _fail(String message) {
  stderr.writeln('release: $message');
  exitCode = 1;
}

final class ReleaseFailure implements Exception {
  const ReleaseFailure(this.message);

  final String message;
}

String? run(List<String> args, String root) => switch (args) {
  ['next'] => _next(root)?.toString() ?? 'none',
  ['hotfix'] => _hotfix(root),
  ['waiting'] => _waiting(root),
  ['absorbable'] => _absorbable(root),
  ['cut-notes', final version] => _cutNotes(root, _parse(version)),
  ['guard', '--dry-run', final branch] => _dryRunVersion(root, branch),
  ['guard', final branch] => _guard(root, branch),
  ['build-number', final version] => '${_parse(version).buildNumber}',
  ['bump', final version] => _bump(root, _parse(version)),
  ['check-notes', final path] => _checkNotes(path),
  _ => throw const ReleaseFailure(
    'usage: next | hotfix | waiting | absorbable | cut-notes <X.Y.Z> | '
    'guard [--dry-run] <branch> | build-number <X.Y.Z> | bump <X.Y.Z> | '
    'check-notes <file>',
  ),
};

String _git(String root, List<String> args) {
  final result = Process.runSync('git', args, workingDirectory: root);
  if (result.exitCode != 0) {
    throw ReleaseFailure('git ${args.join(' ')}: ${result.stderr}'.trim());
  }
  return result.stdout as String;
}

List<String> _gitLines(String root, List<String> args) =>
    const LineSplitter().convert(_git(root, args));

List<String> _tags(String root) => _gitLines(root, ['tag', '--list', 'v*']);

Version _latest(String root) =>
    highestRelease(_tags(root)) ??
    (throw const ReleaseFailure('no vX.Y.Z tag; tag the last release first'));

Version? _next(String root) {
  final latest = _latest(root);
  return nextRelease(latest, _unreleasedSubjects(root, latest));
}

List<String> _unreleasedSubjects(String root, Version latest) {
  final shipped = cherryPickSources(
    _git(root, ['log', '--format=%B', 'HEAD..${latest.tag}']),
  );
  final unreleased = _gitLines(root, [
    'log',
    '--format=%H %s',
    '${latest.tag}..HEAD',
  ]);
  return [
    for (final line in unreleased)
      if (!shipped.contains(line.substring(0, 40))) line.substring(41),
  ];
}

String _hotfix(String root) {
  final latest = _latest(root);
  return '${latest.nextPatch()} ${latest.tag}';
}

Map<String, String> _rcHeads(String root) => {
  for (final line in _gitLines(root, [
    'ls-remote',
    '--heads',
    'origin',
    'refs/heads/rc/*',
  ]))
    line.split('\t').last.replaceFirst('refs/heads/', ''): line
        .split('\t')
        .first,
};

String _waiting(String root) {
  return switch (waitingReleases(_rcHeads(root).keys, _tags(root))) {
    [] => 'none',
    [final version] => '$version',
    final several => throw ReleaseFailure(
      'several releases are waiting to ship '
      '(${several.map((version) => version.branch).join(' ')}); '
      'delete every rc branch but the one to ship',
    ),
  };
}

Map<String, String> _fetchedRcHeads(String root) => {
  for (final line in _gitLines(root, [
    'for-each-ref',
    '--format=%(refname:lstrip=3) %(objectname)',
    'refs/remotes/origin/rc/',
  ]))
    line.split(' ').first: line.split(' ').last,
};

String _absorbable(String root) {
  final heads = _fetchedRcHeads(root);
  final waiting = waitingReleases(heads.keys, _tags(root));
  for (final version in waiting) {
    final foreign = [
      for (final commit in _gitLines(root, [
        'rev-list',
        heads[version.branch]!,
        '--not',
        'HEAD',
      ]))
        if (!_carried(root, commit)) commit,
    ];
    if (foreign.isNotEmpty) {
      throw ReleaseFailure(
        '${version.branch} has commits master lacks: ${foreign.join(' ')}; '
        'ship or delete it by hand',
      );
    }
  }
  return [
    for (final version in waiting) '${version.branch} ${heads[version.branch]}',
  ].join('\n');
}

bool _carried(String root, String commit) =>
    isReleaseCommit(
      _git(root, ['log', '-1', '--format=%s', commit]).trim(),
      _gitLines(root, [
        'diff-tree',
        '--no-commit-id',
        '--name-only',
        '-r',
        commit,
      ]),
    ) ||
    cherryPickSources(_git(root, ['log', '-1', '--format=%B', commit]))
        .any((source) => _onHead(root, source));

bool _onHead(String root, String commit) =>
    Process.runSync('git', [
      'merge-base',
      '--is-ancestor',
      commit,
      'HEAD',
    ], workingDirectory: root).exitCode ==
    0;

String? _cutNotes(String root, Version version) {
  const dir = 'docs/release-notes';
  final draft = File('$root/$dir/next.txt');
  final notes = <Version, File>{
    for (final file in Directory('$root/$dir').listSync().whereType<File>())
      ?_notesVersion(file): file,
  };
  final pending = unshipped(notes.keys, _tags(root));
  final merged = releaseNotes(
    mergeNotes([
      for (final older in pending)
        (path: '$dir/$older.txt', text: notes[older]!.readAsStringSync()),
      (path: '$dir/next.txt', text: draft.readAsStringSync()),
    ]),
    _unreleasedSubjects(root, _latest(root)),
  );
  final problem = notesProblem('$dir/$version.txt', merged);
  if (problem != null) throw ReleaseFailure(problem);
  for (final older in pending) {
    notes[older]!.deleteSync();
  }
  File('$root/$dir/$version.txt').writeAsStringSync('$merged\n');
  draft.writeAsStringSync('');
  return null;
}

Version? _notesVersion(File file) {
  final name = file.uri.pathSegments.last;
  return name.endsWith('.txt')
      ? Version.tryParse(name.substring(0, name.length - 4))
      : null;
}

String _dryRunVersion(String root, String branch) {
  if (branch != 'rc/dry-run') {
    throw ReleaseFailure('a dry run runs on rc/dry-run only, not $branch');
  }
  return '${_next(root) ?? _latest(root).nextPatch()}';
}

String _guard(String root, String branch) {
  final version =
      Version.fromBranch(branch) ??
      (throw ReleaseFailure('$branch is not an rc/X.Y.Z branch'));
  final head = _git(root, ['rev-parse', 'HEAD']).trim();
  final published = _git(root, [
    'ls-remote',
    'origin',
    'refs/heads/$branch',
  ]).split('\t').first.trim();
  if (published != head) {
    throw ReleaseFailure(
      '$branch on origin is at ${published.isEmpty ? 'no commit' : published}, '
      'not $head; dispatch release again to build the branch as it is now',
    );
  }
  final problem = releaseProblem(
    version: version,
    tags: _tags(root),
    pubspec: File('$root/pubspec.yaml').readAsStringSync(),
  );
  if (problem != null) throw ReleaseFailure(problem);
  final dropped = _droppedFixes(root);
  if (dropped.isNotEmpty) {
    throw ReleaseFailure(
      'a tagged release has fixes $version lacks; '
      'cherry-pick -x each onto ${version.branch}: ${dropped.join(' ')}',
    );
  }
  _checkNotes('$root/docs/release-notes/$version.txt');
  return '$version';
}

Set<String> _droppedFixes(String root) {
  final shipped = cherryPickSources(
    _git(root, ['log', '--format=%B', '--tags=v*', '--not', 'HEAD']),
  );
  final carried = {
    ..._gitLines(root, ['rev-list', 'HEAD']),
    ...cherryPickSources(_git(root, ['log', '--format=%B', 'HEAD'])),
  };
  return shipped.difference(carried);
}

Version _parse(String text) =>
    Version.tryParse(text) ?? (throw ReleaseFailure('$text is not X.Y.Z'));

String? _bump(String root, Version version) {
  final pubspec = File('$root/pubspec.yaml');
  pubspec.writeAsStringSync(
    withPubspecVersion(pubspec.readAsStringSync(), version),
  );
  return null;
}

String? _checkNotes(String path) {
  final file = File(path);
  if (!file.existsSync()) throw ReleaseFailure('$path is missing');
  final problem = notesProblem(path, file.readAsStringSync());
  if (problem != null) throw ReleaseFailure(problem);
  return null;
}
