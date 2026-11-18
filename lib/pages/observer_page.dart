import 'package:flutter/material.dart';
import '../services/auth_service.dart';
import '../services/socket_service_v2.dart';
import '../services/debug_service.dart';
import 'login_page.dart';
import 'debug_page.dart';

/// Pantalla para usuarios sin rol Conductor (Admin, observadores, etc).
/// Pueden ver el estado del socket pero no iniciar viajes.
class ObserverPage extends StatefulWidget {
  const ObserverPage({super.key});

  @override
  State<ObserverPage> createState() => _ObserverPageState();
}

class _ObserverPageState extends State<ObserverPage>
    with TickerProviderStateMixin {
  final _socket = SocketServiceV2.instance;
  final _debug = DebugService.instance;

  String _username = '';
  String _rol = '';
  late AnimationController _pulseController;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);

    _socket.addListener(_onSocketUpdate);
    _debug.addListener(_onDebugUpdate);

    WidgetsBinding.instance.addPostFrameCallback((_) => _loadUser());
  }

  Future<void> _loadUser() async {
    final prefs = await AuthService.getUsername();
    if (mounted) {
      setState(() {
        _username = prefs ?? 'Usuario';
        _rol = 'Observador';
      });
    }
    _debug.info('ObserverPage cargada para $_username', tag: 'APP');
  }

  void _onSocketUpdate() {
    if (mounted) setState(() {});
  }

  void _onDebugUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _socket.removeListener(_onSocketUpdate);
    _debug.removeListener(_onDebugUpdate);
    super.dispose();
  }

  Future<void> _logout() async {
    _socket.disconnect();
    await AuthService.logout();
    if (mounted) {
      Navigator.of(
        context,
      ).pushReplacement(MaterialPageRoute(builder: (_) => const LoginPage()));
    }
  }

  Color get _stateColor {
    switch (_socket.socketState) {
      case SocketConnectionState.conectado:
        return const Color(0xFF4ADE80);
      case SocketConnectionState.conectando:
        return const Color(0xFFFBBF24);
      case SocketConnectionState.desconectado:
        return const Color(0xFF94A3B8);
      case SocketConnectionState.error:
        return const Color(0xFFF87171);
    }
  }

  String get _stateLabel {
    switch (_socket.socketState) {
      case SocketConnectionState.conectado:
        return 'CONECTADO';
      case SocketConnectionState.conectando:
        return 'CONECTANDO...';
      case SocketConnectionState.desconectado:
        return 'DESCONECTADO';
      case SocketConnectionState.error:
        return 'ERROR';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0F172A), Color(0xFF1E293B), Color(0xFF0F172A)],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _buildTopBar(),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      _buildRolBadge(),
                      const SizedBox(height: 24),
                      _buildStatusCard(),
                      const SizedBox(height: 16),
                      _buildLastEvents(),
                      const SizedBox(height: 16),
                      _buildInfoCard(),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      floatingActionButton: _buildDebugFab(),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: const Color(0xFF8B5CF6).withAlpha(30),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.visibility_rounded,
              color: Color(0xFF8B5CF6),
              size: 22,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _username,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  _rol,
                  style: const TextStyle(
                    color: Color(0xFF8B5CF6),
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _logout,
            icon: const Icon(
              Icons.logout_rounded,
              color: Colors.white38,
              size: 22,
            ),
            tooltip: 'Cerrar sesión',
          ),
        ],
      ),
    );
  }

  Widget _buildRolBadge() {
    return Container(
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            const Color(0xFF8B5CF6).withAlpha(40),
            const Color(0xFF6D28D9).withAlpha(20),
          ],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFF8B5CF6).withAlpha(60)),
      ),
      child: Column(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: const LinearGradient(
                colors: [Color(0xFF8B5CF6), Color(0xFF6D28D9)],
              ),
              boxShadow: [
                BoxShadow(
                  color: const Color(0xFF8B5CF6).withAlpha(80),
                  blurRadius: 20,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: const Icon(
              Icons.monitor_rounded,
              color: Colors.white,
              size: 36,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'Modo Observador',
            style: TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Tu cuenta puede monitorear el sistema\npero no puede publicar posiciones GPS.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Colors.white.withAlpha(140),
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(8),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _stateColor.withAlpha(60)),
      ),
      child: Row(
        children: [
          AnimatedBuilder(
            animation: _pulseController,
            builder: (_, __) {
              final isActive = _socket.socketState == SocketConnectionState.conectado;
              return Container(
                width: 14,
                height: 14,
                decoration: BoxDecoration(
                  color: _stateColor,
                  shape: BoxShape.circle,
                  boxShadow: isActive
                      ? [
                          BoxShadow(
                            color: _stateColor.withAlpha(
                              (80 * _pulseController.value).round(),
                            ),
                            blurRadius: 10 + 6 * _pulseController.value,
                            spreadRadius: 1,
                          ),
                        ]
                      : null,
                ),
              );
            },
          ),
          const SizedBox(width: 14),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Estado Socket',
                style: TextStyle(
                  color: Colors.white.withAlpha(120),
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _stateLabel,
                style: TextStyle(
                  color: _stateColor,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'monospace',
                ),
              ),
            ],
          ),
          const Spacer(),
          if (_socket.lastServerEvent != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFF3B82F6).withAlpha(20),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: const Color(0xFF3B82F6).withAlpha(40),
                ),
              ),
              child: Text(
                _socket.lastServerEvent!,
                style: const TextStyle(
                  color: Color(0xFF3B82F6),
                  fontSize: 10,
                  fontFamily: 'monospace',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildLastEvents() {
    final recent = _debug.entries.reversed.take(5).toList();
    if (recent.isEmpty) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withAlpha(5),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withAlpha(15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.history, color: Colors.white54, size: 16),
              const SizedBox(width: 8),
              const Text(
                'Últimos eventos',
                style: TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '${_debug.entries.length} total',
                style: TextStyle(
                  color: Colors.white.withAlpha(80),
                  fontSize: 11,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ...recent.map((e) {
            final colors = {
              DebugLevel.info: Colors.white54,
              DebugLevel.success: const Color(0xFF4ADE80),
              DebugLevel.warning: const Color(0xFFFBBF24),
              DebugLevel.error: const Color(0xFFF87171),
              DebugLevel.socket: const Color(0xFF60A5FA),
            };
            final color = colors[e.level] ?? Colors.white54;
            return Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: color,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '[${e.tag}] ${e.message}',
                      style: TextStyle(
                        color: color.withAlpha(200),
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildInfoCard() {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF0F3460).withAlpha(60),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF3B82F6).withAlpha(30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.info_outline, color: Color(0xFF60A5FA), size: 18),
              SizedBox(width: 8),
              Text(
                'Capacidades de tu rol',
                style: TextStyle(
                  color: Color(0xFF60A5FA),
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildCapItem(
            Icons.check_circle_outline,
            'Ver la consola de debug',
            true,
          ),
          _buildCapItem(
            Icons.check_circle_outline,
            'Monitorear el estado del sistema',
            true,
          ),
          _buildCapItem(
            Icons.check_circle_outline,
            'Ver eventos del socket en tiempo real',
            true,
          ),
          _buildCapItem(
            Icons.cancel_outlined,
            'Iniciar viaje como conductor',
            false,
          ),
          _buildCapItem(
            Icons.cancel_outlined,
            'Publicar posiciones GPS',
            false,
          ),
        ],
      ),
    );
  }

  Widget _buildCapItem(IconData icon, String text, bool allowed) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(
            icon,
            color: allowed ? const Color(0xFF4ADE80) : const Color(0xFFF87171),
            size: 16,
          ),
          const SizedBox(width: 10),
          Text(
            text,
            style: TextStyle(
              color: allowed
                  ? Colors.white.withAlpha(180)
                  : Colors.white.withAlpha(80),
              fontSize: 13,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDebugFab() {
    final count = _debug.entries
        .where((e) => e.level == DebugLevel.error)
        .length;
    return Stack(
      children: [
        FloatingActionButton(
          onPressed: () => Navigator.of(
            context,
          ).push(MaterialPageRoute(builder: (_) => const DebugPage())),
          backgroundColor: const Color(0xFF1E293B),
          elevation: 8,
          child: const Icon(Icons.terminal, color: Color(0xFF60A5FA), size: 26),
        ),
        if (count > 0)
          Positioned(
            top: 0,
            right: 0,
            child: Container(
              width: 18,
              height: 18,
              decoration: const BoxDecoration(
                color: Color(0xFFF87171),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  '$count',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
