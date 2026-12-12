import 'dart:async';
import 'package:flutter/widgets.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';
import 'auth_service.dart';
import 'socket_service_v2.dart';
import 'debug_service.dart';

/// Inicializa el servicio en segundo plano del sistema con canal de notificación para primer plano (Foreground).
Future<void> initializeService() async {
  final service = FlutterBackgroundService();

  const AndroidNotificationChannel channel = AndroidNotificationChannel(
    'app2bus_foreground',
    'App2Bus Foreground Service',
    description:
        'Canal para transmisión GPS y seguimiento de rutas en tiempo real.',
    importance: Importance.low,
  );

  try {
    final FlutterLocalNotificationsPlugin flutterLocalNotificationsPlugin =
        FlutterLocalNotificationsPlugin();

    const AndroidInitializationSettings initializationSettingsAndroid =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const InitializationSettings initializationSettings =
        InitializationSettings(android: initializationSettingsAndroid);

    await flutterLocalNotificationsPlugin.initialize(initializationSettings);

    await flutterLocalNotificationsPlugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >()
        ?.createNotificationChannel(channel);
  } catch (e) {
    debugPrint('Error inicializando notificaciones de background: $e');
  }

  await service.configure(
    androidConfiguration: AndroidConfiguration(
      onStart: onStart,
      autoStart: false,
      isForegroundMode: true,
      notificationChannelId: 'app2bus_foreground',
      initialNotificationTitle: 'App2Bus — Servicio Activo',
      initialNotificationContent: 'Iniciando conexión de seguimiento...',
      foregroundServiceNotificationId: 888,
    ),
    iosConfiguration: IosConfiguration(
      autoStart: false,
      onForeground: onStart,
      onBackground: onIosBackground,
    ),
  );
}

@pragma('vm:entry-point')
Future<bool> onIosBackground(ServiceInstance service) async {
  return true;
}

