import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';

/// Servicio encargado de la autenticación del usuario y la gestión del viaje asignado.
/// Nota: El viaje es creado y asignado externamente por la administración; la app
/// del conductor solo consulta y gestiona el viaje asignado existente.
class AuthService {
  static const String _tokenKey = 'jwt_token';
  static const String _usernameKey = 'username';
  static const String _rutaKey = 'numero_ruta';
  static const String _placaKey = 'placa';
  static const String _viajeAsignadoKey = 'id_viaje_asignado';

  /// Realiza el login contra el backend (POST /auth/login).
  static Future<Map<String, dynamic>> login(
    String username,
    String password, {
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();
    final url = '${ApiConfig.baseUrl.replaceAll(RegExp(r'/$'), '')}/auth/login';
    final uri = Uri.parse(url);

    final bodyData = {'username': username, 'password': password};

    try {
      final resp = await httpClient
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: json.encode(bodyData),
          )
          .timeout(ApiConfig.requestTimeout);

      if (resp.statusCode == 200 || resp.statusCode == 201) {
        final data = json.decode(resp.body);
        final token = data['control']?['token'];
        final user = data['control']?['user'];

        if (token != null && token is String && token.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_tokenKey, token);
          await prefs.setString(_usernameKey, user ?? username);

          return {
            'success': true,
            'message': data['message'] ?? 'Login exitoso',
            'token': token,
            'user': user ?? username,
          };
        } else {
          return {
            'success': false,
            'message':
                'No se recibió el token de autenticación en la respuesta',
          };
        }
      } else {
        String errorMsg = 'Error en el inicio de sesión';
        try {
          final data = json.decode(resp.body);
          errorMsg = data['message'] ?? errorMsg;
        } catch (_) {}

        return {'success': false, 'message': errorMsg};
      }
    } on TimeoutException {
      debugPrint('AuthService: Timeout esperando al servidor (cold start)');
      return {
        'success': false,
        'message':
            'El servidor tardó demasiado en despertar. Intenta de nuevo en unos segundos.',
      };
    } catch (e) {
      debugPrint('AuthService: Error en login: $e');
      return {
        'success': false,
        'message': 'Error de conexión: no se pudo contactar al servidor',
      };
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }

  /// Despierta el backend de Render con una petición ligera.
  ///
  /// Render duerme los servicios gratuitos tras un periodo de inactividad.
  /// Se lanza al abrir la app sin `await`, para que el servidor vaya
  /// arrancando mientras el usuario escribe sus credenciales. La respuesta
  /// (200 o 404) es indiferente: lo que despierta al servicio es el tráfico.
  static Future<void> warmUp() async {
    try {
      final uri = Uri.parse(ApiConfig.baseUrl);
      await http.get(uri).timeout(ApiConfig.requestTimeout);
      debugPrint('AuthService: Backend despierto');
    } catch (e) {
      debugPrint('AuthService: Warm-up sin respuesta ($e)');
    }
  }

