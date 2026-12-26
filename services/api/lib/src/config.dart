/// Runtime config from environment. Secrets never come from anywhere else.
class Config {
  final String databaseUrl; // postgres://user:pass@host:port/db
  final String jwtSecret;
  final int port;
  final String bindAddress;
  final String? telegramBotToken;
  final String? bootstrapEmail;
  final String? bootstrapPassword;
  final String? bootstrapDisplayName;
  final String defaultTimezone;
  final String defaultCurrency;
  final String migrationsDir;
  // Phase 2 (server/docker)
  final String dockerApiUrl;
  final String dockerAllowList; // comma-separated compose projects/services
  final String dockerHostName;
  final int dockerDiskAlertBytes; // 0 = disabled
  // Phase 3 (email/receipts): filled in by the Phase 3 branch.
  final String? smtpHost;
  final int smtpPort;
  final String? smtpUser;
  final String? smtpPassword;
  final String smtpFrom;
  final String receiptsDir;
  // Phases 4-6 (anywhere access, media, host health)
  final String mediaDir;
  final String? agentToken; // bearer token the host agent pushes samples with
  final String? tailscaleClientId; // OAuth client used to mint pairing keys
  final String? tailscaleClientSecret;
  final String tailnet; // tailnet name or '-' for the OAuth client's own
  final String serverTailnetHost; // e.g. homelab-01.tail1234.ts.net
  final String serverLanUrl; // e.g. https://homelab.local
  final String serverCertFingerprint;

  /// External storage pool (empty = files stay in the Docker volumes).
  final String storageRoot;
  final List<String> storageDisks; // sha256 of the server certificate

  /// Where the host scripts' reports are mounted (read-only), and the folder
  /// cleanup requests are written to.
  final String hostStateDir;
  final String hostRequestsDir;
  final String hostUpdateRequestsDir; // update/rebuild requests (homeops-update)

  /// Where the terminal opens its SSH session. Empty turns the terminal off.
  /// Only the environment sets this, never a request.
  final String? terminalSshHost;
  final int terminalSshPort;

  /// Most terminal sessions open at once, all users together. Each tab or
  /// split pane is one session.
  final int terminalMaxSessions;

  const Config({
    required this.databaseUrl,
    required this.jwtSecret,
    this.port = 8080,
    this.bindAddress = '0.0.0.0',
    this.telegramBotToken,
    this.bootstrapEmail,
    this.bootstrapPassword,
    this.bootstrapDisplayName,
    this.defaultTimezone = 'UTC',
    this.defaultCurrency = 'INR',
    this.migrationsDir = 'migrations',
    this.dockerApiUrl = 'http://docker-proxy:2375',
    this.dockerAllowList = '',
    this.dockerHostName = 'home-server',
    this.dockerDiskAlertBytes = 0,
    this.smtpHost,
    this.smtpPort = 587,
    this.smtpUser,
    this.smtpPassword,
    this.smtpFrom = 'homeops@localhost',
    this.receiptsDir = '/data/receipts',
    this.mediaDir = '/data/media',
    this.agentToken,
    this.tailscaleClientId,
    this.tailscaleClientSecret,
    this.tailnet = '-',
    this.serverTailnetHost = '',
    this.serverLanUrl = '',
    this.serverCertFingerprint = '',
    this.storageRoot = '',
    this.storageDisks = const ['disk1', 'disk2'],
    this.hostStateDir = '/host/homeops',
    this.hostRequestsDir = '/host/homeops-requests',
    this.hostUpdateRequestsDir = '/host/homeops-update-requests',
    this.terminalSshHost,
    this.terminalSshPort = 22,
    this.terminalMaxSessions = 8,
  });

