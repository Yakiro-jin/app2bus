import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:socket_io_client/socket_io_client.dart' as io;

/// Servicio para manejar la conexión de WebSockets usando Socket.IO.
class SocketService {
  io.Socket? _socket;

  // Para guardar el id del viaje asignado por el servidor
  String? currentViajeId;

  /// Inicializa la conexión del socket usando el token proporcionado
  Future<void> connect(String baseUrl, String token) async {
    final completer = Completer<void>();

    if (_socket != null && _socket!.connected) {
      return Future.value();
    }

    _socket = io.io(baseUrl, <String, dynamic>{
      'transports': ['websocket'],
      'autoConnect': false,
      'auth': {'token': token},
    });

    _socket!.connect();

    _socket!.onConnect((_) {
      debugPrint('SocketService: Conectado a $baseUrl');
      if (!completer.isCompleted) completer.complete();
    });

    _socket!.onConnectError((data) {
      debugPrint('SocketService: Error de conexión: $data');
      if (!completer.isCompleted) completer.completeError(data);
    });

    _socket!.onDisconnect((_) {
      debugPrint('SocketService: Desconectado');
    });

    _socket!.on('error:no_autorizado', (data) {
      debugPrint('SocketService: Error de autorización: $data');
    });

    return completer.future;
  }

  /// Emite 'viaje:start' y retorna una promesa (Future) con la respuesta (ack).
  Future<Map<String, dynamic>> startViaje(
    String idRuta,
    String idVehiculo,
    double lat,
    double lng, {
    int vel = 30,
  }) {
    final completer = Completer<Map<String, dynamic>>();

    if (_socket == null || !_socket!.connected) {
      debugPrint(
        'SocketService: El socket no está conectado aún, reintentará en el próximo tick del GPS.',
      );
      completer.complete({'ok': false, 'error': 'El socket no está conectado'});
      return completer.future;
    }

    // Solo los campos que acepta IniciarViajeWsDto
    final payload = {
      'id_ruta': idRuta,
      'id_vehiculo': idVehiculo,
      'lat': lat,
      'lng': lng,
    };

    debugPrint('SocketService: Emitiendo viaje:start con $payload');

    _socket!.emitWithAck(
      'viaje:start',
      payload,
      ack: (data) {
        debugPrint('SocketService: ACK de viaje:start -> $data');
        if (data != null && data is Map) {
          if (data['ok'] == true && data['id_viaje'] != null) {
            currentViajeId = data['id_viaje'].toString();
          }
          completer.complete(Map<String, dynamic>.from(data));
        } else {
          completer.complete({'ok': false, 'error': 'ACK inválido'});
        }
      },
    );

    return completer.future;
  }

  /// Emite 'viaje:ubicacion' para actualizar la posición en tiempo real.
  /// Solo lat/lng y campos opcionales — UbicacionWsDto NO tiene id_ruta ni id_vehiculo.
  void sendUbicacion(
    double lat,
    double lng, {
    double velocidad = 0,
    int rumbo = 0,
    double precision = 8,
  }) {
    if (_socket == null || !_socket!.connected) return;

    // Solo los campos que acepta UbicacionWsDto
    final payload = {
      'lat': lat,
      'lng': lng,
      'velocidad': velocidad,
      'rumbo': rumbo,
      'precision': precision,
      'ts': DateTime.now().millisecondsSinceEpoch,
    };

    _socket!.emitWithAck(
      'viaje:ubicacion',
      payload,
      ack: (data) {
        debugPrint('SocketService: ACK ubicacion -> $data');
      },
    );
  }

  /// Emite 'viaje:finalizar' enviando el id del viaje
  Future<Map<String, dynamic>> finalizarViaje() {
    final completer = Completer<Map<String, dynamic>>();

    if (_socket == null || !_socket!.connected) {
      completer.complete({'ok': false, 'error': 'El socket no está conectado'});
      return completer.future;
    }

    if (currentViajeId == null) {
      completer.complete({'ok': false, 'error': 'No hay viajeId activo'});
      return completer.future;
    }

    final payload = {
      'id_viaje': int.tryParse(currentViajeId!) ?? currentViajeId,
    };

    debugPrint('SocketService: Emitiendo viaje:finalizar con $payload');

    _socket!.emitWithAck(
      'viaje:finalizar',
      payload,
      ack: (data) {
        debugPrint('SocketService: ACK viaje:finalizar -> $data');
        if (data != null && data is Map) {
          completer.complete(Map<String, dynamic>.from(data));
        } else {
          completer.complete({'ok': false});
        }
      },
    );

    return completer.future;
  }

  /// Cierra la conexión y limpia el viaje activo
  void disconnect() {
    if (_socket != null) {
      _socket!.disconnect();
      _socket = null;
    }
    currentViajeId = null;
  }
}
