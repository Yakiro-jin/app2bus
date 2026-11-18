import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/debug_service.dart';

/// Pantalla de consola de debug en tiempo real.
/// Muestra todos los logs capturados por DebugService con colores por nivel.
class DebugPage extends StatefulWidget {
  const DebugPage({super.key});

  @override
  State<DebugPage> createState() => _DebugPageState();
}

class _DebugPageState extends State<DebugPage> {
  final _debug = DebugService.instance;
  final _scrollController = ScrollController();
  bool _autoScroll = true;
  String _filterLevel = 'ALL';

  final _levelColors = {
    DebugLevel.info: const Color(0xFF94A3B8),
    DebugLevel.success: const Color(0xFF4ADE80),
    DebugLevel.warning: const Color(0xFFFBBF24),
    DebugLevel.error: const Color(0xFFF87171),
    DebugLevel.socket: const Color(0xFF60A5FA),
  };

  final _levelBgColors = {
    DebugLevel.info: const Color(0xFF1E293B),
    DebugLevel.success: const Color(0xFF052E16),
    DebugLevel.warning: const Color(0xFF1C1107),
    DebugLevel.error: const Color(0xFF1C0606),
    DebugLevel.socket: const Color(0xFF071C2C),
  };

  @override
  void initState() {
    super.initState();
    _debug.addListener(_onDebugUpdate);
  }

  void _onDebugUpdate() {
    if (!mounted) return;
    setState(() {});
    if (_autoScroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.animateTo(
            _scrollController.position.maxScrollExtent,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
          );
        }
      });
    }
  }

  @override
  void dispose() {
    _debug.removeListener(_onDebugUpdate);
    _scrollController.dispose();
    super.dispose();
  }

  List<DebugEntry> get _filtered {
    if (_filterLevel == 'ALL') return _debug.entries.toList();
    final level = DebugLevel.values.firstWhere(
      (l) => l.name.toUpperCase() == _filterLevel,
      orElse: () => DebugLevel.info,
    );
    return _debug.entries.where((e) => e.level == level).toList();
  }

  String _copyAll() {
    return _debug.entries
        .map((e) {
          final time =
              '${e.timestamp.hour.toString().padLeft(2, '0')}:${e.timestamp.minute.toString().padLeft(2, '0')}:${e.timestamp.second.toString().padLeft(2, '0')}';
          return '[$time][${e.levelLabel}][${e.tag}] ${e.message}';
        })
        .join('\n');
  }

  @override
  Widget build(BuildContext context) {
    final entries = _filtered;

    return Scaffold(
      backgroundColor: const Color(0xFF0B0F1A),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F172A),
        elevation: 0,
        leading: IconButton(
          icon: const Icon(
            Icons.arrow_back_ios_new,
            color: Colors.white70,
            size: 18,
          ),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: const Color(0xFF4ADE80),
                borderRadius: BorderRadius.circular(4),
                boxShadow: [
                  BoxShadow(
                    color: const Color(0xFF4ADE80).withAlpha(150),
                    blurRadius: 6,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              'Consola Debug',
              style: TextStyle(
                color: Colors.white,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: const Color(0xFF3B82F6).withAlpha(40),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '${_debug.entries.length}',
                style: const TextStyle(
                  color: Color(0xFF3B82F6),
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        actions: [
          // Auto-scroll toggle
          IconButton(
            icon: Icon(
              _autoScroll ? Icons.vertical_align_bottom : Icons.pause,
              color: _autoScroll ? const Color(0xFF4ADE80) : Colors.white54,
              size: 20,
            ),
            tooltip: _autoScroll ? 'Auto-scroll ON' : 'Auto-scroll OFF',
            onPressed: () => setState(() => _autoScroll = !_autoScroll),
          ),
          // Copiar todo
          IconButton(
            icon: const Icon(Icons.copy_all, color: Colors.white54, size: 20),
            tooltip: 'Copiar todo',
            onPressed: () {
              Clipboard.setData(ClipboardData(text: _copyAll()));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text('Copiado al portapapeles'),
                  duration: Duration(seconds: 1),
                ),
              );
            },
          ),
          // Limpiar
          IconButton(
            icon: const Icon(
              Icons.delete_outline,
              color: Colors.redAccent,
              size: 20,
            ),
            tooltip: 'Limpiar logs',
            onPressed: () {
              _debug.clear();
              _debug.info('Consola limpiada', tag: 'APP');
            },
          ),
        ],
      ),
      body: Column(
        children: [
          // Filtros por nivel
          _buildFilterBar(),
          // Lista de logs
          Expanded(
            child: entries.isEmpty
                ? _buildEmptyState()
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    itemCount: entries.length,
                    itemBuilder: (context, index) =>
                        _buildLogEntry(entries[index]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterBar() {
    const levels = ['ALL', 'INFO', 'SUCCESS', 'WARNING', 'ERROR', 'SOCKET'];
    final colors = {
      'ALL': Colors.white70,
      'INFO': const Color(0xFF94A3B8),
      'SUCCESS': const Color(0xFF4ADE80),
      'WARNING': const Color(0xFFFBBF24),
      'ERROR': const Color(0xFFF87171),
      'SOCKET': const Color(0xFF60A5FA),
    };

    return Container(
      color: const Color(0xFF0F172A),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: levels.map((lvl) {
          final isSelected = _filterLevel == lvl;
          final color = colors[lvl] ?? Colors.white54;
          return GestureDetector(
            onTap: () => setState(() => _filterLevel = lvl),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: isSelected ? color.withAlpha(30) : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isSelected ? color : Colors.white12,
                  width: isSelected ? 1.5 : 1,
                ),
              ),
              child: Text(
                lvl,
                style: TextStyle(
                  color: isSelected ? color : Colors.white38,
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                  fontFamily: 'monospace',
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildLogEntry(DebugEntry entry) {
    final color = _levelColors[entry.level] ?? Colors.white70;
    final bg = _levelBgColors[entry.level] ?? const Color(0xFF1E293B);
    final time =
        '${entry.timestamp.hour.toString().padLeft(2, '0')}:${entry.timestamp.minute.toString().padLeft(2, '0')}:${entry.timestamp.second.toString().padLeft(2, '0')}.${(entry.timestamp.millisecond ~/ 10).toString().padLeft(2, '0')}';

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: Border(left: BorderSide(color: color.withAlpha(180), width: 2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Timestamp
          Text(
            time,
            style: TextStyle(
              color: Colors.white.withAlpha(60),
              fontSize: 10,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(width: 6),
          // Nivel badge
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
            decoration: BoxDecoration(
              color: color.withAlpha(25),
              borderRadius: BorderRadius.circular(3),
            ),
            child: Text(
              entry.levelLabel,
              style: TextStyle(
                color: color,
                fontSize: 9,
                fontFamily: 'monospace',
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
          const SizedBox(width: 6),
          // Tag
          Text(
            '[${entry.tag}]',
            style: TextStyle(
              color: color.withAlpha(180),
              fontSize: 10,
              fontFamily: 'monospace',
            ),
          ),
          const SizedBox(width: 6),
          // Mensaje
          Expanded(
            child: SelectableText(
              entry.message,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontFamily: 'monospace',
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.terminal, size: 48, color: Colors.white.withAlpha(30)),
          const SizedBox(height: 12),
          Text(
            _filterLevel == 'ALL'
                ? 'Sin logs aun'
                : 'Sin logs de tipo $_filterLevel',
            style: TextStyle(color: Colors.white.withAlpha(60), fontSize: 14),
          ),
        ],
      ),
    );
  }
}
