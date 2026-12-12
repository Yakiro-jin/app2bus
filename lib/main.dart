import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'pages/login_page.dart';
import 'pages/home_page.dart';
import 'pages/observer_page.dart';
import 'services/auth_service.dart';
import 'services/debug_service.dart';

/// Punto de entrada principal de la aplicacion.
void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final dbg = DebugService.instance;
  dbg.info('App iniciando...', tag: 'MAIN');

  // Despierta Render en segundo plano mientras el usuario ve el login.
  // No se espera: si el usuario ya tiene sesión, no debe bloquear el arranque.
  unawaited(AuthService.warmUp());

  final isLoggedIn = await AuthService.isLoggedIn();

  Widget initialPage;
  if (!isLoggedIn) {
    dbg.info('Sin sesion activa -> LoginPage', tag: 'MAIN');
    initialPage = const LoginPage();
  } else {
    // Determina el destino segun el rol del token guardado.
    final token = await AuthService.getToken();
    final rol = token != null ? _getRolFromToken(token) : '';
    dbg.info('Sesion activa, rol="$rol"', tag: 'MAIN');

    if (rol == 'conductor') {
      initialPage = const HomePage();
    } else {
      initialPage = const ObserverPage();
    }
  }

  runApp(MainApp(initialPage: initialPage));
}

/// Extrae el rol del JWT sin verificar firma (solo para routing de UI).
String _getRolFromToken(String token) {
  try {
    final parts = token.split('.');
    if (parts.length != 3) return '';
    final payload = json.decode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    return (payload['rol'] as String? ?? '').toLowerCase();
  } catch (_) {
    return '';
  }
}

class MainApp extends StatelessWidget {
  final Widget initialPage;
  const MainApp({super.key, required this.initialPage});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'App2Bus',
      theme: ThemeData(
        brightness: Brightness.dark,
        primaryColor: const Color(0xFF2D62FF),
        scaffoldBackgroundColor: const Color(0xFF0F172A),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF2D62FF),
          brightness: Brightness.dark,
          secondary: const Color(0xFF00D2FF),
        ),
        useMaterial3: true,
        textTheme: const TextTheme(
          headlineMedium: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            letterSpacing: 0.5,
          ),
        ),
      ),
      home: initialPage,
    );
  }
}
