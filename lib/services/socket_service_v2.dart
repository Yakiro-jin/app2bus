import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;
import '../config/api_config.dart';
import 'auth_service.dart';
import 'debug_service.dart';

/// Estado de la conexión del transporte / Socket.IO
enum SocketConnectionState { desconectado, conectando, conectado, error }

/// Estado específico del viaje y de la transmisión GPS
enum TripTrackingState {
  sinViaje,
  listoParaIniciar,
  iniciando,
  transmitiendo,
  pausando,
  pausado,
  reanudando,
  finalizando,
  finalizado,
  error,
}

/// Helper para filtrar y convertir valores GPS seguros
class GpsTelemetry {
  /// Convierte velocidad dada por el dispositivo (m/s) a km/h.
  /// Retorna null si el valor es negativo, NaN o infinito.
  static double? velocidadEnKmH(double? velocidadMs) {
    if (velocidadMs == null || !velocidadMs.isFinite || velocidadMs < 0) {
      return null;
    }
    final kmh = velocidadMs * 3.6;
    if (kmh > 250) return 250.0;
    return double.parse(kmh.toStringAsFixed(1));
  }

  /// Normaliza rumbo (0-359 grados). Retorna null si no es finito o es negativo.
  static int? rumboNormalizado(double? heading) {
    if (heading == null || !heading.isFinite || heading < 0) {
      return null;
    }
    final int h = heading.round() % 360;
    return (h < 0) ? (h + 360) : h;
  }

  /// Normaliza la precisión en metros (debe ser positiva y finita).
  static double? precisionNormalizada(double? accuracy) {
    if (accuracy == null || !accuracy.isFinite || accuracy <= 0) {
      return null;
    }
    return double.parse(accuracy.toStringAsFixed(1));
  }
}

/// Servicio de Socket.IO para el conductor con seguimiento en tiempo real,
/// control de pausa/reanudación/finalización y recuperación automática de conexión.
class SocketServiceV2 extends ChangeNotifier {
  static final SocketServiceV2 _instance = SocketServiceV2._internal();
  factory SocketServiceV2() => _instance;
  SocketServiceV2._internal();
  static SocketServiceV2 get instance => _instance;

  final _dbg = DebugService.instance;

  io.Socket? _socket;
  int _connectionEpoch = 0;

  SocketConnectionState _socketState = SocketConnectionState.desconectado;
  SocketConnectionState get socketState => _socketState;

  TripTrackingState _tripState = TripTrackingState.sinViaje;
  TripTrackingState get tripState => _tripState;

  int? _idViaje;
  int? get idViaje => _idViaje;

  String? _numeroRuta;
  String? get numeroRuta => _numeroRuta;

  String? _placa;
  String? get placa => _placa;

  String? _ultimoError;
  String? get ultimoError => _ultimoError;

  Map<String, dynamic>? lastAck;
  String? lastServerEvent;

  Timer? _heartbeatTimer;
  StreamSubscription<Position>? _gpsSubscription;
  DateTime? _lastGpsSendTime;
  Completer<void>? _authCompleter;
  double? _ultimaLat;
  double? _ultimaLng;

  /// Última posición GPS aceptada y emitida al servidor.
  double? get ultimaLat => _ultimaLat;
  double? get ultimaLng => _ultimaLng;

  bool get isOnline => _socketState == SocketConnectionState.conectado;
  bool get isConnected => _socket?.connected ?? false;
  bool get isPaused => _tripState == TripTrackingState.pausado;
  bool get isTransmitting => _tripState == TripTrackingState.transmitiendo;
  bool get isFinished => _tripState == TripTrackingState.finalizado;
  bool get isLoading =>
      _tripState == TripTrackingState.iniciando ||
      _tripState == TripTrackingState.pausando ||
      _tripState == TripTrackingState.reanudando ||
      _tripState == TripTrackingState.finalizando;

  bool get hasTripActive => isTransmitting || isPaused;

  // ── CONFIGURACIÓN DEL VIAJE ASIGNADO ───────────────────────────────────

  /// Configura o actualiza los datos del viaje asignado sin iniciar transmisión aún.
  void setViajeAsignado({
    required int idViaje,
    required String numeroRuta,
    required String placa,
  }) {
    _idViaje = idViaje;
    _numeroRuta = numeroRuta;
    _placa = placa;
    if (_tripState == TripTrackingState.sinViaje ||
        _tripState == TripTrackingState.finalizado) {
      _tripState = TripTrackingState.listoParaIniciar;
    }
    notifyListeners();
  }

