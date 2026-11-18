# Diagrama de Casos de Uso Completo - App de Rastreo (Cliente Villa Rosa)

Este documento detalla de manera exhaustiva todos los Casos de Uso del sistema de rastreo de buses de pasajeros en tiempo real, incluyendo los flujos de control y las interacciones con APIs y servicios locales del dispositivo.

## Actores del Sistema

1.  **Pasajero / Usuario**: Persona que interactúa con la aplicación para ubicar buses, consultar tiempos de llegada e itinerarios de viaje.
2.  **API de Rastreo (Backend)**: Servicio remoto que provee el catálogo de cooperativas, rutas, viajes activos y el estado de la flota de vehículos.
3.  **Servicio de Enrutamiento OSRM (API Externa)**: Motor de enrutamiento que calcula la trayectoria óptima por las calles/carreteras para unir la posición del usuario con la del bus y estimar la distancia real.
4.  **Hardware del GPS / Location Service**: Servicio del sistema operativo (Android/iOS) que provee las coordenadas precisas del dispositivo y maneja los permisos de geolocalización.
5.  **Almacenamiento Local (SharedPreferences)**: Base de datos local persistente clave-valor usada para recordar preferencias del usuario (ej. si ya vio el tutorial).

---

## Diagrama de Casos de Uso en Formato Mermaid

```mermaid
graph TD
    %% Actores
    Usuario((Pasajero / Usuario))
    ApiServer[<< Sistema Externo >>\nAPI de Rastreo]
    OSRM[<< Sistema Externo >>\nServicio OSRM]
    GPS[<< Servicio de Sistema >>\nServicio de Ubicación GPS]
    LocalDB[(Almacenamiento Local\nSharedPreferences)]

    subgraph AppRastreo [App de Rastreo - Módulos]
        subgraph ModuloInicio [Módulo de Inicio]
            UC_CargarDatos(Consultar Catálogo de Rutas y Cooperativas)
            UC_SeleccionarRuta(Filtrar por Ruta Seleccionada)
            UC_MostrarBanner(Mostrar Banner de Estado del Servidor)
            UC_VerificarTutorial(Verificar Estado del Tutorial)
            UC_MostrarTutorial(Visualizar Tutorial Interactivo de Bienvenida)
        end

        subgraph ModuloMapa [Módulo de Mapa Interactivo]
            UC_CargarMapa(Inicializar y Renderizar Mapa)
            UC_PedirPermisos(Solicitar Permisos de Localización)
            UC_ObtenerGPS(Obtener Ubicación en Tiempo Real)
            UC_CentrarMapa(Centrar Vista del Mapa en Usuario)
            UC_PintarBuses(Pintar Marcadores de Buses en Ruta)
            UC_SeleccionarBus(Seleccionar un Bus en el Mapa)
            UC_VerDetallesBus(Visualizar Tarjeta de Información del Bus)
            UC_BusCercano(Auto-Seleccionar Bus Más Cercano)
            UC_CalcularRuta(Trazar Ruta Vial y Distancia)
        end

        subgraph ModuloSincronizacion [Módulo de Sincronización]
            UC_Refresco(Refrescar Ubicaciones de Buses Automáticamente)
        end
    end

    %% Relaciones del Usuario
    Usuario --> UC_VerificarTutorial
    Usuario --> UC_MostrarTutorial
    Usuario --> UC_CargarDatos
    Usuario --> UC_SeleccionarRuta
    Usuario --> UC_CargarMapa
    Usuario --> UC_CentrarMapa
    Usuario --> UC_SeleccionarBus
    Usuario --> UC_BusCercano

    %% Relaciones Include y Extend
    UC_VerificarTutorial -.-> |<< incluye >>| LocalDB
    UC_MostrarTutorial -.-> |<< extiende >>| UC_VerificarTutorial
    
    UC_SeleccionarRuta -.-> |<< incluye >>| UC_PintarBuses
    
    UC_CargarMapa -.-> |<< incluye >>| UC_PedirPermisos
    UC_PedirPermisos -.-> |<< incluye >>| UC_ObtenerGPS
    UC_ObtenerGPS -.-> |<< incluye >>| GPS
    
    UC_SeleccionarBus -.-> |<< incluye >>| UC_VerDetallesBus
    UC_SeleccionarBus -.-> |<< incluye >>| UC_CalcularRuta
    
    UC_BusCercano -.-> |<< incluye >>| UC_SeleccionarBus

    %% Conexiones con API y Servicios Externos
    UC_CargarDatos --- ApiServer
    UC_PintarBuses --- ApiServer
    UC_Refresco --- ApiServer
    UC_CalcularRuta --- OSRM
    UC_MostrarBanner --- ApiServer

    %% Ejecución Asíncrona (Refresco)
    UC_Refresco -.-> |<< extiende >>| UC_PintarBuses
    
    %% Estilos de Nodos
    classDef actor fill:#f9f,stroke:#333,stroke-width:2px;
    classDef system fill:#bbf,stroke:#333,stroke-width:2px;
    classDef storage fill:#dfd,stroke:#333,stroke-width:2px;
    
    class Usuario actor;
    class ApiServer,OSRM,GPS system;
    class LocalDB storage;
```