  factory Config.fromEnv(Map<String, String> env) {
    final jwt = env['JWT_SECRET'];
    if (jwt == null || jwt.length < 16) {
      throw StateError('JWT_SECRET must be set and at least 16 characters');
    }
    final db = env['DATABASE_URL'];
    if (db == null || db.isEmpty) {
      throw StateError('DATABASE_URL must be set');
    }
    String? set(String key) {
      final v = env[key];
      return v == null || v.isEmpty ? null : v;
    }

    return Config(
      databaseUrl: db,
      jwtSecret: jwt,
      port: int.tryParse(env['PORT'] ?? '') ?? 8080,
      bindAddress: env['BIND_ADDRESS'] ?? '127.0.0.1',
      telegramBotToken: env['TELEGRAM_BOT_TOKEN'],
      bootstrapEmail: env['BOOTSTRAP_ADMIN_EMAIL'],
      bootstrapPassword: env['BOOTSTRAP_ADMIN_PASSWORD'],
      bootstrapDisplayName: env['BOOTSTRAP_ADMIN_NAME'],
      defaultTimezone: env['HOMEOPS_TIMEZONE'] ?? 'UTC',
      defaultCurrency: (env['HOMEOPS_CURRENCY'] ?? 'INR').toUpperCase(),
      migrationsDir: env['MIGRATIONS_DIR'] ?? 'migrations',
      dockerApiUrl: env['DOCKER_API_URL'] ?? 'http://docker-proxy:2375',
      dockerAllowList: env['DOCKER_ALLOW_LIST'] ?? '',
      dockerHostName: env['DOCKER_HOST_NAME'] ?? 'home-server',
      dockerDiskAlertBytes:
          int.tryParse(env['DOCKER_DISK_ALERT_BYTES'] ?? '') ?? 0,
      smtpHost: set('SMTP_HOST'),
      smtpPort: int.tryParse(env['SMTP_PORT'] ?? '') ?? 587,
      smtpUser: set('SMTP_USER'),
      smtpPassword: set('SMTP_PASSWORD'),
      smtpFrom: set('SMTP_FROM') ?? 'homeops@localhost',
      receiptsDir: env['RECEIPTS_DIR'] ?? '/data/receipts',
      mediaDir: env['MEDIA_DIR'] ?? '/data/media',
      agentToken: set('AGENT_TOKEN'),
      tailscaleClientId: set('TS_OAUTH_CLIENT_ID'),
      tailscaleClientSecret: set('TS_OAUTH_CLIENT_SECRET'),
      tailnet: set('TS_TAILNET') ?? '-',
      serverTailnetHost: set('SERVER_TAILNET_HOST') ?? '',
      serverLanUrl: set('SERVER_LAN_URL') ?? '',
      serverCertFingerprint: set('SERVER_CERT_FINGERPRINT') ?? '',
      storageRoot: set('STORAGE_ROOT') ?? '',
      hostStateDir: set('HOST_STATE_DIR') ?? '/host/homeops',
      hostRequestsDir: set('HOST_REQUESTS_DIR') ?? '/host/homeops-requests',
      hostUpdateRequestsDir:
          set('HOST_UPDATE_REQUESTS_DIR') ?? '/host/homeops-update-requests',
      terminalSshHost: set('TERMINAL_SSH_HOST'),
      terminalSshPort: int.tryParse(env['TERMINAL_SSH_PORT'] ?? '') ?? 22,
      terminalMaxSessions: (int.tryParse(env['TERMINAL_MAX_SESSIONS'] ?? '') ?? 8).clamp(1, 32),
      storageDisks: (set('STORAGE_DISKS') ?? 'disk1,disk2')
          .split(',')
          .map((d) => d.trim())
          .where((d) => d.isNotEmpty)
          .toList(),
    );
  }
}

/// Minimal timezone handling without a tz database dependency:
/// supports 'UTC', fixed offsets ('UTC+05:30', '+05:30') and a small map of
/// common IANA names at their standard offset. Reminder *display* happens
/// on-device in the local timezone; this is only for scheduling 09:00
/// household-local reminder times. Extend the map as needed.
Duration tzOffsetFor(String zone) {
  final z = zone.trim();
  if (z.isEmpty || z == 'UTC' || z == 'Etc/UTC' || z == 'Z') return Duration.zero;
  final m = RegExp(r'^(?:UTC)?([+-])(\d{1,2})(?::?(\d{2}))?$').firstMatch(z);
  if (m != null) {
    final sign = m.group(1) == '-' ? -1 : 1;
    final h = int.parse(m.group(2)!);
    final min = int.parse(m.group(3) ?? '0');
    return Duration(minutes: sign * (h * 60 + min));
  }
  const known = <String, Duration>{
    'Asia/Kolkata': Duration(hours: 5, minutes: 30),
    'Asia/Colombo': Duration(hours: 5, minutes: 30),
    'Asia/Dubai': Duration(hours: 4),
    'Asia/Singapore': Duration(hours: 8),
    'Asia/Tokyo': Duration(hours: 9),
    'Australia/Sydney': Duration(hours: 10),
    'Europe/London': Duration(hours: 1), // BST approx; winter is off by 1h
    'Europe/Berlin': Duration(hours: 2), // CEST approx
    'America/New_York': Duration(hours: -4),
    'America/Chicago': Duration(hours: -5),
    'America/Denver': Duration(hours: -6),
    'America/Los_Angeles': Duration(hours: -7),
  };
  return known[z] ?? Duration.zero;
}

/// 09:00 household-local on [localDate] (date-only) as a UTC instant.
DateTime atNineAmHousehold(DateTime localDate, String zone) {
  final offset = tzOffsetFor(zone);
  final localNine = DateTime.utc(localDate.year, localDate.month, localDate.day, 9);
  return localNine.subtract(offset);
}
