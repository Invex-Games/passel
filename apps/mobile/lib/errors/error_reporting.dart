import 'dart:async';

import 'package:flutter/foundation.dart';

import 'client_errors.dart';

/// Whether the app reports its unhandled errors, a build value:
/// `--dart-define=PASSEL_ERROR_REPORTS=true`. On in a release build and off otherwise, so a debug
/// build, which calls the emulator's host, reports nothing unless asked to.
const errorReports = bool.fromEnvironment(
  'PASSEL_ERROR_REPORTS',
  defaultValue: kReleaseMode,
);

/// Reports the app's unhandled errors: the framework's, through [FlutterError.onError], and every
/// other one, through [PlatformDispatcher.onError], where the root zone's uncaught errors arrive.
/// The handlers already set keep running, so errors still reach the console. Answers a function
/// that puts the previous handlers back.
VoidCallback installErrorReporting(
  ClientErrorReporter reporter, {
  PlatformDispatcher? dispatcher,
}) {
  final platform = dispatcher ?? PlatformDispatcher.instance;
  final previousFlutter = FlutterError.onError;
  final previousPlatform = platform.onError;

  void send(Object error, StackTrace? stack) {
    try {
      unawaited(reporter.report(error, stack));
    } catch (_) {
      // Never throws into the app.
    }
  }

  // Only the exception and its stack: the details' other parts describe widgets, and may quote
  // what they show.
  FlutterError.onError = (details) {
    send(details.exception, details.stack);
    previousFlutter?.call(details);
  };
  platform.onError = (error, stack) {
    send(error, stack);
    // False leaves the error to the engine, which logs it, as it does with no handler.
    return previousPlatform?.call(error, stack) ?? false;
  };

  return () {
    FlutterError.onError = previousFlutter;
    platform.onError = previousPlatform;
  };
}