---

## Especificación Detallada de los Casos de Uso

### Módulo de Inicio

1.  **Verificar Estado del Tutorial**:
    *   **Descripción**: La app comprueba en el almacenamiento local si es la primera vez que el usuario ingresa.
    *   **Precondición**: Inicio de la aplicación.
    *   **Flujo**: Si la clave `tutorial_visto` es falsa o no existe, ejecuta el caso de uso *Visualizar Tutorial Interactivo de Bienvenida* y luego guarda la preferencia como vista.

2.  **Consultar Catálogo de Rutas y Cooperativas**:
    *   **Descripción**: Realiza peticiones GET a los endpoints `/api/rutas` y `/api/cooperativas` para obtener las rutas vigentes y las empresas que prestan servicio.
    *   **Flujo Alternativo**: Si el servidor no responde, ejecuta *Mostrar Banner de Estado del Servidor* informando del problema de conexión.

3.  **Filtrar por Ruta Seleccionada**:
    *   **Descripción**: Permite elegir una línea de bus específica para centrarse en sus unidades en tránsito, ignorando el tráfico de rutas irrelevantes.

---

### Módulo de Mapa Interactivo

4.  **Solicitar Permisos de Localización**:
    *   **Descripción**: Pide autorización al sistema operativo para usar el sensor GPS.
    *   **Flujo Alternativo**: Si el usuario deniega el permiso, se inhabilita el seguimiento de su posición en tiempo real, operando el mapa en modo de visualización estática.

5.  **Obtener Ubicación en Tiempo Real**:
    *   **Descripción**: Escucha activamente el stream de coordenadas (`LocationService`) para actualizar el marcador del usuario dinámicamente en el mapa.

6.  **Trazar Ruta Vial y Distancia**:
    *   **Descripción**: Envía las coordenadas del usuario y del bus al servicio OSRM. Éste devuelve un conjunto de puntos (polyline) que representan la ruta real por calles y carreteras, junto con la distancia precisa en metros y estimación de viaje.

7.  **Auto-Seleccionar Bus Más Cercano**:
    *   **Descripción**: Compara la distancia lineal entre la ubicación GPS del usuario y todos los buses en tránsito en la ruta activa, seleccionando automáticamente el que se encuentre a menor distancia.

---

### Módulo de Sincronización

8.  **Refrescar Ubicaciones de Buses Automáticamente**:
    *   **Descripción**: Un cronómetro interno (`Timer.periodic`) se dispara cada 10 segundos para descargar nuevamente las ubicaciones de los buses desde la API de Rastreo sin requerir intervención del usuario.
