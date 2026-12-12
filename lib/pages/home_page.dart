import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/background_service.dart';
import '../services/auth_service.dart';
import '../services/socket_service_v2.dart';
import '../theme/app_theme.dart';
import '../widgets/app_loader.dart';
import 'incidencias_page.dart';
import 'login_page.dart';

/// Pantalla principal para el conductor.
/// Controla el ciclo de vida del viaje asignado:
/// - Iniciar transmisión
/// - Pausar transmisión
/// - Reanudar transmisión
/// - Cerrar viaje definitivo
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage>
    with SingleTickerProviderStateMixin {
  final _socket = SocketServiceV2.instance;

  bool _isServiceRunning = false;
  String _coordinates = '—';
  String _statusMessage = 'Cargando información...';
  String _actionMessage = 'Procesando solicitud';

  late AnimationController _animationController;
  late Animation<double> _pulseAnimation;

  String _username = '';
  String _numeroRuta = '';
  String _placa = '';
  int? _viajeId;

  bool _isCheckingAssignedTrip = true;
  bool _isPerformingAction = false;

  @override
  void initState() {
    super.initState();

    _animationController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    );
    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.06).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );

    _socket.addListener(_onSocketUpdate);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _loadUserData();
      await initializeService();
      await _checkServiceStatus();
      _listenToService();
    });
  }

  /// Carga datos del usuario y consulta el viaje asignado existente.
  /// No crea viajes nuevos; el viaje debe ser asignado previamente por la administración.
  Future<void> _loadUserData() async {
    setState(() => _isCheckingAssignedTrip = true);

    final username = await AuthService.getUsername();
    if (username == null || username.isEmpty) {
      if (mounted) {
        Navigator.of(
          context,
        ).pushReplacement(MaterialPageRoute(builder: (_) => const LoginPage()));
      }
      return;
    }

    final prefs = await SharedPreferences.getInstance();
    var ruta = prefs.getString('numero_ruta') ?? '';
    var placa = prefs.getString('placa') ?? '';
    var idViaje = prefs.getInt('id_viaje_asignado');

    // Consultar al backend por el viaje asignado abierto
    final viajeAsignado = await AuthService.obtenerViajeAsignado(username);
    if (viajeAsignado != null) {
      ruta = viajeAsignado['numero_ruta'] ?? ruta;
      placa = viajeAsignado['placa'] ?? placa;
      idViaje = viajeAsignado['id_viaje'] as int?;

      if (idViaje != null && idViaje > 0) {
        _socket.setViajeAsignado(
          idViaje: idViaje,
          numeroRuta: ruta,
          placa: placa,
        );
      }
    }

    if (!mounted) return;
    setState(() {
      _username = username;
      _numeroRuta = ruta;
      _placa = placa;
      _viajeId = idViaje;
      _isCheckingAssignedTrip = false;
      _statusMessage = _buildStatusText();
    });
  }

  void _onSocketUpdate() {
    if (!mounted) return;
    setState(() {
      _viajeId = _socket.idViaje ?? _viajeId;
      _numeroRuta = _socket.numeroRuta ?? _numeroRuta;
      _placa = _socket.placa ?? _placa;
      _statusMessage = _buildStatusText();

      if (_socket.isTransmitting) {
        if (!_animationController.isAnimating) {
          _animationController.repeat(reverse: true);
        }
      } else {
        if (_animationController.isAnimating) _animationController.stop();
      }
    });
  }

  Future<void> _checkServiceStatus() async {
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (!mounted) return;
    setState(() {
      _isServiceRunning = isRunning;
      if (_socket.isTransmitting && _isServiceRunning) {
        _animationController.repeat(reverse: true);
      }
    });
  }

  void _listenToService() {
    FlutterBackgroundService().on('update').listen((event) async {
      if (event != null && mounted) {
        final lat = event['latitude'];
        final lon = event['longitude'];
        final coordString = (lat != null && lon != null)
            ? '${(lat as num).toStringAsFixed(6)}, ${(lon as num).toStringAsFixed(6)}'
            : _coordinates;

        final tripStateName = event['trip_state']?.toString();
        if (tripStateName != null) {
          for (final s in TripTrackingState.values) {
            if (s.name == tripStateName && _socket.tripState != s) {
              _socket.setManualTripState(s);
              break;
            }
          }
        }

        final socketStateName = event['socket_state']?.toString();
        if (socketStateName != null) {
          for (final s in SocketConnectionState.values) {
            if (s.name == socketStateName && _socket.socketState != s) {
              _socket.setManualSocketState(s);
              break;
            }
          }
        }

        setState(() {
          // Solo se muestra la posición que realmente salió hacia el servidor.
          _coordinates = coordString;
          _statusMessage = event['last_response'] ?? _buildStatusText();
          if (event['id_viaje'] != null) {
            _viajeId = event['id_viaje'] as int?;
          }
        });
      }
    });
  }

  String _buildStatusText() {
    if (_isCheckingAssignedTrip) return 'Comprobando viaje asignado...';
    if (_viajeId == null || _viajeId! <= 0) return 'Sin viaje asignado';

    switch (_socket.tripState) {
      case TripTrackingState.sinViaje:
        return 'Sin viaje asignado';
      case TripTrackingState.listoParaIniciar:
        return 'Listo para iniciar (#$_viajeId)';
      case TripTrackingState.iniciando:
        return 'Iniciando transmisión...';
      case TripTrackingState.transmitiendo:
        return 'Transmitiendo ubicación (#$_viajeId)';
      case TripTrackingState.pausando:
        return 'Pausando transmisión...';
      case TripTrackingState.pausado:
        return 'Transmisión pausada (#$_viajeId)';
      case TripTrackingState.reanudando:
        return 'Reanudando transmisión...';
      case TripTrackingState.finalizando:
        return 'Cerrando viaje...';
      case TripTrackingState.finalizado:
        return 'Viaje finalizado';
      case TripTrackingState.error:
        return _socket.ultimoError ?? 'Error en viaje';
    }
  }

  // ── ACCIÓN: INICIAR TRANSMISIÓN ──────────────────────────────────────────

  Future<void> _iniciarTransmision() async {
    if (_isPerformingAction) return;

    if (_viajeId == null || _viajeId! <= 0) {
      _showSnackBar('No tienes un viaje asignado por la administración');
      return;
    }

    setState(() {
      _isPerformingAction = true;
      _actionMessage = 'Iniciando transmisión';
    });

    // Verificar permisos GPS
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      _showSnackBar('Los servicios de ubicación GPS están deshabilitados');
      setState(() => _isPerformingAction = false);
      return;
    }

    LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
      if (permission == LocationPermission.denied) {
        _showSnackBar('Permiso de ubicación GPS denegado');
        setState(() => _isPerformingAction = false);
        return;
      }
    }
    if (permission == LocationPermission.deniedForever) {
      _showSnackBar(
        'Permiso de GPS bloqueado. Habilítalo en los ajustes del dispositivo.',
      );
      setState(() => _isPerformingAction = false);
      return;
    }

    try {
      final service = FlutterBackgroundService();
      final isRunning = await service.isRunning();
      if (!isRunning) {
        await service.startService();
      }

      _showSnackBar('Iniciando transmisión del viaje #$_viajeId...');
    } catch (e) {
      _showSnackBar('Error al iniciar servicio: $e');
    } finally {
      if (mounted) setState(() => _isPerformingAction = false);
    }
  }

  // ── ACCIÓN: PAUSAR TRANSMISIÓN ───────────────────────────────────────────

  Future<void> _pausarTransmision() async {
    if (_isPerformingAction) return;
    setState(() {
      _isPerformingAction = true;
      _actionMessage = 'Pausando transmisión';
    });

    try {
      final service = FlutterBackgroundService();
      final isRunning = await service.isRunning();

      if (isRunning) {
        service.invoke('pauseTrip');
      } else {
        await _socket.pausarViaje();
      }

      _showSnackBar('Transmisión pausada');
    } catch (e) {
      _showSnackBar('Error al pausar: $e');
    } finally {
      if (mounted) setState(() => _isPerformingAction = false);
    }
  }

  // ── ACCIÓN: REANUDAR TRANSMISIÓN ─────────────────────────────────────────

  Future<void> _reanudarTransmision() async {
    if (_isPerformingAction) return;
    setState(() {
      _isPerformingAction = true;
      _actionMessage = 'Reanudando transmisión';
    });

    try {
      final service = FlutterBackgroundService();
      final isRunning = await service.isRunning();

      if (isRunning) {
        service.invoke('resumeTrip');
      } else {
        await _socket.reanudarViaje();
      }

      _showSnackBar('Transmisión reanudada');
    } catch (e) {
      _showSnackBar('Error al reanudar: $e');
    } finally {
      if (mounted) setState(() => _isPerformingAction = false);
    }
  }

  // ── ACCIÓN: CERRAR VIAJE (CON CONFIRMACIÓN) ──────────────────────────────

  Future<void> _confirmarCierreViaje() async {
    if (_isPerformingAction) return;

    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(
              Icons.warning_amber_rounded,
              color: AppColors.danger,
              size: 22,
            ),
            SizedBox(width: 10),
            Text('Cerrar viaje'),
          ],
        ),
        content: Text(
          '¿Estás seguro de que deseas cerrar definitivamente el viaje #$_viajeId?\n\n'
          'Esta acción notificará al servidor y liberará el vehículo para futuros viajes.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Sí, cerrar viaje'),
          ),
        ],
      ),
    );

    if (confirmar == true) {
      await _ejecutarCierreViaje();
    }
  }

  Future<void> _ejecutarCierreViaje() async {
    setState(() {
      _isPerformingAction = true;
      _actionMessage = 'Cerrando viaje';
    });

    try {
      final service = FlutterBackgroundService();
      final isRunning = await service.isRunning();

      bool cerradoExitoso = false;
      if (isRunning) {
        service.invoke('closeTrip');
        // Esperar brevemente confirmación
        await Future.delayed(const Duration(seconds: 1));
        cerradoExitoso = true;
      } else {
        cerradoExitoso = await _socket.finalizarViaje();
      }

      if (cerradoExitoso) {
        _showSnackBar('Viaje finalizado exitosamente');
        setState(() {
          _viajeId = null;
        });
      } else {
        _showSnackBar(
          'No se pudo cerrar el viaje: ${_socket.ultimoError ?? "Reintenta nuevamente"}',
        );
      }
    } catch (e) {
      _showSnackBar('Error al cerrar viaje: $e');
    } finally {
      if (mounted) setState(() => _isPerformingAction = false);
    }
  }

  Future<void> _logout() async {
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    if (isRunning) service.invoke('stopService');

    _socket.disconnect();
    await AuthService.logout();

    if (mounted) {
      Navigator.of(
        context,
      ).pushReplacement(MaterialPageRoute(builder: (_) => const LoginPage()));
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Color get _socketStateColor {
    switch (_socket.socketState) {
      case SocketConnectionState.conectado:
        return AppColors.success;
      case SocketConnectionState.conectando:
        return AppColors.warning;
      case SocketConnectionState.desconectado:
      case SocketConnectionState.error:
        return AppColors.danger;
    }
  }

  String get _socketStateLabel {
    switch (_socket.socketState) {
      case SocketConnectionState.conectado:
        return 'Conectado';
      case SocketConnectionState.conectando:
        return 'Conectando...';
      case SocketConnectionState.desconectado:
        return 'Sin conexión';
      case SocketConnectionState.error:
        return 'Error de conexión';
    }
  }

  Color get _tripStateColor {
    switch (_socket.tripState) {
      case TripTrackingState.sinViaje:
        return AppColors.textMuted;
      case TripTrackingState.listoParaIniciar:
        return AppColors.primary;
      case TripTrackingState.iniciando:
      case TripTrackingState.reanudando:
      case TripTrackingState.pausando:
      case TripTrackingState.finalizando:
        return AppColors.warning;
      case TripTrackingState.transmitiendo:
        return AppColors.success;
      case TripTrackingState.pausado:
        return AppColors.warning;
      case TripTrackingState.finalizado:
        return AppColors.textMuted;
      case TripTrackingState.error:
        return AppColors.danger;
    }
  }

  @override
  void dispose() {
    _animationController.dispose();
    _socket.removeListener(_onSocketUpdate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: LoadingOverlay(
        visible: _isPerformingAction,
        message: _actionMessage,
        subMessage: 'Esperando confirmación del servidor.',
        child: SafeArea(
          child: Column(
            children: [
              _buildTopBar(),
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                  child: Column(
                    children: [
                      _buildAssignedTripHeader(),
                      const SizedBox(height: 28),
                      _buildCenterControls(),
                      const SizedBox(height: 28),
                      _buildStatusSection(),
                      const SizedBox(height: 20),
                      _buildIncidenciasCard(),
                      const SizedBox(height: 16),
                      _buildFooter(),
                    ],
                  ),
                ),
              ),
            ],
          ),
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
                  _username.isEmpty ? 'Conductor' : _username,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _placa.isNotEmpty ? 'Conductor · $_placa' : 'Conductor',
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: _loadUserData,
            icon: const Icon(Icons.sync_rounded, size: 21),
            tooltip: 'Actualizar viaje asignado',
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

  Widget _buildAssignedTripHeader() {
    if (_isCheckingAssignedTrip) {
      return _flatCard(
        child: const Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(width: 12),
            Text(
              'Consultando viaje asignado...',
              style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
            ),
          ],
        ),
      );
    }

    if (_viajeId == null || _viajeId! <= 0) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: AppColors.danger.withAlpha(12),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: AppColors.danger.withAlpha(60)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Row(
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: AppColors.danger,
                  size: 18,
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Sin viaje asignado. Solicita a la administración que te asigne una ruta.',
                    style: TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                      height: 1.4,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _loadUserData,
                child: const Text('Comprobar de nuevo'),
              ),
            ),
          ],
        ),
      );
    }

    return _flatCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.route_rounded,
                color: AppColors.primary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Ruta $_numeroRuta',
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primary.withAlpha(18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '#$_viajeId',
                  style: const TextStyle(
                    color: AppColors.primary,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              const Icon(
                Icons.directions_bus_rounded,
                color: AppColors.textSecondary,
                size: 18,
              ),
              const SizedBox(width: 8),
              Text(
                'Placa $_placa',
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ── CONTROLES CENTRALES SEGÚN ESTADO DEL VIAJE ───────────────────────────

  Widget _buildCenterControls() {
    final isTransmitting = _socket.isTransmitting;
    final isPaused = _socket.isPaused;
    final isFinished = _socket.isFinished;
    final hasNoTrip = _viajeId == null || _viajeId! <= 0;
    final isLoading = _isPerformingAction || _socket.isLoading;

    // Caso 0: Consultando el viaje asignado al abrir la pantalla
    if (_isCheckingAssignedTrip) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: AppLoader(
          message: 'Consultando viaje asignado',
          subMessage: 'Buscando si la administración te asignó una ruta.',
          showWakeupHints: true,
        ),
      );
    }

    // Caso 1: Sin viaje asignado
    if (hasNoTrip) {
      return Column(
        children: [
          _buildStateIcon(Icons.bus_alert_rounded, AppColors.textMuted),
          const SizedBox(height: 16),
          const Text(
            'Esperando asignación',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'La administración aún no te asignó una ruta.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: _loadUserData,
            icon: const Icon(Icons.refresh_rounded, size: 19),
            label: const Text('Buscar viaje asignado'),
          ),
        ],
      );
    }

    // Caso 2: Viaje finalizado
    if (isFinished) {
      return Column(
        children: [
          _buildStateIcon(Icons.check_rounded, AppColors.success),
          const SizedBox(height: 16),
          const Text(
            'Viaje finalizado',
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'El vehículo quedó libre para un próximo viaje.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: _loadUserData,
            icon: const Icon(Icons.sync_rounded, size: 19),
            label: const Text('Comprobar nuevo viaje'),
          ),
        ],
      );
    }

    // Caso 3: Transmitiendo ubicación (Permite Pausar o Cerrar)
    if (isTransmitting) {
      return Column(
        children: [
          _buildActionButton(
            label: 'PAUSAR\nTRANSMISIÓN',
            icon: Icons.pause_rounded,
            color: AppColors.warning,
            onTap: isLoading ? null : _pausarTransmision,
            isLoading: isLoading,
            pulse: true,
          ),
          const SizedBox(height: 18),
          _buildCloseTripButton(isLoading: isLoading),
        ],
      );
    }

    // Caso 4: Transmisión Pausada (Permite Reanudar o Cerrar)
    if (isPaused) {
      return Column(
        children: [
          _buildActionButton(
            label: 'REANUDAR\nTRANSMISIÓN',
            icon: Icons.play_arrow_rounded,
            color: AppColors.success,
            onTap: isLoading ? null : _reanudarTransmision,
            isLoading: isLoading,
          ),
          const SizedBox(height: 18),
          _buildCloseTripButton(isLoading: isLoading),
        ],
      );
    }

    // Caso 5: Listo para Iniciar (Aún no transmitiendo)
    return _buildActionButton(
      label: 'INICIAR\nTRANSMISIÓN',
      icon: Icons.play_arrow_rounded,
      color: AppColors.primary,
      onTap: isLoading ? null : _iniciarTransmision,
      isLoading: isLoading,
    );
  }

  Widget _buildStateIcon(IconData icon, Color color) {
    return Container(
      width: 112,
      height: 112,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color.withAlpha(14),
        border: Border.all(color: color.withAlpha(55)),
      ),
      child: Icon(icon, size: 46, color: color),
    );
  }

  /// Botón circular plano: sin degradados ni sombras, solo un anillo tenue.
  Widget _buildActionButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback? onTap,
    required bool isLoading,
    bool pulse = false,
  }) {
    return SizedBox(
      width: 190,
      height: 190,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (pulse)
            AnimatedBuilder(
              animation: _pulseAnimation,
              builder: (context, _) {
                return Container(
                  width: 178 * _pulseAnimation.value,
                  height: 178 * _pulseAnimation.value,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: color.withAlpha(35), width: 2),
                  ),
                );
              },
            ),
          Container(
            width: 174,
            height: 174,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withAlpha(12),
              border: Border.all(color: color.withAlpha(60)),
            ),
          ),
          Material(
            color: color,
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: onTap,
              child: SizedBox(
                width: 146,
                height: 146,
                child: Center(
                  child: isLoading
                      ? const SizedBox(
                          width: 38,
                          height: 38,
                          child: CircularProgressIndicator(
                            color: Colors.white,
                            strokeWidth: 2.6,
                          ),
                        )
                      : Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(icon, size: 44, color: Colors.white),
                            const SizedBox(height: 6),
                            Text(
                              label,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w700,
                                fontSize: 11,
                                height: 1.25,
                                letterSpacing: 0.4,
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCloseTripButton({required bool isLoading}) {
    return OutlinedButton.icon(
      onPressed: isLoading ? null : _confirmarCierreViaje,
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.danger,
        side: const BorderSide(color: AppColors.danger, width: 1.2),
      ),
      icon: const Icon(Icons.stop_circle_outlined, size: 18),
      label: const Text('CERRAR VIAJE DEFINITIVO'),
    );
  }

  // ── ESTADO DEL SOCKET Y DEL VIAJE ────────────────────────────────────────

  Widget _buildStatusSection() {
    return Column(
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.center,
          children: [
            _buildChip(_socketStateColor, 'Socket · $_socketStateLabel'),
            if (_viajeId != null && _viajeId! > 0)
              _buildChip(_tripStateColor, 'Viaje #$_viajeId'),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: _tripStateColor.withAlpha(10),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: _tripStateColor.withAlpha(45)),
          ),
          child: Text(
            _statusMessage,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _tripStateColor,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildChip(Color color, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 8),
          Text(
            text,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIncidenciasCard() {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute(
            builder: (_) => const IncidenciasPage(puedeEscribir: true),
          ),
        ),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(color: AppColors.border),
          ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.primary.withAlpha(18),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.primary.withAlpha(60)),
                ),
                child: const Icon(
                  Icons.forum_rounded,
                  color: AppColors.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: 14),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Incidencias',
                      style: TextStyle(
                        color: AppColors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      'Canal de reportes entre conductores',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                color: AppColors.textMuted,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFooter() {
    return _flatCard(
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: AppColors.surfaceVariant,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.my_location_rounded,
              color: AppColors.primary,
              size: 20,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Última posición enviada',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _coordinates,
                  style: const TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 13,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _flatCard({required Widget child}) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.border),
      ),
      child: child,
    );
  }
}
