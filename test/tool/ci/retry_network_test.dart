import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final wrapper = File('tool/ci/retry_network.sh').absolute.path;
  final failures = File('tool/ci/network_failures.txt').absolute.path;
  late Directory dir;

  int runs() {
    final counter = File('${dir.path}/runs');
    return counter.existsSync() ? int.parse(counter.readAsStringSync()) : 0;
  }

  Future<ProcessResult> retry(String script) => Process.run(
    'bash',
    [
      wrapper,
      'sh',
      '-c',
      'n=\$(cat runs 2>/dev/null || echo 0); n=\$((n + 1)); echo \$n > runs\n'
          '$script',
    ],
    workingDirectory: dir.path,
    environment: {'RETRY_WAITS': '0 0'},
  );

  bool isNetworkFailure(String line) {
    final grep = Process.runSync(
      'sh',
      ['-c', 'printf "%s\\n" "\$LINE" | grep -Eqf "$failures"'],
      environment: {'LINE': line},
    );
    return grep.exitCode == 0;
  }

  setUp(() => dir = Directory.systemTemp.createTempSync('retry_network'));

  tearDown(() => dir.deleteSync(recursive: true));

  test('passes a success through after one run', () async {
    final result = await retry('echo done');

    expect(result.exitCode, 0, reason: '${result.stdout}');
    expect(result.stdout, contains('done'));
    expect(runs(), 1);
  });

  test('retries a network failure until it passes', () async {
    final result = await retry(
      '[ "\$n" -ge 2 ] && exit 0\n'
      'echo "> Received status code 429 from server: Too Many Requests"\n'
      'exit 1',
    );

    expect(result.exitCode, 0, reason: '${result.stdout}');
    expect(runs(), 2);
    expect(
      result.stdout,
      contains('::warning::Network failure; try 2 of 3 in 0s.'),
    );
  });

  test('does not retry a compile failure', () async {
    final result = await retry('echo "e: Unresolved reference: foo"; exit 1');

    expect(result.exitCode, 1);
    expect(runs(), 1);
  });

  test(
    'gives up after three network failures with the command\'s code',
    () async {
      final result = await retry(
        'echo "Could not resolve host: github.com" >&2; exit 7',
      );

      expect(result.exitCode, 7);
      expect(runs(), 3);
    },
  );

  test('matches the network failures seen in releases', () {
    for (final line in [
      '> Received status code 429 from server: Too Many Requests',
      "- Plugin Repositories (could not resolve plugin artifact 'org.jetbrains.kotlin.android:org.jetbrains.kotlin.android.gradle.plugin:2.4.21')",
      "Could not GET 'https://repo.maven.apache.org/maven2/io/flutter/x.pom'.",
      "fatal: unable to access 'https://github.com/x.git/': Could not resolve host: github.com",
      'fatal: the remote end hung up unexpectedly',
      'error: RPC failed; curl 92 HTTP/2 stream 0 was not closed cleanly',
      "failed downloading 'https://github.com/x/releases/download/v1/x.zip' which is required by binary target 'x'",
      "Failed host lookup: 'pub.dev'",
      'Got TLS error trying to find package http at https://pub.dev.',
      'HTTP error 503: Service Unavailable',
      'Ensure you have network connectivity, then try again.',
      'HttpException: 429 for https://github.com/famedly/dart-vodozemac/releases/download/x',
      'curl: (22) The requested URL returned error: 502',
      'curl: (28) Operation timed out after 30000 milliseconds',
      'Net::ReadTimeout with #<TCPSocket:(closed)>',
      'Failed to open TCP connection to api.appstoreconnect.apple.com:443',
    ]) {
      expect(isNetworkFailure(line), isTrue, reason: line);
    }
  });

  test('leaves real build and test failures alone', () {
    for (final line in [
      'e: Unresolved reference: foo',
      "Test Case '-[RunnerTests.X testY]' failed (0.1 seconds).",
      'Exceeded timeout of 5 seconds, with unfulfilled expectations',
      'javax.net.ssl.SSLHandshakeException: certificate rejected',
      'HttpException: 404 for https://github.com/x',
    ]) {
      expect(isNetworkFailure(line), isFalse, reason: line);
    }
  });

  test('has no blank pattern, which would match every failure', () {
    expect(
      File(failures).readAsLinesSync().where((line) => line.trim().isEmpty),
      isEmpty,
    );
  });
}
