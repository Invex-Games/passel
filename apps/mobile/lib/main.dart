import 'package:flutter/services.dart' show appBuildName;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'errors/client_errors.dart';
import 'errors/error_reporting.dart';
import 'providers.dart';
import 'theme/motion.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // First, so that an error while starting is reported too. Its own client, which sends no
  // credentials. The version is the build's --build-name.
  if (errorReports) {
    installErrorReporting(
      ClientErrorReporter(
        client: http.Client(),
        baseUri: Uri.parse(apiUrl),
        appVersion: appBuildName ?? fallbackAppVersion,
      ),
    );
  }

  await SystemMotion.refresh();

  // The animation scale can change while the app is in the background
  AppLifecycleListener(onResume: SystemMotion.refresh);

  runApp(const ProviderScope(child: PasselApp()));
}
