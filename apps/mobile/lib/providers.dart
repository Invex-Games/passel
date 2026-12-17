import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import 'api/passel_api.dart';
import 'feed/feed_controller.dart';
import 'feed/feed_state.dart';

/// The API's origin, a build value: `--dart-define=PASSEL_API_URL=http://10.0.2.2:5000`. The default
/// is the emulator's address for the host, on the port the contract's local server example uses.
const apiUrl = String.fromEnvironment(
  'PASSEL_API_URL',
  defaultValue: 'http://10.0.2.2:5000',
);

/// The development user, a build value: `--dart-define=PASSEL_DEV_USER=dev`. With nothing configured,
/// every client is the same user, `dev`.
const devUser = String.fromEnvironment('PASSEL_DEV_USER', defaultValue: 'dev');

final httpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

final passelApiProvider = Provider<PasselApi>(
  (ref) => HttpPasselApi(
    client: ref.watch(httpClientProvider),
    baseUri: Uri.parse(apiUrl),
    devUser: devUser,
  ),
);

/// The randomness for reconnection jitter and backoff; tests replace it with a seeded one.
final randomProvider = Provider<Random>((ref) => Random());

final feedProvider = NotifierProvider<FeedController, FeedState>(
  FeedController.new,
);
