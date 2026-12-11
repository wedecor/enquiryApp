import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:we_decor_enquiries/core/utils/callable_errors.dart';

void main() {
  group('rate-limit errors', () {
    test('resource-exhausted from a callable is a rate limit with the server message', () {
      final e = FirebaseFunctionsException(
        code: 'resource-exhausted',
        message: 'Too many requests, try again in a minute',
      );
      expect(isRateLimited(e), isTrue);
      expect(rateLimitMessage(e), 'Too many requests, try again in a minute');
    });

    test('empty message falls back to the default text', () {
      final e = FirebaseFunctionsException(code: 'resource-exhausted', message: '');
      expect(rateLimitMessage(e), rateLimitedFallbackMessage);
    });

    test('other errors are not rate limits', () {
      final denied = FirebaseFunctionsException(code: 'permission-denied', message: 'no');
      expect(isRateLimited(denied), isFalse);
      expect(rateLimitMessage(denied), isNull);
      expect(rateLimitMessage(Exception('resource-exhausted')), isNull);
    });

    test('showRateLimitSnackBar ignores other errors', () {
      expect(showRateLimitSnackBar(Exception('boom')), isFalse);
    });
  });
}
