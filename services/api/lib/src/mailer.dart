import 'package:mailer/mailer.dart' as mailer;
import 'package:mailer/smtp_server.dart' as smtp;

/// Email notification channel (task 3.4). SMTP is configured via env
/// (SMTP_HOST/PORT/USER/PASSWORD/FROM); when SMTP_HOST is unset the worker
/// simply doesn't attempt email deliveries.
abstract class Mailer {
  Future<void> send(String to, String subject, String text);
}

class SmtpMailer implements Mailer {
  final String host;
  final int port;
  final String? username;
  final String? password;
  final String from;

  SmtpMailer({
    required this.host,
    this.port = 587,
    this.username,
    this.password,
    this.from = 'homeops@localhost',
  });

  @override
  Future<void> send(String to, String subject, String text) async {
    final server = smtp.SmtpServer(
      host,
      port: port,
      username: username,
      password: password,
      allowInsecure: port == 25,
    );
    final message = mailer.Message()
      ..from = mailer.Address(from, 'HomeOps')
      ..recipients.add(mailer.Address(to))
      ..subject = subject
      ..text = text;
    await mailer.send(message, server);
  }
}

/// Records sends for tests; can be told to fail the next N sends.
class FakeMailer implements Mailer {
  final List<({String to, String subject, String text})> sent = [];
  int failuresRemaining = 0;

  @override
  Future<void> send(String to, String subject, String text) async {
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('fake SMTP failure');
    }
    sent.add((to: to, subject: subject, text: text));
  }
}
