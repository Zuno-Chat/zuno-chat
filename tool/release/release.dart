final class Version implements Comparable<Version> {
  const Version(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static final _pattern = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');

  static Version? tryParse(String text) {
    final match = _pattern.firstMatch(text);
    if (match == null) return null;
    return Version(
      int.parse(match[1]!),
      int.parse(match[2]!),
      int.parse(match[3]!),
    );
  }

  static Version? fromTag(String tag) =>
      tag.startsWith('v') ? tryParse(tag.substring(1)) : null;

  static Version? fromBranch(String branch) =>
      branch.startsWith('rc/') ? tryParse(branch.substring(3)) : null;

  Version nextMinor() => Version(major, minor + 1, 0);

  Version nextPatch() => Version(major, minor, patch + 1);

  int get buildNumber {
    if (major > 2099 || minor > 999 || patch > 999) {
      throw StateError(
        '$this has no build number: MAJOR must stay at or below 2099, '
        'MINOR and PATCH at or below 999',
      );
    }
    return major * 1000000 + minor * 1000 + patch;
  }

  String get tag => 'v$this';

  String get branch => 'rc/$this';

  String get pubspecVersion => '$this+$buildNumber';

  @override
  int compareTo(Version other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  @override
  bool operator ==(Object other) =>
      other is Version &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => '$major.$minor.$patch';
}

final _commitType = RegExp(
  r'(?:^|;\s*)([a-z]+)(?:\(([^)]*)\))?!?:',
  caseSensitive: false,
);

Set<String> commitTypes(String subject) => {
  for (final match in _commitType.allMatches(subject)) match[1]!.toLowerCase(),
};

bool shipsDependency(String subject) => _commitType
    .allMatches(subject)
    .any((match) => match[2]?.trim().toLowerCase() == 'deps');

Version? highestRelease(Iterable<String> tags) {
  Version? highest;
  for (final version in tags.map(Version.fromTag).nonNulls) {
    if (highest == null || version.compareTo(highest) > 0) highest = version;
  }
  return highest;
}

List<Version> unshipped(Iterable<Version> versions, Iterable<String> tags) {
  final highest = highestRelease(tags);
  return [
    for (final version in versions)
      if (highest == null || version.compareTo(highest) > 0) version,
  ]..sort();
}

List<Version> waitingReleases(
  Iterable<String> branches,
  Iterable<String> tags,
) => unshipped(branches.map(Version.fromBranch).nonNulls, tags);

const _userFacingTypes = {'feat', 'fix'};

bool _userFacing(Iterable<String> subjects) =>
    subjects.expand(commitTypes).any(_userFacingTypes.contains);

Version? nextRelease(Version latest, Iterable<String> subjects) {
  if (subjects.expand(commitTypes).contains('feat')) return latest.nextMinor();
  if (_userFacing(subjects) || subjects.any(shipsDependency)) {
    return latest.nextPatch();
  }
  return null;
}

final _cherryPickTrailer = RegExp(
  r'\(cherry picked from commit ([0-9a-f]{40})\)',
);

Set<String> cherryPickSources(String messages) => {
  for (final match in _cherryPickTrailer.allMatches(messages)) match[1]!,
};

const maxNotesLength = 500;

const _newHeading = 'New';
const _fixedHeading = 'Fixed';
const _bullet = '• ';
final _moreBugs = RegExp(r'^• \+(\d+) more bugs?\.?$');

String mergeNotes(Iterable<({String path, String text})> files) {
  final features = <String>{};
  final fixes = <String>{};
  var moreBugs = 0;
  for (final file in files) {
    Set<String>? section;
    for (final raw in file.text.split('\n')) {
      final line = raw.trim();
      if (line.isEmpty) continue;
      if (line == _newHeading || line == _fixedHeading) {
        section = line == _newHeading ? features : fixes;
        continue;
      }
      final more = _moreBugs.firstMatch(line);
      if (more != null && section == fixes) {
        moreBugs += int.parse(more[1]!);
        continue;
      }
      if (more != null || section == null || !line.startsWith(_bullet)) {
        throw FormatException(
          '${file.path}: "$line" is not a bullet under New or Fixed',
        );
      }
      section.add(line);
    }
  }
  return [
    if (features.isNotEmpty) [_newHeading, ...features].join('\n'),
    if (fixes.isNotEmpty || moreBugs > 0)
      [
        _fixedHeading,
        ...fixes,
        if (moreBugs > 0)
          '• +$moreBugs more ${moreBugs == 1 ? 'bug' : 'bugs'}.',
      ].join('\n'),
  ].join('\n\n');
}

const dependencyNotes = 'Fixed\n• Security and stability updates.';

String releaseNotes(String merged, Iterable<String> subjects) {
  final written = merged == dependencyNotes ? '' : merged;
  return written.isEmpty && !_userFacing(subjects) ? dependencyNotes : written;
}

final _releaseSubject = RegExp(r'^chore: release \d+\.\d+\.\d+$');

bool isReleaseCommit(String subject, Iterable<String> paths) =>
    _releaseSubject.hasMatch(subject) &&
    paths.isNotEmpty &&
    paths.every(
      (path) =>
          path == 'pubspec.yaml' || path.startsWith('docs/release-notes/'),
    );

String? notesProblem(String path, String notes) {
  final text = notes.replaceAll('\r\n', '\n').trim();
  if (text.isEmpty) return '$path: the release notes are empty';
  try {
    mergeNotes([(path: path, text: text)]);
  } on FormatException catch (error) {
    return error.message;
  }
  final length = text.runes.length;
  if (length > maxNotesLength) {
    return '$path: the release notes are $length characters; '
        'Play allows $maxNotesLength';
  }
  return null;
}

final _versionLine = RegExp(r'^version:[ \t]*(\S*).*$', multiLine: true);

String? pubspecVersion(String pubspec) => _versionLine.firstMatch(pubspec)?[1];

String withPubspecVersion(String pubspec, Version version) {
  if (!_versionLine.hasMatch(pubspec)) {
    throw const FormatException('pubspec.yaml has no top-level version line');
  }
  return pubspec.replaceFirst(
    _versionLine,
    'version: ${version.pubspecVersion}',
  );
}

String? releaseProblem({
  required Version version,
  required Iterable<String> tags,
  required String pubspec,
}) {
  final tagList = tags.toList();
  if (tagList.contains(version.tag)) {
    return '${version.tag} already exists, so $version is spent';
  }
  final latest = highestRelease(tagList);
  if (latest != null && version.compareTo(latest) <= 0) {
    return '$version is not above the latest release, $latest; '
        'the App Store rejects a lower version';
  }
  final declared = pubspecVersion(pubspec);
  if (declared != version.pubspecVersion) {
    return 'pubspec.yaml declares $declared, '
        'expected ${version.pubspecVersion}';
  }
  return null;
}
