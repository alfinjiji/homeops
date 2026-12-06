import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/security.dart';
import 'package:test/test.dart';

void main() {
  group('PBKDF2 password hashing', () {
    test('hash verifies and wrong password fails', () {
      final h = hashPassword('correct horse battery staple');
      expect(h, startsWith('pbkdf2-sha256\$210000\$'));
      expect(verifyPassword('correct horse battery staple', h), isTrue);
      expect(verifyPassword('wrong', h), isFalse);
    });

    test('salts differ per hash', () {
      expect(hashPassword('same'), isNot(hashPassword('same')));
    });

    test('tampered stored hash fails closed', () {
      final h = hashPassword('pw123456');
      expect(verifyPassword('pw123456', h.replaceAll('a', 'b')), isFalse);
      expect(verifyPassword('pw123456', 'garbage'), isFalse);
      expect(verifyPassword('pw123456', ''), isFalse);
    });
  });

  group('JWT HS256', () {
    final now = DateTime.utc(2026, 12, 6, 12);
    test('sign/verify round-trips claims', () {
      final t = jwtSign({'sub': 'u1', 'type': 'access'}, 's3cr3t-key-1234',
          const Duration(minutes: 15), now);
      final claims = jwtVerify(t, 's3cr3t-key-1234', now)!.cast<String, Object?>();
      expect(claims['sub'], 'u1');
      expect(claims['type'], 'access');
    });

    test('expired and tampered tokens are rejected', () {
      final t = jwtSign({'sub': 'u1'}, 's3cr3t-key-1234',
          const Duration(minutes: 15), now);
      final later = now.add(const Duration(minutes: 16));
      expect(jwtVerify(t, 's3cr3t-key-1234', later), isNull);
      expect(jwtVerify(t, 'other-secret-1234', now), isNull);
      final parts = t.split('.');
      expect(jwtVerify('${parts[0]}.${parts[1]}.AAAA', 's3cr3t-key-1234', now),
          isNull);
      expect(jwtVerify('not-a-jwt', 'x', now), isNull);
    });
  });

  group('RateLimiter', () {
    test('blocks after max attempts within window, resets after window', () {
      final rl = RateLimiter(maxAttempts: 3, window: const Duration(minutes: 5));
      final t0 = DateTime.utc(2026, 1, 1);
      expect(rl.allow('k', t0), isTrue);
      expect(rl.allow('k', t0), isTrue);
      expect(rl.allow('k', t0), isTrue);
      expect(rl.allow('k', t0), isFalse);
      expect(rl.allow('k', t0.add(const Duration(minutes: 6))), isTrue);
      expect(rl.allow('other', t0), isTrue);
    });
  });

  group('splitSqlStatements', () {
    test('splits on top-level semicolons only', () {
      final stmts = splitSqlStatements('''
        CREATE TABLE a (x text DEFAULT 'a;b');
        -- comment ; with semicolon
        INSERT INTO a VALUES ('it''s;ok');
        CREATE FUNCTION f() RETURNS void AS \$\$ BEGIN PERFORM 1; PERFORM 2; END; \$\$ LANGUAGE plpgsql;
        SELECT 1;
      ''');
      expect(stmts.length, 4);
      expect(stmts[1], contains('-- comment'));
      expect(stmts[2], contains('PERFORM 1; PERFORM 2;'));
    });

    test('drops empty statements', () {
      expect(splitSqlStatements(' ; ;\n'), isEmpty);
      expect(splitSqlStatements('SELECT 1'), ['SELECT 1']);
    });
  });

  group('tokens', () {
    test('numeric codes are zero-padded digits', () {
      for (var i = 0; i < 50; i++) {
        expect(randomNumericCode(6), matches(RegExp(r'^\d{6}$')));
      }
    });
    test('sha256Hex is deterministic', () {
      expect(sha256Hex('abc'), sha256Hex('abc'));
      expect(sha256Hex('abc'), isNot(sha256Hex('abd')));
    });
  });
}
