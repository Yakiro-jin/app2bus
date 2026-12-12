import 'dart:convert';

/// Contenido de un mensaje de incidencias una vez decodificado.
class IncidenciaContenido {
  final String mensaje;
  final String autor;
  final DateTime? fecha;

  /// `true` si el mensaje fue creado por esta app con el formato JSON.
  final bool estructurado;

  const IncidenciaContenido({
    required this.mensaje,
    required this.autor,
    required this.fecha,
    required this.estructurado,
  });
}

/// Incidencia tal como la devuelve el backend.
class Incidencia {
  final int id;
  final String mensaje;
  final String autor;
  final DateTime? fecha;
  final String categoria;
  final bool estructurado;

  const Incidencia({
    required this.id,
    required this.mensaje,
    required this.autor,
    required this.fecha,
    required this.categoria,
    required this.estructurado,
  });

  /// Clave de orden para el chat. Usa la marca de tiempo embebida y cae al id
  /// cuando la incidencia fue creada por otro cliente sin metadata.
  int get orden => fecha?.millisecondsSinceEpoch ?? id;

  factory Incidencia.fromApi(Map<String, dynamic> json) {
    final id =
        (json['incidencias_id'] as num?)?.toInt() ??
        (json['id'] as num?)?.toInt() ??
        0;

    final contenido = IncidenciaCodec.decodificar(
      json['descripcion']?.toString() ?? '',
    );
    final categoria = IncidenciaCodec.decodificarCategoria(
      json['estado']?.toString() ?? '',
    );

    return Incidencia(
      id: id,
      mensaje: contenido.mensaje,
      autor: contenido.autor,
      fecha: contenido.fecha,
      categoria: categoria,
      estructurado: contenido.estructurado,
    );
  }
}

/// Codifica y decodifica el contenido del chat dentro de la única columna de
/// texto libre que ofrece el backend (`descripcion`).
///
/// El backend exige entre 50 y 500 caracteres, así que los mensajes cortos se
/// rellenan con espacios al final (JSON válido) y los largos se recortan.
class IncidenciaCodec {
  const IncidenciaCodec._();

  static const int minDescripcion = 50;
  static const int maxDescripcion = 500;

  /// Formato guardado en `descripcion`:
  /// `{"u":"usuario","t":1730000000,"m":"mensaje"}`
  static String codificarMensaje({
    required String autor,
    required String mensaje,
    required DateTime fecha,
  }) {
    final int timestamp = fecha.millisecondsSinceEpoch ~/ 1000;

    String construir(String texto) =>
        jsonEncode({'u': autor.trim(), 't': timestamp, 'm': texto});

    var texto = mensaje.trim();

    if (construir(texto).length > maxDescripcion) {
      // Recorre por runas para no partir emojis ni caracteres compuestos.
      final runas = texto.runes.toList();
      var cantidad = runas.length;
      while (cantidad > 0 &&
          construir(String.fromCharCodes(runas.take(cantidad))).length >
              maxDescripcion) {
        cantidad--;
      }
      texto = String.fromCharCodes(runas.take(cantidad)).trimRight();
    }

    final codificado = construir(texto);
    if (codificado.length < minDescripcion) {
      return codificado.padRight(minDescripcion, ' ');
    }
    return codificado;
  }

  static IncidenciaContenido decodificar(String crudo) {
    final limpio = crudo.trim();

    if (limpio.startsWith('{')) {
      try {
        final dynamic json = jsonDecode(limpio);
        if (json is Map && json['m'] is String) {
          final t = json['t'];
          DateTime? fecha;
          if (t is num) {
            fecha = DateTime.fromMillisecondsSinceEpoch(t.toInt() * 1000);
          }
          return IncidenciaContenido(
            mensaje: (json['m'] as String).trim(),
            autor: (json['u']?.toString() ?? 'Conductor').trim(),
            fecha: fecha,
            estructurado: true,
          );
        }
      } catch (_) {
        // Si no es JSON válido se muestra el texto tal cual.
      }
    }

    return IncidenciaContenido(
      mensaje: limpio,
      autor: 'Conductor',
      fecha: null,
      estructurado: false,
    );
  }

  /// `estado` es varchar(50). Se rellena para cumplir la validación del DTO y
  /// se recorta al leerlo.
  static String codificarCategoria(String categoria) {
    final limpia = categoria.trim();
    if (limpia.isEmpty) return 'General'.padRight(50, ' ');
    if (limpia.length >= 50) return limpia.substring(0, 50);
    return limpia.padRight(50, ' ');
  }

  static String decodificarCategoria(String crudo) {
    final limpia = crudo.trim();
    if (limpia.isEmpty) return 'General';

    final minuscula = limpia.toLowerCase();
    if (minuscula == 'abierta' ||
        minuscula == 'cerrada' ||
        minuscula == 'activa' ||
        minuscula == 'inactiva') {
      return 'General';
    }
    return limpia;
  }
}
