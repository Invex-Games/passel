import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'theme/motion.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemMotion.refresh();

  // The animation scale can change while the app is in the background
  AppLifecycleListener(onResume: SystemMotion.refresh);

  runApp(const ProviderScope(child: PasselApp()));
}