  // ── CONEXIÓN SOCKET.IO ─────────────────────────────────────────────────

  /// Inicia la conexión Socket.IO con el JWT en handshake.auth.token.
  /// No transmite GPS automáticamente; espera a que el conductor inicie o reanude.
  Future<void> connect({
    required String baseUrl,
    required String token,
    required String numeroRuta,
    required String placa,
    int? idViaje,
  }) async {
    _numeroRuta = numeroRuta;
    _placa = placa;
    if (idViaje != null && idViaje > 0) {
      _idViaje = idViaje;
      if (_tripState == TripTrackingState.sinViaje) {
        _tripState = TripTrackingState.listoParaIniciar;
      }
    }

    _disconnectInternal();
    _connectionEpoch++;
    final currentEpoch = _connectionEpoch;

    _setSocketState(SocketConnectionState.conectando);
    _dbg.socket('Iniciando conexión Socket.IO');

    try {
      final cleanBaseUrl = baseUrl.replaceAll(RegExp(r'/$'), '');
      _socket = io.io(cleanBaseUrl, <String, dynamic>{
        'transports': ['websocket', 'polling'],
        'autoConnect': false,
        'auth': {'token': token},
        // Render puede estar dormido: damos margen al handshake y más
        // intentos de reconexión para cubrir el cold start.
        'timeout': ApiConfig.socketConnectTimeoutMs,
        'reconnection': true,
        'reconnectionAttempts': 20,
        'reconnectionDelay': 2000,
        'reconnectionDelayMax': 8000,
      });

      _registrarListeners(currentEpoch);
      _socket!.connect();
    } catch (e) {
      _dbg.error('Error instanciando socket: $e', tag: 'SOCKET');
      _setSocketState(SocketConnectionState.error);
      _ultimoError = e.toString();
    }
  }

  /// Espera hasta que el servidor confirme la autenticación con
  /// `conexion:lista`. En Render el handshake puede tardar decenas de
  /// segundos por el cold start, así que no alcanza con esperar unos pocos
  /// segundos después de `connect()`.
  Future<bool> waitForAuthentication({
    Duration timeout = const Duration(seconds: 75),
  }) async {
    if (isOnline) return true;

    final completer = _authCompleter ??= Completer<void>();
    try {
      await completer.future.timeout(timeout);
      return isOnline;
    } on TimeoutException {
      return false;
    } finally {
      if (identical(_authCompleter, completer)) {
        _authCompleter = null;
      }
    }
  }

  void _registrarListeners(int epoch) {
    final socket = _socket;
    if (socket == null) return;

    // ── Transporte ──
    socket.onConnect((_) {
      if (_connectionEpoch != epoch) return;
      _dbg.success(
        'Transporte conectado (socket id=${socket.id}). Esperando conexion:lista...',
        tag: 'SOCKET',
      );
      // connect solo confirma transporte; la autenticación la confirma conexion:lista
      _setSocketState(SocketConnectionState.conectando);
    });

    socket.onDisconnect((reason) {
      if (_connectionEpoch != epoch) return;
      _dbg.warning('Socket desconectado: $reason', tag: 'SOCKET');
      _detenerHeartbeat();
      _detenerGpsStream();
      _setSocketState(SocketConnectionState.desconectado);
    });

    socket.onConnectError((err) {
      if (_connectionEpoch != epoch) return;
      _dbg.error('Error de conexión en transporte socket: $err', tag: 'SOCKET');
      _setSocketState(SocketConnectionState.error);
      _ultimoError = 'Error de conexión con el servidor';
    });

    // ── Servidor autentica socket (conexion:lista) ──
    socket.on('conexion:lista', (data) async {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'conexion:lista';
      final username = (data is Map) ? data['username'] : null;
      _dbg.success(
        'conexion:lista recibida (autenticado como: $username)',
        tag: 'SOCKET',
      );

      _setSocketState(SocketConnectionState.conectado);
      _iniciarHeartbeat();

      // Despierta a quien esté esperando la autenticación (background service).
      if (_authCompleter != null && !_authCompleter!.isCompleted) {
        _authCompleter!.complete();
      }

      // Recuperación de conexión durante un viaje en curso
      if (_idViaje != null &&
          _tripState != TripTrackingState.sinViaje &&
          _tripState != TripTrackingState.listoParaIniciar &&
          _tripState != TripTrackingState.finalizado) {
        _dbg.info(
          'Reconectando viaje activo #$_idViaje tras caída de red...',
          tag: 'SOCKET',
        );
        await _reconectarViaje(epoch, _idViaje!);
      }

      notifyListeners();
    });

    // ── Eventos de Negocio del Servidor ──
    socket.on('viaje:iniciado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'viaje:iniciado';
      if (data is Map && data['id_viaje'] != null) {
        _idViaje = (data['id_viaje'] as num).toInt();
        _setTripState(TripTrackingState.transmitiendo);
      }
    });

