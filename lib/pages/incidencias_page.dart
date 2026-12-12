import 'dart:async';

import 'package:flutter/material.dart';

import '../models/incidencia.dart';
import '../services/auth_service.dart';
import '../services/incidencias_service.dart';
import '../theme/app_theme.dart';

/// Canal global de incidencias entre conductores, con apariencia de chat.
///
/// El backend no distingue autor ni fecha, así que esa metadata viaja dentro de
/// `descripcion` (ver [IncidenciaCodec]). Los observadores solo pueden leer.
class IncidenciasPage extends StatefulWidget {
  const IncidenciasPage({super.key, this.puedeEscribir = true});

  /// `false` para cuentas de solo lectura (observadores).
  final bool puedeEscribir;

  @override
  State<IncidenciasPage> createState() => _IncidenciasPageState();
}

class _IncidenciasPageState extends State<IncidenciasPage> {
  static const List<String> _categorias = [
    'General',
    'Tráfico',
    'Accidente',
    'Policía',
    'Vía bloqueada',
    'Otro',
  ];

  final _scrollController = ScrollController();
  final _mensajeController = TextEditingController();
  final _mensajeFocus = FocusNode();

  Timer? _autoRefresh;

  List<Incidencia> _incidencias = [];
  String _categoria = 'General';
  String _username = '';

  bool _cargando = true;
  bool _enviando = false;
  String? _errorCarga;
  bool _errorNotificado = false;
  bool _alFinal = true;