  /// Devuelve el token JWT almacenado.
  static Future<String?> getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_tokenKey);
  }

  /// Devuelve el username almacenado.
  static Future<String?> getUsername() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_usernameKey);
  }

  /// Verifica si hay una sesión activa.
  static Future<bool> isLoggedIn() async {
    final token = await getToken();
    return token != null && token.isNotEmpty;
  }

  /// Cierra la sesión y limpia datos de credenciales y viaje.
  static Future<void> logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    await prefs.remove(_usernameKey);
    await prefs.remove(_rutaKey);
    await prefs.remove(_placaKey);
    await prefs.remove(_viajeAsignadoKey);
  }

  /// Limpia los datos locales del viaje asignado al finalizarlo.
  static Future<void> limpiarViajeAsignado() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_viajeAsignadoKey);
    await prefs.remove(_rutaKey);
    await prefs.remove(_placaKey);
  }

  /// Decodifica el payload del JWT sin verificar la firma (solo lectura UI).
  static Map<String, dynamic> decodeJwtPayload(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 3) return {};
      final normalized = base64Url.normalize(parts[1]);
      final decoded = utf8.decode(base64Url.decode(normalized));
      return json.decode(decoded) as Map<String, dynamic>;
    } catch (_) {
      return {};
    }
  }

  /// Extrae el user_id del JWT almacenado.
  static Future<int?> getUserIdFromToken() async {
    final token = await getToken();
    if (token == null || token.isEmpty) return null;
    final payload = decodeJwtPayload(token);
    final userId = payload['user_id'];
    if (userId is int) return userId;
    if (userId is num) return userId.toInt();
    if (userId is String) return int.tryParse(userId);
    return null;
  }

  // ── Obtener Viaje Asignado ───────────────────────────────────────────────

  /// Consulta el viaje asignado abierto (fecha_final == null) para el conductor.
  /// No crea viajes nuevos; recupera el viaje asignado desde la administración:
  ///   1. GET /viajes/Obtener-viaje-activo/:username
  ///   2. GET /viajes/Tracking/Viajes-activos (filtrando por username o placa)
  ///   3. GET /viajes/Obtener-Viaje (fallback iterativo)
  ///
  /// Retorna un mapa con id_viaje, numero_ruta, placa y detalle, o null si no hay viaje asignado.
  static Future<Map<String, dynamic>?> obtenerViajeAsignado(
    String username, {
    String? placa,
    http.Client? client,
  }) async {
    final token = await getToken();
    final baseUrl = ApiConfig.baseUrl.replaceAll(RegExp(r'/$'), '');
    final headers = {
      'Content-Type': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };

    final httpClient = client ?? http.Client();

    // Presupuesto total para toda la búsqueda. Sin esto, la suma de los
    // timeouts de los tres intentos podría dejar al usuario esperando varios
    // minutos si Render está despertando o el servidor no responde.
    final deadline = DateTime.now().add(ApiConfig.requestTimeout);
    Duration timeLeft() {
      final remaining = deadline.difference(DateTime.now());
      return remaining.isNegative ? Duration.zero : remaining;
    }

    try {
      // 1. Endpoint directo por username
      if (timeLeft() <= Duration.zero) return null;
      final directUri = Uri.parse(
        '$baseUrl/viajes/Obtener-viaje-activo/$username',
      );
      try {
        final directResp = await httpClient
            .get(directUri, headers: headers)
            .timeout(timeLeft());

        if (directResp.statusCode == 200) {
          final dynamic body = json.decode(directResp.body);
          final dynamic item = (body is Map && body.containsKey('control'))
              ? body['control']
              : body;

          if (item is Map &&
              item['id_viaje'] != null &&
              item['fecha_final'] == null) {
            final idViaje = (item['id_viaje'] as num).toInt();
            final rutaMap = item['ruta'];
            final vehiculoMap = item['vehiculo'];
            final numeroRuta = rutaMap is Map
                ? rutaMap['numero_ruta']?.toString() ?? ''
                : (item['numero_ruta']?.toString() ?? '');
            final vPlaca = vehiculoMap is Map
                ? vehiculoMap['placa']?.toString() ?? ''
                : (item['placa']?.toString() ?? placa ?? '');

            final prefs = await SharedPreferences.getInstance();
            if (numeroRuta.isNotEmpty) {
              await prefs.setString(_rutaKey, numeroRuta);
            }
            if (vPlaca.isNotEmpty) {
              await prefs.setString(_placaKey, vPlaca);
            }
            await prefs.setInt(_viajeAsignadoKey, idViaje);

            debugPrint(
              'AuthService: Viaje asignado encontrado por endpoint directo id=$idViaje',
            );
            return {
              'id_viaje': idViaje,
              'numero_ruta': numeroRuta,
              'placa': vPlaca,
              'detalle': item,
            };
          }
        }
      } catch (e) {
        debugPrint('AuthService: Consulta /Obtener-viaje-activo/$username: $e');
      }

      // 2. Endpoint de viajes activos en tracking
      if (timeLeft() <= Duration.zero) return null;
      final activeUri = Uri.parse('$baseUrl/viajes/Tracking/Viajes-activos');
      try {
        final activeResp = await httpClient
            .get(activeUri, headers: headers)
            .timeout(timeLeft());

        if (activeResp.statusCode == 200) {
          final dynamic body = json.decode(activeResp.body);
          final List<dynamic> activos =
              (body is Map && body.containsKey('control'))
              ? (body['control'] as List<dynamic>? ?? [])
              : (body is List ? body : []);

          for (final item in activos) {
            if (item is! Map) continue;
            final userMap = item['usuario'];
            final vehiculoMap = item['vehiculo'];
            final rutaMap = item['ruta'];

            final String? itemUser = userMap is Map
                ? userMap['username']?.toString()
                : null;
            final String? itemPlaca = vehiculoMap is Map
                ? vehiculoMap['placa']?.toString()
                : null;

            final bool userMatches =
                itemUser != null &&
                itemUser.toLowerCase() == username.toLowerCase();
            final bool placaMatches =
                placa != null &&
                placa.isNotEmpty &&
                itemPlaca != null &&
                itemPlaca.toLowerCase() == placa.toLowerCase();

            if (userMatches || placaMatches) {
              final idViajeRaw = item['id_viaje'];
              final int? idViaje = idViajeRaw is int
                  ? idViajeRaw
                  : int.tryParse(idViajeRaw?.toString() ?? '');

              if (idViaje != null && idViaje > 0) {
                final numeroRuta = rutaMap is Map
                    ? rutaMap['numero_ruta']?.toString() ?? ''
                    : '';
                final vPlaca = itemPlaca ?? placa ?? '';

                final prefs = await SharedPreferences.getInstance();
                if (numeroRuta.isNotEmpty) {
                  await prefs.setString(_rutaKey, numeroRuta);
                }
                if (vPlaca.isNotEmpty) {
                  await prefs.setString(_placaKey, vPlaca);
                }
                await prefs.setInt(_viajeAsignadoKey, idViaje);

                debugPrint(
                  'AuthService: Viaje asignado encontrado en Viajes-activos id=$idViaje',
                );
                return {
                  'id_viaje': idViaje,
                  'numero_ruta': numeroRuta,
                  'placa': vPlaca,
                  'detalle': item,
                };
              }
            }
          }
        }
      } catch (e) {
        debugPrint('AuthService: Consulta /Tracking/Viajes-activos: $e');
      }

      // 3. Fallback: /viajes/Obtener-Viaje iterando detalles
      if (timeLeft() <= Duration.zero) return null;
      final listUri = Uri.parse('$baseUrl/viajes/Obtener-Viaje');
      final listResp = await httpClient
          .get(listUri, headers: headers)
          .timeout(timeLeft());

      if (listResp.statusCode != 200) {
        return null;
      }

      final dynamic listBody = json.decode(listResp.body);
      final List<dynamic> viajesList =
          (listBody is Map && listBody.containsKey('control'))
          ? (listBody['control'] as List<dynamic>? ?? [])
          : (listBody is List ? listBody : []);

      for (final v in viajesList) {
        if (v is! Map) continue;
        final idViaje = v['id_viaje'];
        if (idViaje == null) continue;
        if (v['fecha_final'] != null) continue;

        if (timeLeft() <= Duration.zero) break;
        try {
          final detailUri = Uri.parse(
            '$baseUrl/viajes/Obtener-viaje-Id/$idViaje',
          );
          final detailResp = await httpClient
              .get(detailUri, headers: headers)
              .timeout(timeLeft());

          if (detailResp.statusCode == 200) {
            final dynamic detailBody = json.decode(detailResp.body);
            final Map<String, dynamic> detail =
                (detailBody is Map && detailBody.containsKey('control'))
                ? Map<String, dynamic>.from(detailBody['control'] as Map)
                : Map<String, dynamic>.from(detailBody as Map);

            if (detail['fecha_final'] != null) continue;

            final usuario = detail['usuario'];
            final String? viajeUsername = usuario is Map
                ? usuario['username']?.toString()
                : null;
            final vehiculo = detail['vehiculo'];
            final String? viajePlaca = vehiculo is Map
                ? vehiculo['placa']?.toString()
                : null;

            final bool userMatches =
                viajeUsername != null &&
                viajeUsername.toLowerCase() == username.toLowerCase();
            final bool placaMatches =
                placa != null &&
                placa.isNotEmpty &&
                viajePlaca != null &&
                viajePlaca.toLowerCase() == placa.toLowerCase();

            if (userMatches || placaMatches) {
              final String numeroRuta =
                  detail['ruta']?['numero_ruta']?.toString() ?? '';
              final String resolvedPlaca = viajePlaca ?? placa ?? '';
              final int parsedId = int.tryParse(idViaje.toString()) ?? 0;

              final prefs = await SharedPreferences.getInstance();
              if (numeroRuta.isNotEmpty) {
                await prefs.setString(_rutaKey, numeroRuta);
              }
              if (resolvedPlaca.isNotEmpty) {
                await prefs.setString(_placaKey, resolvedPlaca);
              }
              await prefs.setInt(_viajeAsignadoKey, parsedId);

              debugPrint(
                'AuthService: Viaje asignado encontrado por Obtener-Viaje id=$parsedId',
              );
              return {
                'id_viaje': parsedId,
                'numero_ruta': numeroRuta,
                'placa': resolvedPlaca,
                'detalle': detail,
              };
            }
          }
        } catch (_) {}
      }

      debugPrint(
        'AuthService: No se encontró ningún viaje asignado abierto para "$username"',
      );
      return null;
    } catch (e) {
      debugPrint('AuthService: Error al consultar viaje asignado: $e');
      return null;
    } finally {
      if (client == null) {
        httpClient.close();
      }
    }
  }

  // Alias retrocompatible
  static Future<Map<String, dynamic>?> reconciliarViajeAbierto({
    required String username,
    String? placa,
    http.Client? client,
  }) => obtenerViajeAsignado(username, placa: placa, client: client);
}
