import 'package:flutter/material.dart';
import '../services/auth_service.dart';
import '../services/socket_service_v2.dart';
import '../theme/app_theme.dart';
import 'incidencias_page.dart';
import 'login_page.dart';

/// Pantalla para usuarios sin rol Conductor (Admin, observadores, etc).
/// Pueden ver el estado del socket pero no iniciar viajes.
class ObserverPage extends StatefulWidget {
  const ObserverPage({super.key});

  @override
  State<ObserverPage> createState() => _ObserverPageState();
}

class _ObserverPageState extends State<ObserverPage> {
  final _socket = SocketServiceV2.instance;

  String _username = '';
  final String _rol = 'Observador';

  @override
  void initState() {
    super.initState();
    _socket.addListener(_onSocketUpdate);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadUser());
  }

  Future<void> _loadUser() async {
    final username = await AuthService.getUsername();
    if (mounted) {
      setState(() {
        _username = username ?? 'Usuario';
      });
    }
  }

  void _onSocketUpdate() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _socket.removeListener(_onSocketUpdate);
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
        return AppColors.success;
      case SocketConnectionState.conectando:
        return AppColors.warning;
      case SocketConnectionState.desconectado:
        return AppColors.textMuted;
      case SocketConnectionState.error:
        return AppColors.danger;
    }
  }

  String get _stateLabel {
    switch (_socket.socketState) {
      case SocketConnectionState.conectado:
        return 'Conectado';
      case SocketConnectionState.conectando:
        return 'Conectando...';
      case SocketConnectionState.desconectado:
        return 'Desconectado';
      case SocketConnectionState.error:
        return 'Error de conexión';
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            _buildTopBar(),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: Column(
                  children: [
                    _buildRolCard(),
                    const SizedBox(height: 16),
                    _buildStatusCard(),
                    const SizedBox(height: 16),
                    _buildInfoCard(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 12, 4),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset('assets/images/app_icon.png', fit: BoxFit.cover),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _username.isEmpty ? 'Usuario' : _username,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _rol,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => const IncidenciasPage(puedeEscribir: false),
              ),
            ),
            icon: const Icon(Icons.forum_rounded, size: 21),
            tooltip: 'Incidencias (solo lectura)',
          ),
          IconButton(
            onPressed: _logout,
            icon: const Icon(Icons.logout_rounded, size: 21),
            tooltip: 'Cerrar sesión',
          ),
        ],
      ),
    );
  }

  Widget _buildRolCard() {
    return _flatCard(
      child: Column(
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: AppColors.surfaceVariant,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(
              Icons.visibility_rounded,
              color: AppColors.primary,
              size: 30,
            ),
          ),
          const SizedBox(height: 14),
          const Text(
            'Modo observador',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Tu cuenta puede monitorear el sistema, pero no publicar posiciones GPS.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusCard() {
    return _flatCard(
      child: Row(
        children: [
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: _stateColor,
              shape: BoxShape.circle,
            ),
          ),
          const SizedBox(width: 12),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Estado del socket',
                style: TextStyle(color: AppColors.textSecondary, fontSize: 12),
              ),
              const SizedBox(height: 2),
              Text(
                _stateLabel,
                style: TextStyle(
                  color: _stateColor,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const Spacer(),
          if (_socket.lastServerEvent != null)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.surfaceVariant,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.border),
              ),
              child: Text(
                _socket.lastServerEvent!,
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 10,
                  fontFamily: 'monospace',
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInfoCard() {
    return _flatCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(
                Icons.info_outline_rounded,
                color: AppColors.primary,
                size: 18,
              ),
              SizedBox(width: 8),
              Text(
                'Capacidades de tu rol',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildCapItem(
            Icons.check_circle_outline_rounded,
            'Monitorear el estado del sistema',
            true,
          ),
          _buildCapItem(
            Icons.check_circle_outline_rounded,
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
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(
            icon,
            color: allowed ? AppColors.success : AppColors.danger,
            size: 17,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: allowed ? AppColors.textPrimary : AppColors.textMuted,
                fontSize: 13,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _flatCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: child,
    );
  }
}