    socket.on('viaje:reconectado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'viaje:reconectado';
      if (data is Map && data['id_viaje'] != null) {
        _idViaje = (data['id_viaje'] as num).toInt();
      }
    });

    socket.on('viaje:pausado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'viaje:pausado';
      _detenerGpsStream();
      _setTripState(TripTrackingState.pausado);
    });

    socket.on('viaje:finalizado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'viaje:finalizado';
      if (data is Map && data['id_viaje'] == _idViaje) {
        _idViaje = null;
        _detenerHeartbeat();
        _detenerGpsStream();
        _setTripState(TripTrackingState.finalizado);
      }
    });

    socket.on('viaje:descartado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'viaje:descartado';
      final motivo = (data is Map)
          ? data['motivo']
          : 'Servidor descartó el viaje';
      _dbg.error('Viaje descartado por el servidor: $motivo', tag: 'SOCKET');
      _idViaje = null;
      _detenerHeartbeat();
      _detenerGpsStream();
      _setTripState(TripTrackingState.finalizado);
    });

    // ── Errores de Dominio ──
    socket.on('error:no_autorizado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'error:no_autorizado';
      _ultimoError = (data is Map)
          ? data['message']?.toString()
          : 'No autorizado';
      _dbg.error('error:no_autorizado: $_ultimoError', tag: 'SOCKET');
      _setTripState(TripTrackingState.error);
    });

    socket.on('error:validacion', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'error:validacion';
      _ultimoError = (data is Map)
          ? 'Validación fallida: ${data['detalles']}'
          : 'Error de validación';
      _dbg.error('error:validacion: $_ultimoError', tag: 'SOCKET');
    });

    socket.on('error:no_encontrado', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'error:no_encontrado';
      _ultimoError = (data is Map)
          ? data['message']?.toString()
          : 'No encontrado';
      _dbg.error('error:no_encontrado: $_ultimoError', tag: 'SOCKET');
    });

    socket.on('error:conflicto', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'error:conflicto';
      _ultimoError = (data is Map)
          ? data['message']?.toString()
          : 'Conflicto de sesión';
      _dbg.error('error:conflicto: $_ultimoError', tag: 'SOCKET');
    });

    socket.on('error:interno', (data) {
      if (_connectionEpoch != epoch) return;
      lastServerEvent = 'error:interno';
      _ultimoError = (data is Map)
          ? data['message']?.toString()
          : 'Error interno del servidor';
      _dbg.error('error:interno: $_ultimoError', tag: 'SOCKET');
    });
  }

  // ── INICIAR TRANSMISIÓN (VIAJE:START) ───────────────────────────────────

  /// Inicia el tracking del viaje asignado usando `viaje:start`.
  /// No crea un viaje nuevo; enciende el viaje ya asignado por la administración.
  Future<bool> startViaje({required double lat, required double lng}) async {
    if (!isOnline || _socket == null) {
      _dbg.warning(
        'No autenticado con el servidor (esperando conexion:lista)',
        tag: 'SOCKET',
      );
      _ultimoError = 'El socket no está conectado y autenticado';
      notifyListeners();
      return false;
    }

    if (_idViaje == null) {
      _dbg.error('No hay id_viaje asignado para iniciar', tag: 'SOCKET');
      _ultimoError = 'No hay viaje asignado para iniciar';
      notifyListeners();
      return false;
    }

    _setTripState(TripTrackingState.iniciando);

    // `error_interno` y los timeouts suelen ser fallos transitorios (Render
    // despertando, DB lenta, ACK perdido). El servidor es idempotente al
    // iniciar el mismo viaje, así que reintentar es seguro.
    const maxIntentos = 3;
    for (var intento = 1; intento <= maxIntentos; intento++) {
      _dbg.socket(
        'Emitiendo viaje:start para viaje #$_idViaje '
        '(intento $intento/$maxIntentos)',
      );

      final ack = await _enviarViajeStart(lat: lat, lng: lng);
      lastAck = ack;
      final ok = ack['ok'] == true;

      if (ok) {
        _idViaje = ack['id_viaje'] != null
            ? (ack['id_viaje'] as num).toInt()
            : _idViaje;
        _setTripState(TripTrackingState.transmitiendo);
        _dbg.success(
          'Viaje #$_idViaje iniciado OK (ACK recibido). Arrancando GPS...',
          tag: 'SOCKET',
        );
        _iniciarGpsStream();
        notifyListeners();
        return true;
      }

      final code = ack['code']?.toString() ?? 'rechazado';
      final msg = ack['message'] ?? ack['error'] ?? 'Rechazado por servidor';
      _ultimoError = '[$code] $msg';
      _dbg.error(
        'viaje:start rechazado (intento $intento/$maxIntentos): $_ultimoError',
        tag: 'SOCKET',
      );

      // Un conflicto, una validación o un permiso no se arreglan repitiendo
      // el mismo payload. Solo se reintentan fallos transitorios.
      final reintentable = code == 'error_interno' || code == 'timeout';
      if (!reintentable || intento == maxIntentos) break;

      if (!isOnline) {
        _dbg.warning(
          'Socket desconectado durante el reintento de viaje:start',
          tag: 'SOCKET',
        );
        break;
      }

      final espera = Duration(seconds: intento * 2);
      _dbg.warning(
        'Reintentando viaje:start en ${espera.inSeconds}s...',
        tag: 'SOCKET',
      );
      await Future.delayed(espera);
    }

    _setTripState(TripTrackingState.error);
    notifyListeners();
    return false;
  }

  /// Emite `viaje:start` una sola vez y espera el ACK (máximo 10 s).
  Future<Map<String, dynamic>> _enviarViajeStart({
    required double lat,
    required double lng,
  }) {
    final socket = _socket;
    if (socket == null || !isOnline) {
      return Future.value(<String, dynamic>{
        'ok': false,
        'code': 'sin_conexion',
        'message': 'El socket no está conectado',
      });
    }

    final payload = {
      'id_viaje': _idViaje,
      'id_ruta': _numeroRuta ?? '',
      'id_vehiculo': _placa ?? '',
      'lat': lat,
      'lng': lng,
    };

    final completer = Completer<Map<String, dynamic>>();
    final timeoutTimer = Timer(const Duration(seconds: 10), () {
      if (completer.isCompleted) return;
      _dbg.error('Timeout esperando ACK de viaje:start', tag: 'SOCKET');
      completer.complete(<String, dynamic>{
        'ok': false,
        'code': 'timeout',
        'message': 'Timeout al activar viaje en socket',
      });
    });

    socket.emitWithAck(
      'viaje:start',
      payload,
      ack: (data) {
        timeoutTimer.cancel();
        if (completer.isCompleted) return;
        completer.complete(
          data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
        );
      },
    );

    return completer.future;
  }

  // ── PAUSAR TRANSMISIÓN (VIAJE:PAUSA) ───────────────────────────────────

  /// Detiene la lectura/envío de GPS y emite `viaje:pausa`.
  /// No desconecta el socket ni finaliza el viaje; mantiene el heartbeat ping.
  Future<bool> pausarViaje() async {
    if (_idViaje == null) return false;
    if (_tripState == TripTrackingState.pausado) return true;

    final prevTripState = _tripState;
    _setTripState(TripTrackingState.pausando);
    _detenerGpsStream();

    if (_socket == null || !_socket!.connected) {
      // Si el socket está caído, mantener el viaje pausado localmente
      _setTripState(TripTrackingState.pausado);
      return true;
    }

    final completer = Completer<bool>();
    Timer? timeoutTimer = Timer(const Duration(seconds: 10), () {
      if (!completer.isCompleted) {
        _dbg.error('Timeout esperando ACK de viaje:pausa', tag: 'SOCKET');
        _ultimoError = 'Timeout al pausar transmisión';
        _setTripState(prevTripState);
        completer.complete(false);
      }
    });

    _socket!.emitWithAck(
      'viaje:pausa',
      {'id_viaje': _idViaje},
      ack: (data) {
        timeoutTimer?.cancel();
        timeoutTimer = null;

        lastAck = (data is Map) ? Map<String, dynamic>.from(data) : {};
        final ok = lastAck!['ok'] == true;

        if (ok) {
          _setTripState(TripTrackingState.pausado);
          _dbg.success(
            'Transmisión pausada exitosamente para viaje #$_idViaje',
            tag: 'SOCKET',
          );
          if (!completer.isCompleted) completer.complete(true);
        } else {
          _ultimoError =
              lastAck!['message']?.toString() ??
              lastAck!['code']?.toString() ??
              'Error al pausar';
          _dbg.error('viaje:pausa rechazado: $_ultimoError', tag: 'SOCKET');
          _setTripState(prevTripState);
          if (!completer.isCompleted) completer.complete(false);
        }
        notifyListeners();
      },
    );

    return completer.future;
  }

  // ── REANUDAR TRANSMISIÓN (VIAJE:REANUDAR) ───────────────────────────────

  /// Emite `viaje:reanudar` y, tras ACK satisfactorio, reinicia el GPS para el mismo viaje.
  Future<bool> reanudarViaje() async {
    if (_idViaje == null) return false;
    if (_tripState == TripTrackingState.transmitiendo) return true;

    final prevTripState = _tripState;
    _setTripState(TripTrackingState.reanudando);

    if (_socket == null || !_socket!.connected) {
      _ultimoError =
          'Socket desconectado. Espera a recuperar la conexión para reanudar.';
      _setTripState(prevTripState);
      return false;
    }

    final completer = Completer<bool>();
    Timer? timeoutTimer = Timer(const Duration(seconds: 10), () {
      if (!completer.isCompleted) {
        _dbg.error('Timeout esperando ACK de viaje:reanudar', tag: 'SOCKET');
        _ultimoError = 'Timeout al reanudar transmisión';
        _setTripState(prevTripState);
        completer.complete(false);
      }
    });

    _socket!.emitWithAck(
      'viaje:reanudar',
      {'id_viaje': _idViaje},
      ack: (data) {
        timeoutTimer?.cancel();
        timeoutTimer = null;

        lastAck = (data is Map) ? Map<String, dynamic>.from(data) : {};
        final ok = lastAck!['ok'] == true;

        if (ok) {
          _setTripState(TripTrackingState.transmitiendo);
          _dbg.success(
            'Transmisión reanudada exitosamente para viaje #$_idViaje',
            tag: 'SOCKET',
          );
          _iniciarGpsStream();
          if (!completer.isCompleted) completer.complete(true);
        } else {
          _ultimoError =
              lastAck!['message']?.toString() ??
              lastAck!['code']?.toString() ??
              'Error al reanudar';
          _dbg.error('viaje:reanudar rechazado: $_ultimoError', tag: 'SOCKET');
          _setTripState(prevTripState);
          if (!completer.isCompleted) completer.complete(false);
        }
        notifyListeners();
      },
    );

    return completer.future;
  }

  // ── CERRAR VIAJE (VIAJE:FINALIZAR) ─────────────────────────────────────

  /// Emite `viaje:finalizar` con { id_viaje }.
  /// Solo cuando el ACK confirma ok: true, detiene GPS, limpia el viaje y marca como finalizado.
  Future<bool> finalizarViaje() async {
    if (_idViaje == null) {
      _detenerHeartbeat();
      _detenerGpsStream();
      _setTripState(TripTrackingState.finalizado);
      return true;
    }

    final prevTripState = _tripState;
    _setTripState(TripTrackingState.finalizando);
    _detenerGpsStream();

    final completer = Completer<bool>();
    Timer? timeoutTimer = Timer(const Duration(seconds: 10), () {
      if (!completer.isCompleted) {
        _dbg.error('Timeout esperando ACK de viaje:finalizar', tag: 'SOCKET');
        _ultimoError = 'Timeout al cerrar el viaje';
        // Si no hay confirmación, NO borrar el viaje local ni asumir finalización
        _setTripState(prevTripState);
        completer.complete(false);
      }
    });

    if (_socket == null || !_socket!.connected) {
      timeoutTimer.cancel();
      _ultimoError = 'Sin conexión para enviar cierre definitivo';
      _setTripState(prevTripState);
      return false;
    }

    _socket!.emitWithAck(
      'viaje:finalizar',
      {'id_viaje': _idViaje},
      ack: (data) async {
        timeoutTimer?.cancel();
        timeoutTimer = null;

        lastAck = (data is Map) ? Map<String, dynamic>.from(data) : {};
        final ok = lastAck!['ok'] == true;

        if (ok) {
          _dbg.success(
            'Viaje #$_idViaje cerrado satisfactoriamente',
            tag: 'SOCKET',
          );
          _detenerHeartbeat();
          _detenerGpsStream();
          _idViaje = null;
          _setTripState(TripTrackingState.finalizado);
          await AuthService.limpiarViajeAsignado();
          if (!completer.isCompleted) completer.complete(true);
        } else {
          // Si ok es false, no borrar viaje local ni mostrar finalizado
          _ultimoError =
              lastAck!['message']?.toString() ??
              lastAck!['code']?.toString() ??
              'Error al cerrar viaje';
          _dbg.error('viaje:finalizar rechazado: $_ultimoError', tag: 'SOCKET');
          _setTripState(prevTripState);
          if (!completer.isCompleted) completer.complete(false);
        }
        notifyListeners();
      },
    );

    return completer.future;
  }

  // ── RECONEXIÓN DE VIAJE TRAS CAÍDA DE RED ──────────────────────────────

  /// Reanuda la sesión en el servidor conservando el estado previo del viaje.
  /// Si el viaje estaba pausado, se conserva pausado sin arrancar GPS.
  Future<bool> _reconectarViaje(int epoch, int idViaje) async {
    if (_socket == null || !_socket!.connected) return false;
    _dbg.socket('Emitiendo viaje:reconectar para viaje #$idViaje');

    final completer = Completer<bool>();
    Timer? timeoutTimer = Timer(const Duration(seconds: 10), () {
      if (!completer.isCompleted) {
        _dbg.warning('Timeout en viaje:reconectar', tag: 'SOCKET');
        completer.complete(false);
      }
    });

    _socket!.emitWithAck(
      'viaje:reconectar',
      {'id_viaje': idViaje},
      ack: (data) {
        timeoutTimer?.cancel();
        timeoutTimer = null;
        if (_connectionEpoch != epoch) return;

        lastAck = (data is Map) ? Map<String, dynamic>.from(data) : {};
        final ok = lastAck!['ok'] == true;

        if (ok) {
          _idViaje = lastAck!['id_viaje'] != null
              ? (lastAck!['id_viaje'] as num).toInt()
              : idViaje;
          _dbg.success(
            'Reconexión exitosa para viaje #$_idViaje (estado actual: ${_tripState.name})',
            tag: 'SOCKET',
          );

          // Conserva el estado pausado si el viaje estaba pausado; no arrancar GPS
          if (_tripState == TripTrackingState.pausado) {
            _dbg.info(
              'Viaje continúa en pausa tras reconectar. GPS permanece detenido.',
              tag: 'SOCKET',
            );
          } else {
            _setTripState(TripTrackingState.transmitiendo);
            _iniciarGpsStream();
          }

          if (!completer.isCompleted) completer.complete(true);
        } else {
          _ultimoError =
              lastAck!['message']?.toString() ??
              lastAck!['code']?.toString() ??
              'Error al reconectar';
          _dbg.warning(
            'viaje:reconectar rechazado: $_ultimoError. Conservando datos locales.',
            tag: 'SOCKET',
          );
          // No abrir otro viaje automáticamente al fallar reconexión
          if (!completer.isCompleted) completer.complete(false);
        }
        notifyListeners();
      },
    );

    return completer.future;
  }

  // ── ENVÍO DE UBICACIÓN GPS ─────────────────────────────────────────────

  /// Envía la posición GPS al servidor por `viaje:ubicacion`.
  /// No emite si el viaje está pausado o no está en transmisión activa.
  void sendUbicacion({
    required double lat,
    required double lng,
    double? velocidadMs,
    double? rumboDegrees,
    double? precisionMetros,
    int? customTs,
  }) {
    if (_socket == null ||
        !_socket!.connected ||
        !isOnline ||
        _idViaje == null) {
      return;
    }

    if (_tripState != TripTrackingState.transmitiendo) {
      return;
    }

    if (!lat.isFinite ||
        !lng.isFinite ||
        lat < -90 ||
        lat > 90 ||
        lng < -180 ||
        lng > 180) {
      return;
    }

    final double? velKmh = GpsTelemetry.velocidadEnKmH(velocidadMs);
    final int? rumbo = GpsTelemetry.rumboNormalizado(rumboDegrees);
    final double? precision = GpsTelemetry.precisionNormalizada(
      precisionMetros,
    );

    _ultimaLat = lat;
    _ultimaLng = lng;

    final payload = <String, dynamic>{
      'id_viaje': _idViaje,
      'lat': lat,
      'lng': lng,
      if (velKmh != null) 'velocidad': velKmh,
      if (rumbo != null) 'rumbo': rumbo,
      if (precision != null) 'precision': precision,
      'ts': customTs ?? DateTime.now().millisecondsSinceEpoch,
    };

    _socket!.emitWithAck(
      'viaje:ubicacion',
      payload,
      ack: (data) {
        if (data is Map) {
          lastAck = Map<String, dynamic>.from(data);
          if (data['ok'] == true) {
            final aceptado = data['aceptado'] ?? true;
            final motivo = data['motivo'];
            if (aceptado == false) {
              _dbg.info('GPS filtrado por servidor ($motivo)', tag: 'GPS');
            }
          } else if (data['ok'] == false) {
            if (data['code'] == 'viaje_pausado') {
              _dbg.warning(
                'Servidor indica viaje_pausado: deteniendo transmisión GPS',
                tag: 'GPS',
              );
              _detenerGpsStream();
              _setTripState(TripTrackingState.pausado);
            } else {
              _dbg.error(
                'Ubicación rechazada: ${data['message'] ?? data['code']}',
                tag: 'GPS',
              );
            }
          }
        }
      },
    );

    // Refresca la UI con la posición que acaba de salir hacia el servidor.
    notifyListeners();
  }

  // ── GESTIÓN DE STREAM GPS ──────────────────────────────────────────────

  /// Inicia un stream GPS único con filtrado de intervalo y distancia.
  void _iniciarGpsStream() {
    _detenerGpsStream();
    if (_tripState != TripTrackingState.transmitiendo) return;

    _dbg.info('Iniciando stream GPS (frecuencia ~2-3s)...', tag: 'GPS');

    _gpsSubscription =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 2,
          ),
        ).listen(
          (Position position) {
            final now = DateTime.now();
            // Control de límite del servidor: al menos 1-2 segundos entre puntos
            if (_lastGpsSendTime != null &&
                now.difference(_lastGpsSendTime!).inMilliseconds < 1500) {
              return;
            }
            _lastGpsSendTime = now;

            sendUbicacion(
              lat: position.latitude,
              lng: position.longitude,
              velocidadMs: position.speed,
              rumboDegrees: position.heading,
              precisionMetros: position.accuracy,
            );
          },
          onError: (e) {
            _dbg.error('Error en stream GPS: $e', tag: 'GPS');
          },
        );
  }

  void _detenerGpsStream() {
    _gpsSubscription?.cancel();
    _gpsSubscription = null;
  }

  // ── HEARTBEAT (PING CADA 15s) ───────────────────────────────────────────

  void _iniciarHeartbeat() {
    _detenerHeartbeat();
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_socket != null && _socket!.connected) {
        final ts = DateTime.now().millisecondsSinceEpoch;
        _socket!.emitWithAck('ping', {'ts': ts}, ack: (data) {});
      }
    });
  }

  void _detenerHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  // ── LIMPIEZA Y DESCONEXIÓN ──────────────────────────────────────────────

  void _disconnectInternal() {
    _detenerHeartbeat();
    _detenerGpsStream();
    if (_socket != null) {
      try {
        _socket!.disconnect();
        _socket!.dispose();
      } catch (_) {}
      _socket = null;
    }
  }

  void disconnect() {
    _disconnectInternal();
    _setSocketState(SocketConnectionState.desconectado);
  }

  void _setSocketState(SocketConnectionState s) {
    if (_socketState != s) {
      _socketState = s;
      notifyListeners();
    }
  }

  void _setTripState(TripTrackingState s) {
    if (_tripState != s) {
      _tripState = s;
      notifyListeners();
    }
  }

  // Helpers para pruebas y reseteo local
  void setManualSocketState(SocketConnectionState s) => _setSocketState(s);
  void setManualTripState(TripTrackingState s) => _setTripState(s);
  void clearViajeLocal() {
    _idViaje = null;
    _detenerGpsStream();
    _detenerHeartbeat();
    _setTripState(TripTrackingState.finalizado);
  }

  @override
  void dispose() {
    _detenerGpsStream();
    _detenerHeartbeat();
    disconnect();
    super.dispose();
  }
}
