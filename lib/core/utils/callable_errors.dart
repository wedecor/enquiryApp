import 'package:cloud_functions/cloud_functions.dart';
import 'package:flutter/material.dart';

import '../notifications/notification_router.dart';
import '../theme/app_theme.dart';

/// Error code the Cloud Functions send when a caller is over its rate limit
/// (functions/src/rateLimit.ts).
const String rateLimitedCode = 'resource-exhausted';

/// Shown when the server's rate-limit error carries no message.
const String rateLimitedFallbackMessage = 'Too many requests, try again in a minute';

bool isRateLimited(Object error) =>
    error is FirebaseFunctionsException && error.code == rateLimitedCode;

/// The server's rate-limit message for [error], or null when it is another error.
String? rateLimitMessage(Object error) {
  if (error is! FirebaseFunctionsException || error.code != rateLimitedCode) return null;
  final message = error.message;
  return message != null && message.isNotEmpty ? message : rateLimitedFallbackMessage;
}

const Duration _rateLimitSnackGap = Duration(seconds: 10);
DateTime? _lastRateLimitSnack;

/// For callers that otherwise swallow failures (search, customer lookup, places,
/// date clash): shows the rate-limit message via the app-wide messenger, at most
/// once per [_rateLimitSnackGap]. Returns true when [error] was a rate limit.
bool showRateLimitSnackBar(Object error) {
  final message = rateLimitMessage(error);
  if (message == null) return false;
  final now = DateTime.now();
  final last = _lastRateLimitSnack;
  if (last != null && now.difference(last) < _rateLimitSnackGap) return true;
  final messenger = appScaffoldMessengerKey.currentState;
  if (messenger == null) return true;
  _lastRateLimitSnack = now;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColorScheme.snackError,
        behavior: SnackBarBehavior.floating,
      ),
    );
  return true;
}
