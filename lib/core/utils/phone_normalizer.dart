/// Customer identity key stored as `phoneNormalized` on every enquiry.
///
/// Rule (must match `normalizePhone` in functions/src/customers.ts; shared
/// cases in test/fixtures/phone_normalize_cases.json):
///   1. keep digits only;
///   2. strip a leading `00`;
///   3. 12 digits starting `91` → last 10 (Indian, +91);
///      13 digits starting `910` → last 10 (+91 with trunk 0);
///   4. typed with `+` / `00` and digits do NOT start with `91` → keep all
///      digits even when there are exactly 10 (`+65 9123 4567` → `6591234567`);
///   5. 11 digits starting `0` → last 10 (Indian trunk 0);
///   6. exactly 10 digits → kept (Indian mobile / bare local);
///   7. typed with `+` or `00` → all digits, country code included
///      (`+44 7911 123456` → `447911123456`);
///   8. otherwise more than 10 digits → last 10 (legacy).
///
/// So `+91 98765 43210`, `0091…`, `09876543210` and `9876543210` all become
/// `9876543210`. Shorter numbers (landlines) are kept as-is. Returns '' for
/// null / no digits.
String normalizePhone(String? phone) {
  if (phone == null) return '';
  var digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
  final international = phone.trim().startsWith('+') || digits.startsWith('00');
  if (digits.startsWith('00')) digits = digits.substring(2);
  String last10() => digits.substring(digits.length - 10);
  if (digits.length == 12 && digits.startsWith('91')) return last10();
  if (digits.length == 13 && digits.startsWith('910')) return last10();
  // Foreign + / 00: keep full digit string before the bare-10 Indian path.
  if (international && !digits.startsWith('91')) return digits;
  if (digits.length == 11 && digits.startsWith('0')) return last10();
  if (digits.length == 10) return digits;
  if (international) return digits;
  return digits.length > 10 ? last10() : digits;
}

/// Number of digits in [phone] (0 for null).
int phoneDigitCount(String? phone) =>
    phone == null ? 0 : phone.replaceAll(RegExp(r'[^0-9]'), '').length;
