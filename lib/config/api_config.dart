/// Contiene las constantes de configuración usadas para comunicarse con la API.
class ApiConfig {
  /// URL base del backend al que se enviarán las ubicaciones.
  static const String baseUrl = 'https://indriver.onrender.com';

  /// Identificador del viaje o prueba que se está usando actualmente.
  static const String testId = '10';

  /// Tiempo máximo de espera para una petición REST.
  ///
  /// Render suspende los servicios gratuitos por inactividad y el primer
  /// acceso tiene que esperar a que arranque ("cold start"), lo que puede
  /// tardar entre 30 y 60 segundos. Con un timeout corto el login fallaría
  /// justo mientras el servidor está despertando.
  static const Duration requestTimeout = Duration(seconds: 75);

  /// Tiempo máximo para completar el handshake de Socket.IO. También se ve
  /// afectado por el cold start de Render.
  static const int socketConnectTimeoutMs = 60000;
}
