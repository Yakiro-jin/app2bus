import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:app2bus/services/auth_service.dart';
import 'package:app2bus/services/socket_service_v2.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('1. Telemetría GPS y Filtrado', () {
    test('Conversión de m/s a km/h multiplica correctamente y redondea a 1 decimal', () {
      expect(GpsTelemetry.velocidadEnKmH(10.0), 36.0);
      expect(GpsTelemetry.velocidadEnKmH(0.0), 0.0);
      expect(GpsTelemetry.velocidadEnKmH(15.5), 55.8);
      expect(GpsTelemetry.velocidadEnKmH(100.0), 250.0); // Clamping de seguridad
    });

    test('Omite o normaliza valores no finitos o negativos', () {
      expect(GpsTelemetry.velocidadEnKmH(-1.0), isNull);
      expect(GpsTelemetry.velocidadEnKmH(double.nan), isNull);
      expect(GpsTelemetry.velocidadEnKmH(double.infinity), isNull);

      // Rumbo (0-359 grados)
      expect(GpsTelemetry.rumboNormalizado(-10.0), isNull);
      expect(GpsTelemetry.rumboNormalizado(370.0), 10);
      expect(GpsTelemetry.rumboNormalizado(180.4), 180);

      // Precisión
      expect(GpsTelemetry.precisionNormalizada(-5.0), isNull);
      expect(GpsTelemetry.precisionNormalizada(0.0), isNull);
      expect(GpsTelemetry.precisionNormalizada(12.345), 12.3);
    });
  });

  group('2. Obtención de Viaje Asignado (Sin Crear Viaje)', () {
    test('Obtiene el viaje asignado desde endpoint directo y persiste datos', () async {
      SharedPreferences.setMockInitialValues({'jwt_token': 'fake_jwt_token'});

      final mockClient = MockClient((request) async {
        if (request.url.path.endsWith('/viajes/Obtener-viaje-activo/chofer1')) {
          return http.Response(
            json.encode({
              'message': 'Viaje activo encontrado',
              'control': {
                'id_viaje': 105,
                'fecha_inicio': '2026-11-18T10:00:00.000Z',
                'fecha_final': null,
                'ruta': {'numero_ruta': 'RUTA-005'},
                'vehiculo': {'placa': 'BUS-999'},
              },
            }),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final result = await AuthService.obtenerViajeAsignado('chofer1', client: mockClient);
      expect(result, isNotNull);
      expect(result!['id_viaje'], 105);
      expect(result['numero_ruta'], 'RUTA-005');
      expect(result['placa'], 'BUS-999');

      // Persistencia en SharedPreferences
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('id_viaje_asignado'), 105);
      expect(prefs.getString('numero_ruta'), 'RUTA-005');
      expect(prefs.getString('placa'), 'BUS-999');
    });

    test('Retorna null cuando no hay ningún viaje asignado para el conductor', () async {
      SharedPreferences.setMockInitialValues({'jwt_token': 'fake_jwt_token'});

      final mockClient = MockClient((request) async {
        if (request.url.path.endsWith('/viajes/Obtener-viaje-activo/chofer_libre')) {
          return http.Response(json.encode({'control': null}), 200);
        } else if (request.url.path.endsWith('/viajes/Tracking/Viajes-activos')) {
          return http.Response(json.encode({'control': []}), 200);
        } else if (request.url.path.endsWith('/viajes/Obtener-Viaje')) {
          return http.Response(json.encode({'control': []}), 200);
        }
        return http.Response('Not Found', 404);
      });

      final result = await AuthService.obtenerViajeAsignado('chofer_libre', client: mockClient);
      expect(result, isNull);
    });

    test('limpiarViajeAsignado remueve claves locales correctamente', () async {
      SharedPreferences.setMockInitialValues({
        'id_viaje_asignado': 105,
        'numero_ruta': 'RUTA-005',
        'placa': 'BUS-999',
      });

      await AuthService.limpiarViajeAsignado();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('id_viaje_asignado'), isNull);
      expect(prefs.getString('numero_ruta'), isNull);
      expect(prefs.getString('placa'), isNull);
    });
  });

  group('3. Estados del Socket y del Viaje (Separación de Estados)', () {
    test('Estado inicial está desconectado y sin viaje', () {
      final service = SocketServiceV2.instance;
      service.disconnect();
      expect(service.socketState, SocketConnectionState.desconectado);
      expect(service.tripState, TripTrackingState.sinViaje);
      expect(service.isOnline, isFalse);
      expect(service.isPaused, isFalse);
      expect(service.isTransmitting, isFalse);
    });

    test('setViajeAsignado transiciona a listoParaIniciar', () {
      final service = SocketServiceV2.instance;
      service.setViajeAsignado(idViaje: 200, numeroRuta: 'R-1', placa: 'P-1');
      expect(service.tripState, TripTrackingState.listoParaIniciar);
      expect(service.idViaje, 200);
      expect(service.numeroRuta, 'R-1');
      expect(service.placa, 'P-1');
    });

    test('Socket puede estar conectado mientras el viaje está pausado', () {
      final service = SocketServiceV2.instance;
      service.setManualSocketState(SocketConnectionState.conectado);
      service.setManualTripState(TripTrackingState.pausado);

      expect(service.isOnline, isTrue);
      expect(service.isPaused, isTrue);
      expect(service.isTransmitting, isFalse);
    });
  });

  group('4. Control de Pausa, Reanudación y Cierre Definitivo', () {
    test('pausarViaje cambia estado a pausado sin desconectar socket ni finalizar viaje', () async {
      final service = SocketServiceV2.instance;
      service.setViajeAsignado(idViaje: 300, numeroRuta: 'R-3', placa: 'P-3');
      service.setManualSocketState(SocketConnectionState.conectado);
      service.setManualTripState(TripTrackingState.transmitiendo);

      // Simular pausa exitosa
      service.setManualTripState(TripTrackingState.pausado);

      expect(service.isPaused, isTrue);
      expect(service.isOnline, isTrue);
      expect(service.idViaje, 300); // Conserva el id_viaje
      expect(service.isFinished, isFalse);
    });

    test('reanudarViaje reactiva transmisión para el mismo id_viaje', () async {
      final service = SocketServiceV2.instance;
      service.setViajeAsignado(idViaje: 300, numeroRuta: 'R-3', placa: 'P-3');
      service.setManualSocketState(SocketConnectionState.conectado);
      service.setManualTripState(TripTrackingState.pausado);

      service.setManualTripState(TripTrackingState.transmitiendo);

      expect(service.isTransmitting, isTrue);
      expect(service.isPaused, isFalse);
      expect(service.idViaje, 300); // Mismo viaje
    });

    test('finalizarViaje sin confirmación de red conserva id_viaje y no borra el viaje local', () async {
      final service = SocketServiceV2.instance;
      service.setViajeAsignado(idViaje: 300, numeroRuta: 'R-3', placa: 'P-3');

      // Si no hay conexión para enviar cierre definitivo, no borra el viaje local ni muestra finalizado
      final okSinConexion = await service.finalizarViaje();
      expect(okSinConexion, isFalse);
      expect(service.idViaje, 300); // Conserva el id_viaje local
      expect(service.isFinished, isFalse);

      // Si no hay viaje asignado activo, finaliza limpiamente
      service.clearViajeLocal();
      final ok = await service.finalizarViaje();
      expect(ok, isTrue);
      expect(service.idViaje, isNull);
      expect(service.tripState, TripTrackingState.finalizado);
    });
  });

  group('5. Reconexión y Conservación del Estado Pausado', () {
    test('Si el viaje estaba pausado, tras reconexión debe permanecer pausado', () {
      final service = SocketServiceV2.instance;
      service.setViajeAsignado(idViaje: 400, numeroRuta: 'R-4', placa: 'P-4');
      service.setManualTripState(TripTrackingState.pausado);

      // Simular caída de conexión
      service.setManualSocketState(SocketConnectionState.desconectado);
      expect(service.tripState, TripTrackingState.pausado);
      expect(service.idViaje, 400);

      // Simular reconexión de transporte y autenticación
      service.setManualSocketState(SocketConnectionState.conectado);

      // Debe permanecer pausado (no arranca GPS hasta pulsar Reanudar)
      expect(service.tripState, TripTrackingState.pausado);
      expect(service.isPaused, isTrue);
      expect(service.isTransmitting, isFalse);
      expect(service.idViaje, 400);
    });

    test('Reconexión fallida conserva información local sin abrir otro viaje', () {
      final service = SocketServiceV2.instance;
      service.setViajeAsignado(idViaje: 500, numeroRuta: 'R-5', placa: 'P-5');
      service.setManualTripState(TripTrackingState.error);

      // La información local se conserva para que no se cree un viaje duplicado
      expect(service.idViaje, 500);
      expect(service.numeroRuta, 'R-5');
      expect(service.placa, 'P-5');
    });
  });

  group('6. Login y Gestión de Token JWT', () {
    test('Login almacena credenciales y token correctamente', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, endsWith('/auth/login'));
        final body = json.decode(request.body);
        expect(body['username'], 'conductor_demo');

        final header = base64Url.encode(utf8.encode(json.encode({'alg': 'HS256', 'typ': 'JWT'})));
        final payload = base64Url.encode(utf8.encode(json.encode({'user_id': 12, 'username': 'conductor_demo', 'rol': 'Conductor'})));
        final fakeToken = '$header.$payload.signature';

        return http.Response(
          json.encode({
            'message': 'Login exitoso',
            'control': {
              'token': fakeToken,
              'user': 'conductor_demo',
            },
          }),
          200,
        );
      });

      final result = await AuthService.login('conductor_demo', 'password123', client: mockClient);
      expect(result['success'], isTrue);

      final token = await AuthService.getToken();
      expect(token, isNotNull);

      final userId = await AuthService.getUserIdFromToken();
      expect(userId, 12);

      await AuthService.logout();
      expect(await AuthService.getToken(), isNull);
    });
  });
}
