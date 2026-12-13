import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'data/server_registry.dart';
import 'providers/theme_provider.dart';
import 'providers/app_startup_provider.dart';
import 'screens/first_run_screen.dart';
import 'screens/main_scaffold.dart';
import 'theme/app_theme.dart';

class LiberatedBeatsApp extends StatelessWidget {
  const LiberatedBeatsApp({super.key});

  @override
  Widget build(BuildContext context) {
    final themeController = context.watch<ThemeController>();
    final startup = context.watch<AppStartupProvider>();
    // Fresh installs get the welcome screen after the persisted registry has
    // loaded; adding a server swaps in the scaffold.
    final registry = context.watch<ServerRegistry>();
    return MaterialApp(
      title: 'Liberated Beats',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: themeController.mode,
      home: !startup.ready
          ? const _StartupScreen()
          : registry.servers.isEmpty
              ? const FirstRunScreen()
              : const MainScaffold(),
    );
  }
}

class _StartupScreen extends StatelessWidget {
  const _StartupScreen();

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.graphic_eq,
                  size: 64, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 12),
              Text('LibreBeats', style: Theme.of(context).textTheme.titleLarge),
            ],
          ),
        ),
      );
}
