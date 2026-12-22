import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/terminal.dart';
import 'package:test/test.dart';

/// The real SSH backend against a real server. Skipped unless SSH_TEST_PORT is
/// set; see the comment in the CI workflow-free run below:
///   docker run -d --rm -p 52222:22 alpine:3 sh -c "apk add openssh bash && \
///     adduser -D -s /bin/bash sam && echo sam:pw-12345 | chpasswd && ssh-keygen -A && \
///     exec /usr/sbin/sshd -D -o PasswordAuthentication=yes"
///   SSH_TEST_PORT=52222 dart test test/terminal_ssh_test.dart
void main() {
  final port = int.tryParse(Platform.environment['SSH_TEST_PORT'] ?? '');
  group('DartSshBackend', skip: port == null ? 'SSH_TEST_PORT not set' : false, () {
    const backend = DartSshBackend();

    Future<SshShell> open(String pass, {Future<bool> Function(String)? trust}) => backend.open(
          host: '127.0.0.1',
          port: port!,
          username: 'sam',
          password: pass,
          cols: 90,
          rows: 30,
          trustHostKey: trust ?? (_) async => true,
        );

    test('runs a command and reports the terminal size', () async {
      final fingerprints = <String>[];
      final shell = await open('pw-12345', trust: (f) async {
        fingerprints.add(f);
        return true;
      });
      expect(fingerprints.single, startsWith('SHA256:'));
      final text = StringBuffer();
      shell.output.listen((b) => text.write(utf8.decode(b, allowMalformed: true)));
      shell.write(utf8.encode('echo hello-\$((6*7)); stty size\n'));
      await _until(() => text.toString().contains('hello-42') && text.toString().contains('30 90'));
      shell.resize(120, 40);
      shell.write(utf8.encode('stty size\n'));
      await _until(() => text.toString().contains('40 120'));
      shell.write(utf8.encode('exit\n'));
      await shell.done.timeout(const Duration(seconds: 5));
      await shell.close();
    });

    test('a wrong password, a refused key and a closed port', () async {
      await expectLater(open('nope'),
          throwsA(isA<TerminalLoginException>().having((e) => e.kind, 'kind', LoginFailure.auth)));
      await expectLater(open('pw-12345', trust: (_) async => false),
          throwsA(isA<TerminalLoginException>().having((e) => e.kind, 'kind', LoginFailure.hostKey)));
      await expectLater(
          backend.open(
              host: '127.0.0.1', port: 1, username: 'a', password: 'b', cols: 80, rows: 24,
              trustHostKey: (_) async => true),
          throwsA(isA<TerminalLoginException>().having((e) => e.kind, 'kind', LoginFailure.unreachable)));
    });
  });
}

Future<void> _until(bool Function() test) async {
  final end = DateTime.now().add(const Duration(seconds: 8));
  while (!test()) {
    if (DateTime.now().isAfter(end)) fail('timed out');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}
