/// Money as integer minor units (cents/paise) + ISO-4217 currency code.
/// Never use float for money (plan NFR-4).
class Money {
  final int cents;
  final String currency;

  Money(this.cents, String currency)
      : currency = currency.toUpperCase() {
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(this.currency)) {
      throw ArgumentError.value(currency, 'currency', 'must be a 3-letter ISO code');
    }
  }

  Money.zero(String currency) : this(0, currency);

  Money operator +(Money other) {
    _checkSameCurrency(other);
    return Money(cents + other.cents, currency);
  }

  Money operator -(Money other) {
    _checkSameCurrency(other);
    return Money(cents - other.cents, currency);
  }

  bool operator <(Money other) {
    _checkSameCurrency(other);
    return cents < other.cents;
  }

  bool operator >(Money other) {
    _checkSameCurrency(other);
    return cents > other.cents;
  }

  bool get isNegative => cents < 0;
  bool get isZero => cents == 0;

  void _checkSameCurrency(Money other) {
    if (other.currency != currency) {
      throw ArgumentError('currency mismatch: $currency vs ${other.currency}');
    }
  }

  /// Formats with major/minor units using '.' and ',' grouping only
  /// (locale-aware formatting is the caller's job via `intl`).
  /// e.g. Money(124050, 'INR') -> 'INR 1240.50'; Money(-500,'INR') -> '-INR 5.00'
  String format() {
    final sign = cents < 0 ? '-' : '';
    final abs = cents.abs();
    final major = abs ~/ 100;
    final minor = (abs % 100).toString().padLeft(2, '0');
    final grouped = _groupThousands(major.toString());
    return '$sign$currency $grouped.$minor';
  }

  static String _groupThousands(String digits) {
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && (digits.length - i) % 3 == 0) buf.write(',');
      buf.write(digits[i]);
    }
    return buf.toString();
  }

  Map<String, Object?> toJson() => {'amount_cents': cents, 'currency': currency};

  @override
  bool operator ==(Object other) =>
      other is Money && other.cents == cents && other.currency == currency;

  @override
  int get hashCode => Object.hash(cents, currency);

  @override
  String toString() => format();
}