/// Punto de entrada del servicio en background.
///
/// Flujo:
/// 1. Comprueba credenciales y obtiene el viaje asignado existente (NO crea viaje).
/// 2. Obtiene coordenadas iniciales válidas.
/// 3. Conecta Socket.IO con handshake auth: { token: JWT }.
/// 4. Espera conexion:lista e inicia el tracking del viaje asignado con viaje:start.
/// 5. Gestiona comandos de pausa, reanudación y cierre definitivo.
@pragma('vm:entry-point')
void onStart(ServiceInstance service) async {
  WidgetsFlutterBinding.ensureInitialized();

  final dbg = DebugService.instance;
  final FlutterLocalNotificationsPlugin notifications =
      FlutterLocalNotificationsPlugin();

  final prefs = await SharedPreferences.getInstance();
  final token = prefs.getString('jwt_token');
  final username = prefs.getString('username') ?? '';
  String numeroRuta = prefs.getString('numero_ruta') ?? '';
  String placa = prefs.getString('placa') ?? '';
  int? idViaje = prefs.getInt('id_viaje_asignado');

  dbg.info(
    'BackgroundService iniciado para $username | Viaje #$idViaje | Ruta: $numeroRuta | Placa: $placa',
    tag: 'BG',
  );

  void updateUI({
    required String statusText,
    required SocketConnectionState socketState,
    required TripTrackingState tripState,
    double? lat,
    double? lng,
  }) {
    service.invoke('update', {
      if (lat != null) 'latitude': lat,
      if (lng != null) 'longitude': lng,
      'timestamp': DateTime.now().toIso8601String(),
      'last_response': statusText,
      'socket_state': socketState.name,
      'trip_state': tripState.name,
      'is_online': socketState == SocketConnectionState.conectado,
      'is_paused': tripState == TripTrackingState.pausado,
      'id_viaje': idViaje,
    });
  }

  if (token == null || token.isEmpty) {
    dbg.error('BackgroundService: Sin token JWT. Deteniendo.', tag: 'BG');
    updateUI(
      statusText: 'Error: No autenticado',
      socketState: SocketConnectionState.error,
      tripState: TripTrackingState.error,
    );
    service.stopSelf();
    return;
  }

  // 1. Obtener viaje asignado existente (NO crea un viaje nuevo)
  if (idViaje == null || idViaje <= 0 || numeroRuta.isEmpty || placa.isEmpty) {
    dbg.info('Buscando viaje asignado existente...', tag: 'BG');
    final viajeAsignado = await AuthService.obtenerViajeAsignado(username);
    if (viajeAsignado != null) {
      idViaje = viajeAsignado['id_viaje'];
      numeroRuta = viajeAsignado['numero_ruta'] ?? numeroRuta;
      placa = viajeAsignado['placa'] ?? placa;
    } else {
      dbg.error(
        'BackgroundService: Sin viaje asignado por administración. Deteniendo.',
        tag: 'BG',
      );
      updateUI(
        statusText: 'Sin viaje asignado por administración',
        socketState: SocketConnectionState.desconectado,
        tripState: TripTrackingState.sinViaje,
      );
      service.stopSelf();
      return;
    }
  }

  // 2. Preparar ubicación inicial y validar servicio GPS
  bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
  if (!serviceEnabled) {
    dbg.error('Servicios de GPS deshabilitados en el dispositivo', tag: 'BG');
    updateUI(
      statusText: 'Servicios GPS apagados',
      socketState: SocketConnectionState.desconectado,
      tripState: TripTrackingState.error,
    );
    service.stopSelf();
    return;
  }

  LocationPermission permission = await Geolocator.checkPermission();
  if (permission == LocationPermission.denied) {
    permission = await Geolocator.requestPermission();
    if (permission == LocationPermission.denied) {
      dbg.error('Permiso de GPS denegado', tag: 'BG');
      updateUI(
        statusText: 'Permiso GPS denegado',
        socketState: SocketConnectionState.desconectado,
        tripState: TripTrackingState.error,
      );
      service.stopSelf();
      return;
    }
  }

  if (permission == LocationPermission.deniedForever) {
    dbg.error('Permiso de GPS denegado permanentemente', tag: 'BG');
    updateUI(
      statusText: 'Permiso GPS bloqueado',
      socketState: SocketConnectionState.desconectado,
      tripState: TripTrackingState.error,
    );
    service.stopSelf();
    return;
  }

  double initLat = 0.0;
  double initLng = 0.0;
  try {
    dbg.info('Obteniendo ubicación inicial...', tag: 'BG');
    final pos = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.high,
    ).timeout(const Duration(seconds: 12));
    initLat = pos.latitude;
    initLng = pos.longitude;
    dbg.success('Ubicación inicial: $initLat, $initLng', tag: 'BG');
  } catch (e) {
    final lastKnown = await Geolocator.getLastKnownPosition();
    if (lastKnown != null) {
      initLat = lastKnown.latitude;
      initLng = lastKnown.longitude;
    } else {
      dbg.error('No hay ubicación GPS disponible para iniciar', tag: 'BG');
      updateUI(
        statusText: 'GPS no disponible',
        socketState: SocketConnectionState.desconectado,
        tripState: TripTrackingState.error,
      );
      service.stopSelf();
      return;
    }
  }

  final socketService = SocketServiceV2.instance;

  void syncNotification() {
    if (service is AndroidServiceInstance) {
      service.isForegroundService().then((isFg) {
        if (!isFg) return;

        String title = 'Ruta $numeroRuta — App2Bus';
        String content = 'Viaje #$idViaje ($placa)';

        if (socketService.isTransmitting) {
          title = 'Ruta $numeroRuta — Transmitiendo';
          content = 'Viaje #$idViaje en curso | GPS activo';
        } else if (socketService.isPaused) {
          title = 'Ruta $numeroRuta — Transmisión Pausada';
          content = 'Viaje #$idViaje en pausa';
        } else if (socketService.isFinished) {
          title = 'Ruta $numeroRuta — Finalizado';
          content = 'Viaje #$idViaje cerrado';
        }

        notifications.show(
          888,
          title,
          content,
          const NotificationDetails(
            android: AndroidNotificationDetails(
              'app2bus_foreground',
              'App2Bus Foreground Service',
              ongoing: true,
            ),
          ),
        );
      });
    }
  }

  SocketConnectionState? ultimoSocketState;
  TripTrackingState? ultimoTripState;

  void onSocketServiceUpdated() {
    String statusDesc = switch (socketService.tripState) {
      TripTrackingState.sinViaje => 'Sin viaje asignado',
      TripTrackingState.listoParaIniciar => 'Listo para iniciar',
      TripTrackingState.iniciando => 'Iniciando transmisión...',
      TripTrackingState.transmitiendo => 'Transmitiendo viaje #$idViaje',
      TripTrackingState.pausando => 'Pausando transmisión...',
      TripTrackingState.pausado => 'Transmisión pausada (#$idViaje)',
      TripTrackingState.reanudando => 'Reanudando transmisión...',
      TripTrackingState.finalizando => 'Cerrando viaje...',
      TripTrackingState.finalizado => 'Viaje finalizado',
      TripTrackingState.error => socketService.ultimoError ?? 'Error en viaje',
    };

    updateUI(
      statusText: statusDesc,
      socketState: socketService.socketState,
      tripState: socketService.tripState,
      lat: socketService.ultimaLat,
      lng: socketService.ultimaLng,
    );

    // La notificación solo se reescribe cuando cambia el estado; la posición
    // sí puede refrescarse en cada lectura del GPS.
    if (ultimoSocketState != socketService.socketState ||
        ultimoTripState != socketService.tripState) {
      ultimoSocketState = socketService.socketState;
      ultimoTripState = socketService.tripState;
      syncNotification();
    }
  }

  socketService.addListener(onSocketServiceUpdated);

  // Escuchar comandos IPC desde la interfaz de usuario
  service.on('pauseTrip').listen((_) async {
    dbg.info('Comando IPC: Pausar transmisión', tag: 'BG');
    await socketService.pausarViaje();
  });

  service.on('resumeTrip').listen((_) async {
    dbg.info('Comando IPC: Reanudar transmisión', tag: 'BG');
    await socketService.reanudarViaje();
  });

  service.on('closeTrip').listen((_) async {
    dbg.info('Comando IPC: Cerrar viaje', tag: 'BG');
    final ok = await socketService.finalizarViaje();
    if (ok) {
      service.stopSelf();
    }
  });

  service.on('stopService').listen((_) async {
    dbg.info('Comando IPC: Detener servicio', tag: 'BG');
    if (socketService.hasTripActive) {
      await socketService.finalizarViaje();
    }
    socketService.removeListener(onSocketServiceUpdated);
    socketService.disconnect();
    service.stopSelf();
  });

  if (service is AndroidServiceInstance) {
    service
        .on('setAsForeground')
        .listen((_) => service.setAsForegroundService());
    service
        .on('setAsBackground')
        .listen((_) => service.setAsBackgroundService());
  }

  // 3. Conectar Socket.IO
  try {
    await socketService.connect(
      baseUrl: ApiConfig.baseUrl,
      token: token,
      numeroRuta: numeroRuta,
      placa: placa,
      idViaje: idViaje,
    );
  } catch (e) {
    dbg.error('Error al conectar Socket.IO: $e', tag: 'BG');
    updateUI(
      statusText: 'Error al conectar socket',
      socketState: SocketConnectionState.error,
      tripState: TripTrackingState.error,
    );
    service.stopSelf();
    return;
  }

  // 4. Esperar la autenticación real (`conexion:lista`) antes de encender el
  // viaje. En Render el handshake puede tardar decenas de segundos por el
  // cold start; antes se abandonaba a los 6 s y el viaje quedaba sin iniciar.
  final autenticado = await socketService.waitForAuthentication(
    timeout: const Duration(seconds: 75),
  );

  if (autenticado) {
    dbg.info(
      'Socket online. Activando viaje #$idViaje con viaje:start...',
      tag: 'BG',
    );
    final iniciado = await socketService.startViaje(lat: initLat, lng: initLng);
    if (!iniciado) {
      dbg.error('No se pudo activar el viaje #$idViaje', tag: 'BG');
    }
  } else {
    dbg.error(
      'Socket sin autenticar tras 75 s. No se pudo activar el viaje #$idViaje.',
      tag: 'BG',
    );
    updateUI(
      statusText: 'No se pudo autenticar el socket',
      socketState: SocketConnectionState.error,
      tripState: TripTrackingState.error,
    );
  }
}
