import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'screens/connect_screen.dart';
import 'screens/home_screen.dart';
import 'services/app_state.dart';
import 'theme.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final state = AppState();
  // incoming messages are read aloud by themselves only while the app is on screen
  final now = WidgetsBinding.instance.lifecycleState;
  if (now != null) state.setLifecycle(now);
  AppLifecycleListener(onStateChange: state.setLifecycle); // registers itself with the binding for the app's life
  runApp(ChangeNotifierProvider.value(value: state, child: const SurgicalAssistantApp()));
  state.loadSaved();
}

class SurgicalAssistantApp extends StatelessWidget {
  const SurgicalAssistantApp({super.key});

  @override
  Widget build(BuildContext context) {
    // The palette (Settings > Appearance) is read by every screen: a new one rebuilds them all (KeyedSubtree).
    final palette = context.select<AppState, Palette>((s) => s.palette);
    AppColors.current = palette;
    return MaterialApp(
      title: 'Surgical AI Assistant',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(palette),
      home: KeyedSubtree(
        key: ValueKey(palette.id),
        child: Consumer<AppState>(
            builder: (_, s, __) => s.connected
                ? const HomeScreen()
                : s.starting
                    ? const Scaffold(body: Center(child: CircularProgressIndicator()))
                    : const ConnectScreen()),
      ),
    );
  }
}