  @override
  void initState() {
    super.initState();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _username = await AuthService.getUsername() ?? '';
      await _cargar(mostrarLoader: true);
      if (!mounted) return;
      _autoRefresh = Timer.periodic(const Duration(seconds: 15), (_) {
        if (!_enviando) _cargar();
      });
    });

    _scrollController.addListener(() {
      if (!_scrollController.hasClients) return;
      final posicion = _scrollController.position;
      _alFinal = posicion.pixels >= posicion.maxScrollExtent - 80;
    });
  }

  @override
  void dispose() {
    _autoRefresh?.cancel();
    _scrollController.dispose();
    _mensajeController.dispose();
    _mensajeFocus.dispose();
    super.dispose();
  }

  // ── CARGA Y ENVÍO ────────────────────────────────────────────────────────

  Future<void> _cargar({bool mostrarLoader = false, bool bajar = false}) async {
    if (mostrarLoader && mounted) {
      setState(() {
        _cargando = true;
        _errorCarga = null;
      });
    }

    try {
      final lista = await IncidenciasService.listar();
      if (!mounted) return;

      final habiaMensajes = _incidencias.isNotEmpty;
      setState(() {
        _incidencias = lista;
        _cargando = false;
        _errorCarga = null;
        _errorNotificado = false;
      });

      if (!habiaMensajes || bajar || _alFinal) {
        _bajarAlFinal(animar: habiaMensajes);
      }
    } on IncidenciasException catch (e) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        if (_incidencias.isEmpty) _errorCarga = e.mensaje;
      });
      if (_incidencias.isNotEmpty && !_errorNotificado) {
        _errorNotificado = true;
        _mostrarSnack(e.mensaje);
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _cargando = false;
        if (_incidencias.isEmpty) {
          _errorCarga = 'No se pudieron cargar las incidencias.';
        }
      });
      if (_incidencias.isNotEmpty && !_errorNotificado) {
        _errorNotificado = true;
        _mostrarSnack('No se pudieron actualizar las incidencias.');
      }
    }
  }

  Future<void> _enviar() async {
    if (!widget.puedeEscribir || _enviando) return;

    final texto = _mensajeController.text.trim();
    if (texto.isEmpty) return;

    final autor = _username.isEmpty ? 'Conductor' : _username;

    setState(() => _enviando = true);

    try {
      final creada = await IncidenciasService.crear(
        autor: autor,
        mensaje: texto,
        categoria: _categoria,
      );

      if (!mounted) return;
      setState(() {
        _incidencias = [..._incidencias, creada];
        _enviando = false;
      });

      _mensajeController.clear();
      _bajarAlFinal();
      _mensajeFocus.requestFocus();
    } on IncidenciasException catch (e) {
      if (!mounted) return;
      setState(() => _enviando = false);
      _mostrarSnack(e.mensaje);
    } catch (_) {
      if (!mounted) return;
      setState(() => _enviando = false);
      _mostrarSnack('No se pudo enviar el mensaje.');
    }
  }

  Future<void> _editar(Incidencia incidencia) async {
    final resultado = await showDialog<_EdicionResultado>(
      context: context,
      builder: (ctx) {
        final controller = TextEditingController(text: incidencia.mensaje);
        var categoria = incidencia.categoria;

        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Editar incidencia'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    TextField(
                      controller: controller,
                      autofocus: true,
                      minLines: 3,
                      maxLines: 6,
                      maxLength: 400,
                      decoration: const InputDecoration(
                        hintText: 'Descripción de la incidencia',
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Categoría',
                      style: TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _categorias.map((c) {
                        final activa = c == categoria;
                        return ChoiceChip(
                          label: Text(c),
                          selected: activa,
                          onSelected: (_) =>
                              setDialogState(() => categoria = c),
                          labelStyle: TextStyle(
                            fontSize: 12,
                            color: activa
                                ? Colors.white
                                : AppColors.textSecondary,
                          ),
                          selectedColor: AppColors.primary,
                          backgroundColor: AppColors.surfaceVariant,
                          side: const BorderSide(color: AppColors.border),
                          showCheckmark: false,
                        );
                      }).toList(),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cancelar'),
                ),
                ElevatedButton(
                  onPressed: () {
                    final texto = controller.text.trim();
                    if (texto.isEmpty) return;
                    Navigator.pop(ctx, _EdicionResultado(texto, categoria));
                  },
                  child: const Text('Guardar'),
                ),
              ],
            );
          },
        );
      },
    );

    if (resultado == null) return;

    try {
      await IncidenciasService.actualizar(
        incidencia: incidencia,
        mensaje: resultado.mensaje,
        categoria: resultado.categoria,
      );

      if (!mounted) return;
      setState(() {
        _incidencias = _incidencias
            .map(
              (i) => i.id == incidencia.id
                  ? Incidencia(
                      id: i.id,
                      mensaje: resultado.mensaje,
                      autor: i.autor,
                      fecha: i.fecha ?? DateTime.now(),
                      categoria: resultado.categoria,
                      estructurado: true,
                    )
                  : i,
            )
            .toList();
      });
      _mostrarSnack('Incidencia actualizada.');
    } on IncidenciasException catch (e) {
      if (mounted) _mostrarSnack(e.mensaje);
    } catch (_) {
      if (mounted) _mostrarSnack('No se pudo actualizar la incidencia.');
    }
  }

  Future<void> _eliminar(Incidencia incidencia) async {
    final confirmar = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Eliminar mensaje'),
        content: Text(
          '¿Eliminar esta incidencia del canal?\n\n"${incidencia.mensaje}"',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.danger,
              foregroundColor: Colors.white,
            ),
            child: const Text('Eliminar'),
          ),
        ],
      ),
    );

    if (confirmar != true) return;

    try {
      await IncidenciasService.eliminar(incidencia.id);

      if (!mounted) return;
      setState(() {
        _incidencias = _incidencias
            .where((i) => i.id != incidencia.id)
            .toList();
      });
      _mostrarSnack('Incidencia eliminada.');
    } on IncidenciasException catch (e) {
      if (mounted) _mostrarSnack(e.mensaje);
    } catch (_) {
      if (mounted) _mostrarSnack('No se pudo eliminar la incidencia.');
    }
  }

  /// Muestra autor, fecha y categoría del mensaje. Las acciones de edición y
  /// eliminación solo aparecen si el mensaje pertenece al usuario actual.
  void _accionesMensaje(Incidencia incidencia) {
    final propia = _esPropia(incidencia);
    final puedeGestionar = propia && widget.puedeEscribir;
    final color = _colorCategoria(incidencia.categoria);

    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppRadius.lg)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 8),
            Center(
              child: Container(
                width: 38,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: AppColors.surfaceVariant,
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.border),
                        ),
                        child: const Icon(
                          Icons.person_outline_rounded,
                          color: AppColors.textSecondary,
                          size: 19,
                        ),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              incidencia.autor,
                              style: const TextStyle(
                                color: AppColors.textPrimary,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _fechaCompleta(incidencia.fecha),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: color.withAlpha(20),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: color.withAlpha(60)),
                        ),
                        child: Text(
                          incidencia.categoria,
                          style: TextStyle(
                            color: color,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    incidencia.mensaje,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 13,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            if (puedeGestionar) ...[
              ListTile(
                leading: const Icon(Icons.edit_rounded, size: 20),
                title: const Text('Editar mensaje'),
                onTap: () {
                  Navigator.pop(ctx);
                  _editar(incidencia);
                },
              ),
              ListTile(
                leading: const Icon(
                  Icons.delete_outline_rounded,
                  color: AppColors.danger,
                  size: 20,
                ),
                title: const Text(
                  'Eliminar mensaje',
                  style: TextStyle(color: AppColors.danger),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _eliminar(incidencia);
                },
              ),
            ] else
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                child: Text(
                  propia
                      ? 'Tu cuenta está en modo solo lectura.'
                      : 'Solo el autor puede editar o eliminar este mensaje.',
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 12,
                    height: 1.4,
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  // ── UTILIDADES DE UI ─────────────────────────────────────────────────────

  void _bajarAlFinal({bool animar = true}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final destino = _scrollController.position.maxScrollExtent;
      if (animar) {
        _scrollController.animateTo(
          destino,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
        );
      } else {
        _scrollController.jumpTo(destino);
      }
    });
  }

  void _mostrarSnack(String mensaje) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(SnackBar(content: Text(mensaje)));
  }

  /// Propiedad estricta por autor: solo el username que creó el mensaje puede
  /// gestionarlo. No se usan IDs locales para evitar que, al cambiar de cuenta
  /// en el mismo dispositivo, los mensajes ajenos se marquen como propios.
  bool _esPropia(Incidencia incidencia) {
    if (_username.trim().isEmpty) return false;
    return incidencia.autor.trim().toLowerCase() ==
        _username.trim().toLowerCase();
  }

  Color _colorCategoria(String categoria) {
    switch (categoria) {
      case 'Tráfico':
        return AppColors.warning;
      case 'Accidente':
        return AppColors.danger;
      case 'Policía':
        return AppColors.primary;
      case 'Vía bloqueada':
        return const Color(0xFFF97316);
      case 'Otro':
        return AppColors.textSecondary;
      default:
        return AppColors.success;
    }
  }

  String _hora(DateTime? fecha) {
    if (fecha == null) return '';
    final local = fecha.toLocal();
    final ahora = DateTime.now();
    String dos(int n) => n.toString().padLeft(2, '0');
    final hora = '${dos(local.hour)}:${dos(local.minute)}';

    final mismoDia =
        local.year == ahora.year &&
        local.month == ahora.month &&
        local.day == ahora.day;
    if (mismoDia) return hora;

    final ayer = ahora.subtract(const Duration(days: 1));
    final esAyer =
        local.year == ayer.year &&
        local.month == ayer.month &&
        local.day == ayer.day;
    if (esAyer) return 'Ayer $hora';

    return '${dos(local.day)}/${dos(local.month)} $hora';
  }

  String _fechaCompleta(DateTime? fecha) {
    if (fecha == null) return 'Fecha no disponible';
    final local = fecha.toLocal();
    String dos(int n) => n.toString().padLeft(2, '0');
    return '${dos(local.day)}/${dos(local.month)}/${local.year} '
        'a las ${dos(local.hour)}:${dos(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        title: const Text('Incidencias'),
        actions: [
          IconButton(
            onPressed: _cargando ? null : () => _cargar(bajar: true),
            icon: const Icon(Icons.refresh_rounded, size: 21),
            tooltip: 'Actualizar',
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            _buildCanalHeader(),
            Expanded(child: _buildCuerpo()),
            if (widget.puedeEscribir) _buildComposer(),
          ],
        ),
      ),
    );
  }

  Widget _buildCanalHeader() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(20, 10, 20, 12),
      decoration: const BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.border)),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.primary.withAlpha(18),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.primary.withAlpha(60)),
            ),
            child: const Icon(
              Icons.forum_rounded,
              color: AppColors.primary,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Canal de conductores',
                  style: TextStyle(
                    color: AppColors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                SizedBox(height: 2),
                Text(
                  'Reportes visibles para toda la flota',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: AppColors.surfaceVariant,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: AppColors.border),
            ),
            child: Text(
              widget.puedeEscribir ? 'En vivo' : 'Solo lectura',
              style: TextStyle(
                color: widget.puedeEscribir
                    ? AppColors.success
                    : AppColors.textSecondary,
                fontSize: 10,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCuerpo() {
    if (_cargando) {
      return const Center(
        child: SizedBox(
          width: 26,
          height: 26,
          child: CircularProgressIndicator(strokeWidth: 2.4),
        ),
      );
    }

    if (_errorCarga != null) {
      return _buildError();
    }

    if (_incidencias.isEmpty) {
      return _buildVacio();
    }

    return RefreshIndicator(
      onRefresh: () => _cargar(bajar: true),
      color: AppColors.primary,
      backgroundColor: AppColors.surface,
      child: ListView.builder(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 20),
        itemCount: _incidencias.length,
        itemBuilder: (context, index) {
          final incidencia = _incidencias[index];
          final anterior = index > 0 ? _incidencias[index - 1] : null;
          final mostrarFecha =
              anterior == null || !_mismoDia(anterior.fecha, incidencia.fecha);

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (mostrarFecha) _buildSeparadorFecha(incidencia.fecha),
              _buildBurbuja(incidencia),
            ],
          );
        },
      ),
    );
  }

  bool _mismoDia(DateTime? a, DateTime? b) {
    if (a == null || b == null) return false;
    final x = a.toLocal();
    final y = b.toLocal();
    return x.year == y.year && x.month == y.month && x.day == y.day;
  }

  Widget _buildSeparadorFecha(DateTime? fecha) {
    final local = fecha?.toLocal();
    final texto = local == null
        ? 'Sin fecha'
        : '${local.day.toString().padLeft(2, '0')}/'
              '${local.month.toString().padLeft(2, '0')}/${local.year}';

    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 14),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: AppColors.surfaceVariant,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: AppColors.border),
          ),
          child: Text(
            texto,
            style: const TextStyle(
              color: AppColors.textMuted,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBurbuja(Incidencia incidencia) {
    final propia = _esPropia(incidencia);
    final color = _colorCategoria(incidencia.categoria);

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: propia
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  incidencia.autor,
                  style: const TextStyle(
                    color: AppColors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  _hora(incidencia.fecha),
                  style: const TextStyle(
                    color: AppColors.textMuted,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 5),
          GestureDetector(
            onLongPress: () => _accionesMensaje(incidencia),
            child: Container(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.78,
              ),
              padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
              decoration: BoxDecoration(
                color: propia
                    ? AppColors.primary.withAlpha(26)
                    : AppColors.surface,
                borderRadius: BorderRadius.only(
                  topLeft: const Radius.circular(AppRadius.md),
                  topRight: const Radius.circular(AppRadius.md),
                  bottomLeft: Radius.circular(propia ? AppRadius.md : 4),
                  bottomRight: Radius.circular(propia ? 4 : AppRadius.md),
                ),
                border: Border.all(
                  color: propia
                      ? AppColors.primary.withAlpha(70)
                      : AppColors.border,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    incidencia.mensaje,
                    style: const TextStyle(
                      color: AppColors.textPrimary,
                      fontSize: 13.5,
                      height: 1.45,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: color.withAlpha(20),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: color.withAlpha(60)),
                        ),
                        child: Text(
                          incidencia.categoria,
                          style: TextStyle(
                            color: color,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (!incidencia.estructurado) ...[
                        const SizedBox(width: 6),
                        const Text(
                          'externo',
                          style: TextStyle(
                            color: AppColors.textMuted,
                            fontSize: 9,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVacio() {
    return RefreshIndicator(
      onRefresh: () => _cargar(mostrarLoader: true),
      color: AppColors.primary,
      backgroundColor: AppColors.surface,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 80),
        children: [
          Container(
            width: 84,
            height: 84,
            decoration: BoxDecoration(
              color: AppColors.surface,
              shape: BoxShape.circle,
              border: Border.all(color: AppColors.border),
            ),
            child: const Icon(
              Icons.forum_outlined,
              color: AppColors.textMuted,
              size: 34,
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            'Sin incidencias por ahora',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: AppColors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            widget.puedeEscribir
                ? 'Sé el primero en reportar algo en la vía.'
                : 'Cuando un conductor reporte algo, aparecerá aquí.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.cloud_off_rounded,
              color: AppColors.danger,
              size: 40,
            ),
            const SizedBox(height: 14),
            Text(
              _errorCarga ?? 'No se pudieron cargar las incidencias.',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.textSecondary,
                fontSize: 13,
                height: 1.5,
              ),
            ),
            const SizedBox(height: 18),
            ElevatedButton.icon(
              onPressed: () => _cargar(mostrarLoader: true),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Reintentar'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildComposer() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: const BoxDecoration(
        color: AppColors.background,
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 30,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _categorias.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final categoria = _categorias[index];
                final activa = categoria == _categoria;
                final color = _colorCategoria(categoria);

                return GestureDetector(
                  onTap: () => setState(() => _categoria = categoria),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: activa
                          ? color.withAlpha(22)
                          : AppColors.surfaceVariant,
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: activa ? color.withAlpha(110) : AppColors.border,
                      ),
                    ),
                    child: Text(
                      categoria,
                      style: TextStyle(
                        color: activa ? color : AppColors.textMuted,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: _mensajeController,
                  focusNode: _mensajeFocus,
                  minLines: 1,
                  maxLines: 4,
                  maxLength: 400,
                  textInputAction: TextInputAction.newline,
                  decoration: const InputDecoration(
                    hintText: 'Escribe una incidencia...',
                    counterText: '',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 46,
                height: 46,
                child: Material(
                  color: _enviando ? AppColors.primaryMuted : AppColors.primary,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    onTap: _enviando ? null : _enviar,
                    child: Center(
                      child: _enviando
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.send_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _EdicionResultado {
  final String mensaje;
  final String categoria;

  const _EdicionResultado(this.mensaje, this.categoria);
}
