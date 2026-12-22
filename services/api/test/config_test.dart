import 'package:homeops_api/src/config.dart';
import 'package:test/test.dart';

void main() {
  const required = {
    'DATABASE_URL': 'postgresql://u:p@localhost/db',
    'JWT_SECRET': 'integration-test-secret-0123456789',
  };

  test('the terminal is off unless an SSH host is set', () {
    for (final env in [
      {...required},
      {...required, 'TERMINAL_SSH_HOST': ''},
    ]) {
      final c = Config.fromEnv(env);
      expect(c.terminalSshHost, isNull);
      expect(c.terminalSshPort, 22);
    }
  });

  test('the terminal target comes from the environment', () {
    final c = Config.fromEnv(
        {...required, 'TERMINAL_SSH_HOST': 'host.docker.internal', 'TERMINAL_SSH_PORT': '2200'});
    expect((c.terminalSshHost, c.terminalSshPort), ('host.docker.internal', 2200));
    expect(Config.fromEnv({...required, 'TERMINAL_SSH_HOST': 'h', 'TERMINAL_SSH_PORT': 'x'}).terminalSshPort, 22);
  });
}
