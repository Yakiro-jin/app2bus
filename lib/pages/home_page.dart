import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:geolocator/geolocator.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/background_service.dart';
import '../services/auth_service.dart';
import '../services/socket_service_v2.dart';
import '../services/debug_service.dart';
import '../widgets/app_loader.dart';
import 'login_page.dart';
import 'debug_page.dart';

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

class _HomePageState extends State<HomePage> with SingleTickerProviderStateMixin {
  final _socket = SocketServiceV2.instance;
  final _debug = DebugService.instance;

  bool _isServiceRunning = false;
  String _lastUpdate = '--:--:--';
  String _coordinates = '0.000000, 0.000000';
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
    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.15).animate(
      CurvedAnimation(parent: _animationController, curve: Curves.easeInOut),
    );

    _socket.addListener(_onSocketUpdate);
    _debug.addListener(_onDebugUpdate);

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
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const LoginPage()),
        );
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

    _debug.info('HomePage cargada: usuario=$_username viaje=#$_viajeId ruta=$_numeroRuta placa=$_placa', tag: 'APP');
  }

  void _onSocketUpdate() {
    if (!mounted) return;
    setState(() {
      _viajeId = _socket.idViaje ?? _viajeId;
      _numeroRuta = _socket.numeroRuta ?? _numeroRuta;
      _placa = _socket.placa ?? _placa;
      _statusMessage = _buildStatusText();

      if (_socket.isTransmitting) {
        if (!_animationController.isAnimating) _animationController.repeat(reverse: true);
      } else {
        if (_animationController.isAnimating) _animationController.stop();
      }
    });
  }

  void _onDebugUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _checkServiceStatus() async {
    final service = FlutterBackgroundService();
    final isRunning = await service.isRunning();
    setState(() {
      _isServiceRunning = isRunning;
      if (_socket.isTransmitting && _isServiceRunning) {
        _animationController.repeat(reverse: true);
      }
    });

    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _lastUpdate = prefs.getString('last_update') ?? '--:--:--';
      _coordinates = prefs.getString('last_coords') ?? '0.000000, 0.000000';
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

        String timeString = _lastUpdate;
        if (event['timestamp'] != null) {
          try {
            final ts = DateTime.parse(event['timestamp']);
            timeString = DateFormat('HH:mm:ss').format(ts);
          } catch (_) {}
        }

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
          _lastUpdate = timeString;
          _coordinates = coordString;
          _statusMessage = event['last_response'] ?? _buildStatusText();
          if (event['id_viaje'] != null) {
            _viajeId = event['id_viaje'] as int?;
          }
        });

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('last_update', timeString);
        await prefs.setString('last_coords', coordString);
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
      _showSnackBar('Permiso de GPS bloqueado. Habilítalo en los ajustes del dispositivo.');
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
        backgroundColor: const Color(0xFF1E293B),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Color(0xFFEF4444)),
            SizedBox(width: 10),
            Text('Cerrar viaje', style: TextStyle(color: Colors.white, fontSize: 18)),
          ],
        ),
        content: Text(
          '¿Estás seguro de que deseas cerrar definitivamente el viaje #$_viajeId?\n\nEsta acción notificará al servidor y liberará el vehículo para futuros viajes.',
          style: const TextStyle(color: Colors.white70, fontSize: 14, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar', style: TextStyle(color: Colors.white60)),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFEF4444),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
            ),
            child: const Text('Sí, cerrar viaje', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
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
        _showSnackBar('No se pudo cerrar el viaje: ${_socket.ultimoError ?? "Reintenta nuevamente"}');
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
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => const LoginPage()),
      );
    }
  }

  void _showSnackBar(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        backgroundColor: const Color(0xFF1E293B),
      ),
    );
  }

  Color get _socketStateColor {
    switch (_socket.socketState) {
      case SocketConnectionState.conectado:
        return const Color(0xFF10B981);
      case SocketConnectionState.conectando:
        return const Color(0xFFF59E0B);
      case SocketConnectionState.desconectado:
      case SocketConnectionState.error:
        return const Color(0xFFEF4444);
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
        return const Color(0xFF64748B);
      case TripTrackingState.listoParaIniciar:
        return const Color(0xFF3B82F6);
      case TripTrackingState.iniciando:
      case TripTrackingState.reanudando:
      case TripTrackingState.pausando:
      case TripTrackingState.finalizando:
        return const Color(0xFFF59E0B);
      case TripTrackingState.transmitiendo:
        return const Color(0xFF10B981);
      case TripTrackingState.pausado:
        return const Color(0xFFF59E0B);
      case TripTrackingState.finalizado:
        return const Color(0xFF64748B);
      case TripTrackingState.error:
        return const Color(0xFFEF4444);
    }
  }

  @override
  void dispose() {
    _animationController.dispose();
    _socket.removeListener(_onSocketUpdate);
    _debug.removeListener(_onDebugUpdate);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F172A),
      body: LoadingOverlay(
        visible: _isPerformingAction,
        message: _actionMessage,
        subMessage: 'Esperando confirmación del servidor.',
        child: Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF1E293B), Color(0xFF0F172A)],
            ),
          ),
          child: SafeArea(
            child: Column(
              children: [
                _buildTopBar(),
                _buildAssignedTripHeader(),
                const Spacer(),
                _buildCenterControls(),
                const SizedBox(height: 20),
                _buildStatusPills(),
                const SizedBox(height: 20),
                _buildFooter(),
                const SizedBox(height: 20),
              ],
            ),
          ),
        ),
      ),
      floatingActionButton: _isPerformingAction ? null : _buildDebugFab(),
    );
  }

  Widget _buildTopBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: const Color(0xFF3B82F6).withAlpha(30),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.directions_bus_rounded,
                  color: Color(0xFF3B82F6),
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _username,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    _numeroRuta.isNotEmpty
                        ? 'Conductor • $_placa'
                        : 'Conductor',
                    style: TextStyle(
                      color: Colors.white.withAlpha(120),
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ],
          ),
          Row(
            children: [
              IconButton(
                onPressed: _loadUserData,
                icon: const Icon(Icons.sync_rounded, color: Colors.white54, size: 22),
                tooltip: 'Actualizar viaje asignado',
              ),
              IconButton(
                onPressed: _logout,
                icon: const Icon(Icons.logout_rounded, color: Colors.white54, size: 22),
                tooltip: 'Cerrar sesión',
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAssignedTripHeader() {
    if (_isCheckingAssignedTrip) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.white.withAlpha(10),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Color(0xFF3B82F6))),
              SizedBox(width: 10),
              Text('Consultando viaje asignado...', style: TextStyle(color: Colors.white70, fontSize: 12)),
            ],
          ),
        ),
      );
    }

    if (_viajeId == null || _viajeId! <= 0) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFEF4444).withAlpha(15),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0xFFEF4444).withAlpha(40)),
          ),
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded, color: Color(0xFFEF4444), size: 20),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Sin viaje asignado. Solicita a la administración que te asigne una ruta.',
                  style: TextStyle(color: Colors.white70, fontSize: 12),
                ),
              ),
              TextButton(
                onPressed: _loadUserData,
                child: const Text('Comprobar', style: TextStyle(color: Color(0xFF3B82F6), fontSize: 12)),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: const Color(0xFF3B82F6).withAlpha(15),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: const Color(0xFF3B82F6).withAlpha(40)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.route, color: Color(0xFF3B82F6), size: 14),
            const SizedBox(width: 6),
            Text(
              'Ruta $_numeroRuta',
              style: const TextStyle(
                color: Color(0xFF3B82F6),
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(width: 12),
            const Icon(Icons.directions_bus, color: Color(0xFF60A5FA), size: 14),
            const SizedBox(width: 6),
            Text(
              'Placa $_placa',
              style: const TextStyle(
                color: Color(0xFF60A5FA),
                fontSize: 12,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(width: 12),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF10B981).withAlpha(30),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                '#$_viajeId',
                style: const TextStyle(
                  color: Color(0xFF10B981),
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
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
      return const AppLoader(
        message: 'Consultando viaje asignado',
        subMessage: 'Buscando si la administración te asignó una ruta.',
        showWakeupHints: true,
      );
    }

    // Caso 1: Sin viaje asignado
    if (hasNoTrip) {
      return Column(
        children: [
          Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Colors.white.withAlpha(5),
              border: Border.all(color: Colors.white24, width: 2),
            ),
            child: const Center(
              child: Icon(Icons.bus_alert_rounded, size: 54, color: Colors.white38),
            ),
          ),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: _loadUserData,
            icon: const Icon(Icons.refresh_rounded, color: Colors.white),
            label: const Text('Buscar viaje asignado', style: TextStyle(color: Colors.white)),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF3B82F6),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      );
    }

    // Caso 2: Viaje finalizado
    if (isFinished) {
      return Column(
        children: [
          Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: const Color(0xFF10B981).withAlpha(15),
              border: Border.all(color: const Color(0xFF10B981).withAlpha(60), width: 2),
            ),
            child: const Center(
              child: Icon(Icons.check_circle_outline_rounded, size: 64, color: Color(0xFF10B981)),
            ),
          ),
          const SizedBox(height: 16),
          const Text('Viaje finalizado exitosamente', style: TextStyle(color: Colors.white70, fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          ElevatedButton.icon(
            onPressed: _loadUserData,
            icon: const Icon(Icons.sync_rounded, color: Colors.white),
            label: const Text('Comprobar nuevo viaje', style: TextStyle(color: Colors.white)),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF3B82F6),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            ),
          ),
        ],
      );
    }

    // Caso 3: Transmitiendo ubicación (Permite Pausar o Cerrar)
    if (isTransmitting) {
      return Column(
        children: [
          _buildCircularActionButton(
            label: 'PAUSAR TRANSMISIÓN',
            icon: Icons.pause_rounded,
            gradientColors: [const Color(0xFFF59E0B), const Color(0xFFD97706)],
            shadowColor: const Color(0xFFF59E0B),
            onTap: isLoading ? null : _pausarTransmision,
            isLoading: isLoading,
            isPulseActive: true,
          ),
          const SizedBox(height: 16),
          _buildCloseTripButton(isLoading: isLoading),
        ],
      );
    }

    // Caso 4: Transmisión Pausada (Permite Reanudar o Cerrar)
    if (isPaused) {
      return Column(
        children: [
          _buildCircularActionButton(
            label: 'REANUDAR TRANSMISIÓN',
            icon: Icons.play_arrow_rounded,
            gradientColors: [const Color(0xFF10B981), const Color(0xFF059669)],
            shadowColor: const Color(0xFF10B981),
            onTap: isLoading ? null : _reanudarTransmision,
            isLoading: isLoading,
            isPulseActive: false,
          ),
          const SizedBox(height: 16),
          _buildCloseTripButton(isLoading: isLoading),
        ],
      );
    }

    // Caso 5: Listo para Iniciar (Aún no transmitiendo)
    return Column(
      children: [
        _buildCircularActionButton(
          label: 'INICIAR TRANSMISIÓN',
          icon: Icons.play_arrow_rounded,
          gradientColors: [const Color(0xFF3B82F6), const Color(0xFF1D4ED8)],
          shadowColor: const Color(0xFF3B82F6),
          onTap: isLoading ? null : _iniciarTransmision,
          isLoading: isLoading,
          isPulseActive: false,
        ),
      ],
    );
  }

  Widget _buildCircularActionButton({
    required String label,
    required IconData icon,
    required List<Color> gradientColors,
    required Color shadowColor,
    required VoidCallback? onTap,
    required bool isLoading,
    required bool isPulseActive,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (isPulseActive)
            AnimatedBuilder(
              animation: _pulseAnimation,
              builder: (context, child) {
                return Container(
                  width: 200 * _pulseAnimation.value,
                  height: 200 * _pulseAnimation.value,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: shadowColor.withAlpha((35 / _pulseAnimation.value).round()),
                  ),
                );
              },
            ),
          Container(
            width: 210,
            height: 210,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(
                color: isPulseActive ? shadowColor.withAlpha(100) : Colors.white10,
                width: 2,
              ),
            ),
          ),
          Container(
            width: 175,
            height: 175,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(colors: gradientColors),
              boxShadow: [
                BoxShadow(
                  color: shadowColor.withAlpha(80),
                  blurRadius: 20,
                  spreadRadius: 4,
                ),
              ],
            ),
            child: Center(
              child: isLoading
                  ? const SizedBox(
                      width: 45,
                      height: 45,
                      child: CircularProgressIndicator(color: Colors.white, strokeWidth: 3),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(icon, size: 54, color: Colors.white),
                        const SizedBox(height: 6),
                        Text(
                          label,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ],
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
      icon: const Icon(Icons.stop_circle_outlined, color: Color(0xFFEF4444), size: 18),
      label: const Text(
        'CERRAR VIAJE DEFINITIVO',
        style: TextStyle(
          color: Color(0xFFEF4444),
          fontWeight: FontWeight.bold,
          fontSize: 12,
          letterSpacing: 0.5,
        ),
      ),
      style: OutlinedButton.styleFrom(
        side: const BorderSide(color: Color(0xFFEF4444), width: 1.5),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }

  // ── ESTADO DEL SOCKET Y TRIP STATUS PILLS ────────────────────────────────

  Widget _buildStatusPills() {
    return Column(
      children: [
        // Indicador de conexión Socket
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: _socketStateColor.withAlpha(15),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: _socketStateColor.withAlpha(50)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: _socketStateColor,
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: _socketStateColor.withAlpha(100), blurRadius: 6)],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Socket: $_socketStateLabel',
                style: TextStyle(
                  color: _socketStateColor,
                  fontSize: 11,
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        // Indicador del viaje
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            color: _tripStateColor.withAlpha(15),
            borderRadius: BorderRadius.circular(24),
            border: Border.all(color: _tripStateColor.withAlpha(60)),
          ),
          child: Text(
            _statusMessage,
            style: TextStyle(
              color: _tripStateColor,
              fontSize: 13,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildFooter() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24.0),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.white.withAlpha(8),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withAlpha(15)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            _buildInfoItem('Última actualización', _lastUpdate),
            Container(width: 1, height: 35, color: Colors.white24),
            _buildInfoItem('Coordenadas', _coordinates),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoItem(String title, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            color: Colors.white.withAlpha(150),
            fontSize: 11,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontFamily: 'monospace',
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildDebugFab() {
    final errorCount = _debug.entries
        .where((e) => e.level == DebugLevel.error)
        .length;
    return Stack(
      children: [
        FloatingActionButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const DebugPage()),
          ),
          backgroundColor: const Color(0xFF1E293B),
          elevation: 8,
          child: const Icon(Icons.terminal, color: Color(0xFF60A5FA), size: 26),
        ),
        if (errorCount > 0)
          Positioned(
            top: 0,
            right: 0,
            child: Container(
              width: 18,
              height: 18,
              decoration: const BoxDecoration(
                color: Color(0xFFEF4444),
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  '$errorCount',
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
