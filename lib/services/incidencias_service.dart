import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';
import '../models/incidencia.dart';
import 'auth_service.dart';

/// Error controlado del módulo de incidencias.
class IncidenciasException implements Exception {
  final String mensaje;

  IncidenciasException(this.mensaje);

  @override
  String toString() => mensaje;
}

/// Cliente REST del chat de incidencias.
///
/// El backend solo guarda `descripcion` y `estado`, así que el autor y la hora
/// viajan dentro de `descripcion` con el formato definido en [IncidenciaCodec].
class IncidenciasService {
  const IncidenciasService._();

  static const String _propiasKey = 'incidencias_propias_ids';
  static final Random _random = Random.secure();

  static String get _baseUrl => ApiConfig.baseUrl.replaceAll(RegExp(r'/$'), '');

  static Future<Map<String, String>> _headers() async {
    final token = await AuthService.getToken();
    return {
      'Content-Type': 'application/json; charset=utf-8',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  /// IDs en el rango alto para no chocar con la secuencia automática de la BD.
  static int _nuevoId() => 1000000000 + _random.nextInt(1000000000);

  // ── CRUD ─────────────────────────────────────────────────────────────────

  /// Devuelve todas las incidencias ordenadas de la más antigua a la más nueva.
  static Future<List<Incidencia>> listar({http.Client? client}) async {
    final httpClient = client ?? http.Client();
    try {
      final resp = await httpClient
          .get(
            Uri.parse('$_baseUrl/incidencias/Obtener-Incidencias'),
            headers: await _headers(),
          )
          .timeout(ApiConfig.requestTimeout);

      if (resp.statusCode == 200) {
        final dynamic body = json.decode(utf8.decode(resp.bodyBytes));
        final dynamic control = body is Map ? body['control'] : body;
        final List<dynamic> lista = control is List ? control : <dynamic>[];

        final incidencias = lista
            .whereType<Map>()
            .map((m) => Incidencia.fromApi(Map<String, dynamic>.from(m)))
            .where((i) => i.id > 0)
            .toList();

        incidencias.sort((a, b) => a.orden.compareTo(b.orden));
        return incidencias;
      }

      throw IncidenciasException(_errorDe(resp));
    } on TimeoutException {
      throw IncidenciasException(
        'El servidor tardó demasiado en responder. Intenta de nuevo.',
      );
    } on IncidenciasException {
      rethrow;
    } catch (_) {
      throw IncidenciasException(
        'No se pudo conectar con el servidor. Revisa tu conexión.',
      );
    } finally {
      if (client == null) httpClient.close();
    }
  }

  /// Publica un mensaje nuevo. Reintenta ante cold start o fallos de red.
  static Future<Incidencia> crear({
    required String autor,
    required String mensaje,
    required String categoria,
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();

    final descripcion = IncidenciaCodec.codificarMensaje(
      autor: autor,
      mensaje: mensaje,
      fecha: DateTime.now(),
    );
    final estado = IncidenciaCodec.codificarCategoria(categoria);

    try {
      String? ultimoError;

      for (var intento = 1; intento <= 3; intento++) {
        final id = _nuevoId();
        final timeout = intento == 1
            ? ApiConfig.requestTimeout
            : const Duration(seconds: 20);

        try {
          final resp = await httpClient
              .post(
                Uri.parse('$_baseUrl/incidencias/Crear-Incidencias'),
                headers: await _headers(),
                body: json.encode({
                  'id_incidencias': id,
                  'descripcion': descripcion,
                  'estado': estado,
                }),
              )
              .timeout(timeout);

          if (resp.statusCode == 201 || resp.statusCode == 200) {
            final dynamic body = json.decode(utf8.decode(resp.bodyBytes));
            final dynamic control = body is Map ? body['control'] : body;

            final creada = control is Map
                ? Incidencia.fromApi(Map<String, dynamic>.from(control))
                : Incidencia(
                    id: id,
                    mensaje: mensaje.trim(),
                    autor: autor,
                    fecha: DateTime.now(),
                    categoria: categoria,
                    estructurado: true,
                  );

            if (creada.id > 0) {
              await marcarPropia(creada.id);
            }
            return creada;
          }

          ultimoError = _errorDe(resp);

          // Errores de validación o permisos no se arreglan reintentando.
          if (resp.statusCode == 400 ||
              resp.statusCode == 401 ||
              resp.statusCode == 403 ||
              resp.statusCode == 404) {
            break;
          }
        } on TimeoutException {
          ultimoError =
              'El servidor tardó demasiado en responder. Intenta de nuevo.';
        } catch (_) {
          ultimoError =
              'No se pudo conectar con el servidor. Revisa tu conexión.';
        }

        if (intento < 3) {
          await Future.delayed(Duration(milliseconds: 600 * intento));
        }
      }

      throw IncidenciasException(
        ultimoError ?? 'No se pudo crear la incidencia.',
      );
    } finally {
      if (client == null) httpClient.close();
    }
  }

  /// Actualiza el texto y la categoría de una incidencia existente.
  static Future<void> actualizar({
    required Incidencia incidencia,
    required String mensaje,
    required String categoria,
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();
    final descripcion = IncidenciaCodec.codificarMensaje(
      autor: incidencia.autor,
      mensaje: mensaje,
      fecha: incidencia.fecha ?? DateTime.now(),
    );
    final estado = IncidenciaCodec.codificarCategoria(categoria);

    try {
      final resp = await httpClient
          .patch(
            Uri.parse(
              '$_baseUrl/incidencias/Actualizar-Incidencia/${incidencia.id}',
            ),
            headers: await _headers(),
            body: json.encode({'descripcion': descripcion, 'estado': estado}),
          )
          .timeout(ApiConfig.requestTimeout);

      if (resp.statusCode != 200) {
        throw IncidenciasException(_errorDe(resp));
      }
    } on TimeoutException {
      throw IncidenciasException(
        'El servidor tardó demasiado en responder. Intenta de nuevo.',
      );
    } on IncidenciasException {
      rethrow;
    } catch (_) {
      throw IncidenciasException(
        'No se pudo actualizar la incidencia. Revisa tu conexión.',
      );
    } finally {
      if (client == null) httpClient.close();
    }
  }

  /// Elimina una incidencia por su identificador.
  static Future<void> eliminar(int id, {http.Client? client}) async {
    final httpClient = client ?? http.Client();
    try {
      final resp = await httpClient
          .delete(
            Uri.parse('$_baseUrl/incidencias/Eliminar-Incidencias/$id'),
            headers: await _headers(),
          )
          .timeout(ApiConfig.requestTimeout);

      if (resp.statusCode != 200) {
        throw IncidenciasException(_errorDe(resp));
      }
    } on TimeoutException {
      throw IncidenciasException(
        'El servidor tardó demasiado en responder. Intenta de nuevo.',
      );
    } on IncidenciasException {
      rethrow;
    } catch (_) {
      throw IncidenciasException(
        'No se pudo eliminar la incidencia. Revisa tu conexión.',
      );
    } finally {
      if (client == null) httpClient.close();
    }
  }

  // ── MENSAJES PROPIOS (registro local) ────────────────────────────────────

  /// IDs de los mensajes creados desde este dispositivo.
  static Future<Set<int>> obtenerPropias() async {
    final prefs = await SharedPreferences.getInstance();
    final ids = prefs.getStringList(_propiasKey) ?? const <String>[];
    return ids.map(int.tryParse).whereType<int>().toSet();
  }

  static Future<void> marcarPropia(int id) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = (prefs.getStringList(_propiasKey) ?? <String>[]).toSet();
    ids.add(id.toString());
    await prefs.setStringList(_propiasKey, ids.toList());
  }

  static Future<void> desmarcarPropia(int id) async {
    final prefs = await SharedPreferences.getInstance();
    final ids = (prefs.getStringList(_propiasKey) ?? <String>[]).toSet();
    ids.remove(id.toString());
    await prefs.setStringList(_propiasKey, ids.toList());
  }

  // ── UTILIDADES ───────────────────────────────────────────────────────────

  static String _errorDe(http.Response resp) {
    try {
      final dynamic body = json.decode(utf8.decode(resp.bodyBytes));
      if (body is Map) {
        final dynamic mensaje = body['message'];
        if (mensaje is List) {
          return mensaje.join(' ');
        }
        if (mensaje != null && mensaje.toString().trim().isNotEmpty) {
          return mensaje.toString();
        }
      }
    } catch (_) {
      // La respuesta no era JSON.
    }

    switch (resp.statusCode) {
      case 401:
        return 'Tu sesión expiró. Inicia sesión de nuevo.';
      case 403:
        return 'No tienes permiso para gestionar incidencias.';
      case 404:
        return 'La incidencia ya no existe.';
      default:
        return 'Error del servidor (${resp.statusCode}).';
    }
  }
}
