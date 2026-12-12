import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:app2bus/models/incidencia.dart';
import 'package:app2bus/services/incidencias_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Codec de incidencias', () {
    test('Mensaje corto se rellena al minimo exigido por el DTO', () {
      final codificado = IncidenciaCodec.codificarMensaje(
        autor: 'ana',
        mensaje: 'Hola',
        fecha: DateTime.fromMillisecondsSinceEpoch(1730000000000),
      );

      expect(codificado.length, greaterThanOrEqualTo(50));
      expect(codificado.length, lessThanOrEqualTo(500));

      final contenido = IncidenciaCodec.decodificar(codificado);
      expect(contenido.estructurado, isTrue);
      expect(contenido.mensaje, 'Hola');
      expect(contenido.autor, 'ana');
      expect(contenido.fecha?.millisecondsSinceEpoch, 1730000000000);
    });

    test('Mensaje largo se recorta sin superar el maximo', () {
      final codificado = IncidenciaCodec.codificarMensaje(
        autor: 'conductor_largo',
        mensaje: 'x' * 1000,
        fecha: DateTime.now(),
      );

      expect(codificado.length, lessThanOrEqualTo(500));
      expect(
        IncidenciaCodec.decodificar(codificado).mensaje.length,
        lessThan(1000),
      );
    });

    test('Categoria se rellena y se recorta al leerla', () {
      final estado = IncidenciaCodec.codificarCategoria('Trafico');
      expect(estado.length, 50);
      expect(IncidenciaCodec.decodificarCategoria(estado), 'Trafico');

      expect(IncidenciaCodec.decodificarCategoria('abierta'), 'General');
    });

    test('Texto plano sin metadata se muestra como externo', () {
      final contenido = IncidenciaCodec.decodificar(
        '  Averia en la ruta 5 a la altura del semaforo  ',
      );

      expect(contenido.estructurado, isFalse);
      expect(contenido.mensaje, 'Averia en la ruta 5 a la altura del semaforo');
      expect(contenido.autor, 'Conductor');
      expect(contenido.fecha, isNull);
    });
  });

  group('Servicio de incidencias', () {
    test('Lista, decodifica y ordena por fecha', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(
          request.url.toString(),
          'https://indriver.onrender.com/incidencias/Obtener-Incidencias',
        );
        return http.Response(
          jsonEncode({
            'message': 'ok',
            'control': [
              {
                'incidencias_id': 2,
                'descripcion': IncidenciaCodec.codificarMensaje(
                  autor: 'luis',
                  mensaje: 'Segundo',
                  fecha: DateTime.fromMillisecondsSinceEpoch(1730000100000),
                ),
                'estado': IncidenciaCodec.codificarCategoria('Trafico'),
              },
              {
                'incidencias_id': 1,
                'descripcion': IncidenciaCodec.codificarMensaje(
                  autor: 'ana',
                  mensaje: 'Primero',
                  fecha: DateTime.fromMillisecondsSinceEpoch(1730000000000),
                ),
                'estado': IncidenciaCodec.codificarCategoria('General'),
              },
            ],
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });

      final lista = await IncidenciasService.listar(client: client);

      expect(lista.map((i) => i.mensaje).toList(), ['Primero', 'Segundo']);
      expect(lista.first.categoria, 'General');
      expect(lista.last.autor, 'luis');
    });

    test(
      'Crea un mensaje con los limites del backend y lo marca como propio',
      () async {
        late Map<String, dynamic> cuerpo;

        final client = MockClient((request) async {
          expect(request.method, 'POST');
          expect(
            request.url.toString(),
            'https://indriver.onrender.com/incidencias/Crear-Incidencias',
          );
          cuerpo = jsonDecode(request.body) as Map<String, dynamic>;

          return http.Response(
            jsonEncode({
              'message': 'creada',
              'control': {
                'incidencias_id': cuerpo['id_incidencias'],
                'descripcion': cuerpo['descripcion'],
                'estado': cuerpo['estado'],
              },
            }),
            201,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        });

        final creada = await IncidenciasService.crear(
          autor: 'ana',
          mensaje: 'Retraso en la ruta',
          categoria: 'Trafico',
          client: client,
        );

        expect(cuerpo.keys.toSet(), {
          'id_incidencias',
          'descripcion',
          'estado',
        });
        expect(
          (cuerpo['descripcion'] as String).length,
          inInclusiveRange(50, 500),
        );
        expect((cuerpo['estado'] as String).length, 50);

        expect(creada.mensaje, 'Retraso en la ruta');
        expect(creada.categoria, 'Trafico');

        final propias = await IncidenciasService.obtenerPropias();
        expect(propias.contains(creada.id), isTrue);
      },
    );

    test('Elimina y actualiza contra las rutas correctas', () async {
      final llamadas = <String>[];

      final client = MockClient((request) async {
        llamadas.add('${request.method} ${request.url.path}');
        return http.Response(jsonEncode({'message': 'ok'}), 200);
      });

      await IncidenciasService.actualizar(
        incidencia: Incidencia(
          id: 77,
          mensaje: 'antes',
          autor: 'ana',
          fecha: DateTime.fromMillisecondsSinceEpoch(1730000000000),
          categoria: 'General',
          estructurado: true,
        ),
        mensaje: 'despues',
        categoria: 'Accidente',
        client: client,
      );

      await IncidenciasService.eliminar(77, client: client);

      expect(llamadas, [
        'PATCH /incidencias/Actualizar-Incidencia/77',
        'DELETE /incidencias/Eliminar-Incidencias/77',
      ]);
    });
  });
}
