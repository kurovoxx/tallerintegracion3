import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform, Process;
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/database/app_database.dart';
import '../../core/database/app_database_manager.dart';
import '../../core/database/local_notes_repository.dart';
import '../../core/services/ai_service.dart';
import '../../core/services/api_config.dart';
import '../../core/services/authed_client.dart';
import '../../core/services/profile_service.dart';
import '../../core/services/session_manager.dart';
import '../../core/theme/app_theme.dart';
import '../../core/common_widgets.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../../core/widgets/section_header.dart';
import '../academic/academic_mappers.dart';
import '../ai_assistant/note_tutor_screen.dart';
import 'attachment_bytes_opener.dart';
import 'attachment_content.dart';
import 'attachment_resources.dart';
import 'drive_connect_suggestion.dart';
import 'drive_sync_signal.dart';
import 'note_copy_runner.dart';
import 'note_file_picker.dart';
import 'note_id_search_screen.dart';
import 'note_tag_suggestions.dart';
import 'notes_api.dart';
import 'public_notes_screen.dart';
import 'saved_notes_screen.dart';
import 'authenticated_attachment_image.dart';
import 'latex_support.dart';
import 'note_live_editor.dart';
import 'note_markdown_body.dart';
import 'note_share_dialog.dart';

/// Base URL del microservicio de notas. Por defecto apunta a Pillán
/// (`notesApiBaseUrl`); en el emulador Android reescribe `localhost`/`127.0.0.1`
/// a `10.0.2.2` únicamente cuando se configuró un backend local por `--dart-define`.
String get notesBaseUrl => notesApiBaseUrl;

/// Cliente HTTP inyectable para pruebas de subida/vinculación de adjuntos.
/// En producción se crea (y cierra) un cliente por petición.
@visibleForTesting
http.Client? notesHttpClientOverride;

/// Bytes de adjuntos seleccionados que aún no se han subido al backend,
/// indexados por su URL temporal `attachment-pending://...`. Permiten
/// previsualizar el archivo local (memoria) mientras la nota es local y
/// reintentar la subida desde REFRESCAR / SINCRONIZAR DRIVE sin volver a
/// pedírselo al usuario.
final Map<String, PickedNoteFile> _pendingAttachmentFiles =
    <String, PickedNoteFile>{};

/// Inyecta bytes pendientes para tests (REFRESCAR manual con adjunto).
@visibleForTesting
void debugInjectPendingAttachment(String placeholder, PickedNoteFile file) {
  _pendingAttachmentFiles[placeholder] = file;
}

/// Limpia los pendientes inyectados (tests).
@visibleForTesting
void debugClearPendingAttachments() {
  _pendingAttachmentFiles.clear();
}

/// POST /notes en vuelo por clave de idempotencia, compartido por TODAS las
/// instancias de la pantalla (shell + vista por materia) y por los tres
/// disparadores de creación (diálogo, sincronización automática y REFRESCAR).
/// Una segunda petición con la misma clave se une al Future existente en vez
/// de lanzar otro POST que el backend respondería con 409 "en progreso".
final Map<(String?, int, String, String), Future<String?>> _inflightCreates =
    {};
int _lastTempNoteId = 0;

String _newTempNoteId() {
  final now = DateTime.now().microsecondsSinceEpoch;
  _lastTempNoteId = now > _lastTempNoteId ? now : _lastTempNoteId + 1;
  return '$_lastTempNoteId';
}

/// Límite de páginas de GET /notes/me por sincronización (50 × 40 = 2000).
const int _kMaxNotesPages = 40;

/// Margen final de la lista: el botón flotante no tapa el último apunte.
const double _kListBottomSpace = 90;

/// Tiempo máximo de espera del POST /notes. El backend crea la fila en PG,
/// sube el .md a Drive (hasta 15 s con reintentos) y, si es pública, concede
/// el permiso de enlace (otros 15 s). Cortar antes (antes eran 8 s) dejaba la
/// nota creada en el servidor mientras el cliente la creía fallida: la fila
/// temporal quedaba junto a la remota y aparecía duplicada.
const Duration _kCreateTimeout = Duration(seconds: 45);

/// Ejecuta [run] con el cliente inyectado o con uno nuevo que se cierra al
/// terminar, para no filtrar conexiones en la subida de adjuntos.
Future<T> _withNotesClient<T>(
  Future<T> Function(http.Client client) run,
) async {
  final client = notesHttpClientOverride ?? http.Client();
  try {
    return await run(client);
  } finally {
    if (notesHttpClientOverride == null) client.close();
  }
}

/// Ancho máximo del documento del apunte abierto. Evita que en monitores
/// ultra-wide el título, el Markdown y las acciones se estiren al 100 % de
/// forma desproporcionada (skill 3.3, contenedor máximo de contenido).
const double _noteEditorMaxWidth = 1120;

/// Por debajo de este ancho el editor de notas se trata como móvil y ocupa
/// el 100 % de la pantalla.
const double _noteEditorMobileBreakpoint = 600;

/// Margen exterior del editor de notas (crear/editar): casi pantalla completa
/// en escritorio (~95 %) y sin margen en móvil.
EdgeInsets _noteEditorInset(BuildContext context) {
  final width = MediaQuery.sizeOf(context).width;
  return width < _noteEditorMobileBreakpoint
      ? EdgeInsets.zero
      : const EdgeInsets.all(AppDimens.spaceXl);
}

/// Alto mínimo útil para que el editor se estire con `Expanded`; con menos
/// (teclado abierto, ventana muy baja) todo el formulario pasa a hacer scroll.
const double _noteEditorExpandMinHeight = 640;

/// Espacio para las sombras duras de los botones, que el scroll recortaría.
const EdgeInsets _shadowRoom = EdgeInsets.only(
  right: AppDimens.spaceXs,
  bottom: AppDimens.spaceXs,
);

class AllNotesScreen extends StatefulWidget {
  const AllNotesScreen({
    super.key,
    this.database,
    this.initialSubjectCode,
    this.initialSubjectId,
    this.initialSubjectName,
    this.autoOpenCreate = false,
    this.noteToOpen,
    this.showBackButton = false,
    this.onNoteCreated,
    this.onOpenProfile,
    this.driveStatusChecker,
    this.syncDriveStatusChecker,
    this.maxWidth = double.infinity,
  });
  final AppDatabase? database;

  /// Ancho máximo del contenido; el shell lo acota al ancho canónico de
  /// sección y las rutas independientes conservan todo el ancho.
  final double maxWidth;

  /// Filtro de materia academic (código, ej. "INF-301"): lista solo apuntes
  /// cuyo título empieza con "[CODE] ". Null = sin filtro.
  final String? initialSubjectCode;

  /// UUID de materia academic para el POST (subject_id del backend).
  final String? initialSubjectId;

  /// Nombre de materia para el título (p. ej. "APUNTES REDES").
  final String? initialSubjectName;

  /// Abre el diálogo de crear al iniciar (con el prefijo de materia).
  final bool autoOpenCreate;

  /// Abre el detalle de este apunte al terminar de cargar la lista.
  final LocalNote? noteToOpen;

  /// Muestra back en el header (UX consolidar: volver a Materiales al
  /// navegar desde academic; en el shell va false).
  final bool showBackButton;

  /// Se invoca con el id local al guardar, antes de completar la sincronización.
  final Future<void> Function(String noteId)? onNoteCreated;

  /// Lleva a la tarjeta «Google Drive» del perfil. Si se entrega (shell
  /// principal), se muestra la sugerencia de conectar Drive cuando la cuenta
  /// no lo tiene conectado; sin ella (p. ej. desde una materia) no se muestra.
  final VoidCallback? onOpenProfile;

  /// Consulta del estado de Drive inyectable (pruebas / shell).
  final DriveStatusChecker? driveStatusChecker;

  /// Consulta del estado de Drive para la sincronización automática
  /// (inyectable en pruebas). Null = se crea un [ProfileService] temporal.
  /// Separada de [driveStatusChecker] porque la sugerencia del shell solo
  /// consulta cuando corresponde mostrarla.
  final DriveStatusChecker? syncDriveStatusChecker;

  @override
  State<AllNotesScreen> createState() => AllNotesScreenState();
}

class AllNotesScreenState extends State<AllNotesScreen> {
  AppDatabase? _db;
  LocalNotesRepository? _repo;

  /// Dueño capturado al abrir la pantalla. Evita que una sincronización en
  /// vuelo escriba filas del usuario anterior si la sesión cambia mientras
  /// la operación sigue viva (aislamiento entre usuarios).
  late final String? _sessionOwnerId;
  late final int _sessionRevision;
  bool _ownsDatabase = false;

  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;

  late Future<List<LocalNote>> _notesFuture;
  List<LocalNote> _filtered = [];
  List<LocalNote> _memoryFallback = [];
  final Set<String> _deletedNoteIds = {};
  bool _isLoading = true;
  bool _isGridView = false;
  String _selectedFilter = 'all';
  String? _error;
  bool _useMemoryFallback = false;
  bool _isSyncingBackend = false;
  // Reconciliación manual Drive (botón REFRESCAR / SINCRONIZAR DRIVE).
  bool _isReconciling = false;
  String? _backendError;
  bool _showingLocalExample = false;
  int _hiddenDemoCount = 0;
  String _currentQuery = '';

  // --- Conversión PDF → Markdown (microservicio IA externo) ---
  late final AiService _aiService;
  String? _convertedMarkdown;
  String? _convertedFilename;
  int? _convertedSizeBytes;
  bool _convertingPdf = false;
  String? _convertingWord;

  /// Palabras mostradas en el botón mientras se convierte el PDF.
  static const List<String> _kConvertingWords = <String>[
    'Pensando',
    'Convirtiendo',
    'Ponderando',
    'Cavilando',
    'Meditando',
    'Recapacitando',
    'Rumiando',
    'Discurriendo',
    'Juzgando',
    'Considerando',
    'Reflexionando',
    'ME PROYECTO',
  ];

  /// Historial de conversiones exitosas (últimas 24 h) para el rate limit
  /// local de 5 conversiones por hora.
  final List<DateTime> _conversionTimes = [];

  /// Máximo de conversiones por hora (rate limit del servicio IA).
  static const int _kMaxConversionsPerHour = 5;

  /// Conversiones restantes en la hora actual.
  int get _conversionsRemaining {
    final cutoff = DateTime.now().subtract(const Duration(hours: 1));
    final recent = _conversionTimes.where((t) => t.isAfter(cutoff)).length;
    return (_kMaxConversionsPerHour - recent).clamp(0, _kMaxConversionsPerHour);
  }

  /// Filtro de materia desde academic (UX-05): prefijo "[CODE] " en título.
  String? _subjectFilter;

  /// UUID de materia para el POST de crear (UX nombres: evita huérfanas).
  String? _subjectIdForCreate;

  // Identificación verificable de ejemplos sembrados (sin borrar nada).
  // Demo solo existe con id '1'..'7' Y título exacto de _demoNotes().
  // Las notas reales usan UUID (36 con guiones) y las locales del usuario
  // usan timestamp (13 dígitos): ninguna colisiona con este par id+título.
  static const Map<String, String> _kDemoTitles = <String, String>{
    '1': 'Cálculo - Límites y derivadas',
    '2': 'Estructuras de Datos - Árboles',
    '3': 'Bases de Datos - SQL Joins',
    '4': 'Redes - Modelo OSI',
    '5': 'Frontend - NestJS MVC',
    '6': 'Cálculo - Integrales dobles',
    '7': 'Apunte con Adjuntos de Prueba (Conejita y PDF)',
  };

  bool _isKnownDemo(LocalNote n) => _kDemoTitles[n.id] == n.title;
  // Dueño para aislamiento por cuenta: user_id del JWT al abrir la pantalla
  // (solo scoping local; el backend sigue siendo la autoridad). Null sin sesión.
  String? _ownerId() => _sessionOwnerId;
  // Sellado de dueño en notas que pertenecen a la cuenta activa.
  LocalNote _stampOwner(LocalNote n) => n.ownerUserId == _ownerId()
      ? n
      : n.copyWith(ownerUserId: Value(_ownerId()));
  // Ids de notas del backend que pertenecen al usuario (GET /notes/me + POST 201).
  // El modelo local no guarda autor: un id con formato UUID no listado aquí se
  // trata como ajeno (solo lectura); los ids locales (dígitos) son del dispositivo.
  final Set<String> _ownedNoteIds = {};
  final Map<String, int> _versions = {};
  final Map<String, LocalNote> _latestNotes = {};
  final Map<String, String> _remoteIds = {};
  // Pipeline de creación en curso por id vigente (tempId y, tras el POST,
  // también el UUID real). Abrir una nota espera este Future en vez de
  // mostrar contenido stale que obligaba a cerrar/reabrir.
  final Map<String, Future<void>> _pendingNoteSyncs = {};
  // Badge por nota recién creada: SINCRONIZANDO… / SOLO LOCAL.
  final Map<String, _NoteSyncState> _noteSyncState = {};

  // Estado interactivo por nota
  final Map<String, int> _likesCount = {};
  final Map<String, bool> _isLiked = {};
  final Map<String, bool> _isSaved = {};

  // Etiquetas demo para filtros
  final Map<String, String> _noteTags = {
    '1': 'Cálculo',
    '2': 'Redes',
    '3': 'Frontend',
    '4': 'Redes',
  };

  List<LocalNote> _demoNotes() {
    final now = DateTime.now();
    return [
      LocalNote(
        needsSync: false,
        id: '1',
        title: 'Cálculo - Límites y derivadas',
        content:
            'Apuntes de cálculo diferencial: límites, continuidad y reglas de derivación. **Markdown** con fórmulas.\n\n- Definición epsilon-delta\n- Regla de la cadena',
        visibility: 'private',
        updatedAt: now,
      ),
      LocalNote(
        needsSync: false,
        id: '2',
        title: 'Estructuras de Datos - Árboles',
        content:
            'Árboles binarios, AVL y recorridos preorden, inorden, postorden.\n\n```\n   1\n  / \\\n 2   3\n```',
        visibility: 'private',
        updatedAt: now.subtract(const Duration(hours: 2)),
      ),
      LocalNote(
        needsSync: false,
        id: '3',
        title: 'Bases de Datos - SQL Joins',
        content:
            'Joins internos, externos, subconsultas y optimización con índices.\n\nSELECT * FROM users JOIN orders ON users.id = orders.user_id;',
        visibility: 'public',
        updatedAt: now.subtract(const Duration(days: 1)),
      ),
      LocalNote(
        needsSync: false,
        id: '4',
        title: 'Redes - Modelo OSI',
        content:
            'Capas OSI y TCP/IP, encapsulamiento y protocolos.\n\n7 Aplicación\n6 Presentación\n5 Sesión',
        visibility: 'public',
        updatedAt: now.subtract(const Duration(days: 2)),
      ),
      LocalNote(
        needsSync: false,
        id: '5',
        title: 'Frontend - NestJS MVC',
        content:
            'Patrón MVC en NestJS con controladores, servicios y módulos.\n\n```ts\n@Controller(\'notes\')\nexport class NotesController {}\n```',
        visibility: 'public',
        updatedAt: now.subtract(const Duration(days: 3)),
      ),
      LocalNote(
        needsSync: false,
        id: '6',
        title: 'Cálculo - Integrales dobles',
        content:
            'Integrales dobles en coordenadas polares y cambio de variables.\n\n∫∫ f(x,y) dA',
        visibility: 'private',
        updatedAt: now.subtract(const Duration(days: 4)),
      ),
      LocalNote(
        needsSync: false,
        id: '7',
        title: 'Apunte con Adjuntos de Prueba (Conejita y PDF)',
        content:
            'Adjuntos probados desde el repo: imagen local y documento PDF.\n\n#### Verificación técnica H4\n\n![Conejita](conejita.jpg)\n\nDocumento adjunto: [Prueba PDF](prueba.pdf)',
        visibility: 'public',
        updatedAt: now.subtract(const Duration(hours: 3)),
      ),
    ];
  }

  @override
  void initState() {
    super.initState();
    _sessionOwnerId = SessionManager.currentUserId;
    _sessionRevision = SessionManager.revision.value;
    _aiService = AiService();
    _subjectFilter = widget.initialSubjectCode?.trim().isNotEmpty == true
        ? widget.initialSubjectCode!.trim()
        : null;
    _subjectIdForCreate = widget.initialSubjectId?.trim().isNotEmpty == true
        ? widget.initialSubjectId!.trim()
        : null;
    _notesFuture = AppDatabaseManager.instance.guard(_initAndLoad);
    NoteCopyRunner.completed.addListener(_onNoteCopyCompleted);
    DriveSyncSignal.requests.addListener(_onDriveSyncRequested);
    DriveSyncSignal.localRefreshes.addListener(_onLocalNotesRefreshRequested);
    final noteToOpen = widget.noteToOpen;
    if (noteToOpen != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notesFuture.then((_) {
          if (mounted) unawaited(_openNoteViewer(noteToOpen));
        });
      });
    }
    if (widget.autoOpenCreate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          openCreateDialog(
            initialTitle: _subjectTitlePrefix(),
            subjectId: widget.initialSubjectId,
          );
        }
      });
    }
  }

  void _onDriveSyncRequested() {
    if (!mounted || _isReconciling) return;
    unawaited(_syncWithDrive());
  }

  void _onLocalNotesRefreshRequested() {
    if (!mounted || _useMemoryFallback || _repo == null) return;
    unawaited(_refreshLocalNotes());
  }

  Future<void> _refreshLocalNotes() async {
    try {
      final local = await _repo!.getAllNotes(ownerId: _ownerId());
      for (final note in local) {
        _latestNotes[note.id] = note;
      }
      await _applySearch(_currentQuery);
    } catch (e) {
      debugPrint('[Notes] No se pudo recargar la copia local: $e');
    }
  }

  /// Prefijo "[CODE] " para crear/listar por materia (UX-05, lado cliente).
  String _subjectTitlePrefix() {
    final code = _subjectFilter;
    if (code == null || code.isEmpty) return '';
    return subjectNotePrefix(code);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Inicializar likes/saved para demo
    for (final n in _demoNotes()) {
      _likesCount.putIfAbsent(n.id, () => (int.tryParse(n.id) ?? 1) * 3);
      _isLiked.putIfAbsent(n.id, () => false);
      _isSaved.putIfAbsent(n.id, () => false);
    }
  }

  Future<List<LocalNote>> _initAndLoad() async {
    if (mounted) {
      setState(() {
        _isLoading = true;
        _error = null;
      });
    }
    try {
      try {
        final injected = widget.database;
        if (injected != null) {
          _db = injected;
          _ownsDatabase = false;
        } else if (_db == null || !_ownsDatabase) {
          _db = await AppDatabaseManager.instance.acquire();
          _ownsDatabase = true;
        }
        _repo = LocalNotesRepository(_db!);
        await _repo!.getAllNotes(ownerId: _ownerId());
        await _loadTombstones();
      } catch (e) {
        debugPrint('Drift init falló, fallback a memoria: $e');
        final token = SessionManager.token;
        final hasSession = token != null && token.isNotEmpty;
        if (hasSession) {
          // Con sesión no se siembran demos nuevas: error real.
          if (mounted) {
            setState(() {
              _error = 'No se pudo abrir la base local: $e';
              _backendError = _error;
              _isLoading = false;
            });
          }
          return _filtered;
        }
        _useMemoryFallback = true;
        _memoryFallback = _demoNotes();
        for (final n in _memoryFallback) {
          _likesCount[n.id] = (int.tryParse(n.id) ?? 1) * 2;
          _isLiked[n.id] = false;
          _isSaved[n.id] = false;
        }
        _filtered = _applyFilters(
          _memoryFallback,
          _currentQuery,
          _selectedFilter,
        );
        if (mounted) {
          setState(() {
            _isLoading = false;
            _showingLocalExample = true;
          });
        }
        return _filtered;
      }

      final existing = await _repo!.getAllNotes(ownerId: _ownerId());
      if (existing.isEmpty) {
        final token = SessionManager.token;
        final hasSession = token != null && token.isNotEmpty;
        if (hasSession) {
          // Con sesión no se siembran demos nuevas: se intenta backend y,
          // si falla, se muestra vacío/error real (nunca ejemplos).
          await _syncFromBackend();
          await _syncWithDrive(auto: true);
        } else {
          final demo = _demoNotes();
          for (final n in demo) {
            await _repo!.upsertNote(n);
            _likesCount[n.id] = (int.tryParse(n.id) ?? 1) * 2;
          }
          await _syncFromBackend();
        }
      } else {
        for (final n in existing) {
          _likesCount.putIfAbsent(n.id, () => 0);
          _isLiked.putIfAbsent(n.id, () => false);
          _isSaved.putIfAbsent(n.id, () => false);
        }
        unawaited(
          _syncFromBackend().then((_) async {
            await _syncWithDrive(auto: true);
            await _applySearch(_currentQuery);
          }),
        );
      }

      await _applySearch(_currentQuery);
      if (mounted) setState(() => _isLoading = false);
      return _filtered;
    } catch (e) {
      debugPrint('AllNotes init error: $e');
      if (mounted) {
        final token = SessionManager.token;
        final hasSession = token != null && token.isNotEmpty;
        setState(() {
          _isLoading = false;
          if (hasSession) {
            // Con sesión: error real, no se oculta tras demo.
            _error = 'No se pudieron cargar tus apuntes: $e';
            _backendError = _error;
          } else if (_filtered.isEmpty && _memoryFallback.isEmpty) {
            _useMemoryFallback = true;
            _memoryFallback = _demoNotes();
            _filtered = _applyFilters(
              _memoryFallback,
              _currentQuery,
              _selectedFilter,
            );
            _error = null;
            _showingLocalExample = true;
          } else {
            _error = e.toString();
          }
        });
      }
      return _filtered;
    }
  }

  /// Carga los tombstones persistentes del dueño activo (Fase 1 §P3) para que
  /// una nota borrada no reaparezca tras reiniciar la app.
  Future<void> _loadTombstones() async {
    if (_useMemoryFallback || _repo == null) return;
    try {
      final tombstones = await _repo!.getTombstones(ownerId: _ownerId());
      for (final t in tombstones) {
        _deletedNoteIds.add(t.id);
      }
    } catch (e) {
      debugPrint('No se pudieron cargar tombstones: $e');
    }
  }

  // Sincroniza GET /notes/me (real). Si hay sesión y falla, guarda
  // _backendError real en vez de ocultar el fallo tras datos demo.
  // Ver back/notes/cmd/server/main.go:130 y note_handler.go:241 ListMy.
  //
  // Coalescente: si ya hay una sincronización en curso, la llamada nueva no
  // lanza otra en paralelo (dos merges intercalados podían promover la misma
  // fila temporal dos veces); se marca una pasada extra al terminar la actual
  // para que quien llamó vea un estado posterior a su petición.
  Future<void>? _backendSyncRunning;
  bool _backendSyncAgain = false;

  Future<void> _syncFromBackend() {
    if (AppDatabaseManager.instance.isClosed) return Future<void>.value();
    final running = _backendSyncRunning;
    if (running != null) {
      _backendSyncAgain = true;
      return running;
    }
    final future = () async {
      do {
        _backendSyncAgain = false;
        if (AppDatabaseManager.instance.isClosed) return;
        await AppDatabaseManager.instance.guard(_syncFromBackendImpl);
      } while (_backendSyncAgain);
    }();
    _backendSyncRunning = future;
    return future.whenComplete(() {
      if (identical(_backendSyncRunning, future)) _backendSyncRunning = null;
    });
  }

  /// true mientras la sesión activa sigue siendo la del dueño con el que se
  /// abrió la pantalla. Si cambió (logout/login de otra cuenta), ninguna
  /// operación en vuelo debe escribir filas: se sellarían con el dueño
  /// anterior y mezclarían notas entre cuentas.
  bool _sessionStillOwner() =>
      SessionManager.currentUserId == _sessionOwnerId &&
      SessionManager.revision.value == _sessionRevision;

  (String?, int, String, String) _inflightKey(String key) =>
      (_sessionOwnerId, _sessionRevision, notesBaseUrl, key);

  /// GET /notes/me paginado con `next_cursor`. Antes solo se pedía la primera
  /// página (limit=50) y las notas más antiguas nunca llegaban a SQLite.
  /// Devuelve null si alguna página falla (no se hace convergencia parcial).
  Future<({List<Map<String, dynamic>> notes, bool complete})?>
  _fetchAllMyNotes() async {
    final out = <String, Map<String, dynamic>>{};
    final seenCursors = <String>{};
    var cursor = '';
    for (var page = 0; page < _kMaxNotesPages; page++) {
      if (!_sessionStillOwner()) return null;
      if (!seenCursors.add(cursor)) {
        return (notes: out.values.toList(), complete: false);
      }
      final uri = Uri.parse('$notesBaseUrl/notes/me').replace(
        queryParameters: <String, String>{
          'limit': '50',
          if (cursor.isNotEmpty) 'cursor': cursor,
        },
      );
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .get(uri, headers: _authHeaders())
              .timeout(const Duration(seconds: 8)),
        ),
      );
      if (res.statusCode != 200) {
        String detail = 'HTTP ${res.statusCode}';
        try {
          final body = jsonDecode(utf8.decode(res.bodyBytes));
          if (body is Map && body['error'] is Map) {
            detail =
                '${body['error']['code'] ?? 'error'}: ${body['error']['message'] ?? detail}';
          }
        } catch (_) {}
        debugPrint('Backend sync error real: $detail');
        return null;
      }
      final data = jsonDecode(utf8.decode(res.bodyBytes));
      final List notes = (data is Map ? data['notes'] : null) ?? const [];
      for (final n in notes) {
        if (n is Map<String, dynamic> && n['id'] is String) {
          out[n['id'] as String] = n;
        }
      }
      final next = data is Map ? data['next_cursor'] : null;
      cursor = next is String ? next.trim() : '';
      if (cursor.isEmpty) return (notes: out.values.toList(), complete: true);
    }
    // Tope de páginas alcanzado: se fusiona lo leído sin converger tombstones.
    return (notes: out.values.toList(), complete: false);
  }

  Future<void> _syncFromBackendImpl() async {
    if (_useMemoryFallback || _repo == null) return;
    if (mounted) {
      setState(() {
        _isSyncingBackend = true;
        _backendError = null;
      });
    }
    try {
      final token = SessionManager.token;
      if (token == null || token.isEmpty) {
        // Sin sesión (tests/modo local): no se exige backend. Se marca como
        // ejemplo local para no presentar _demoNotes como notas del usuario.
        if (mounted) setState(() => _showingLocalExample = true);
        return;
      }
      if (!_sessionStillOwner()) {
        debugPrint('[Notes] sync omitido: la sesión cambió de cuenta');
        return;
      }
      final fetched = await _fetchAllMyNotes();
      if (!_sessionStillOwner()) return;
      if (fetched != null) {
        if (mounted) {
          setState(() {
            _backendError = null;
            _showingLocalExample = false;
          });
        }
        // 1. Resolver ANTES del merge las creaciones locales pendientes (POST
        //    sin confirmar: timeout, cierre de la app, cambio de ventana). Se
        //    reenvía la MISMA clave: el backend responde con la nota ya creada
        //    (replay) y la fila temporal se promueve a su UUID. Sin este paso
        //    la fila temporal convivía con la remota => nota duplicada.
        await _resolvePendingCreates();
        if (!_sessionStillOwner()) return;
        final remoteIds = <String>{};
        final cached = {
          for (final n in await _repo!.getAllNotes(ownerId: _ownerId()))
            n.id: n,
        };
        for (final n in fetched.notes) {
          try {
            final remoteId = n['id'] as String?;
            if (remoteId == null || remoteId.isEmpty) continue;
            remoteIds.add(remoteId);
            final remoteVersion = (n['version'] as num?)?.toInt() ?? 0;
            // Copia de otro apunte que nunca llegó a Drive (p. ej. intentada
            // sin Drive conectado): no se muestra como apunte copiado. Si ya
            // estaba en la caché local se retira solo esa fila (sin tombstone
            // ni cambios en el servidor), salvo que tenga ediciones locales.
            if (isIncompleteNoteCopy(n)) {
              await _db!.transaction(() async {
                final latest =
                    await _repo!.getNoteById(remoteId) ?? cached[remoteId];
                if (latest != null && !latest.needsSync) {
                  await _repo!.deleteNote(remoteId);
                }
              });
              _ownedNoteIds.remove(remoteId);
              continue;
            }
            // No resucitar una nota borrada localmente (tombstone §P3): el
            // backend puede seguir devolviéndola hasta confirmar el DELETE.
            if (await _isTombstoned(remoteId)) continue;
            // Likes: el servidor es la única fuente (pueden llegar desde la
            // pestaña de notas de un grupo, un perfil público u otro usuario).
            // Se adoptan aunque el contenido local sea más nuevo; antes la
            // lista quedaba en 0 hasta abrir la nota y leer /stats.
            _likesCount[remoteId] =
                (n['likes_count'] as num?)?.toInt() ??
                _likesCount[remoteId] ??
                0;
            if (n.containsKey('is_liked')) {
              _isLiked[remoteId] = n['is_liked'] == true;
            }
            if (!_sessionStillOwner()) return;
            // El listado y la caché inicial pueden quedar obsoletos mientras
            // se descarga el contenido. Releer dentro de la misma transacción
            // que hace el upsert evita que esa respuesta antigua borre
            // needsSync=true y el borrador local recién guardado.
            var adoptedRemote = false;
            await _db!.transaction(() async {
              final latest =
                  await _repo!.getNoteById(remoteId) ?? cached[remoteId];
              if (latest?.needsSync == true ||
                  (latest?.version ?? 0) > remoteVersion) {
                return;
              }
              await _repo!.upsertNote(
                _stampOwner(
                  LocalNote(
                    needsSync: false,
                    id: remoteId,
                    version: remoteVersion,
                    title: n['title'] as String? ?? 'Sin título',
                    content: n['content'] as String? ?? latest?.content ?? '',
                    visibility: n['visibility'] as String? ?? 'private',
                    tagsJson: jsonEncode(
                      (n['tags'] as List? ?? const [])
                          .whereType<String>()
                          .toList(),
                    ),
                    updatedAt: n['updated_at'] != null
                        ? DateTime.tryParse(n['updated_at'].toString()) ??
                              DateTime.now()
                        : DateTime.now(),
                    ownerUserId: _ownerId(),
                  ),
                ),
              );
              adoptedRemote = true;
            });
            if (!adoptedRemote) continue;
            _ownedNoteIds.add(remoteId);
          } catch (_) {}
        }
        // Repintar con los likes recién adoptados del servidor.
        if (mounted) setState(() {});
        // Convergencia de tombstones: si el servidor ya no devuelve una nota
        // cuyo DELETE se confirmó, el tombstone dejó de ser necesario. Solo
        // con el listado COMPLETO, y nunca para una nota temporal cuyo CREATE
        // sigue en vuelo (su tombstone es lo que traslada el borrado al UUID).
        if (fetched.complete && !_useMemoryFallback && _repo != null) {
          try {
            final tombstones = await _repo!.getTombstones(ownerId: _ownerId());
            for (final t in tombstones) {
              if (t.remotePending || remoteIds.contains(t.id)) continue;
              if (!_isRemoteNote(t.id) &&
                  (_inflightCreates.containsKey(
                        _inflightKey(_createKeyFor(t.id)),
                      ) ||
                      _pendingNoteSyncs.containsKey(t.id))) {
                continue;
              }
              await _repo!.removeTombstone(t.id);
              _deletedNoteIds.remove(t.id);
            }
          } catch (_) {}
        }
      } else {
        if (mounted) {
          setState(
            () => _backendError =
                'No pudimos sincronizar tus apuntes. Puedes seguir usando los apuntes guardados en este equipo.',
          );
        }
      }
    } catch (_) {
      debugPrint('Backend sync falló (offline)');
      if (mounted) {
        final token = SessionManager.token;
        if (token != null && token.isNotEmpty) {
          setState(
            () => _backendError =
                'No pudimos sincronizar tus apuntes. Puedes seguir usando los apuntes guardados en este equipo.',
          );
        } else {
          setState(() => _showingLocalExample = true);
        }
      }
    } finally {
      if (mounted) setState(() => _isSyncingBackend = false);
    }
  }

  /// Reintenta (idempotente) las creaciones locales que ya tienen intención
  /// persistida (`create_key`) y no tienen un pipeline del diálogo en curso.
  /// Cubre: crear offline y sincronizar después, reiniciar antes de confirmar
  /// el POST y timeout tras crear en el backend.
  Future<void> _resolvePendingCreates() async {
    if (_useMemoryFallback || _repo == null) return;
    List<LocalNote> local;
    try {
      local = await _repo!.getAllNotes(ownerId: _ownerId());
    } catch (_) {
      return;
    }
    for (final note in local) {
      if (_isRemoteNote(note.id) || _isKnownDemo(note)) continue;
      if ((note.createKey ?? '').isEmpty) continue;
      if (_pendingNoteSyncs.containsKey(note.id)) continue;
      if (!_sessionStillOwner()) return;
      if (_deletedNoteIds.contains(note.id)) {
        // Borrada por el usuario con el CREATE sin confirmar.
        await _settleDeletedPendingCreate(note);
        continue;
      }
      await _pushPendingCreate(note);
    }
    // Una creación ya promovida puede tener un PATCH pendiente tras reiniciar.
    for (final note in local.where((n) => _isRemoteNote(n.id) && n.needsSync)) {
      if (!_sessionStillOwner() || await _isTombstoned(note.id)) continue;
      if (_pendingSyncFor(note.id) != null) continue;
      await _retryPendingEdit(note);
    }
  }

  /// Crea en el backend (idempotente) una nota local con id temporal, la
  /// promueve a su UUID y, si el usuario la editó mientras el CREATE seguía
  /// pendiente o tenía adjuntos en memoria, aplica el PATCH con el contenido
  /// vigente. Compartido por REFRESCAR y por la sincronización automática.
  Future<_PendingCreateResult> _pushPendingCreate(LocalNote note) async {
    // Pipeline del diálogo aún en curso: esperarlo en vez de duplicarlo.
    final pipeline = _pendingNoteSyncs[note.id];
    if (pipeline != null) {
      try {
        await pipeline.timeout(_kCreateTimeout + const Duration(seconds: 30));
      } catch (_) {}
      final resolved = _remoteIds[note.id];
      return resolved == null
          ? const _PendingCreateResult(failed: 1)
          : _PendingCreateResult(realId: resolved);
    }
    // Idempotente: reutiliza la misma clave/snapshot en cada reintento
    // (misma nota, sin duplicar fila PG ni archivo Drive).
    final intent = await _ensureCreateIntent(note);
    final realId = await _createNoteOnBackend(
      title: intent.title,
      content: intent.content,
      visibility: intent.visibility,
      subjectId: intent.subjectId,
      tags: intent.tags,
      idempotencyKey: intent.key,
    );
    if (realId == null || realId.isEmpty) {
      return const _PendingCreateResult(failed: 1);
    }
    if (!_sessionStillOwner()) return const _PendingCreateResult();
    await _replaceLocalId(note.id, realId);
    if (_deletedNoteIds.contains(realId)) {
      return _PendingCreateResult(realId: realId);
    }
    final remoteNote = _latestNotes[realId] ?? note.copyWith(id: realId);
    final uploadedIds = <String>[];
    final failedNames = <String>[];
    final newContent = await _uploadPendingAttachmentsToNote(
      remoteNote,
      realId,
      uploadedIds,
      failedNames,
    );
    // PATCH si cambiaron los adjuntos O si el contenido/título vigentes
    // difieren del snapshot con el que se creó (edición con CREATE pendiente).
    if (newContent != intent.content ||
        remoteNote.title != intent.title ||
        remoteNote.needsSync) {
      final saved = await _patchNoteRemote(
        remoteNote,
        remoteNote.title,
        _withoutPendingAttachments(newContent),
      );
      if (saved.ok) {
        await _applyLocalUpsert(
          remoteNote.copyWith(
            content: newContent,
            version: Value(_versions[realId]),
            needsSync: newContent.contains('attachment-pending://'),
          ),
        );
      }
    }
    return _PendingCreateResult(
      realId: realId,
      linked: uploadedIds.length,
      failed: failedNames.length,
    );
  }

  Future<bool> _retryPendingEdit(LocalNote note) async {
    final uploaded = <String>[];
    final failures = <String>[];
    final content = await _uploadPendingAttachmentsToNote(
      note,
      note.id,
      uploaded,
      failures,
    );
    final result = await _patchNoteRemote(
      note,
      note.title,
      _withoutPendingAttachments(content),
      tags: note.tagsJson == null ? null : _decodeStoredNoteTags(note.tagsJson),
    );
    if (!_sessionStillOwner()) return false;
    await _applyLocalUpsert(
      note.copyWith(
        content: content,
        version: Value(result.ok ? _versions[note.id] : note.version),
        needsSync: !result.ok || content.contains('attachment-pending://'),
      ),
    );
    return result.ok && failures.isEmpty;
  }

  /// SnackBar neobrutalista reutilizable: borde negro, esquinas rectas y texto
  /// de alto contraste. Se usa para el resultado de la sincronización.
  void _notifySnack(String message, {bool ok = true}) {
    if (!mounted) return;
    if (!ok) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: ok ? AppColors.surface : AppColors.accentYellow,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDimens.radius),
          side: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
        content: Row(
          children: [
            Icon(
              ok ? Icons.cloud_done_rounded : Icons.warning_amber_rounded,
              size: 18,
              color: AppColors.text,
            ),
            const SizedBox(width: AppDimens.spaceSm),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: AppColors.text,
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// REFRESCAR / SINCRONIZAR DRIVE manual: procesa SOLO lo pendiente (notas
  /// locales sin UUID, placeholders de adjuntos, notas en error). Una nota ya
  /// sincronizada sin cambios NO recibe PATCH. Termina con GET /notes/me.
  /// No duplica el pipeline de creación: si hay un Future en curso lo espera.
  Future<void> _syncWithDrive({bool auto = false}) async {
    if (AppDatabaseManager.instance.isClosed) return;
    final future = AppDatabaseManager.instance.guard(
      () => _syncWithDriveImpl(auto: auto),
    );
    DriveSyncSignal.trackPending(_ownerId(), future);
    await future;
  }

  Future<void> _syncWithDriveImpl({required bool auto}) async {
    // La sincronización automática se lanza sin esperarla (ver
    // _initAndLoad): si la pantalla se desmontó antes de empezar, no hay
    // estado que actualizar ni notas que el usuario esté viendo.
    if (!mounted) return;
    if (_isReconciling) return;
    if (auto) {
      bool driveConnected;
      // Hook inyectable (pruebas): mismo contrato que ProfileService, sin red.
      final checker = widget.syncDriveStatusChecker;
      if (checker != null) {
        try {
          driveConnected = await checker();
        } catch (_) {
          driveConnected = false;
        }
      } else {
        final profileService = ProfileService();
        try {
          driveConnected = await profileService.getDriveStatus();
        } catch (_) {
          driveConnected = false;
        } finally {
          profileService.dispose();
        }
      }
      // La consulta es asíncrona: la pantalla puede haberse cerrado mientras
      // tanto. Sin esto, el setState de abajo corre sobre un State defunct.
      if (!mounted) return;
      if (!driveConnected) return;
    }
    final token = SessionManager.token;
    if (token == null || token.isEmpty) {
      _notifySnack(
        'Inicia sesión para sincronizar tus apuntes con Google Drive.',
        ok: false,
      );
      return;
    }
    if (!_sessionStillOwner()) {
      // Pantalla abierta con otra cuenta: no mezclar notas entre sesiones.
      _notifySnack(
        'La sesión cambió. Vuelve a abrir tus apuntes para sincronizar.',
        ok: false,
      );
      return;
    }
    if (!mounted) return;
    setState(() => _isReconciling = true);
    var pushed = 0;
    var refreshed = 0;
    var failed = 0;
    var linkedAttachments = 0;
    var tombstonesCleared = 0;
    try {
      // 0. Tombstones pendientes (Fase 1 §P3): reintentar el DELETE de notas
      //    borradas sin conexión. Solo ids propios marcados localmente; nunca
      //    notas ajenas ni comparticiones de otros usuarios.
      if (!_useMemoryFallback && _repo != null) {
        final pendingTombstones = await _repo!.getTombstones(
          ownerId: _ownerId(),
        );
        for (final t in pendingTombstones.where((t) => t.remotePending)) {
          if (!_isRemoteNote(t.id)) continue;
          final res = await _deleteNoteRemoteById(t.id);
          if (res.ok || res.status == 404) {
            await _repo!.updateTombstone(t.id, remotePending: false);
            tombstonesCleared++;
          } else {
            await _repo!.updateTombstone(
              t.id,
              remotePending: true,
              lastError: res.message ?? res.code,
            );
            failed++;
          }
        }
      }
      final notes = _useMemoryFallback
          ? List<LocalNote>.from(_memoryFallback)
          : await _repo!.getAllNotes(ownerId: _ownerId());
      // 1. Sin respaldo remoto: id local (timestamp) => crear en backend y
      //    asociar los adjuntos pendientes que sigan en memoria.
      for (final note in notes.where(
        (n) =>
            !_isRemoteNote(n.id) &&
            !_isKnownDemo(n) &&
            !_deletedNoteIds.contains(n.id),
      )) {
        final result = await _pushPendingCreate(note);
        linkedAttachments += result.linked;
        failed += result.failed;
        if (result.realId != null) pushed++;
      }
      // 2. Ya remotas propias: SOLO las que necesitan reconciliación
      // (placeholders pendientes o error conocido). Sin pendientes no hay
      // PATCH: pulsar el botón con todo sincronizado es solo un refresh.
      for (final note in notes.where(
        (n) =>
            _isRemoteNote(n.id) &&
            _isMine(n) &&
            !_deletedNoteIds.contains(n.id),
      )) {
        // Pipeline de creación en curso: esperarlo en vez de duplicarlo.
        final pending = _pendingSyncFor(note.id);
        if (pending != null) {
          try {
            await pending.timeout(const Duration(seconds: 30));
            refreshed++;
          } catch (_) {
            failed++;
          }
          continue;
        }
        final needsRetry =
            note.needsSync || _noteSyncState[note.id] == _NoteSyncState.error;
        final hasPendingAttachments = note.content.contains(
          'attachment-pending://',
        );
        if (!needsRetry && !hasPendingAttachments) continue;
        final uploadedIds = <String>[];
        final failedNames = <String>[];
        final newContent = await _uploadPendingAttachmentsToNote(
          note,
          note.id,
          uploadedIds,
          failedNames,
        );
        linkedAttachments += uploadedIds.length;
        failed += failedNames.length;
        final res = await _patchNoteRemote(
          note,
          note.title,
          _withoutPendingAttachments(newContent),
        );
        if (res.ok) {
          if (newContent != note.content || note.needsSync) {
            await _applyLocalUpsert(
              note.copyWith(
                content: newContent,
                version: Value(_versions[note.id]),
                needsSync: newContent.contains('attachment-pending://'),
              ),
            );
          }
          _noteSyncState.remove(note.id);
          refreshed++;
        } else {
          failed++;
        }
      }
      await _syncFromBackend();
      await _applySearch(_currentQuery);
    } catch (e) {
      failed++;
      debugPrint('[Notes] Reconciliación Drive falló: $e');
    } finally {
      if (mounted) setState(() => _isReconciling = false);
    }
    // 3. Reconciliación Drive→App: eliminaciones hechas directamente en
    // Google Drive (1 request; el backend confirma cada ausencia).
    int removedNotes = 0;
    int removedAttachments = 0;
    var driveNotConnected = false;
    final reconcile = failed == 0 ? await _reconcileDriveDeletions() : null;
    if (failed > 0) {
      // Una migración/edición pendiente puede apuntar a otra cuenta Drive.
      // No correr Drive→App tras fallar el push; podría borrar la nota origen.
    } else if (reconcile == null) {
      failed++;
    } else if (reconcile[_kDriveNotConnected] == true) {
      driveNotConnected = true;
    } else {
      removedNotes = (reconcile['removed_notes'] as num?)?.toInt() ?? 0;
      removedAttachments =
          (reconcile['removed_attachments'] as num?)?.toInt() ?? 0;
      failed += (reconcile['pending'] as num?)?.toInt() ?? 0;
      final ids =
          (reconcile['removed_note_ids'] as List?)
              ?.whereType<String>()
              .toList() ??
          [];
      for (final id in ids) {
        final local = await _currentNoteById(id);
        if (local != null) await _applyLocalDelete(local);
      }
    }
    if (!mounted) return;
    if (failed == 0 &&
        pushed == 0 &&
        refreshed == 0 &&
        linkedAttachments == 0 &&
        removedNotes == 0 &&
        removedAttachments == 0 &&
        tombstonesCleared == 0) {
      _notifySnack(
        driveNotConnected
            ? 'Tus apuntes de este equipo están al día. Conecta Google Drive '
                  'desde tu perfil para guardarlos en la nube.'
            : 'Tus apuntes están sincronizados.',
      );
      return;
    }
    final parts = <String>[];
    if (pushed > 0) parts.add('$pushed respaldada(s) en Drive');
    if (refreshed > 0) parts.add('$refreshed actualizada(s)');
    if (linkedAttachments > 0) {
      parts.add('$linkedAttachments adjunto(s) vinculado(s)');
    }
    if (tombstonesCleared > 0) {
      parts.add('$tombstonesCleared borrado(s) pendiente(s) confirmado(s)');
    }
    if (removedNotes > 0 || removedAttachments > 0) {
      parts.add(
        '$removedNotes apunte(s) y $removedAttachments archivo(s) '
        'eliminados en Drive fueron actualizados',
      );
    }
    final detail = parts.join(', ');
    if (failed == 0) {
      _notifySnack('Sincronización completa: $detail.');
    } else {
      final partial = detail.isEmpty ? 'sin cambios aplicados' : detail;
      _notifySnack(
        'Sincronización parcial: $partial, $failed con error. '
        'Revisa tu conexión.',
        ok: false,
      );
    }
  }

  /// POST /notes/reconcile: eliminaciones hechas directamente en Drive.
  /// Devuelve el resumen del backend o null si falló (el llamador lo cuenta
  /// como error sin borrar nada local).
  Future<Map<String, dynamic>?> _reconcileDriveDeletions() async {
    try {
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .post(
                Uri.parse('$notesBaseUrl/notes/reconcile'),
                headers: _authHeaders(),
              )
              .timeout(const Duration(seconds: 60)),
        ),
      );
      debugPrint('[Notes] POST /notes/reconcile status=${res.statusCode}');
      if (res.statusCode == 200) {
        final data = jsonDecode(utf8.decode(res.bodyBytes));
        if (data is Map<String, dynamic>) return data;
      }
      // Sin Google Drive conectado no hay nada que reconciliar en Drive: no
      // es un apunte con error (antes se contaba como «1 con error»).
      final code = _parseBackendError(utf8.decode(res.bodyBytes))['code'];
      if (res.statusCode == 403 && code == _kDriveNotConnected) {
        return const <String, dynamic>{_kDriveNotConnected: true};
      }
    } catch (e) {
      debugPrint('[Notes] reconcile Drive falló: $e');
    }
    return null;
  }

  /// Verifica los adjuntos pendientes (`attachment-pending://...`) referenciados
  /// por [note] y gatilla su subida real contra `POST /notes/{id}/attachments`.
  /// Los bytes que siguen en memoria (sesión) se envían como multipart y la
  /// referencia se reescribe con el UUID devuelto (`attachment:<id>`). Devuelve
  /// el contenido listo para PATCH: sin placeholders irresolubles.
  Future<String> _uploadPendingAttachmentsToNote(
    LocalNote note,
    String noteId,
    List<String> uploadedIds,
    List<String> failedNames,
  ) async {
    var content = note.content;
    final matches = RegExp(
      r'\((attachment-pending://[^)]+|attachment:[0-9a-fA-F-]{36})\)',
    ).allMatches(content).toList();
    for (final match in matches) {
      final url = match.group(1);
      if (url == null) continue;
      if (!_sessionStillOwner()) break;
      final stored = await _repo?.pendingAttachment(url, _ownerId());
      final preservedAttachmentId = url.startsWith('attachment:')
          ? url.substring('attachment:'.length)
          : null;
      final file = stored == null
          ? _pendingAttachmentFiles[url]
          : PickedNoteFile(stored.fileName, stored.bytes, stored.mime);
      if (file == null) {
        failedNames.add(url);
        continue; // Conservar referencia; nunca borrar silenciosamente el adjunto.
      }
      final previousId = stored?.uploadedId;
      // Un recibo guardado solo evita repetir una subida de un placeholder
      // temporal dentro del mismo flujo. Para `attachment:<uuid>` se debe
      // consultar siempre al backend: el recibo no identifica a qué cuenta de
      // Drive pertenece y podría dejar el adjunto apuntando al Drive anterior.
      if (previousId != null && preservedAttachmentId == null) {
        content = content.replaceAll('($url)', '(attachment:$previousId)');
        uploadedIds.add(previousId);
        continue;
      }
      final result = await _uploadAttachmentBinary(
        noteId: noteId,
        bytes: file.bytes,
        fileName: file.name,
        isInline: file.isImage,
        attachmentId: preservedAttachmentId,
      );
      if (result.ok && result.attachmentId != null) {
        if (preservedAttachmentId == null) {
          await _repo?.recordAttachmentUpload(url, result.attachmentId!);
        }
        _pendingAttachmentFiles.remove(url);
        if (preservedAttachmentId == null) {
          content = content.replaceAll(
            '($url)',
            '(attachment:${result.attachmentId})',
          );
        }
        uploadedIds.add(result.attachmentId!);
      } else {
        failedNames.add(file.name);
      }
    }
    if (content != note.content) {
      await _applyLocalUpsert(note.copyWith(content: content, needsSync: true));
    }
    return content;
  }

  /// Intento de creación remota. Devuelve el UUID real del backend (201/200) o
  /// null. No bloquea el guardado local: si el backend falla, solo se imprime
  /// el error (offline-first).
  ///
  /// Idempotencia (Fase 1 §P1): [idempotencyKey] viaja como `X-Idempotency-Key`
  /// y debe ser ESTABLE entre reintentos y acompañar SIEMPRE al MISMO payload.
  /// El backend reclama la clave antes de tocar PG/Drive, de modo que
  /// misma clave + mismo payload => replay del recurso ya creado (sin segunda
  /// fila ni segundo archivo); misma clave + payload distinto => 409. Por eso un
  /// 409 NUNCA dispara aquí una creación independiente (evitaría duplicados):
  /// se devuelve null y se reintenta más tarde con la misma intención.
  Future<String?> _createNoteOnBackend({
    required String title,
    required String content,
    required String visibility,
    String? subjectId,
    List<String> tags = const <String>[],
    String? idempotencyKey,
  }) {
    final key = idempotencyKey ?? '';
    if (key.isEmpty) {
      return _postCreate(
        title: title,
        content: content,
        visibility: visibility,
        subjectId: subjectId,
        tags: tags,
        idempotencyKey: null,
      );
    }
    if (!_sessionStillOwner()) return Future.value(null);
    final scopedKey = _inflightKey(key);
    final inflight = _inflightCreates[scopedKey];
    if (inflight != null) return inflight;
    final future = _postCreate(
      title: title,
      content: content,
      visibility: visibility,
      subjectId: subjectId,
      tags: tags,
      idempotencyKey: key,
    );
    _inflightCreates[scopedKey] = future;
    return future.whenComplete(() {
      if (identical(_inflightCreates[scopedKey], future)) {
        _inflightCreates.remove(scopedKey);
      }
    });
  }

  Future<String?> _postCreate({
    required String title,
    required String content,
    required String visibility,
    String? subjectId,
    List<String> tags = const <String>[],
    String? idempotencyKey,
  }) async {
    final url = '$notesBaseUrl/notes';
    final body = <String, dynamic>{
      'title': title,
      'content': content,
      'visibility': visibility,
      'tags': tags,
      if (subjectId != null && subjectId.trim().isNotEmpty)
        'subject_id': subjectId.trim(),
    };
    debugPrint(
      '[Notes] POST titleChars=${title.length} contentChars=${content.length} '
      'idem=${idempotencyKey != null && idempotencyKey.isNotEmpty}',
    );
    try {
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .post(
                Uri.parse(url),
                headers: {
                  ..._authHeaders(),
                  if (idempotencyKey != null && idempotencyKey.isNotEmpty)
                    'X-Idempotency-Key': idempotencyKey,
                },
                body: jsonEncode(body),
              )
              .timeout(_kCreateTimeout),
        ),
      );
      debugPrint('[Notes] POST /notes status=${res.statusCode}');
      if (res.statusCode == 201 || res.statusCode == 200) {
        try {
          final data = jsonDecode(utf8.decode(res.bodyBytes));
          final newId = data['note_id'] as String?;
          if (newId != null &&
              RegExp(
                r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
              ).hasMatch(newId)) {
            _ownedNoteIds.add(newId);
            _versions[newId] = (data['version'] as num?)?.toInt() ?? 1;
            debugPrint('[Notes] POST /notes note_ready=$newId');
            return newId;
          }
        } catch (_) {}
      } else if (res.statusCode == 409) {
        // Claim en progreso o clave reutilizada con payload distinto: se
        // reintentará con la misma intención, nunca con una creación nueva.
        debugPrint(
          '[Notes] POST /notes 409 idempotencia -> reintento diferido',
        );
      }
    } catch (e) {
      debugPrint('[Notes] POST /notes status=error offline_or_failed');
    }
    return null;
  }

  /// Clave de idempotencia estable derivada del id local persistente: el mismo
  /// id produce la misma clave en cada reintento y tras reiniciar la app.
  String _createKeyFor(String tempId) => 'flutter-note-create-$tempId';

  /// Serializa el payload original de creación (la "intención") a JSON para
  /// persistirlo junto a la nota local.
  String _encodeCreateSnapshot(
    String title,
    String content,
    String visibility,
    String? subjectId,
    List<String> tags,
  ) => jsonEncode(<String, dynamic>{
    'title': title,
    'content': content,
    'visibility': visibility,
    'tags': tags,
    if (subjectId != null && subjectId.trim().isNotEmpty)
      'subject_id': subjectId.trim(),
  });

  /// Obtiene (o crea y persiste la primera vez) la intención de creación de una
  /// nota local: la clave idempotente y el snapshot congelado del payload.
  ///
  /// El payload se congela porque el backend hashea (clave+payload): enviar
  /// contenido editado con la misma clave daría 409 y obligaría a crear una
  /// segunda nota. Si el usuario edita mientras el CREATE sigue pendiente, se
  /// crea con este snapshot y luego se aplica un PATCH con el contenido vigente.
  Future<_CreateIntent> _ensureCreateIntent(
    LocalNote note, {
    String? subjectId,
  }) async {
    final existingKey = note.createKey;
    final existingSnapshot = note.createSnapshot;
    if (existingKey != null &&
        existingKey.isNotEmpty &&
        existingSnapshot != null &&
        existingSnapshot.isNotEmpty) {
      try {
        final map = jsonDecode(existingSnapshot) as Map<String, dynamic>;
        return _CreateIntent(
          key: existingKey,
          title: map['title'] as String? ?? note.title,
          content:
              map['content'] as String? ??
              _withoutPendingAttachments(note.content),
          visibility: map['visibility'] as String? ?? note.visibility,
          subjectId: map['subject_id'] as String?,
          tags: (map['tags'] as List? ?? _decodeStoredNoteTags(note.tagsJson))
              .whereType<String>()
              .toList(growable: false),
        );
      } catch (_) {
        // Snapshot corrupto: se reutiliza la MISMA clave con el payload actual.
        // Si un intento previo usó otro payload, el backend responderá 409 y no
        // se creará un duplicado (nunca se genera una clave nueva a ciegas).
      }
    }
    final key = (existingKey != null && existingKey.isNotEmpty)
        ? existingKey
        : _createKeyFor(note.id);
    final snapshotContent = _withoutPendingAttachments(note.content);
    final snapshot = _encodeCreateSnapshot(
      note.title,
      snapshotContent,
      note.visibility,
      subjectId,
      _decodeStoredNoteTags(note.tagsJson),
    );
    if (!_useMemoryFallback && _repo != null) {
      try {
        await _repo!.setPendingCreate(note.id, key: key, snapshot: snapshot);
      } catch (_) {}
    } else {
      final i = _memoryFallback.indexWhere((n) => n.id == note.id);
      if (i >= 0) {
        _memoryFallback[i] = _memoryFallback[i].copyWith(
          createKey: Value(key),
          createSnapshot: Value(snapshot),
        );
      }
    }
    return _CreateIntent(
      key: key,
      title: note.title,
      content: snapshotContent,
      visibility: note.visibility,
      subjectId: subjectId,
      tags: _decodeStoredNoteTags(note.tagsJson),
    );
  }

  /// Crea una nota local (id sin UUID) en el backend de forma idempotente:
  /// garantiza que cada reintento reutilice la misma clave y el mismo payload.
  Future<String?> _createLocalNoteIdempotent(
    LocalNote note, {
    String? subjectId,
  }) async {
    final intent = await _ensureCreateIntent(note, subjectId: subjectId);
    return _createNoteOnBackend(
      title: intent.title,
      content: intent.content,
      visibility: intent.visibility,
      subjectId: intent.subjectId,
      tags: intent.tags,
      idempotencyKey: intent.key,
    );
  }

  /// Reemplaza el id temporal (timestamp) por el UUID real del backend en
  /// Drift/memoria y migra el estado interactivo (likes/saved/tags) para que
  /// PATCH/DELETE usen el UUID válido de Postgres.
  ///
  /// La escritura en SQLite NO depende de `mounted`: si el usuario cambió de
  /// ventana mientras el POST seguía en vuelo, la fila temporal debe
  /// promoverse igual. Antes se abortaba con la pantalla desmontada y la fila
  /// temporal convivía con la remota que traía el siguiente GET /notes/me
  /// (nota duplicada, incluso tras reiniciar la app).
  Future<void> _replaceLocalId(String tempId, String realId) async {
    _ownedNoteIds.add(realId);
    _remoteIds[tempId] = realId;
    // Borrada localmente mientras el CREATE estaba en vuelo: el backend ya la
    // creó, así que el borrado se traslada al UUID real (tombstone + DELETE)
    // para que el GET siguiente no la resucite.
    if (await _isTombstoned(tempId)) {
      await _forwardDeleteToRemote(tempId, realId);
      return;
    }
    LocalNote? current;
    if (_useMemoryFallback || _repo == null) {
      final i = _memoryFallback.indexWhere((n) => n.id == tempId);
      if (i < 0) return;
      current = _memoryFallback[i];
    } else {
      try {
        current = await _repo!.promoteTempNote(
          tempId,
          realId,
          version: _versions[realId],
        );
      } catch (e) {
        debugPrint('[Notes] promote temp=$tempId real=$realId falló: $e');
        // Recuperación de una promoción fallida: no dejar que el GET posterior
        // muestre simultáneamente la fila temporal y la remota.
        try {
          final temp = await _repo!.getNoteById(tempId);
          if (temp != null) {
            current = LocalNote(
              id: realId,
              version: _versions[realId] ?? temp.version,
              title: temp.title,
              content: temp.content,
              visibility: temp.visibility,
              tagsJson: temp.tagsJson,
              updatedAt: temp.updatedAt,
              ownerUserId: temp.ownerUserId ?? _ownerId(),
              needsSync: true,
            );
            await _repo!.upsertNote(current!);
            await _repo!.deleteNote(tempId);
          }
        } catch (fallbackError) {
          debugPrint(
            '[Notes] fallback promote temp=$tempId real=$realId falló: $fallbackError',
          );
        }
      }
      // null: otra sincronización ya la promovió (o el usuario la borró justo
      // ahora). En ambos casos no hay fila temporal que renombrar.
      if (current == null) {
        if (await _isTombstoned(tempId)) {
          await _forwardDeleteToRemote(tempId, realId);
        }
        return;
      }
    }
    // El pipeline sigue en curso: el Future y el badge ahora responden por
    // el UUID real (se conserva también la llave tempId hasta el cleanup).
    if (_pendingNoteSyncs.containsKey(tempId)) {
      _pendingNoteSyncs[realId] = _pendingNoteSyncs[tempId]!;
    }
    if (_noteSyncState.containsKey(tempId)) {
      _noteSyncState[realId] = _noteSyncState[tempId]!;
    }
    final renamed = LocalNote(
      id: realId,
      version: _versions[realId] ?? current.version,
      title: current.title,
      content: current.content,
      visibility: current.visibility,
      tagsJson: current.tagsJson,
      updatedAt: current.updatedAt,
      ownerUserId: current.ownerUserId,
      needsSync: current.needsSync,
    );
    _latestNotes[realId] = renamed;
    void migrate() {
      if (_likesCount.containsKey(tempId)) {
        _likesCount[realId] = _likesCount.remove(tempId)!;
      }
      if (_isLiked.containsKey(tempId)) {
        _isLiked[realId] = _isLiked.remove(tempId)!;
      }
      if (_isSaved.containsKey(tempId)) {
        _isSaved[realId] = _isSaved.remove(tempId)!;
      }
      if (_noteTags.containsKey(tempId)) {
        _noteTags[realId] = _noteTags.remove(tempId)!;
      }
      if (_useMemoryFallback || _repo == null) {
        final i = _memoryFallback.indexWhere((n) => n.id == tempId);
        if (i >= 0) {
          _memoryFallback[i] = renamed;
        } else if (!_memoryFallback.any((n) => n.id == realId)) {
          _memoryFallback.insert(0, renamed);
        }
      }
    }

    if (mounted) {
      setState(migrate);
      await _applySearch(_currentQuery);
    } else {
      migrate();
    }
  }

  /// true si [id] fue borrado localmente (memoria o tombstone persistente).
  Future<bool> _isTombstoned(String id) async {
    if (_deletedNoteIds.contains(id)) return true;
    if (_useMemoryFallback || _repo == null) return false;
    try {
      return await _repo!.hasTombstone(id);
    } catch (_) {
      return false;
    }
  }

  /// El usuario borró la nota temporal [tempId] mientras su CREATE seguía en
  /// vuelo y el backend terminó creándola como [realId]: se registra el
  /// tombstone del UUID real y se intenta el DELETE remoto. Si falla, queda
  /// `remotePending` y REFRESCAR lo reintenta; mientras tanto el tombstone
  /// impide que GET /notes/me la vuelva a mostrar.
  Future<void> _forwardDeleteToRemote(String tempId, String realId) async {
    if (!_sessionStillOwner()) return;
    _deletedNoteIds.add(realId);
    _ownedNoteIds.remove(realId);
    _remoteIds.remove(tempId);
    if (!_useMemoryFallback && _repo != null) {
      try {
        await _repo!.addTombstone(
          id: realId,
          ownerUserId: _ownerId(),
          remotePending: true,
        );
        await _repo!.deleteNote(realId);
        await _repo!.deleteNote(tempId);
      } catch (_) {}
    }
    final res = await _deleteNoteRemoteById(realId);
    if (!_useMemoryFallback && _repo != null) {
      try {
        // El tombstone temporal ya cumplió: el borrado vive ahora en realId.
        await _repo!.updateTombstone(tempId, remotePending: false);
        if (res.ok || res.status == 404) {
          await _repo!.updateTombstone(realId, remotePending: false);
        } else {
          await _repo!.updateTombstone(
            realId,
            remotePending: true,
            lastError: res.message ?? res.code,
          );
        }
      } catch (_) {}
    }
    debugPrint(
      '[Notes] CREATE temp=$tempId borrada en vuelo -> DELETE real=$realId '
      'status=${res.status}',
    );
  }

  /// Oculta de inmediato una nota temporal con CREATE sin confirmar que el
  /// usuario borró. La fila se conserva (con su clave y snapshot) bajo un
  /// tombstone `remotePending` hasta saber si el backend la llegó a crear.
  Future<void> _hidePendingCreate(LocalNote note) async {
    void hide() {
      _deletedNoteIds.add(note.id);
      _filtered.removeWhere((n) => n.id == note.id);
      _latestNotes.remove(note.id);
      _noteSyncState.remove(note.id);
    }

    if (mounted) {
      setState(hide);
    } else {
      hide();
    }
    try {
      await _repo!.addTombstone(
        id: note.id,
        ownerUserId: note.ownerUserId ?? _ownerId(),
        remotePending: true,
        lastError: 'pending_create',
      );
    } catch (_) {}
    await _applySearch(_currentQuery);
  }

  /// Resuelve una nota temporal borrada cuyo CREATE no se confirmó: reenvía
  /// la MISMA intención (replay si el backend ya la creó) y borra el UUID real.
  /// Sin conexión queda pendiente y se reintenta en la próxima sincronización.
  Future<void> _settleDeletedPendingCreate(LocalNote note) async {
    final token = SessionManager.token;
    if (token == null || token.isEmpty || !_sessionStillOwner()) return;
    // El pipeline del diálogo sigue en vuelo: su _replaceLocalId verá el
    // tombstone y trasladará el borrado al UUID real.
    if (_pendingNoteSyncs.containsKey(note.id)) return;
    final intent = await _ensureCreateIntent(note);
    final realId = await _createNoteOnBackend(
      title: intent.title,
      content: intent.content,
      visibility: intent.visibility,
      subjectId: intent.subjectId,
      tags: intent.tags,
      idempotencyKey: intent.key,
    );
    if (realId == null || realId.isEmpty || !_sessionStillOwner()) return;
    await _forwardDeleteToRemote(note.id, realId);
  }

  Map<String, String> _authHeaders() {
    if (!_sessionStillOwner()) {
      throw StateError('La sesión de esta pantalla cambió');
    }
    final headers = <String, String>{'Content-Type': 'application/json'};
    final token = SessionManager.token;
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  /// Registra contra la nota recién creada los adjuntos que ya viven en Drive:
  /// POST /notes/{id}/attachments con el external_file_id devuelto por
  /// /notes/upload. Best-effort: si falla, la URL de Drive ya quedó incrustada
  /// en el Markdown y el guardado local no se revierte.
  Future<Map<String, String>> _linkAttachmentsToNote(
    String noteId,
    List<_DriveUploadResult> attachments,
  ) async {
    final references = <String, String>{};
    if (attachments.isEmpty ||
        !RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(noteId)) {
      return references;
    }
    for (final att in attachments) {
      final externalId = att.externalFileId;
      if (externalId == null || externalId.isEmpty) continue;
      try {
        final res = await AuthedHttp.run(
          () => _withNotesClient(
            (client) => client
                .post(
                  Uri.parse('$notesBaseUrl/notes/$noteId/attachments'),
                  headers: _authHeaders(),
                  body: jsonEncode(<String, dynamic>{
                    'external_file_id': externalId,
                    'file_name': att.fileName,
                    'file_type': att.fileType,
                    'file_size_bytes': att.fileSizeBytes,
                    'is_inline': att.isInline,
                  }),
                )
                .timeout(const Duration(seconds: 8)),
          ),
        );
        if (res.statusCode == 201) {
          final data =
              jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
          final id = data['attachment_id'] as String?;
          if (id != null && att.fileUrl != null) {
            references[att.fileUrl!] = 'attachment:$id';
          }
        } else {
          if (mounted) {
            showAppErrorDialog(
              context,
              message:
                  'El apunte se conservó, pero no se pudo vincular ${att.fileName ?? 'el archivo'}.',
            );
          }
          debugPrint(
            '[Notes] CREATE remote=$noteId link=failed status=${res.statusCode}',
          );
        }
      } catch (e) {
        if (mounted) {
          showAppErrorDialog(
            context,
            message:
                'El apunte se conservó, pero no se pudo vincular ${att.fileName ?? 'el archivo'}.',
          );
        }
      }
    }
    return references;
  }

  /// Lectura híbrida: GET /notes/:id. 200 trae content/title del Drive del autor.
  Future<_RemoteResult> _fetchHybridContent(LocalNote note) async {
    if (!_isRemoteNote(note.id)) {
      return const _RemoteResult(ok: true, status: 200);
    }
    final url = '$notesBaseUrl/notes/${note.id}';
    try {
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .get(Uri.parse(url), headers: _authHeaders())
              .timeout(const Duration(seconds: 8)),
        ),
      );
      if (res.statusCode == 200) {
        final data =
            jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final version = (data['version'] as num?)?.toInt();
        final local = await _repo?.getNoteById(note.id);
        if (local?.needsSync == true) {
          // Mantener edición/adjuntos locales mientras falla PATCH. La respuesta
          // al editor combina metadata remota con el borrador durable.
          return _RemoteResult(
            ok: true,
            status: 200,
            data: {...data, 'title': local!.title, 'content': local.content},
          );
        }
        if (version != null) _versions[note.id] = version;
        await _applyLocalUpsert(
          note.copyWith(
            title: data['title'] as String? ?? note.title,
            content: data['content'] as String? ?? note.content,
            version: Value(version),
          ),
        );
        debugPrint(
          '[Notes] GET id=${note.id} owner=${data['user_id']} version=$version status=200',
        );
        return _RemoteResult(ok: true, status: 200, data: data);
      }
      final parsed = _parseBackendError(utf8.decode(res.bodyBytes));
      final result = _RemoteResult(
        ok: false,
        status: res.statusCode,
        code: parsed['code'],
        message: parsed['message'],
      );
      // Una nota cuyo archivo ya no es accesible en Drive sigue teniendo una
      // copia local editable. Marcarla pendiente aquí evita que el siguiente
      // guardado vuelva a tratarla como una nota remota sincronizada.
      if (_isDriveUnavailable(result)) {
        await _applyLocalUpsert(note.copyWith(needsSync: true));
        _noteSyncState[note.id] = _NoteSyncState.error;
        if (mounted) setState(() {});
      }
      return result;
    } catch (e) {
      return _RemoteResult(ok: false, status: -1, message: e.toString());
    }
  }

  /// Edición sincronizada: PATCH /notes/:id con {title, content}.
  /// [visibility] solo se envía cuando cambia: el backend recalcula los
  /// permisos de Drive (anyone/reader) al recibirla, así que se evita hacerlo
  /// en cada guardado de texto.
  Future<_RemoteResult> _patchNoteRemote(
    LocalNote note,
    String title,
    String content, {
    String? visibility,
    List<String>? tags,
  }) async {
    final url = '$notesBaseUrl/notes/${note.id}';
    var version = _versions[note.id] ?? note.version;
    if (version == null) {
      final read = await _fetchHybridContent(note);
      if (!read.ok) return read;
      version = _versions[note.id];
    }
    if (version == null || version < 1) {
      debugPrint('[Notes] PATCH blocked id=${note.id} code=missing_version');
      return const _RemoteResult(ok: false, status: 0, code: 'missing_version');
    }
    final body = <String, Object>{
      'title': title,
      'content': content,
      'version': version,
      'visibility': ?visibility,
      'tags': ?tags,
    };
    final operationId =
        'note-${note.id}-${DateTime.now().microsecondsSinceEpoch}';
    debugPrint(
      '[Notes] PATCH id=${note.id} owner=${note.ownerUserId} version=$version titleChars=${title.length} contentChars=${content.length}',
    );
    try {
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .patch(
                Uri.parse(url),
                headers: {..._authHeaders(), 'X-Idempotency-Key': operationId},
                body: jsonEncode(body),
              )
              .timeout(const Duration(seconds: 30)),
        ),
      );
      if (res.statusCode == 200) {
        final data =
            jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final next = (data['version'] as num?)?.toInt();
        if (next != null) _versions[note.id] = next;
        debugPrint('[Notes] PATCH id=${note.id} status=200 version=$next');
        return _RemoteResult(ok: true, status: 200, data: data);
      }
      final parsed = _parseBackendError(utf8.decode(res.bodyBytes));
      debugPrint(
        '[Notes] PATCH id=${note.id} status=${res.statusCode} code=${parsed['code']} version=$version',
      );
      return _RemoteResult(
        ok: false,
        status: res.statusCode,
        code: parsed['code'],
        message: parsed['message'],
      );
    } catch (e) {
      return _RemoteResult(ok: false, status: -1, message: e.toString());
    }
  }

  /// Borrado en cascada: DELETE /notes/:id. Éxito con 200 o 204.
  Future<_RemoteResult> _deleteNoteRemote(LocalNote note) =>
      _deleteNoteRemoteById(note.id);

  Future<_RemoteResult> _deleteNoteRemoteById(String id) async {
    final url = '$notesBaseUrl/notes/$id';
    try {
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .delete(Uri.parse(url), headers: _authHeaders())
              // 30s (no 8s): el backend borra PG + todos los Drive best-effort
              // en el mismo request; con varios adjuntos supera 8s y un
              // timeout corto fingiría error aunque el borrado prosiga.
              .timeout(const Duration(seconds: 30)),
        ),
      );
      debugPrint('[Notes] DELETE NOTE note=$id status=${res.statusCode}');
      if (res.statusCode == 200 || res.statusCode == 204) {
        return _RemoteResult(ok: true, status: res.statusCode);
      }
      final parsed = _parseBackendError(utf8.decode(res.bodyBytes));
      return _RemoteResult(
        ok: false,
        status: res.statusCode,
        code: parsed['code'],
        message: parsed['message'],
      );
    } catch (e) {
      return _RemoteResult(ok: false, status: -1, message: e.toString());
    }
  }

  /// ¿Puede el usuario actual editar/borrar esta nota? El backend es quien lo
  /// impone (403 si no es autor); aquí se decide visibilidad de los botones.
  bool _isMine(LocalNote note) {
    if (_ownedNoteIds.contains(note.id)) return true;
    final ownerId = _ownerId();
    if (ownerId != null && note.ownerUserId == ownerId) return true;
    return !note.id.contains('-');
  }

  /// Future del pipeline de creación si sigue en curso para [id]
  /// (tempId o UUID real). Null cuando ya terminó: quien abre no espera.
  Future<void>? _pendingSyncFor(String id) {
    if (_noteSyncState[id] != _NoteSyncState.syncing) return null;
    final direct = _pendingNoteSyncs[id];
    if (direct != null) return direct;
    for (final entry in _remoteIds.entries) {
      if (entry.value == id) {
        final viaTemp = _pendingNoteSyncs[entry.key];
        if (viaTemp != null &&
            _noteSyncState[entry.key] == _NoteSyncState.syncing) {
          return viaTemp;
        }
      }
    }
    return null;
  }

  /// Etiqueta del badge de sincronización en la tarjeta, o null si no aplica.
  String? _syncBadgeFor(String id, {LocalNote? note}) {
    switch (_noteSyncState[id]) {
      case _NoteSyncState.syncing:
        return 'SINCRONIZANDO…';
      case _NoteSyncState.error:
        return 'LOCAL';
      default:
        return (note?.needsSync ?? _latestNotes[id]?.needsSync ?? false)
            ? 'LOCAL'
            : null;
    }
  }

  /// Nota vigente por id (caché, memoria o Drift). Null si ya no existe.
  Future<LocalNote?> _currentNoteById(String id) async {
    if (_useMemoryFallback || _repo == null) {
      for (final n in _memoryFallback) {
        if (n.id == id) return n;
      }
      return _latestNotes[id];
    }
    try {
      final stored = await _repo!.getNoteById(id);
      if (stored != null) {
        _latestNotes[id] = stored;
        return stored;
      }
    } catch (_) {}
    return _latestNotes[id];
  }

  /// true si el resultado indica nota no disponible en Drive (404/403 Drive,
  /// code note_unavailable o mensaje "no disponible").
  bool _isDriveUnavailable(_RemoteResult r) {
    if (r.code == 'note_unavailable') return true;
    final message = (r.message ?? '').toLowerCase();
    if (message.contains('no disponible')) return true;
    if (r.status == 403 &&
        message.contains('google drive') &&
        (message.contains('conecte') || message.contains('renueve'))) {
      return true;
    }
    return r.status == 404 && r.code != 'note_deleted';
  }

  /// Persiste [note] localmente. La escritura en SQLite ocurre aunque la
  /// pantalla ya se haya desmontado (p. ej. PATCH que termina después de
  /// cambiar de ventana): solo el repintado depende de `mounted`. Antes se
  /// descartaba y la copia local quedaba con placeholders ya subidos, que el
  /// siguiente REFRESCAR volvía a subir (adjunto duplicado).
  Future<void> _applyLocalUpsert(LocalNote note) async {
    _latestNotes[note.id] = note;
    if (_useMemoryFallback || _repo == null) {
      void apply() {
        final i = _memoryFallback.indexWhere((n) => n.id == note.id);
        if (i >= 0) {
          _memoryFallback[i] = note;
        } else {
          _memoryFallback.insert(0, note);
        }
      }

      if (mounted) {
        setState(apply);
      } else {
        apply();
      }
    } else {
      try {
        await _repo!.upsertNote(_stampOwner(note));
      } catch (_) {}
    }
    await _applySearch(_currentQuery);
  }

  Future<void> _applyLocalDelete(
    LocalNote note, {
    bool remotePending = false,
    String? lastError,
  }) async {
    // El tombstone y el borrado en SQLite se aplican aunque la pantalla ya no
    // esté montada (DELETE que responde tras cambiar de ventana); si no, la
    // nota borrada en el servidor seguía en la base local.
    void forget() {
      // Tombstone (memoria + persistente §P3): la nota borrada no reaparece.
      _deletedNoteIds.add(note.id);
      _filtered.removeWhere((n) => n.id == note.id);
      _latestNotes.remove(note.id);
      _versions.remove(note.id);
      _ownedNoteIds.remove(note.id);
      _remoteIds.removeWhere(
        (key, value) => key == note.id || value == note.id,
      );
      _noteTags.remove(note.id);
      _likesCount.remove(note.id);
      _isLiked.remove(note.id);
      _isSaved.remove(note.id);
      _memoryFallback.removeWhere((n) => n.id == note.id);
    }

    if (mounted) {
      setState(forget);
    } else {
      forget();
    }
    if (!_useMemoryFallback && _repo != null) {
      try {
        // Persistir ANTES de borrar la fila: si el proceso muere justo después,
        // el tombstone sigue bloqueando la resurrección y conserva el reintento.
        await _repo!.addTombstone(
          id: note.id,
          ownerUserId: note.ownerUserId ?? _ownerId(),
          remotePending: remotePending,
          lastError: lastError,
        );
      } catch (_) {}
      try {
        await _repo!.deleteNote(note.id);
      } catch (_) {
        // Keep the successful server deletion reflected in the current list.
        return;
      }
    }
    await _applySearch(_currentQuery);
  }

  /// Al crear, la etiqueta se deriva de la visibilidad ('General'/'Privado').
  /// Si la nota cambia de visibilidad y conserva esa etiqueta automática, se
  /// actualiza; una etiqueta distinta (p. ej. 'Desde PDF') no se toca.
  void _syncAutoTag(String id, String visibility) {
    final current = _noteTags[id];
    if (current != null && current != 'General' && current != 'Privado') {
      return;
    }
    _noteTags[id] = visibility == 'public' ? 'General' : 'Privado';
    if (mounted) setState(() {});
  }

  /// Guarda edición: solo con 200 actualiza local y reporta sincronizado.
  Future<_EditSaveOutcome> _saveEditFlow(
    LocalNote note,
    String title,
    String content,
    String visibility,
    List<String>? tags,
  ) async {
    final remoteId = _remoteIds[note.id];
    if (remoteId != null) {
      note = _latestNotes[remoteId] ?? note.copyWith(id: remoteId);
    }
    final visibilityChanged = visibility != note.visibility;
    final tagsChanged = tags != null;
    final tagsJson = tags == null ? null : jsonEncode(tags);
    final localMode =
        !_isRemoteNote(note.id) ||
        note.needsSync ||
        _noteSyncState[note.id] == _NoteSyncState.error;
    if (localMode) {
      await _applyLocalUpsert(
        note.copyWith(
          title: title,
          content: content,
          visibility: visibility,
          tagsJson: tagsJson == null ? const Value.absent() : Value(tagsJson),
          updatedAt: DateTime.now(),
          needsSync: _isRemoteNote(note.id) || note.needsSync,
        ),
      );
      if (visibilityChanged) _syncAutoTag(note.id, visibility);
      return _EditSaveOutcome.synced;
    }
    final remote = await _patchNoteRemote(
      note,
      title,
      content,
      visibility: visibilityChanged ? visibility : null,
      tags: tags,
    );
    if (remote.ok) {
      // Se guarda la visibilidad que confirma el servidor (fuente de verdad).
      final savedVisibility =
          remote.data?['visibility'] as String? ?? visibility;
      final remoteTags = remote.data?['tags'];
      final savedTagsJson = remoteTags is List
          ? jsonEncode(remoteTags.whereType<String>().toList())
          : (tagsChanged ? tagsJson : note.tagsJson);
      await _applyLocalUpsert(
        LocalNote(
          needsSync: false,
          id: note.id,
          version: _versions[note.id],
          ownerUserId: note.ownerUserId,
          title: remote.data?['title'] as String? ?? title,
          content: content,
          visibility: savedVisibility,
          tagsJson: savedTagsJson,
          updatedAt: DateTime.now(),
        ),
      );
      if (savedVisibility != note.visibility) {
        _syncAutoTag(note.id, savedVisibility);
      }
      // La nota volvió a quedar sincronizada: se retira el badge de error.
      _noteSyncState.remove(note.id);
      if (mounted) setState(() {});
      return _EditSaveOutcome.synced;
    }
    if (remote.status == 409) return _EditSaveOutcome.conflict;
    if (remote.code == 'missing_version') {
      return _EditSaveOutcome.missingVersion;
    }
    if (_isDriveUnavailable(remote)) {
      await _applyLocalUpsert(
        note.copyWith(
          title: title,
          content: content,
          visibility: visibility,
          tagsJson: tagsJson == null ? const Value.absent() : Value(tagsJson),
          updatedAt: DateTime.now(),
          needsSync: true,
        ),
      );
      _noteSyncState[note.id] = _NoteSyncState.error;
      return _EditSaveOutcome.synced;
    }
    if (remote.status == -1) return _EditSaveOutcome.offline;
    if (remote.status == 403 && remote.code == 'forbidden') {
      return _EditSaveOutcome.forbidden;
    }
    if (_isDriveUnavailable(remote)) return _EditSaveOutcome.unavailable;
    return _EditSaveOutcome.error;
  }

  /// Clona una nota ajena (guardada o pública) a la BD y el Drive propios:
  /// POST /notes/:id/copy vía [NotesApi.copyNote]. Con 201 registra el nuevo
  /// id en _ownedNoteIds y refresca la lista local con la copia. Si el autor
  /// borró el original, el backend responde 410 note_deleted.
  Future<_RemoteResult> _cloneFlow(LocalNote note) async {
    final realId = _remoteIds[note.id] ?? note.id;
    try {
      final copy = await _withNotesClient(
        (client) => NoteCopyRunner.start(
          NotesApi(client: client, baseUrl: notesBaseUrl),
          realId,
          idempotencyKey:
              'copy-$realId-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      _ownedNoteIds.add(copy.noteId);
      _versions[copy.noteId] = copy.version;
      if (!_useMemoryFallback && _repo != null) {
        await _syncFromBackend();
      }
      await _applySearch(_currentQuery);
      if (mounted) setState(() {});
      return const _RemoteResult(ok: true, status: 201);
    } on NotesApiException catch (e) {
      return _RemoteResult(
        ok: false,
        status: e.statusCode ?? -1,
        code: e.code,
        message: e.message,
      );
    } catch (e) {
      return _RemoteResult(ok: false, status: -1, message: e.toString());
    }
  }

  /// Borra en backend y, con 200/204, elimina local. Con 404 (el recurso ya no
  /// existe en el backend) también limpia local para no dejar la referencia bloqueada.
  Future<_RemoteResult> _deleteFlow(LocalNote note) async {
    final fresh = await _currentNoteById(note.id);
    if (fresh != null) note = fresh;
    final realId = _remoteIds[note.id];
    if (realId != null) {
      note = _latestNotes[realId] ?? note.copyWith(id: realId);
    }
    if (!_isRemoteNote(note.id)) {
      // Nota local cuyo CREATE ya se intentó (tiene intención persistida): el
      // backend pudo crearla aunque el cliente no recibiera la respuesta
      // (timeout). Borrar solo la fila temporal la dejaba viva en el servidor
      // y el siguiente GET /notes/me la resucitaba. Se oculta con un
      // tombstone pendiente que CONSERVA la intención y se resuelve: replay de
      // la misma clave -> UUID real -> DELETE remoto.
      LocalNote? stored;
      if (!_useMemoryFallback && _repo != null) {
        try {
          stored = await _repo!.getNoteById(note.id);
        } catch (_) {}
      }
      if (stored != null && (stored.createKey ?? '').isNotEmpty) {
        await _hidePendingCreate(stored);
        await _settleDeletedPendingCreate(stored);
        return const _RemoteResult(ok: true, status: 204);
      }
      await _applyLocalDelete(note);
      return const _RemoteResult(ok: true, status: 204);
    }
    final localOnly =
        note.needsSync || _noteSyncState[note.id] == _NoteSyncState.error;
    if (localOnly) {
      await _applyLocalDelete(
        note,
        remotePending: true,
        lastError: 'local_delete_pending',
      );
      _notifySnack(
        'El apunte se quitó de este equipo; también se borrará del servidor y de los grupos al reconectar Drive.',
      );
      return const _RemoteResult(ok: true, status: 202);
    }
    final remote = await _deleteNoteRemote(note);
    if (remote.ok) {
      await _applyLocalDelete(note);
      if (!mounted) return remote;
      setState(() {});
      return remote;
    }
    if (remote.status == 404) {
      await _applyLocalDelete(note);
      if (!mounted) return const _RemoteResult(ok: true, status: 404);
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.border,
          content: Text(
            'El apunte ya no existía en el servidor; se eliminó la copia local.',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      );
      return const _RemoteResult(ok: true, status: 404);
    }
    // Sin conexión (offline-first §P3): el borrado local se aplica de inmediato
    // y se encola en un tombstone persistente. El siguiente REFRESCAR /
    // SINCRONIZAR DRIVE reintenta el DELETE remoto de forma idempotente.
    if (remote.status == -1) {
      await _applyLocalDelete(
        note,
        remotePending: true,
        lastError: remote.message ?? remote.code ?? 'offline',
      );
      if (!mounted) return const _RemoteResult(ok: true, status: 202);
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: AppColors.border,
          content: Text(
            'El apunte se eliminó de este equipo; se borrará del servidor al recuperar la conexión.',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      );
      return const _RemoteResult(ok: true, status: 202);
    }
    return remote;
  }

  void _onSearchChanged(String query) {
    final hadId = extractNoteId(_currentQuery) != null;
    _currentQuery = query;
    // El aviso "Buscar por ID" aparece/desaparece al instante al pegar un
    // UUID o un enlace que lo contenga, sin esperar el debounce del FTS.
    if (hadId != (extractNoteId(query) != null)) setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _applySearch(query);
    });
  }

  Future<void> _applySearch(String query) async {
    // Desmontada: no hay lista que repintar (evita consultas inútiles).
    if (!mounted) return;
    try {
      List<LocalNote> base;
      if (_useMemoryFallback) {
        base = List.from(_memoryFallback);
      } else {
        base = await _repo!.searchNotesFts(query, ownerId: _ownerId());
        // Si la búsqueda FTS devuelve vacío con query vacío, usar getAll
        if (query.trim().isEmpty) {
          base = await _repo!.getAllNotes(ownerId: _ownerId());
        }
      }
      final filtered = _applyFilters(base, query, _selectedFilter);
      if (mounted) setState(() => _filtered = filtered);
    } catch (e) {
      debugPrint('Search error: $e');
      if (mounted) setState(() => _filtered = []);
    }
  }

  List<LocalNote> _applyFilters(
    List<LocalNote> notes,
    String query,
    String filter,
  ) {
    var res = notes.where((n) => !_deletedNoteIds.contains(n.id)).toList();
    // Filtro de materia academic (UX-05, lado cliente): título con prefijo
    // "[CODE] " (insensible a caso). No toca FTS: evita sintaxis MATCH.
    final subject = _subjectFilter;
    if (subject != null && subject.isNotEmpty) {
      res = res.where((n) => noteMatchesSubjectCode(n.title, subject)).toList();
    }
    // Con sesión y fallo de backend, se ocultan (sin borrar) solo los
    // ejemplos verificables id+título. Nunca se presentan como reales.
    final token = SessionManager.token;
    final hasSession = token != null && token.isNotEmpty;
    if (hasSession && _backendError != null && res.isNotEmpty) {
      final before = res.length;
      res = res.where((n) => !_isKnownDemo(n)).toList();
      _hiddenDemoCount = before - res.length;
    } else {
      _hiddenDemoCount = 0;
    }
    // Filtro de chips
    if (filter == 'public') {
      res = res.where((n) => n.visibility == 'public').toList();
    } else if (filter == 'private') {
      res = res.where((n) => n.visibility == 'private').toList();
    } else if (filter == 'recent') {
      res = List.from(res)..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      res = res.take(3).toList();
    }
    // El filtrado por texto ya lo hace FTS/LIKE, pero reforzamos para memoria y etiquetas
    if (query.trim().isNotEmpty && _useMemoryFallback) {
      final lower = query.toLowerCase();
      res = res.where((n) {
        final tag = (_noteTags[n.id] ?? '').toLowerCase();
        return n.title.toLowerCase().contains(lower) ||
            n.content.toLowerCase().contains(lower) ||
            tag.contains(lower);
      }).toList();
    }
    return res;
  }

  Future<void> _retry() async {
    _searchController.clear();
    _currentQuery = '';
    _selectedFilter = 'all';
    _notesFuture = AppDatabaseManager.instance.guard(_initAndLoad);
    await _notesFuture;
  }

  /// Abre un file picker para seleccionar un PDF y lo convierte a Markdown
  /// usando el microservicio IA externo.
  Future<void> _pickAndConvertPdf() async {
    final XFile? file = await openFile(
      acceptedTypeGroups: <XTypeGroup>[
        XTypeGroup(label: 'PDF', extensions: <String>['pdf']),
      ],
    );
    if (file == null || !mounted) return;
    setState(() {
      _convertingPdf = true;
      _convertingWord =
          _kConvertingWords[Random().nextInt(_kConvertingWords.length)];
    });
    try {
      final bytes = await file.readAsBytes();
      final result = await _aiService.convertPdfToMarkdown(bytes, file.name);
      if (!mounted) return;
      setState(() {
        _convertedMarkdown = result.markdown;
        _convertedFilename = result.filename;
        _convertedSizeBytes = result.sizeBytes;
        _convertingPdf = false;
        _convertingWord = null;
        // Registrar conversión para el rate limit local
        _conversionTimes.add(DateTime.now());
      });
      _showMarkdownDialog();
    } on AiApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _convertingPdf = false;
        _convertingWord = null;
      });
      debugPrint(
        '[IA] ApiException status=${e.statusCode} code=${e.code}: ${e.message}',
      );
      _notifySnack(
        'Error IA (${e.statusCode ?? '?'})${e.code != null ? ' [${e.code}]' : ''}: ${e.message}',
        ok: false,
      );
    } catch (e, st) {
      if (!mounted) return;
      setState(() {
        _convertingPdf = false;
        _convertingWord = null;
      });
      debugPrint('[IA] Error inesperado: $e\n$st');
      _notifySnack('Error al convertir PDF: $e', ok: false);
    }
  }

  /// Abre un diálogo con el Markdown convertido y un botón para guardarlo
  /// como una nota nueva. El diálogo tiene scroll propio para no desbordar
  /// la pantalla cuando el texto es largo.
  Future<void> _showMarkdownDialog() async {
    if (_convertedMarkdown == null || !mounted) return;
    final scrollsAll = context.scrollsWholePage;
    final saved = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'PDF → Markdown',
        cancelLabel: 'Descartar',
        confirmLabel: 'Guardar como apunte',
        closeOnConfirm: false,
        maxWidth: 760,
        onConfirm: () async {
          if (_convertedMarkdown == null || !mounted) return;
          Navigator.of(context).pop(true);
          await _saveConvertedNote();
        },
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(AppDimens.spaceMd),
              child: Row(
                children: [
                  Icon(
                    Icons.picture_as_pdf_rounded,
                    size: 18,
                    color: AppColors.text,
                  ),
                  const SizedBox(width: AppDimens.spaceSm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _convertedFilename ?? 'documento.pdf',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                            color: AppColors.text,
                          ),
                        ),
                        Text(
                          '${_convertedSizeBytes ?? 0} bytes',
                          style: TextStyle(
                            fontSize: 11,
                            color: AppColors.mutedStrong,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Divider(
              color: AppColors.border,
              thickness: AppDimens.borderWidth,
              height: 1,
            ),
            // Scroll propio para el texto largo. En el celular se desplaza el
            // diálogo: con dos scrolls el final del texto quedaba tapado.
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: scrollsAll ? double.infinity : 500,
              ),
              child: SingleChildScrollView(
                physics: scrollsAll
                    ? const NeverScrollableScrollPhysics()
                    : null,
                child: Padding(
                  padding: const EdgeInsets.all(AppDimens.spaceMd),
                  child: SelectableText(
                    _convertedMarkdown!,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.text,
                      height: 1.5,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) {
      // El guardado ya se hizo dentro del onConfirm.
    }
  }

  /// Crea una nota nueva con el Markdown convertido.
  Future<void> _saveConvertedNote() async {
    if (_convertedMarkdown == null || !mounted) return;
    setState(() => _convertingPdf = true);
    try {
      final tempId = _newTempNoteId();
      final note = LocalNote(
        needsSync: false,
        id: tempId,
        title: _convertedFilename ?? 'Apunte desde PDF',
        content: _convertedMarkdown!,
        visibility: 'private',
        updatedAt: DateTime.now(),
        ownerUserId: _ownerId(),
      );
      _noteTags[tempId] = 'Desde PDF';
      if (_useMemoryFallback) {
        setState(() {
          _memoryFallback.insert(0, note);
          _likesCount[tempId] = 0;
          _isLiked[tempId] = false;
          _isSaved[tempId] = false;
        });
        _applySearch(_currentQuery);
      } else {
        try {
          await _db!.transaction(() async {
            await _repo!.upsertNote(note);
          });
          _likesCount[tempId] = 0;
          _isLiked[tempId] = false;
          _isSaved[tempId] = false;
          await _applySearch(_currentQuery);
        } catch (e) {
          setState(() {
            _useMemoryFallback = true;
            _memoryFallback = [note, ..._memoryFallback];
            _likesCount[tempId] = 0;
          });
          _applySearch(_currentQuery);
        }
      }
      _noteSyncState[tempId] = _NoteSyncState.syncing;
      final syncFuture = AppDatabaseManager.instance.guard(
        () => _completeRemoteCreation(
          tempId: tempId,
          note: note,
          attachments: const [],
          revision: SessionManager.revision.value,
          subjectId: null,
          attachmentsPersisted: false,
        ),
      );
      _pendingNoteSyncs[tempId] = syncFuture;
      unawaited(syncFuture);
      _notifySnack('Apunte creado desde PDF.');
    } catch (_) {
      if (!mounted) return;
      _notifySnack('No se pudo guardar el apunte.', ok: false);
    } finally {
      if (mounted) setState(() => _convertingPdf = false);
    }
  }

  /// Id remoto (UUID) de una nota, o null si solo existe en este equipo.
  String? _remoteIdOf(LocalNote note) {
    final id = _remoteIds[note.id] ?? note.id;
    return _isRemoteNote(id) ? id : null;
  }

  bool get _hasSession => (SessionManager.token ?? '').isNotEmpty;

  /// Aplica en los mapas locales los contadores confirmados por el servidor.
  void _applyInteractions(String localId, NoteInteractions s) {
    _likesCount[localId] = s.likesCount;
    _isLiked[localId] = s.isLiked;
    _isSaved[localId] = s.isSaved;
  }

  /// Relee los contadores reales (GET /notes/:id/stats) antes de abrir el
  /// detalle de una nota remota. Best-effort: sin red se usan los locales.
  Future<void> _refreshInteractions(LocalNote note) async {
    final rid = _remoteIdOf(note);
    if (rid == null || !_hasSession) return;
    try {
      final s = await _withNotesClient(
        (c) => NotesApi(
          client: c,
          baseUrl: notesBaseUrl,
        ).stats(rid).timeout(const Duration(seconds: 3)),
      );
      if (mounted) setState(() => _applyInteractions(note.id, s));
    } catch (_) {}
  }

  /// Like con persistencia en el backend para notas remotas: cambio
  /// optimista, POST/DELETE /notes/:id/like y adopción del contador real; si
  /// falla, se revierte. Las notas solo locales mantienen el estado en memoria.
  void _toggleLike(LocalNote note) {
    final wasLiked = _isLiked[note.id] ?? false;
    final prevCount = _likesCount[note.id] ?? 0;
    setState(() {
      _isLiked[note.id] = !wasLiked;
      _likesCount[note.id] = (prevCount + (wasLiked ? -1 : 1)).clamp(
        0,
        1 << 30,
      );
    });
    final rid = _remoteIdOf(note);
    if (rid == null || !_hasSession) return;
    unawaited(() async {
      try {
        final s = await _withNotesClient(
          (c) => NotesApi(
            client: c,
            baseUrl: notesBaseUrl,
          ).setLiked(rid, !wasLiked),
        );
        if (mounted) setState(() => _applyInteractions(note.id, s));
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _isLiked[note.id] = wasLiked;
          _likesCount[note.id] = prevCount;
        });
        _notifySnack(
          e is NotesApiException ? e.message : notesFriendlyMessage(-1, null),
          ok: false,
        );
      }
    }());
  }

  void _toggleSave(LocalNote note) {
    final wasSaved = _isSaved[note.id] ?? false;
    setState(() {
      _isSaved[note.id] = !wasSaved;
    });
    final rid = _remoteIdOf(note);
    if (rid != null && _hasSession) {
      unawaited(() async {
        try {
          final s = await _withNotesClient(
            (c) => NotesApi(
              client: c,
              baseUrl: notesBaseUrl,
            ).setSaved(rid, !wasSaved),
          );
          if (s != null && mounted) {
            setState(() => _applyInteractions(note.id, s));
          }
        } catch (e) {
          if (!mounted) return;
          setState(() => _isSaved[note.id] = wasSaved);
          _notifySnack(
            e is NotesApiException ? e.message : notesFriendlyMessage(-1, null),
            ok: false,
          );
        }
      }());
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.border,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.zero,
          side: BorderSide(color: AppColors.outline, width: 2),
        ),
        content: Text(
          (_isSaved[note.id] ?? false)
              ? (rid != null ? 'Apunte guardado' : 'Apunte guardado localmente')
              : 'Apunte removido de guardados',
          style: TextStyle(
            color: AppColors.surface,
            fontWeight: FontWeight.w800,
          ),
        ),
        duration: const Duration(seconds: 1),
      ),
    );
  }

  Future<void> _shareNote(LocalNote note) async {
    if (!_isMine(note)) {
      _notifySnack('Solo puedes compartir tus propios apuntes.', ok: false);
      return;
    }
    final remoteId = _remoteIdOf(note);
    if (remoteId == null) {
      _notifySnack('Sincroniza el apunte antes de compartirlo.', ok: false);
      return;
    }
    await showNoteShareFlow(context: context, noteId: remoteId);
  }

  List<Map<String, dynamic>> _mockResourcesFor(String id) {
    const mocks = <String, List<Map<String, dynamic>>>{
      '1': [
        {
          'type': 'pdf',
          'name': 'Guía_Derivadas_2026.pdf',
          'url': 'prueba.pdf',
          'size': '1.2 MB',
        },
      ],
      '2': [
        {
          'type': 'doc',
          'name': 'CheatSheet_Bash.pdf',
          'url': 'prueba.pdf',
          'size': '450 KB',
        },
      ],
      '7': [
        {
          'type': 'image',
          'name': 'Conejita Adjunta',
          'url': 'conejita.jpg',
          'size': '104 KB',
        },
        {
          'type': 'pdf',
          'name': 'Prueba PDF Adjunto.pdf',
          'url': 'prueba.pdf',
          'size': '124 KB',
        },
      ],
    };
    return mocks[id] ?? const <Map<String, dynamic>>[];
  }

  /// Diálogo de espera mientras termina el pipeline de creación. El
  /// llamador debe cerrarlo con pop en finally (ver [_openNoteViewer]).
  void _showSyncWaitDialog() {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 2),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.dialog,
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
              SizedBox(width: 12),
              Text(
                'Sincronizando apunte…',
                style: TextStyle(fontWeight: FontWeight.w900),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Abre el detalle esperando, si corresponde, el pipeline de creación en
  /// curso: una sola apertura muestra el estado real (tempId → UUID real +
  /// GET final). Con timeout o fallo se abre la copia local usable.
  Future<void> _openNoteViewer(LocalNote note) async {
    var target = note;
    final pending = _pendingSyncFor(note.id);
    if (pending != null) {
      debugPrint('[Notes] OPEN id=${note.id} waitSync=true');
      var waitShown = false;
      try {
        _showSyncWaitDialog();
        waitShown = true;
        await pending.timeout(const Duration(seconds: 30));
      } catch (_) {
        // Timeout o fallo: se abre igual con lo disponible (ver abajo).
      } finally {
        if (waitShown && mounted) {
          Navigator.of(context, rootNavigator: true).pop();
        }
      }
      if (!mounted) return;
      final realId = _remoteIds[note.id] ?? note.id;
      final fresh =
          await _currentNoteById(realId) ?? await _currentNoteById(note.id);
      if (fresh != null) {
        target = fresh;
      } else if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'El apunte aún se está sincronizando; se actualizará solo.',
            ),
          ),
        );
      }
    } else {
      debugPrint('[Notes] OPEN id=${note.id} waitSync=false');
    }
    if (!mounted) return;
    target = await _currentNoteById(target.id) ?? target;
    if (_noteSyncState[target.id] == _NoteSyncState.error &&
        !target.needsSync) {
      target = target.copyWith(needsSync: true);
      await _applyLocalUpsert(target);
    }
    if (!mounted) return;
    await _refreshInteractions(target);
    if (!mounted) return;
    final opened = target;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      // En desktop/web el modal por defecto se limita a 640px. Lo abrimos a
      // casi todo el ancho para que el modo edición (editor + vista previa)
      // tenga espacio; la lectura se centra a `_noteEditorMaxWidth` dentro.
      constraints: BoxConstraints(
        maxWidth: _noteEditorInset(
          context,
        ).deflateSize(MediaQuery.sizeOf(context)).width,
      ),
      builder: (sheetContext) => Padding(
        // Sin esto, el teclado tapaba lo que se escribe al editar.
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(sheetContext).bottom,
        ),
        child: DraggableScrollableSheet(
          initialChildSize: 0.95,
          minChildSize: 0.5,
          maxChildSize: 1.0,
          expand: false,
          builder: (context, scroll) => _NoteDetailSheet(
            scrollController: scroll,
            note: opened,
            isMine: _isMine(opened),
            isLocalOnly: _syncBadgeFor(opened.id, note: opened) == 'LOCAL',
            tag: _noteTags[opened.id] ?? 'General',
            likesCount: _likesCount[opened.id] ?? 0,
            isLiked: _isLiked[opened.id] ?? false,
            isSaved: _isSaved[opened.id] ?? false,
            onTagTap: (tag) => unawaited(_openPublicNotes(initialTag: tag)),
            resources: _mockResourcesFor(opened.id),
            onToggleLike: () => _toggleLike(opened),
            onToggleSave: () => _toggleSave(opened),
            onShare: () => _shareNote(opened),
            onFetchRemote: () => _fetchHybridContent(opened),
            onSaveEdit: (title, content, visibility, tags) =>
                _saveEditFlow(opened, title, content, visibility, tags),
            onDelete: () => _deleteFlow(opened),
            onClone: () => _cloneFlow(opened),
            pendingSyncOf: _pendingSyncFor,
            refreshNote: _currentNoteById,
            repo: _repo,
            ownerId: _ownerId(),
            onReopenWith: (fresh) {
              Navigator.of(context).pop();
              unawaited(_openNoteViewer(fresh));
            },
          ),
        ),
      ),
    );
  }

  /// Una copia terminó (quizá iniciada en otra pantalla): se trae a la lista.
  void _onNoteCopyCompleted() {
    if (!mounted || _useMemoryFallback || _repo == null) return;
    _syncFromBackend().then((_) {
      if (mounted) _applySearch(_currentQuery);
    });
  }

  @override
  void dispose() {
    NoteCopyRunner.completed.removeListener(_onNoteCopyCompleted);
    DriveSyncSignal.requests.removeListener(_onDriveSyncRequested);
    DriveSyncSignal.localRefreshes.removeListener(
      _onLocalNotesRefreshRequested,
    );
    _debounce?.cancel();
    _searchController.dispose();
    _aiService.dispose();
    // La base es compartida y la posee AppDatabaseManager. Cerrarla aquí
    // mataba el isolate mientras una sincronización seguía en vuelo.
    if (_ownsDatabase) {
      AppDatabaseManager.instance.release();
    }
    super.dispose();
  }

  String get _shortcutLabel =>
      defaultTargetPlatform == TargetPlatform.macOS ? '⌘N' : 'Ctrl+N';

  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width > 1024;
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyN, control: true):
            _showCreateForSubject,
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
            _showCreateForSubject,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: AppColors.bg,
          // Abierta desde un curso no está el botón flotante de MainShell.
          floatingActionButton: widget.showBackButton && context.isCompact
              ? NeobrutalistFab(
                  tooltip: 'Nueva Nota',
                  onPressed: _showCreateForSubject,
                )
              : null,
          body: SafeArea(
            child: HeaderListPage(
              maxWidth: widget.maxWidth,
              padding: EdgeInsets.fromLTRB(
                isDesktop ? 32 : 16,
                16,
                isDesktop ? 32 : 16,
                // En compacto, espacio para el botón flotante de crear.
                context.isCompact ? _kListBottomSpace : 16,
              ),
              header: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _buildHeader(isDesktop),
                  const SizedBox(height: 16),
                  _buildSearchBar(),
                  if (_isSyncingBackend || _isReconciling) ...<Widget>[
                    const SizedBox(height: 8),
                    LinearProgressIndicator(
                      color: AppColors.border,
                      backgroundColor: AppColors.bg,
                    ),
                  ],
                  if (_isReconciling) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      'Reconciliando apuntes con Google Drive…',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                        color: AppColors.muted,
                      ),
                    ),
                  ],
                  if (_backendError != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.errorTintSoft,
                        border: Border.all(color: AppColors.outline, width: 2),
                      ),
                      child: Text(
                        _hiddenDemoCount > 0
                            ? '${_backendError!} Se ocultaron $_hiddenDemoCount ejemplos locales; no se muestran como reales.'
                            : _backendError!,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ],
                  if (_backendError == null &&
                      _showingLocalExample) ...<Widget>[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppColors.warningTint,
                        border: Border.all(color: AppColors.outline, width: 2),
                      ),
                      child: Text(
                        'Modo local sin sesión: se muestran datos de ejemplo. Inicia sesión para sincronizar tus apuntes.',
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ],
                  if (extractNoteId(_currentQuery) != null) ...<Widget>[
                    const SizedBox(height: 8),
                    _buildIdSearchHint(),
                  ],
                  const SizedBox(height: 12),
                  if (widget.onOpenProfile != null)
                    DriveConnectSuggestion(
                      checkStatus: widget.driveStatusChecker,
                      onOpenProfile: widget.onOpenProfile,
                    ),
                  _buildCommunityActions(),
                  const SizedBox(height: 16),
                ],
              ),
              sliver: _buildBody(),
            ),
          ),
        ),
      ),
    );
  }

  /// Crear con preset de materia cuando hay filtro (UX nombres): título
  /// "[CODE] " + subject_id para el POST. Sin filtro, diálogo normal.
  void _showCreateForSubject() {
    final code = _subjectFilter;
    if (code == null || code.isEmpty) {
      _showCreateDialog();
      return;
    }
    _showCreateDialog(
      initialTitle: subjectNotePrefix(code),
      subjectId: _subjectIdForCreate,
    );
  }

  /// Punto de entrada público para que el shell (sidebar, rail, FAB o atajo
  /// Ctrl+N) abra el diálogo de creación de nota.
  /// [initialTitle] pre-rellena el título (UX-05: prefijo "[CODE] " academic).
  void openCreateDialog({String? initialTitle, String? subjectId}) =>
      _showCreateDialog(initialTitle: initialTitle, subjectId: subjectId);

  void _showCreateDialog({String? initialTitle, String? subjectId}) {
    showNeobrutalistDialog<void>(
      context: context,
      insetPadding: _noteEditorInset(context),
      dialog: _CreateNoteDialog(
        initialTitle: initialTitle ?? '',
        onCreate: (title, content, visibility, tags, attachments) async {
          final revision = SessionManager.revision.value;
          final note = LocalNote(
            needsSync: false,
            id: _newTempNoteId(),
            title: title,
            content: content,
            visibility: visibility,
            tagsJson: jsonEncode(tags),
            updatedAt: DateTime.now(),
            ownerUserId: _ownerId(),
          );
          _noteTags[note.id] = visibility == 'public' ? 'General' : 'Privado';
          final tempId = note.id;
          var persistedAttachments = false;
          var persistedLocally = false;
          if (_useMemoryFallback) {
            setState(() {
              _memoryFallback.insert(0, note);
              _likesCount[note.id] = 0;
              _isLiked[note.id] = false;
              _isSaved[note.id] = false;
            });
            _applySearch(_currentQuery);
          } else {
            try {
              final toPersist = [
                for (final a in attachments)
                  if (a.selectedFile != null && a.fileUrl != null) a,
              ];
              // Cuota offline: si no caben, la nota se guarda igual y esos
              // bytes quedan solo en memoria (se avisa al usuario).
              persistedAttachments = await _repo!.canStorePendingAttachments(
                _ownerId(),
                toPersist.map((a) => a.selectedFile!.bytes.length),
              );
              await _db!.transaction(() async {
                await _repo!.upsertNote(note);
                if (!persistedAttachments) return;
                for (final attachment in toPersist) {
                  final file = attachment.selectedFile!;
                  await _repo!.savePendingAttachment(
                    placeholder: attachment.fileUrl!,
                    noteId: note.id,
                    ownerId: _ownerId(),
                    fileName: file.name,
                    mime: file.mime,
                    bytes: file.bytes,
                  );
                }
              });
              persistedLocally = true;
              if (!persistedAttachments) {
                _notifySnack(
                  'No hay espacio offline para guardar estos adjuntos en el '
                  'equipo; mantén la app abierta hasta que se suban.',
                  ok: false,
                );
              }
              _likesCount[note.id] = 0;
              _isLiked[note.id] = false;
              _isSaved[note.id] = false;
              await _applySearch(_currentQuery);
            } catch (e) {
              setState(() {
                _useMemoryFallback = true;
                _memoryFallback = [note, ..._memoryFallback];
                _likesCount[note.id] = 0;
              });
              _applySearch(_currentQuery);
            }
          }
          if (widget.onNoteCreated != null) {
            if (persistedLocally) {
              try {
                await widget.onNoteCreated!(note.id);
              } catch (error) {
                debugPrint('[Notes] onNoteCreated para $tempId falló: $error');
                _notifySnack(
                  'El apunte se creó, pero no se pudo asociar a la unidad.',
                  ok: false,
                );
              }
            } else {
              _notifySnack(
                'El apunte quedó solo en memoria y no se pudo asociar a la unidad.',
                ok: false,
              );
            }
          }
          // Pipeline completo registrado: abrir la nota espera este Future
          // (badge SINCRONIZANDO…) en vez de mostrar estado stale.
          // Se conserva el flujo validado E2E (upload + vínculo JSON +
          // PATCH final); la variante multipart directa de Development queda
          // disponible en el backend pero sin cablear en este flujo.
          _noteSyncState[tempId] = _NoteSyncState.syncing;
          debugPrint('[Notes] CREATE temp=$tempId state=syncing');
          if (mounted) setState(() {});
          final syncFuture = AppDatabaseManager.instance.guard(
            () => _completeRemoteCreation(
              tempId: tempId,
              note: note,
              attachments: attachments,
              revision: revision,
              subjectId: subjectId,
              attachmentsPersisted: persistedAttachments,
            ),
          );
          _pendingNoteSyncs[tempId] = syncFuture;
          DriveSyncSignal.trackPending(_ownerId(), syncFuture);
          unawaited(syncFuture);
        },
      ),
    );
  }

  /// Pipeline completo de creación: POST nota → UUID → subir adjuntos →
  /// vincular → PATCH final → GET real. Solo al terminar (o fallar) se
  /// actualiza [_noteSyncState] y se libera [_pendingNoteSyncs], de modo que
  /// abrir la nota durante el proceso espera en vez de leer estado stale.
  Future<void> _completeRemoteCreation({
    required String tempId,
    required LocalNote note,
    required List<_DriveUploadResult> attachments,
    required int revision,
    String? subjectId,
    bool attachmentsPersisted = false,
  }) async {
    String? resolvedId;
    try {
      final realId = await _createLocalNoteIdempotent(
        note,
        subjectId: subjectId,
      );
      if (realId != null &&
          realId.isNotEmpty &&
          revision == SessionManager.revision.value) {
        resolvedId = realId;
        debugPrint('[Notes] CREATE remote=$realId state=note_ready');
        await _replaceLocalId(tempId, realId);
        // Borrada mientras el POST estaba en vuelo: _replaceLocalId ya
        // trasladó el borrado al UUID. Subir adjuntos o hacer PATCH ahora
        // recrearía la fila local de una nota eliminada.
        if (_deletedNoteIds.contains(realId)) return;
        final currentLocal = _latestNotes[realId] ?? note.copyWith(id: realId);
        final uploadedIds = <String>[];
        final failedNames = <String>[];
        var finalContent = await _uploadPendingAttachmentsToNote(
          currentLocal,
          realId,
          uploadedIds,
          failedNames,
        );
        final legacy = attachments
            .where((a) => a.selectedFile == null)
            .toList();
        final references = await _linkAttachmentsToNote(realId, legacy);
        for (final ref in references.entries) {
          finalContent = finalContent.replaceAll(
            '(${ref.key})',
            '(${ref.value})',
          );
        }
        if (revision != SessionManager.revision.value) return;
        final remoteNote = currentLocal.copyWith(content: finalContent);
        var patchOk = true;
        if (_withoutPendingAttachments(finalContent) !=
                _withoutPendingAttachments(note.content) ||
            remoteNote.title != note.title ||
            remoteNote.needsSync) {
          final saved = await _patchNoteRemote(
            remoteNote,
            remoteNote.title,
            _withoutPendingAttachments(finalContent),
          );
          patchOk = saved.ok;
        }
        if (revision != SessionManager.revision.value) return;
        final pending =
            !patchOk || finalContent.contains('attachment-pending://');
        await _applyLocalUpsert(
          remoteNote.copyWith(
            version: Value(_versions[realId]),
            needsSync: pending,
          ),
        );
        if (pending) {
          _noteSyncState[realId] = _NoteSyncState.error;
          _noteSyncState.remove(tempId);
          final names = failedNames
              .where((n) => !n.startsWith('attachment-pending://'))
              .toList();
          _notifySnack(
            names.isEmpty
                ? 'El apunte se conservó en este equipo. Hay cambios o adjuntos '
                      'pendientes de sincronizar.'
                : 'El apunte se creó, pero no se pudo adjuntar '
                      '${names.join(', ')}. Quedó guardado en este equipo y se '
                      'reintentará al sincronizar.',
            ok: false,
          );
          return;
        }
        if (revision != SessionManager.revision.value) return;
        // GET real final: la apertura posterior muestra el estado del
        // servidor sin necesidad de cerrar/reabrir.
        final current = _latestNotes[realId];
        if (current != null) {
          await _fetchHybridContent(current);
          debugPrint('[Notes] CREATE remote=$realId state=attachments_ready');
        }
        _noteSyncState.remove(tempId);
        _noteSyncState.remove(realId);
        if (mounted) {
          setState(() {});
          await _applySearch(_currentQuery);
        }
        debugPrint('[Notes] CREATE remote=$realId state=synced');
      } else if (mounted &&
          attachments.isNotEmpty &&
          revision == SessionManager.revision.value) {
        _noteSyncState[tempId] = _NoteSyncState.error;
        setState(() {});
        debugPrint('[Notes] CREATE temp=$tempId state=error');
        showAppErrorDialog(
          context,
          message: attachmentsPersisted
              // Los bytes ya están en SQLite: pedir que los vuelva a
              // seleccionar provocaría adjuntos duplicados.
              ? 'El apunte y sus archivos quedaron guardados en este equipo; '
                    'se subirán al recuperar la conexión.'
              : 'El apunte quedó guardado localmente. No se pudieron subir '
                    'sus archivos; vuelve a seleccionarlos cuando se '
                    'recupere la conexión.',
        );
      } else if (revision == SessionManager.revision.value) {
        // POST falló sin adjuntos pendientes: queda solo local.
        _noteSyncState[tempId] = _NoteSyncState.error;
        if (mounted) setState(() {});
        debugPrint('[Notes] CREATE temp=$tempId state=error');
      }
    } finally {
      _pendingNoteSyncs.remove(tempId);
      if (resolvedId != null) _pendingNoteSyncs.remove(resolvedId);
      if (revision != SessionManager.revision.value) {
        // Sesión cambiada a mitad del pipeline: se descarta el estado
        // transitorio sin tocar la copia local.
        _noteSyncState.remove(tempId);
        if (resolvedId != null) _noteSyncState.remove(resolvedId);
      }
    }
  }

  Widget _buildHeader(bool isDesktop) {
    final title = widget.initialSubjectName?.trim().isNotEmpty == true
        ? 'APUNTES ${widget.initialSubjectName!.trim().toUpperCase()}'
        : 'TODOS LOS APUNTES';
    final noteCount = _filtered.length;
    final compact =
        MediaQuery.sizeOf(context).width < AppDimens.breakpointCompact;
    return SectionHeroHeader(
      tag: 'ESPACIO DE TRABAJO',
      title: title,
      leading: widget.showBackButton
          ? NeobrutalistIconButton(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Volver',
              onPressed: () => Navigator.of(context).maybePop(),
            )
          : null,
      stats: [
        SectionHeroStat(
          icon: Icons.description_rounded,
          label: _isLoading
              ? '— apuntes'
              : noteCount == 1
              ? '1 apunte'
              : '$noteCount apuntes',
        ),
        if (_useMemoryFallback)
          const SectionHeroStat(
            icon: Icons.cloud_off_rounded,
            label: 'Modo offline',
          ),
      ],
      actions: [
        if (compact)
          NeobrutalistIconButton(
            icon: Icons.cloud_sync_rounded,
            tooltip: _isReconciling
                ? 'Sincronizando…'
                : 'Refrescar / sincronizar Drive',
            variant: NeobrutalistButtonVariant.info,
            onPressed: _isReconciling ? null : _syncWithDrive,
          )
        else
          NeobrutalistButton(
            label: _isReconciling
                ? 'SINCRONIZANDO…'
                : 'REFRESCAR / SINCRONIZAR DRIVE',
            icon: Icons.cloud_sync_rounded,
            variant: NeobrutalistButtonVariant.info,
            borderWidth: AppDimens.borderWidthAction,
            onPressed: _isReconciling ? null : _syncWithDrive,
          ),
        // En el celular lo reemplaza el botón flotante.
        if (!compact)
          NeobrutalistButton(
            label: 'Nuevo apunte',
            icon: Icons.add_rounded,
            trailing: isDesktop
                ? NeobrutalistBadge(label: _shortcutLabel, compact: true)
                : null,
            variant: NeobrutalistButtonVariant.primary,
            borderWidth: AppDimens.borderWidthAction,
            onPressed: _showCreateForSubject,
          ),
        NeobrutalistIconButton(
          icon: _isGridView ? Icons.view_list_rounded : Icons.grid_view_rounded,
          tooltip: _isGridView ? 'Vista lista' : 'Vista grilla',
          onPressed: () => setState(() => _isGridView = !_isGridView),
        ),
      ],
    );
  }

  Widget _buildSearchBar() {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: TextField(
        controller: _searchController,
        onChanged: _onSearchChanged,
        cursorColor: AppColors.text,
        decoration: InputDecoration(
          hintText:
              'Buscar por título o contenido... (ej: "calculo*", "joins")',
          hintStyle: TextStyle(
            color: AppColors.muted,
            fontWeight: FontWeight.w600,
            fontSize: 13,
          ),
          prefixIcon: Icon(Icons.search_rounded, color: AppColors.border),
          suffixIcon: ValueListenableBuilder<TextEditingValue>(
            valueListenable: _searchController,
            builder: (context, value, child) {
              if (value.text.isEmpty) return const SizedBox.shrink();
              return IconButton(
                icon: Icon(Icons.clear_rounded, color: AppColors.muted),
                onPressed: () {
                  _searchController.clear();
                  _onSearchChanged('');
                },
              );
            },
          ),
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 14,
          ),
        ),
        style: TextStyle(
          fontWeight: FontWeight.w700,
          fontSize: 14,
          color: AppColors.text,
        ),
      ),
    );
  }

  /// Abre el buscador de apuntes por ID exacto (propios, públicos o
  /// compartidos). Tras copiar uno a los propios se refresca la lista.
  Future<void> _openIdSearch({String? initialQuery}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NoteIdSearchScreen(
          api: NotesApi(baseUrl: notesBaseUrl),
          initialQuery: initialQuery,
          onNoteCopied: () async {
            if (!_useMemoryFallback && _repo != null) {
              await _syncFromBackend();
            }
            await _applySearch(_currentQuery);
          },
        ),
      ),
    );
  }

  /// Acciones del encabezado: filtro, Explorar públicos y Guardados (ícono)
  /// a la izquierda; PDF → Markdown al extremo derecho para diferenciarlo.
  Widget _buildCommunityActions() {
    const padding = EdgeInsets.symmetric(
      horizontal: AppDimens.spaceMd,
      vertical: AppDimens.spaceSm,
    );
    final filter = _buildFilterSelect();
    final public = NeobrutalistButton(
      key: const Key('notes-open-public'),
      label: 'Explorar públicos',
      icon: Icons.public_rounded,
      variant: NeobrutalistButtonVariant.secondary,
      padding: padding,
      onPressed: _openPublicNotes,
    );
    // Guardados sin texto: el marcador se reconoce solo y deja espacio al
    // filtro, que ahora vive en esta misma fila.
    final saved = NeobrutalistIconButton(
      key: const Key('notes-open-saved'),
      icon: Icons.bookmarks_rounded,
      tooltip: 'Apuntes guardados',
      onPressed: _openSavedNotes,
    );
    // Loading en el botón mientras se convierte el PDF.
    final pdf = NeobrutalistButton(
      key: const Key('notes-pdf-to-markdown'),
      label: _convertingPdf
          ? (_convertingWord ?? 'Convirtiendo…')
          : 'PDF → Markdown',
      icon: _convertingPdf
          ? Icons.hourglass_empty_rounded
          : Icons.picture_as_pdf_rounded,
      variant: NeobrutalistButtonVariant.accent,
      padding: padding,
      onPressed: _convertingPdf || _conversionsRemaining == 0
          ? null
          : _pickAndConvertPdf,
    );
    // Contador de conversiones restantes (rate limit: 5 por hora).
    final remaining = _conversionsRemaining < _kMaxConversionsPerHour
        ? Padding(
            padding: const EdgeInsets.only(right: AppDimens.spaceSm),
            child: Text(
              'Conversiones restantes: '
              '$_conversionsRemaining/$_kMaxConversionsPerHour',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: AppColors.mutedStrong,
              ),
            ),
          )
        : null;

    // Compacto: filtro y guardados arriba; debajo, Explorar públicos y el
    // PDF al extremo derecho. Cada fila ocupa todo el ancho.
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(child: filter),
              const SizedBox(width: AppDimens.spaceSm),
              saved,
            ],
          ),
          const SizedBox(height: AppDimens.spaceSm),
          NeobrutalistButtonGroup.tabs(
            children: <NeobrutalistButton>[public, pdf],
          ),
          if (remaining != null)
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(top: AppDimens.spaceSm),
                child: remaining,
              ),
            ),
        ],
      );
    }
    final left = Wrap(
      spacing: AppDimens.spaceSm,
      runSpacing: AppDimens.spaceSm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: <Widget>[
        SizedBox(width: 200, child: filter),
        public,
        saved,
      ],
    );
    return Row(
      children: <Widget>[
        Expanded(child: left),
        ?remaining,
        pdf,
      ],
    );
  }

  /// Sección "Apuntes guardados": marcadores propios y de otros, incluidos
  /// los que su autor eliminó (se muestran como no disponibles).
  Future<void> _openSavedNotes() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SavedNotesScreen(
          api: NotesApi(baseUrl: notesBaseUrl),
          onNoteCopied: () async {
            if (!_useMemoryFallback && _repo != null) {
              await _syncFromBackend();
            }
            await _applySearch(_currentQuery);
          },
        ),
      ),
    );
  }

  /// Apuntes públicos de otros usuarios con like/guardar en cada tarjeta.
  Future<void> _openPublicNotes({String? initialTag}) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PublicNotesScreen(
          api: NotesApi(baseUrl: notesBaseUrl),
          initialTag: initialTag,
          onNoteCopied: () async {
            if (!_useMemoryFallback && _repo != null) {
              await _syncFromBackend();
            }
            await _applySearch(_currentQuery);
          },
        ),
      ),
    );
  }

  /// Aviso cuando la búsqueda general contiene un ID de apunte: la búsqueda
  /// de texto solo mira apuntes locales, así que se ofrece buscarlo por ID.
  Widget _buildIdSearchHint() {
    return NeobrutalistCard(
      key: const Key('notes-id-search-hint'),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      shadow: AppShadows.hard2,
      backgroundColor: AppColors.accentYellow,
      // Se abre el buscador solo con el UUID extraído (no la URL completa).
      onTap: () => _openIdSearch(initialQuery: extractNoteId(_currentQuery)),
      child: Row(
        children: <Widget>[
          Icon(Icons.tag_rounded, color: AppColors.text, size: 18),
          SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Text(
              'Eso parece el ID (o enlace) de un apunte. Toca aquí para buscarlo directamente.',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
          Icon(Icons.arrow_forward_rounded, color: AppColors.text, size: 18),
        ],
      ),
    );
  }

  /// Filtro de la lista en un combobox del sistema (Todas, Públicas,
  /// Privadas, Recientes). Vive en la fila de acciones, donde antes iba
  /// «Guardados», para dejar el encabezado en una sola línea de controles.
  Widget _buildFilterSelect() {
    return NeobrutalistSelectField<String>(
      key: const Key('notes-filter-select'),
      value: _selectedFilter,
      hint: 'Filtrar apuntes',
      dialogTitle: 'Filtrar apuntes',
      icon: Icons.filter_list_rounded,
      options: const <NeobrutalistSelectOption<String>>[
        NeobrutalistSelectOption(
          value: 'all',
          label: 'Todas',
          icon: Icons.apps_rounded,
        ),
        NeobrutalistSelectOption(
          value: 'public',
          label: 'Públicas',
          icon: Icons.public_rounded,
        ),
        NeobrutalistSelectOption(
          value: 'private',
          label: 'Privadas',
          icon: Icons.lock_outline_rounded,
        ),
        NeobrutalistSelectOption(
          value: 'recent',
          label: 'Recientes',
          icon: Icons.schedule_rounded,
        ),
      ],
      onChanged: (value) {
        setState(() => _selectedFilter = value);
        _applySearch(_currentQuery);
      },
    );
  }

  /// Lista de apuntes como sliver; carga, error y vacío van centrados en el
  /// espacio que deja la cabecera.
  Widget _buildBody() {
    final status = _buildStatus();
    if (status != null) {
      return SliverFillRemaining(hasScrollBody: false, child: status);
    }

    final padding = context.isCompact
        ? EdgeInsets.zero
        : const EdgeInsets.fromLTRB(8, 8, 8, _kListBottomSpace);
    if (_isGridView) {
      // Desktop: grilla adaptativa de 3-4 columnas tipo post-it / ficha técnica.
      final width = MediaQuery.of(context).size.width;
      final crossAxisCount = width > 1024 ? (width > 1500 ? 4 : 3) : 2;
      return SliverPadding(
        padding: padding,
        sliver: SliverGrid.builder(
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: crossAxisCount,
            crossAxisSpacing: AppDimens.spaceLg,
            mainAxisSpacing: AppDimens.spaceLg,
            childAspectRatio: width > 1024 ? 1.35 : (width < 600 ? 0.72 : 1.1),
          ),
          itemCount: _filtered.length,
          itemBuilder: (context, i) {
            final note = _filtered[i];
            return _NoteCard(
              note: note,
              isGrid: true,
              likes: _likesCount[note.id] ?? 0,
              isLiked: _isLiked[note.id] ?? false,
              isSaved: _isSaved[note.id] ?? false,
              tag: _noteTags[note.id] ?? 'General',
              syncLabel: _syncBadgeFor(note.id, note: note),
              onTap: () => _openNoteViewer(note),
              onLike: () => _toggleLike(note),
              // El autor no puede guardar su propio apunte.
              onSave: _isMine(note) ? null : () => _toggleSave(note),
              onShare: () => _shareNote(note),
            );
          },
        ),
      );
    }

    // Lista: una columna, ancho acotado en desktop para que la fila no se
    // estire de borde a borde y el extracto de 2 líneas siga siendo legible.
    return SliverPadding(
      padding: padding,
      sliver: SliverList.separated(
        itemCount: _filtered.length,
        separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceMd),
        itemBuilder: (context, i) {
          final note = _filtered[i];
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 880),
              child: _NoteCard(
                note: note,
                isGrid: false,
                likes: _likesCount[note.id] ?? 0,
                isLiked: _isLiked[note.id] ?? false,
                isSaved: _isSaved[note.id] ?? false,
                tag: _noteTags[note.id] ?? 'General',
                syncLabel: _syncBadgeFor(note.id, note: note),
                onTap: () => _openNoteViewer(note),
                onLike: () => _toggleLike(note),
                // El autor no puede guardar su propio apunte.
                onSave: _isMine(note) ? null : () => _toggleSave(note),
                onShare: () => _shareNote(note),
              ),
            ),
          );
        },
      ),
    );
  }

  /// Carga, error o sin apuntes; null cuando hay algo que listar.
  Widget? _buildStatus() {
    if (_isLoading) {
      return Center(child: CircularProgressIndicator(color: AppColors.text));
    }
    if (_error != null) {
      return Center(
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 2),
            boxShadow: [AppShadows.hard4],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.error_outline_rounded,
                size: 36,
                color: AppColors.error,
              ),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.text,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: AppColors.border,
                    foregroundColor: AppColors.onPrimary,
                    shape: const RoundedRectangleBorder(
                      borderRadius: BorderRadius.zero,
                    ),
                  ),
                  onPressed: _retry,
                  child: const Text(
                    'REINTENTAR',
                    style: TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (_filtered.isEmpty) {
      final isSearching =
          _searchController.text.trim().isNotEmpty || _selectedFilter != 'all';
      if (isSearching) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    border: Border.all(color: AppColors.outline, width: 2),
                    boxShadow: [AppShadows.hard3],
                  ),
                  child: Icon(
                    Icons.search_off_rounded,
                    size: 36,
                    color: AppColors.muted,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'SIN RESULTADOS',
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Prueba con otra palabra clave o prefijo (ej: prog*)',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: AppColors.muted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        );
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  border: Border.all(color: AppColors.outline, width: 2),
                  boxShadow: [AppShadows.hard3],
                ),
                child: Icon(
                  Icons.note_add_rounded,
                  size: 36,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'NO TIENES APUNTES CREADOS TODAVÍA',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                  fontSize: 14,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Crea tu primer apunte y aparecerá aquí',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  color: AppColors.muted,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.border,
                  foregroundColor: AppColors.onPrimary,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.zero,
                  ),
                  side: BorderSide(color: AppColors.outline, width: 2),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                ),
                onPressed: _showCreateForSubject,
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text(
                  'CREAR PRIMER APUNTE',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12),
                ),
              ),
            ],
          ),
        ),
      );
    }
    return null;
  }
}

/// Selector PÚBLICO / PRIVADO compartido por «Nuevo apunte» y «Editar».
/// [value] es 'public' o 'private'. Los colores coinciden con los badges de
/// la nota (público = azul profundo, privado = amarillo) y salen de
/// [AppColors], así que sigue a la paleta activa (Sigma o UCT).
class _VisibilitySelector extends StatelessWidget {
  const _VisibilitySelector({
    required this.value,
    required this.onChanged,
    this.enabled = true,
  });

  final String value;
  final ValueChanged<String> onChanged;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final public = _VisibilityOption(
      key: const ValueKey('visibility-public'),
      label: 'PÚBLICO',
      icon: Icons.public_rounded,
      active: value == 'public',
      activeColor: AppColors.accentBlueDeep,
      activeForeground: AppColors.surface,
      enabled: enabled,
      onTap: () => onChanged('public'),
    );
    final private = _VisibilityOption(
      key: const ValueKey('visibility-private'),
      label: 'PRIVADO',
      icon: Icons.lock_rounded,
      active: value == 'private',
      activeColor: AppColors.accentYellow,
      activeForeground: AppColors.text,
      enabled: enabled,
      onTap: () => onChanged('private'),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AppFieldLabel('VISIBILIDAD'),
        const SizedBox(height: AppDimens.spaceXs),
        Semantics(
          container: true,
          label: 'Visibilidad del apunte',
          // Muy angosto (móvil pequeño o texto al 200 %): se apilan para no
          // recortar las etiquetas.
          child: LayoutBuilder(
            builder: (context, box) => box.maxWidth < 260
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      public,
                      const SizedBox(height: AppDimens.spaceSm),
                      private,
                    ],
                  )
                : Row(
                    children: [
                      Expanded(child: public),
                      const SizedBox(width: AppDimens.spaceSm),
                      Expanded(child: private),
                    ],
                  ),
          ),
        ),
      ],
    );
  }
}

/// Opción del selector: borde de tinta, sombra dura que se hunde al presionar
/// o al quedar seleccionada, cursor de click, foco visible con teclado y
/// área táctil ≥ 48 dp. El estado se lee por icono + check, no solo color.
class _VisibilityOption extends StatefulWidget {
  const _VisibilityOption({
    super.key,
    required this.label,
    required this.icon,
    required this.active,
    required this.activeColor,
    required this.activeForeground,
    required this.onTap,
    this.enabled = true,
  });

  final String label;
  final IconData icon;
  final bool active;
  final Color activeColor;
  final Color activeForeground;
  final VoidCallback onTap;
  final bool enabled;

  @override
  State<_VisibilityOption> createState() => _VisibilityOptionState();
}

class _VisibilityOptionState extends State<_VisibilityOption> {
  bool _pressed = false;
  bool _focused = false;

  void _setPressed(bool v) {
    if (_pressed != v) setState(() => _pressed = v);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final sunk = _pressed || widget.active;
    final fg = widget.active ? widget.activeForeground : AppColors.text;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      button: true,
      selected: widget.active,
      enabled: enabled,
      label: widget.label,
      excludeSemantics: true,
      child: FocusableActionDetector(
        enabled: enabled,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.forbidden,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: enabled ? (_) => _setPressed(true) : null,
          onTapUp: enabled ? (_) => _setPressed(false) : null,
          onTapCancel: enabled ? () => _setPressed(false) : null,
          onTap: enabled ? widget.onTap : null,
          child: AnimatedContainer(
            duration: reduceMotion ? Duration.zero : AppMotion.press,
            curve: AppMotion.standard,
            constraints: const BoxConstraints(minHeight: 48),
            transform: Matrix4.translationValues(
              sunk ? AppShadows.offsetBadge.dx : 0,
              sunk ? AppShadows.offsetBadge.dy : 0,
              0,
            ),
            padding: const EdgeInsets.symmetric(
              horizontal: AppDimens.spaceMd,
              vertical: AppDimens.spaceSm,
            ),
            decoration: BoxDecoration(
              color: !enabled
                  ? AppColors.surfaceLow
                  : widget.active
                  ? widget.activeColor
                  : AppColors.surface,
              border: Border.all(
                // Foco de teclado: borde de tinta más grueso.
                color: _focused ? AppColors.border : AppColors.outline,
                width: _focused
                    ? AppDimens.borderWidthThick
                    : AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
              boxShadow: sunk || !enabled
                  ? const <BoxShadow>[]
                  : AppShadows.badge,
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(widget.icon, size: 18, color: fg),
                const SizedBox(width: AppDimens.spaceSm),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: fg,
                    ),
                  ),
                ),
                if (widget.active) ...[
                  const SizedBox(width: AppDimens.spaceXs),
                  Icon(Icons.check_rounded, size: 16, color: fg),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Aviso en Editar cuando la visibilidad elegida difiere de la guardada:
/// explica el efecto antes de GUARDAR (nada cambia hasta entonces).
class _VisibilityChangeNotice extends StatelessWidget {
  const _VisibilityChangeNotice({required this.toPublic});

  final bool toPublic;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('visibility-change-notice'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppDimens.spaceSm,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: toPublic ? AppColors.infoTint : AppColors.warningTint,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            toPublic ? Icons.public_rounded : Icons.lock_rounded,
            size: 14,
            color: AppColors.text,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              toPublic
                  ? 'Al guardar, cualquier persona podrá verla en Apuntes públicos.'
                  : 'Al guardar, dejará de aparecer en Apuntes públicos. Los grupos con los que ya la compartiste conservan su acceso.',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NoteCard extends StatefulWidget {
  const _NoteCard({
    required this.note,
    required this.isGrid,
    required this.likes,
    required this.isLiked,
    required this.isSaved,
    required this.tag,
    this.syncLabel,
    required this.onTap,
    required this.onLike,
    this.onSave,
    required this.onShare,
  });

  final LocalNote note;
  final bool isGrid;
  final int likes;
  final bool isLiked;
  final bool isSaved;
  final String tag;
  final String? syncLabel;
  final VoidCallback onTap;
  final VoidCallback onLike;

  /// Null oculta «Guardar» (apuntes propios: el autor no puede guardarlos).
  final VoidCallback? onSave;
  final VoidCallback onShare;

  @override
  State<_NoteCard> createState() => _NoteCardState();
}

class _NoteCardState extends State<_NoteCard> {
  bool _hovered = false;
  bool _pressed = false;

  void _setHovered(bool value) {
    if (_hovered == value) return;
    setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    // Microinteracción: hover desktop eleva la tarjeta hacia su sombra
    // (hard4 -> hard6); el press la hunde (traslación (4,4) sin sombra).
    final pressed = _pressed;
    final Offset offset = pressed
        ? AppShadows.offsetCard
        : (_hovered ? const Offset(-2, -2) : Offset.zero);
    final List<BoxShadow> shadow = pressed
        ? const <BoxShadow>[]
        : (_hovered ? AppShadows.dialog : AppShadows.card);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => _setHovered(true),
      onExit: (_) {
        _setHovered(false);
        if (_pressed) setState(() => _pressed = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppMotion.press,
          curve: AppMotion.standard,
          transform: Matrix4.translationValues(offset.dx, offset.dy, 0),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: shadow,
          ),
          child: widget.isGrid
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _buildBadgesRow(),
                    const SizedBox(height: 6),
                    Text(
                      widget.note.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 13,
                        color: AppColors.text,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Expanded(
                      child: Text(
                        widget.note.content,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.muted,
                          height: 1.3,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    _buildBottomActions(isGrid: true),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _buildBadgesRow(),
                    const SizedBox(height: 6),
                    Text(
                      widget.note.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 16,
                        color: AppColors.text,
                        height: 1.2,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      widget.note.content,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.muted,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 12),
                    _buildBottomActions(isGrid: false),
                  ],
                ),
        ),
      ),
    );
  }

  Widget _buildBadgesRow() {
    final isPublic = widget.note.visibility == 'public';
    return Row(
      children: <Widget>[
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
          decoration: BoxDecoration(
            color: isPublic ? AppColors.accentBlueDeep : AppColors.accentYellow,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: AppShadows.badge,
          ),
          child: Text(
            isPublic ? 'PUB' : 'PRIV',
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              color: isPublic ? AppColors.surface : AppColors.text,
            ),
          ),
        ),
        const SizedBox(width: AppDimens.spaceXs),
        if (widget.syncLabel != null) ...[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
            decoration: BoxDecoration(
              color: AppColors.accentYellow,
              border: Border.all(color: AppColors.outline, width: 1.5),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: AppShadows.badge,
            ),
            child: Text(
              widget.syncLabel!,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w900,
                color: AppColors.text,
              ),
            ),
          ),
          const SizedBox(width: AppDimens.spaceXs),
        ],
        Expanded(
          child: Text(
            _formatDate(widget.note.updatedAt),
            textAlign: TextAlign.end,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              color: AppColors.muted,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
  }

  Widget _buildBottomActions({required bool isGrid}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: <Widget>[
        _CardAction(
          onTap: widget.onLike,
          background: widget.isLiked ? AppColors.errorDeep : AppColors.surface,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.favorite_rounded,
                size: 12,
                color: widget.isLiked ? AppColors.surface : AppColors.text,
              ),
              const SizedBox(width: 3),
              Text(
                '${widget.likes}',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  color: widget.isLiked ? AppColors.surface : AppColors.text,
                ),
              ),
            ],
          ),
        ),
        if (widget.onSave != null)
          _CardAction(
            onTap: widget.onSave!,
            background: widget.isSaved
                ? AppColors.accentYellow
                : AppColors.surface,
            child: Icon(
              widget.isSaved
                  ? Icons.bookmark_rounded
                  : Icons.bookmark_border_rounded,
              size: 13,
              color: AppColors.text,
            ),
          ),
        _CardAction(
          onTap: widget.onShare,
          background: AppColors.surface,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.share_rounded, size: 13, color: AppColors.text),
              if (!isGrid) ...<Widget>[
                const SizedBox(width: 4),
                Text(
                  'Compartir',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  String _formatDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
}

/// Acción compacta de la barra inferior de la tarjeta: borde de tinta de
/// 1.5 px, sombra dura 'hard2' y hundimiento mecánico al presionar.
class _CardAction extends StatefulWidget {
  const _CardAction({
    required this.onTap,
    required this.background,
    required this.child,
  });

  final VoidCallback onTap;
  final Color background;
  final Widget child;

  @override
  State<_CardAction> createState() => _CardActionState();
}

class _CardActionState extends State<_CardAction> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() {
        _hovered = false;
        _pressed = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: AppMotion.press,
          curve: AppMotion.standard,
          transform: Matrix4.translationValues(
            _pressed ? AppShadows.offsetBadge.dx : (_hovered ? -1 : 0),
            _pressed ? AppShadows.offsetBadge.dy : (_hovered ? -1 : 0),
            0,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
          decoration: BoxDecoration(
            color: widget.background,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: _pressed ? const <BoxShadow>[] : AppShadows.badge,
          ),
          child: widget.child,
        ),
      ),
    );
  }
}

/// Botón de la barra de acciones del apunte abierto (estilo documento
/// editorial): borde de tinta, sombra dura y hundimiento al presionar.
class _DocumentActionButton extends StatefulWidget {
  const _DocumentActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
    this.accent = false,
    this.activeColor,
    this.activeForeground,
    this.dimmed = false,
    this.count,
    this.compact = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// Estado activo (like / guardado): conserva color propio.
  final bool isActive;

  /// CTA destacado con relleno amarillo (preguntar a la IA).
  final bool accent;

  final Color? activeColor;
  final Color? activeForeground;

  /// Acción no disponible por ahora: se pinta atenuada (sin sombra) pero el
  /// toque sigue llegando a [onTap] para explicar el motivo.
  final bool dimmed;

  /// Contador opcional junto a la etiqueta (likes).
  final int? count;

  /// Versión densa para pantallas estrechas (se usa en la barra fija).
  final bool compact;

  @override
  State<_DocumentActionButton> createState() => _DocumentActionButtonState();
}

class _DocumentActionButtonState extends State<_DocumentActionButton> {
  bool _pressed = false;
  bool _focused = false;

  void _setPressed(bool value) {
    if (_pressed != value) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final background = widget.dimmed
        ? AppColors.surfaceLow
        : (widget.isActive
              ? (widget.activeColor ?? AppColors.accentYellow)
              : (widget.accent ? AppColors.accentYellow : AppColors.surface));
    final foreground = widget.dimmed
        ? AppColors.muted
        : (widget.isActive
              ? (widget.activeForeground ?? AppColors.onAccent)
              : (widget.accent ? AppColors.onAccent : AppColors.text));
    final borderColor = _focused ? AppColors.border : AppColors.outline;
    final sunk = _pressed && !widget.dimmed;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Semantics(
      button: true,
      enabled: true,
      label: widget.label,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => _setPressed(true),
          onTapUp: (_) => _setPressed(false),
          onTapCancel: () => _setPressed(false),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: reduceMotion ? Duration.zero : AppMotion.press,
            curve: AppMotion.standard,
            transform: Matrix4.translationValues(
              sunk ? AppShadows.offsetButton.dx : 0,
              sunk ? AppShadows.offsetButton.dy : 0,
              0,
            ),
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 9 : 14,
              vertical: widget.compact ? 8 : 10,
            ),
            decoration: BoxDecoration(
              color: background,
              border: Border.all(
                color: borderColor,
                width: _focused
                    ? AppDimens.borderWidthThick
                    : AppDimens.borderWidth,
              ),
              borderRadius: BorderRadius.circular(AppDimens.radius),
              boxShadow: sunk || widget.dimmed
                  ? const <BoxShadow>[]
                  : AppShadows.button,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  widget.icon,
                  size: widget.compact ? 16 : 18,
                  color: foreground,
                ),
                SizedBox(width: widget.compact ? 5 : 8),
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: widget.compact ? 12 : 13,
                      fontWeight: FontWeight.w800,
                      color: foreground,
                    ),
                  ),
                ),
                if (widget.count != null && widget.count! > 0) ...[
                  SizedBox(width: widget.compact ? 5 : 7),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: foreground,
                      borderRadius: BorderRadius.circular(2),
                    ),
                    child: Text(
                      '${widget.count}',
                      style: TextStyle(
                        fontSize: widget.compact ? 9 : 10,
                        fontWeight: FontWeight.w900,
                        color: background,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Etiqueta numerada de sección (estilo documento impreso): caja amarilla con
/// borde y sombra dura.
class _EditorialSectionNumber extends StatelessWidget {
  const _EditorialSectionNumber(this.value);

  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 28,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        value,
        style: TextStyle(
          fontFamily: 'monospace',
          fontSize: 10,
          fontWeight: FontWeight.w900,
          color: AppColors.onAccent,
        ),
      ),
    );
  }
}

/// Fondo de escritorio con retícula de puntos tenue.
class _DottedPaperPainter extends CustomPainter {
  const _DottedPaperPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.outline.withValues(alpha: 0.18)
      ..style = PaintingStyle.fill;
    const spacing = 20.0;
    for (double y = 10; y < size.height; y += spacing) {
      for (double x = 10; x < size.width; x += spacing) {
        canvas.drawCircle(Offset(x, y), 1.1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DottedPaperPainter oldDelegate) => true;
}

/// Resultado de una operación remota contra el backend de notas (8082).
class _RemoteResult {
  final bool ok;
  final int status; // -1 = error de red/offline
  final String?
  code; // code semántico del backend (note_unavailable, forbidden...)
  final String? message;
  final Map<String, dynamic>? data; // payload del 200
  const _RemoteResult({
    required this.ok,
    required this.status,
    this.code,
    this.message,
    this.data,
  });
}

bool _isRemoteNote(String id) => RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
).hasMatch(id);

enum _EditSaveOutcome {
  synced,
  forbidden,
  unavailable,
  offline,
  conflict,
  missingVersion,
  error,
}

/// Estado visible del pipeline de creación de una nota (POST + adjuntos +
/// vínculo + PATCH final). Solo aplica a notas recién creadas; el resto no
/// tiene entrada en [_noteSyncState] y se comporta como antes.
enum _NoteSyncState { syncing, synced, error }

/// Intención de creación idempotente (Fase 1 §P1): clave + payload congelado.
/// El payload se reutiliza en cada reintento para que el backend haga replay
/// (misma fila/archivo) en lugar de crear un duplicado.
class _CreateIntent {
  const _CreateIntent({
    required this.key,
    required this.title,
    required this.content,
    required this.visibility,
    required this.tags,
    this.subjectId,
  });
  final String key;
  final String title;
  final String content;
  final String visibility;
  final List<String> tags;
  final String? subjectId;
}

List<String> _decodeStoredNoteTags(String? tagsJson) {
  if (tagsJson == null || tagsJson.isEmpty) return const <String>[];
  try {
    final decoded = jsonDecode(tagsJson);
    if (decoded is List) {
      return decoded.whereType<String>().toList(growable: false);
    }
  } on FormatException {
    return const <String>[];
  }
  return const <String>[];
}

String _normalizeNoteTagInput(String raw) => raw
    .trim()
    .replaceFirst(RegExp(r'^#'), '')
    .replaceAll(RegExp(r'\s+'), ' ')
    .toLowerCase();

bool _isValidNoteTag(String tag) {
  if (tag.runes.length > 100) return false;
  final validSingleCharacter = RegExp(r'^[a-z0-9_áéíóúüñ]$').hasMatch(tag);
  final validMultiCharacter = RegExp(
    r'^[a-z0-9_áéíóúüñ][a-z0-9_ ,áéíóúüñ\-–]{0,98}[a-z0-9_áéíóúüñ]$',
  ).hasMatch(tag);
  return validSingleCharacter || validMultiCharacter;
}

bool _sameNoteTags(List<String> a, List<String> b) {
  if (a.length != b.length) return false;
  final set = a.toSet();
  return b.every(set.contains);
}

String _foldNoteTagSearch(String value) => value
    .toLowerCase()
    .replaceAll('á', 'a')
    .replaceAll('é', 'e')
    .replaceAll('í', 'i')
    .replaceAll('ó', 'o')
    .replaceAll('ú', 'u')
    .replaceAll('ü', 'u')
    .replaceAll('ñ', 'n');

List<String> _noteTagSuggestionsFor(String rawQuery, List<String> selected) {
  final query = _foldNoteTagSearch(
    rawQuery.trim().replaceFirst(RegExp(r'^#'), ''),
  );
  if (query.isEmpty) return const <String>[];
  final selectedLower = selected.map((tag) => tag.toLowerCase()).toSet();
  final matches = noteTagSuggestions
      .toSet()
      .where(
        (suggestion) =>
            _foldNoteTagSearch(suggestion).contains(query) &&
            !selectedLower.contains(suggestion.toLowerCase()),
      )
      .toList();
  matches.sort((a, b) {
    final aStartsWithQuery = _foldNoteTagSearch(a).startsWith(query);
    final bStartsWithQuery = _foldNoteTagSearch(b).startsWith(query);
    if (aStartsWithQuery != bStartsWithQuery) {
      return aStartsWithQuery ? -1 : 1;
    }
    return a.compareTo(b);
  });
  return matches.take(8).toList(growable: false);
}

/// Resultado de empujar una creación pendiente: UUID confirmado (o null),
/// adjuntos vinculados y elementos con error.
class _PendingCreateResult {
  const _PendingCreateResult({this.realId, this.linked = 0, this.failed = 0});
  final String? realId;
  final int linked;
  final int failed;
}

/// Modal de detalle con lectura híbrida (GET /notes/:id), edición (PATCH) y
/// borrado (DELETE). El contenido local se muestra de inmediato como fallback.
class _NoteDetailSheet extends StatefulWidget {
  final ScrollController scrollController;
  final LocalNote note;
  final bool isMine;
  final bool isLocalOnly;
  final String tag;
  final int likesCount;
  final bool isLiked;
  final bool isSaved;
  final ValueChanged<String>? onTagTap;
  final List<Map<String, dynamic>> resources;
  final VoidCallback onToggleLike;
  final VoidCallback onToggleSave;
  final VoidCallback onShare;
  final Future<_RemoteResult> Function() onFetchRemote;
  final Future<_EditSaveOutcome> Function(
    String title,
    String content,
    String visibility,
    List<String>? tags,
  )
  onSaveEdit;
  final Future<_RemoteResult> Function() onDelete;
  final Future<_RemoteResult> Function() onClone;
  // Red de seguridad para aperturas que alcanzaron al sync en curso
  // (p. ej. timeout de la espera al abrir): el detalle se refresca solo.
  final Future<void>? Function(String noteId)? pendingSyncOf;
  final Future<LocalNote?> Function(String noteId)? refreshNote;
  final void Function(LocalNote fresh)? onReopenWith;
  final LocalNotesRepository? repo;
  final String? ownerId;

  const _NoteDetailSheet({
    required this.scrollController,
    required this.note,
    required this.isMine,
    required this.isLocalOnly,
    required this.tag,
    required this.likesCount,
    required this.isLiked,
    required this.isSaved,
    this.onTagTap,
    this.resources = const [],
    required this.onToggleLike,
    required this.onToggleSave,
    required this.onShare,
    required this.onFetchRemote,
    required this.onSaveEdit,
    required this.onDelete,
    required this.onClone,
    this.pendingSyncOf,
    this.refreshNote,
    this.onReopenWith,
    this.repo,
    this.ownerId,
  });

  @override
  State<_NoteDetailSheet> createState() => _NoteDetailSheetState();
}

class _NoteDetailSheetState extends State<_NoteDetailSheet> {
  List<Map<String, dynamic>> _attachments = [];
  final Set<String> _removedResources = {};
  bool _removingAttachment = false;
  bool _linkingAttachment = false;
  // IDs marcados para borrar al GUARDAR (Fase 5): X en Editar solo marca,
  // CANCELAR los restaura, GUARDAR hace PATCH y luego DELETE reales.
  final Set<String> _pendingRemovedIds = {};
  // Respaldo para que CANCELAR restaure los adjuntos quitados durante Editar.
  List<Map<String, dynamic>> _attachmentsBackup = [];
  Set<String> _removedResourcesBackup = {};
  late String _title;
  late String _content;
  // Visibilidad vigente (badge de cabecera) y la elegida en modo Editar;
  // solo se confirma al GUARDAR con éxito, CANCELAR la descarta.
  late String _visibility;
  late String _editVisibility;
  late List<String> _tags;
  List<String> _editTags = [];
  late int _likes;
  late bool _liked;
  late bool _saved;
  bool _loadingRemote = true;
  String? _driveWarning;
  bool _remoteNoteUnavailable = false;
  bool _hasPendingLocalCopy = false;
  bool _editing = false;
  bool _saving = false;
  String? _editError;
  bool _deleting = false;
  bool _cloning = false;
  String? _attachNotice;
  bool _attachNoticeOk = false;
  TextEditingController? _titleCtrl;
  TextEditingController? _contentCtrl;
  TextEditingController? _tagCtrl;
  String? _tagError;

  bool get _canManageNoteLocally =>
      widget.isMine ||
      widget.isLocalOnly ||
      !_isRemoteNote(widget.note.id) ||
      widget.note.needsSync ||
      _hasPendingLocalCopy;

  @override
  void initState() {
    super.initState();
    _title = widget.note.title;
    _content = widget.note.content;
    _visibility = widget.note.visibility;
    _editVisibility = _visibility;
    _tags = List<String>.of(_decodeStoredNoteTags(widget.note.tagsJson));
    _likes = widget.likesCount;
    _liked = widget.isLiked;
    _saved = widget.isSaved;
    _hasPendingLocalCopy = widget.note.needsSync || widget.isLocalOnly;
    _loadRemote();
    // Si la apertura alcanzó al sync en curso, refrescar solo al
    // finalizarlo (una vez, sin polling): el usuario no cierra/reabre.
    unawaited(_settlePendingSync());
  }

  bool _settleDone = false;

  Future<void> _settlePendingSync() async {
    if (_settleDone) return;
    final pendingOf = widget.pendingSyncOf;
    if (pendingOf == null) return;
    final pending = pendingOf(widget.note.id);
    if (pending == null) return;
    _settleDone = true;
    try {
      await pending.timeout(const Duration(seconds: 10));
    } catch (_) {
      // Timeout o fallo: igual se intenta un refresh best-effort abajo.
    }
    if (!mounted) return;
    // Si el sync sigue en curso, reenganchar UNA sola vez a su
    // finalización (sin polling ciego) y refrescar entonces.
    final stillPending = pendingOf(widget.note.id);
    if (stillPending != null) {
      unawaited(
        stillPending.then((_) => _refreshFromSync()).catchError((_) {}),
      );
    }
    await _refreshFromSync();
  }

  /// Trae la nota vigente del padre y actualiza el detalle: si el id cambió
  /// (tempId → UUID) se reabre con datos reales; si no, recarga remota.
  Future<void> _refreshFromSync() async {
    if (!mounted) return;
    final fresh = await widget.refreshNote?.call(widget.note.id);
    if (!mounted) return;
    if (fresh != null && fresh.id != widget.note.id) {
      widget.onReopenWith?.call(fresh);
      return;
    }
    await _loadRemote();
  }

  @override
  void dispose() {
    _disposeEditControllers();
    super.dispose();
  }

  /// Aviso humano según el estado REAL:
  /// - id local (timestamp, sin '-') que nunca se sincronizó → pendiente;
  /// - id backend (UUID) ilegible → fallo del servidor, sin tecnicismos.
  String _remoteWarningFor(String noteId, _RemoteResult res) {
    final neverSynced = !noteId.contains('-');
    if (res.code == 'note_unavailable' ||
        (res.message ?? '').contains('no disponible') ||
        res.status == 404) {
      if (neverSynced) {
        return 'Este apunte todavía no se ha sincronizado con Google Drive.';
      }
      return 'No pudimos abrir la versión guardada. Inténtalo más tarde.';
    }
    if (res.status == 403) {
      return 'No tienes acceso a este apunte.';
    }
    return 'No se pudo cargar la versión del servidor. Se muestra la copia local.';
  }

  /// Adjuntos que «Guardar copia local» dejó en la base para esta nota. Se
  /// usan como fuente cuando el detalle remoto ya no puede responder.
  Future<List<Map<String, dynamic>>> _cachedAttachmentResources() async {
    final repo = widget.repo;
    final ownerId = widget.ownerId;
    if (repo == null || ownerId == null || ownerId.isEmpty) return const [];
    try {
      final cached = await repo.localAttachmentsForNote(
        noteId: widget.note.id,
        ownerId: ownerId,
      );
      return cachedAttachmentResources(widget.note.id, cached);
    } catch (_) {
      return const [];
    }
  }

  Future<void> _loadRemote() async {
    final local = await widget.refreshNote?.call(widget.note.id);
    if (!mounted) return;
    if (local != null && local.needsSync) {
      setState(() {
        _hasPendingLocalCopy = true;
        _title = local.title;
        _content = local.content;
        _visibility = local.visibility;
        if (!_editing) {
          _tags = List<String>.of(_decodeStoredNoteTags(local.tagsJson));
        }
      });
    }
    final cachedAttachments = await _cachedAttachmentResources();
    if (!mounted) return;
    if (cachedAttachments.isNotEmpty) {
      setState(() => _attachments = cachedAttachments);
    }
    final res = await widget.onFetchRemote();
    if (!mounted) return;
    setState(() {
      _loadingRemote = false;
      if (res.ok) {
        final d = res.data ?? {};
        _attachments = attachmentResources(
          widget.note.id,
          (d['attachments'] as List?) ?? [],
        );
        final rc = d['content'];
        if (rc is String) _content = rc;
        final rt = d['title'];
        if (rt is String && rt.isNotEmpty) _title = rt;
        final remoteTags = d['tags'];
        if (!_editing && remoteTags is List) {
          _tags = remoteTags.whereType<String>().toList();
        }
      } else if (res.status == -1) {
        // Offline: se mantiene el contenido y los adjuntos locales.
      } else {
        _remoteNoteUnavailable =
            res.code == 'note_unavailable' ||
            (res.status == 404 && res.code != 'note_deleted');
        final hasLocalCopy =
            widget.note.needsSync || widget.note.content.isNotEmpty;
        _driveWarning = _remoteNoteUnavailable && hasLocalCopy
            ? null
            : _remoteWarningFor(widget.note.id, res);
      }
    });
  }

  /// Editar solo si la lectura remota no reportó error: con el aviso
  /// visible se bloquea mostrando el mismo motivo.
  /// Eliminar permanece habilitado para limpiar la referencia local.
  void _onEditTap() {
    if (_driveWarning != null &&
        !_remoteNoteUnavailable &&
        !_canManageNoteLocally) {
      showAppErrorDialog(context, message: _driveWarning!);
      return;
    }
    _startEdit();
  }

  void _startEdit() {
    _titleCtrl = TextEditingController(text: _title);
    _contentCtrl = TextEditingController(text: _content);
    _contentCtrl?.addListener(_onEditContentChanged);
    _tagCtrl = TextEditingController();
    setState(() {
      _editing = true;
      _editError = null;
      _editVisibility = _visibility;
      _editTags = List<String>.of(_tags);
      _tagError = null;
      _pendingRemovedIds.clear();
      // Snapshot para que CANCELAR restaure el estado previo.
      _attachmentsBackup = List<Map<String, dynamic>>.from(_attachments);
      _removedResourcesBackup = Set<String>.from(_removedResources);
    });
    // Entrar a Editar debe mostrar el inicio del formulario (título y
    // visibilidad), no conservar el desplazamiento de la lectura.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.scrollController.hasClients) {
        widget.scrollController.jumpTo(0);
      }
    });
  }

  void _onEditContentChanged() {
    if (mounted) setState(() {});
  }

  void _cancelEdit() {
    setState(() {
      _editing = false;
      _editError = null;
      _tagError = null;
      // Cancelar no borra nada: se restauran los marcados y los adjuntos.
      _pendingRemovedIds.clear();
      _attachments = List<Map<String, dynamic>>.from(_attachmentsBackup);
      _removedResources
        ..clear()
        ..addAll(_removedResourcesBackup);
    });
    _releaseEditControllersAfterFrame();
  }

  void _releaseEditControllersAfterFrame() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _disposeEditControllers();
    });
  }

  void _disposeEditControllers() {
    _contentCtrl?.removeListener(_onEditContentChanged);
    _titleCtrl?.dispose();
    _titleCtrl = null;
    _contentCtrl?.dispose();
    _contentCtrl = null;
    _tagCtrl?.dispose();
    _tagCtrl = null;
  }

  List<String> get _editTagSuggestions =>
      _noteTagSuggestionsFor(_tagCtrl?.text ?? '', _editTags);

  void _addEditTag() {
    _addEditTagValue(_tagCtrl?.text ?? '');
  }

  bool _addEditTagValue(String raw) {
    final tag = _normalizeNoteTagInput(raw);
    if (tag.isEmpty) return true;
    if (!_isValidNoteTag(tag)) {
      setState(
        () => _tagError =
            'Usa letras, números, espacios, comas, guiones o _ '
            '(máx. 100 caracteres).',
      );
      return false;
    }
    if (_editTags.contains(tag)) {
      _tagCtrl?.clear();
      setState(() => _tagError = null);
      return true;
    }
    if (_editTags.length >= 10) {
      setState(() => _tagError = 'Puedes agregar hasta 10 etiquetas.');
      return false;
    }
    setState(() {
      _editTags.add(tag);
      _tagCtrl?.clear();
      _tagError = null;
    });
    return true;
  }

  Future<void> _confirmEdit() async {
    final t = _titleCtrl?.text.trim() ?? '';
    var c = _contentCtrl?.text ?? '';
    if (t.isEmpty) {
      setState(() => _editError = 'El título no puede estar vacío.');
      return;
    }
    // Si el usuario escribió una etiqueta sin pulsar +, se incorpora antes de
    // guardar (validando igual que el botón agregar).
    if (!_addEditTagValue(_tagCtrl?.text ?? '')) return;
    final tags = _sameNoteTags(_editTags, _tags)
        ? null
        : List<String>.unmodifiable(_editTags);
    // 1. Eliminar del contenido las refs inline de los marcados.
    // Borrar solo Markdown NO borra el attachment; QUITAR sí (paso 3).
    for (final id in _pendingRemovedIds) {
      final resource = _attachments.firstWhere(
        (a) => a['attachment_id'] == id,
        orElse: () => {'attachment_id': id, 'url': ''},
      );
      c = removeAttachmentReferences(c, resource);
    }
    // LaTeX: neutraliza macros peligrosos dentro de las fórmulas antes de
    // guardar (el resto del contenido no cambia).
    c = sanitizeNoteMarkdown(c);
    setState(() {
      _saving = true;
      _editError = null;
    });
    // 2. PATCH contenido/versión.
    final outcome = await widget.onSaveEdit(t, c, _editVisibility, tags);
    if (!mounted) return;
    if (outcome != _EditSaveOutcome.synced) {
      setState(() => _saving = false);
      switch (outcome) {
        case _EditSaveOutcome.forbidden:
          _editError = 'Solo el autor puede editar este apunte.';
          break;
        case _EditSaveOutcome.unavailable:
          _editError =
              'Este apunte todavía no se ha sincronizado con Google Drive.';
          break;
        case _EditSaveOutcome.offline:
          _editError = 'Sin conexión: se mantiene el contenido local.';
          break;
        case _EditSaveOutcome.conflict:
          _editError =
              'El apunte cambió en otra sesión. Conserva tu texto y vuelve a abrirlo antes de guardar.';
          break;
        case _EditSaveOutcome.missingVersion:
          _editError =
              'El servidor no entregó la versión del apunte. Actualiza Notes y vuelve a abrirlo.';
          break;
        case _EditSaveOutcome.error:
          _editError = 'No se pudo guardar la edición en el servidor.';
          break;
        case _EditSaveOutcome.synced:
          break;
      }
      return;
    }
    // 3. PATCH ok → DELETE físicos de los marcados.
    final toDelete = _pendingRemovedIds.toList();
    if (toDelete.isNotEmpty) {
      setState(() => _removingAttachment = true);
      for (final id in toDelete) {
        if (!mounted) break;
        await _deleteAttachmentFromServer(id);
      }
      if (mounted) setState(() => _removingAttachment = false);
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      _pendingRemovedIds.clear();
      _title = t;
      _content = c;
      _visibility = _editVisibility;
      _tags = List<String>.of(_editTags);
      if (_contentCtrl != null) _contentCtrl!.text = _content;
      _editing = false;
      _releaseEditControllersAfterFrame();
    });
    if (toDelete.isNotEmpty) await _loadRemote();
    return;
  }

  Future<void> _confirmDelete() async {
    final sure = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        title: 'ELIMINAR APUNTE',
        cancelLabel: 'CANCELAR',
        confirmLabel: 'ELIMINAR',
        confirmVariant: NeobrutalistButtonVariant.danger,
        closeOnConfirm: false,
        onConfirm: () => Navigator.of(context).pop(true),
        content: Text(
          '¿Eliminar este apunte? También se eliminarán sus archivos adjuntos.',
          style: TextStyle(fontWeight: FontWeight.w600, color: AppColors.text),
        ),
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _deleting = true);
    final res = await widget.onDelete();
    if (!mounted) return;
    setState(() => _deleting = false);
    if (res.ok) {
      Navigator.pop(context);
    } else {
      showAppErrorDialog(
        context,
        message: res.status == -1
            ? 'Sin conexión: no se pudo eliminar.'
            : 'No se pudo eliminar. Inténtalo más tarde.',
      );
    }
  }

  String _fmtDate(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  String _cloneErrorText(_RemoteResult res) {
    if (res.status == -1) return 'Sin conexión: no se pudo guardar la copia.';
    return notesFriendlyMessage(
      res.status,
      res.code,
      fallback: 'No se pudo guardar la copia. Inténtalo más tarde.',
    );
  }

  /// Cambios locales pendientes según lo conocido al abrir el detalle
  /// (id local sin sincronizar, insignia LOCAL o `needsSync`).
  bool get _tutorSyncPending =>
      !_isRemoteNote(widget.note.id) ||
      widget.isLocalOnly ||
      widget.note.needsSync ||
      _hasPendingLocalCopy;

  /// Abre el tutor de IA. Antes vuelve a leer la nota en Drift: `needsSync`
  /// es la señal fiable de cambios locales sin subir. Si los hay, no se abre
  /// (la IA usaría una versión desactualizada) y se avisa.
  Future<void> _openTutor() async {
    var pending = _tutorSyncPending;
    if (_isRemoteNote(widget.note.id) && widget.refreshNote != null) {
      final current = await widget.refreshNote!(widget.note.id);
      if (!mounted) return;
      if (current != null) pending = current.needsSync;
    }
    if (pending) {
      showAppErrorDialog(context, message: kNoteTutorSyncFirstMessage);
      return;
    }
    await openNoteTutor(context, noteId: widget.note.id, noteTitle: _title);
  }

  Future<void> _confirmClone() async {
    setState(() => _cloning = true);
    final res = await widget.onClone();
    if (!mounted) return;
    setState(() => _cloning = false);
    if (!res.ok) {
      showAppErrorDialog(context, message: _cloneErrorText(res));
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.border,
        content: Text(
          'Copia guardada exitosamente en tu Drive',
          style: TextStyle(
            color: AppColors.surface,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Future<void> _downloadResource(Map<String, dynamic> resource) async {
    final url = (resource['url'] ?? '') as String;
    final info = _ResourceFileInfo.resolve(url);
    String message;
    var error = false;
    if (info.localFile != null) {
      final dest = await _copyLocalResourceToDownloads(info.localFile!);
      message = dest != null
          ? 'Documento copiado a descargas: $dest'
          : 'El archivo ya está en disco: ${info.localFile!.absolute.path}';
    } else if (info.isRemote) {
      final opened = await _openResourceExternally(url);
      message = opened
          ? 'Abriendo el archivo…'
          : 'No se pudo abrir el archivo.';
      error = !opened;
    } else {
      message = 'No se encontró el archivo para descargar: ${resource['name']}';
      error = true;
    }
    if (!mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.border,
        content: Text(
          message,
          style: TextStyle(
            color: AppColors.surface,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  void _showResourceDialog(Map<String, dynamic> resource) {
    final identity = resourceIdentity(resource['url'] as String? ?? '');
    final matched = _mergedResources.where(
      (r) =>
          resourceIdentity(r['url'] as String? ?? '') == identity ||
          urlMatchesAttachment(r, identity),
    );
    final resolved = matched.isEmpty ? resource : matched.first;
    showNeobrutalistDialog<void>(
      context: context,
      dialog: _ResourceViewerDialog(resource: resolved),
    );
  }

  /// Adjunto recién subido desde la edición: registra su metadata contra la
  /// nota (si ya tiene UUID remoto) y muestra confirmación en el banner.
  Future<void> _onAttachmentUploadedInEdit(_DriveUploadResult result) async {
    if (mounted) {
      setState(() {
        _attachNotice =
            'Subido a Google Drive: ${result.fileName ?? 'adjunto'}';
        _attachNoticeOk = true;
      });
    }
    final externalId = result.externalFileId;
    final noteId = widget.note.id;
    if (externalId == null || externalId.isEmpty) return;
    // Los ids locales (solo dígitos) aún no existen en el backend.
    if (noteId.isEmpty || int.tryParse(noteId) != null) return;
    setState(() => _linkingAttachment = true);
    try {
      final res = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .post(
                Uri.parse('$notesBaseUrl/notes/$noteId/attachments'),
                headers: _notesAuthHeaders(),
                body: jsonEncode(<String, dynamic>{
                  'external_file_id': externalId,
                  'file_name': result.fileName,
                  'file_type': result.fileType,
                  'file_size_bytes': result.fileSizeBytes,
                  'is_inline': result.isInline,
                }),
              )
              .timeout(const Duration(seconds: 8)),
        ),
      );
      if (res.statusCode == 201 && mounted) {
        final payload =
            jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        final id = payload['attachment_id'] as String?;
        if (id != null && result.fileUrl != null && _contentCtrl != null) {
          _contentCtrl!.text = _contentCtrl!.text.replaceAll(
            '(${result.fileUrl})',
            '(attachment:$id)',
          );
        }
        setState(
          () => _attachments.addAll(
            attachmentResources(noteId, [
              {
                'id': payload['attachment_id'],
                'note_id': noteId,
                'file_url': result.fileUrl,
                'file_name': result.fileName,
                'file_type': result.fileType,
                'external_file_id': externalId,
              },
            ]),
          ),
        );
      } else if (res.statusCode != 201 && mounted) {
        setState(() {
          _attachNotice =
              'El apunte se conservó, pero no se pudo vincular ${result.fileName ?? 'el archivo'}.';
          _attachNoticeOk = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _attachNotice =
              'El apunte se conservó, pero no se pudo vincular ${result.fileName ?? 'el archivo'}.';
          _attachNoticeOk = false;
        });
      }
    } finally {
      if (mounted) setState(() => _linkingAttachment = false);
    }
  }

  List<Map<String, dynamic>> get _mergedResources {
    // 1 attachment ID = 1 tarjeta. Las referencias inline `attachment:<uuid>`
    // que resuelven al adjunto real no generan tarjeta extra; las stale se
    // excluyen para no mostrar una tarjeta genérica duplicada.
    final markdown = _resourcesFromMarkdown(_content);
    final merged = mergeAttachmentResources(_attachments, [
      ...widget.resources,
      ...markdown,
    ]);
    return merged.where((r) {
      final id = r['attachment_id'] as String?;
      if (id != null && id.isNotEmpty) {
        if (_removedResources.contains('attachment:$id')) return false;
      }
      final key = resourceIdentity((r['url'] ?? r['name']) as String);
      return !_removedResources.contains(key);
    }).toList();
  }

  /// Marca/desmarca un adjunto para borrar al GUARDAR. No toca el servidor.
  /// CANCELAR limpia [_pendingRemovedIds] y restaura todo. Es el ÚNICO
  /// mecanismo de borrado (todas las X visuales lo llaman): la referencia
  /// Markdown se limpia al GUARDAR y borrar solo Markdown NO elimina.
  void _togglePendingRemove(Map<String, dynamic> resource) {
    if (!widget.isMine || _saving || _removingAttachment) return;
    final id = resource['attachment_id'] as String?;
    if (id == null || id.isEmpty) return;
    setState(() {
      if (_pendingRemovedIds.contains(id)) {
        _pendingRemovedIds.remove(id);
      } else {
        _pendingRemovedIds.add(id);
      }
    });
  }

  /// DELETE físico contra el backend. Solo se llama tras PATCH exitoso.
  /// Si falla: mensaje humano + recarga desde servidor sin fingir.
  Future<bool> _deleteAttachmentFromServer(String id) async {
    try {
      final response = await AuthedHttp.run(
        () => _withNotesClient(
          (client) => client
              .delete(
                Uri.parse(
                  '$notesBaseUrl/notes/${widget.note.id}/attachments/$id',
                ),
                headers: _notesAuthHeaders(),
              )
              .timeout(const Duration(seconds: 30)),
        ),
      );
      debugPrint(
        '[Notes] DELETE ATTACHMENT note=${widget.note.id} attachment=$id status=${response.statusCode}',
      );
      if (response.statusCode != 200 && response.statusCode != 204) {
        throw const FormatException('delete failed');
      }
      debugPrint(
        '[Notes] ATTACHMENT attachment=$id status=${response.statusCode}',
      );
      if (!mounted) return false;
      setState(() {
        for (final resource in _attachments.where(
          (resource) => resource['attachment_id'] == id,
        )) {
          final url = resource['url'] as String?;
          if (url != null && url.isNotEmpty) {
            _removedResources.add(resourceIdentity(url));
          }
        }
        _removedResources.add('attachment:$id');
        _pendingRemovedIds.remove(id);
        _attachments.removeWhere((a) => a['attachment_id'] == id);
      });
      return true;
    } catch (_) {
      if (mounted) {
        showAppErrorDialog(
          context,
          message: 'No se pudo quitar el archivo. Puedes volver a intentarlo.',
        );
      }
      return false;
    }
  }

  /// Tarjeta de lectura: miniatura + filename, sin QUITAR ni X.
  Widget _readOnlyResource(Map<String, dynamic> resource, Widget child) {
    final name = (resource['name'] ?? 'Adjunto') as String;
    if (resource['type'] != 'image') return child;
    return Container(
      width: 160,
      decoration: BoxDecoration(
        // Fondo neutro del canvas en lugar de blanco puro: cualquier hueco
        // sobrante de la miniatura se funde con la paleta neobrutalista.
        color: AppColors.bg,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      clipBehavior: Clip.hardEdge,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          child,
          Container(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: AppColors.outline, width: 2),
              ),
              color: AppColors.bg,
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Sección exclusiva de Editar: ARCHIVOS ADJUNTOS con X por attachment.
  /// Marca pending (SE QUITARÁ, con DESHACER), no borra hasta GUARDAR.
  Widget _buildEditAttachments() {
    if (!widget.isMine || _attachments.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'ARCHIVOS ADJUNTOS (${_attachments.length})',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              // X siempre disponible al editar nota propia (sin feature
              // flag): marca pending, con DESHACER y borrado real al GUARDAR.
              for (final att in _attachments)
                _EditAttachmentChip(
                  resource: att,
                  pending: _pendingRemovedIds.contains(att['attachment_id']),
                  onToggle: () => _togglePendingRemove(att),
                ),
            ],
          ),
          if (_pendingRemovedIds.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Se quitarán al GUARDAR. CANCELAR los conserva.',
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted,
                ),
              ),
            ),
        ],
      ),
    );
  }

  List<Widget> _buildResourceItems() {
    final resources = _mergedResources;
    final images = resources.where((r) => r['type'] == 'image').toList();
    final docs = resources.where((r) => r['type'] != 'image').toList();
    // La X solo aparece para el dueño durante la edición (marca pending y
    // limpia el Markdown); en lectura pura las tarjetas son informativas.
    final canRemove = widget.isMine && _editing;
    return <Widget>[
      if (images.isNotEmpty) ...[
        if (docs.isNotEmpty) ...[
          Text(
            'IMÁGENES',
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 10,
              letterSpacing: 0.5,
              color: AppColors.muted,
            ),
          ),
          const SizedBox(height: 8),
        ],
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final img in images)
              _readOnlyResource(
                img,
                _ResourceImageThumb(
                  resource: img,
                  onTap: () => _showResourceDialog(img),
                  // X de Development recableada al ÚNICO mecanismo pending.
                  onRemove: canRemove ? () => _togglePendingRemove(img) : null,
                ),
              ),
          ],
        ),
        if (docs.isNotEmpty) const SizedBox(height: 14),
      ],
      if (docs.isNotEmpty) ...[
        Text(
          'DOCUMENTOS',
          style: TextStyle(
            fontWeight: FontWeight.w900,
            fontSize: 10,
            letterSpacing: 0.5,
            color: AppColors.muted,
          ),
        ),
        const SizedBox(height: 8),
        for (final doc in docs) ...[
          _readOnlyResource(
            doc,
            _ResourceDocTile(
              resource: doc,
              onView: () => _showResourceDialog(doc),
              onDownload: _downloadResource,
              // X de Development recableada al ÚNICO mecanismo pending.
              onRemove: canRemove ? () => _togglePendingRemove(doc) : null,
            ),
          ),
          const SizedBox(height: 8),
        ],
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border(
          top: BorderSide(color: AppColors.outline, width: 2),
          left: BorderSide(color: AppColors.outline, width: 2),
          right: BorderSide(color: AppColors.outline, width: 2),
        ),
        boxShadow: [AppShadows.hard6],
      ),
      child: ClipRect(
        child: CustomPaint(
          painter: const _DottedPaperPainter(),
          child: LayoutBuilder(
            builder: (context, box) {
              return Column(
                children: [
                  Container(
                    margin: const EdgeInsets.only(top: 10, bottom: 6),
                    width: 44,
                    height: 4,
                    color: AppColors.text,
                  ),
                  Expanded(child: _buildBody(box)),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// Alto de la barra del sistema: la hoja llega hasta el borde inferior y, con
  /// la de tres botones de Android, tapaba las últimas acciones.
  double get _systemBar => MediaQuery.paddingOf(context).bottom;

  Widget _buildBody(BoxConstraints box) {
    if (_editing) return _buildEditBody(box);
    final compact = box.maxWidth < AppDimens.breakpointCompact;
    final outerPad = compact ? 10.0 : 28.0;
    // El documento conserva un pequeño margen de scroll (aunque el apunte sea
    // corto) para que abrir el modal y desplazarse hasta las acciones no se
    // sienta rígido y el foco pueda alcanzar la barra inferior.
    return SingleChildScrollView(
      controller: widget.scrollController,
      padding: EdgeInsets.fromLTRB(outerPad, 4, outerPad, 24 + _systemBar),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight + 160),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: _noteEditorMaxWidth,
                ),
                child: _buildDocumentCard(box, compact),
              ),
            ),
            const SizedBox(height: 14),
            _buildSheetFooter(compact),
          ],
        ),
      ),
    );
  }

  /// Edición: conserva el formulario de siempre a ancho completo (editor +
  /// vista previa), con su cabecera de visibilidad, categoría y fecha.
  Widget _buildEditBody(BoxConstraints box) {
    return SingleChildScrollView(
      controller: widget.scrollController,
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + _systemBar),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: _visibility == 'public'
                      ? AppColors.accentBlueDeep
                      : AppColors.accentYellow,
                  border: Border.all(color: AppColors.outline, width: 1.5),
                ),
                child: Text(
                  _visibility == 'public' ? 'PÚBLICO' : 'PRIVADO',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.5,
                    color: _visibility == 'public'
                        ? AppColors.surface
                        : AppColors.text,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.bg,
                      border: Border.all(color: AppColors.outline, width: 1.5),
                    ),
                    child: Text(
                      widget.tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                _fmtDate(widget.note.updatedAt),
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
          if (_loadingRemote) ...[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              color: AppColors.text,
              backgroundColor: AppColors.bg,
            ),
            const SizedBox(height: 4),
            Text(
              'Sincronizando con Drive…',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: AppColors.muted,
              ),
            ),
          ],
          const SizedBox(height: 16),
          _buildEditContent(box),
        ],
      ),
    );
  }

  Widget _buildDocumentCard(BoxConstraints box, bool compact) {
    final paperPadding = compact
        ? const EdgeInsets.fromLTRB(16, 20, 16, 24)
        : const EdgeInsets.fromLTRB(40, 32, 40, 36);
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.dialog,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildDocumentTopBar(compact),
          if (_loadingRemote) _buildSyncBanner(),
          Padding(
            padding: paperPadding,
            child: _buildReadingContent(box, compact),
          ),
          _buildActionBar(compact),
        ],
      ),
    );
  }

  Widget _buildDocumentTopBar(bool compact) {
    final foreground = AppColors.onPrimary;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 18,
        vertical: 11,
      ),
      decoration: BoxDecoration(color: AppColors.border),
      child: Row(
        children: [
          Icon(Icons.description_rounded, size: 16, color: foreground),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'DOCUMENTO / .MD',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: compact ? 10 : 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: compact ? 0.4 : 1.0,
                color: foreground,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Container(width: 7, height: 7, color: AppColors.accentYellow),
          const SizedBox(width: 7),
          Text(
            _visibility == 'public' ? 'PÚBLICO' : 'PRIVADO',
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: compact ? 10 : 11.5,
              fontWeight: FontWeight.w800,
              letterSpacing: compact ? 0.4 : 1.0,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSyncBanner() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border(
          bottom: BorderSide(color: AppColors.outline, width: 1.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            color: AppColors.text,
            backgroundColor: AppColors.bg,
          ),
          const SizedBox(height: 5),
          Text(
            'Sincronizando con Drive…',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.muted,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWarningBox() {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.warningTint,
        border: Border.all(color: AppColors.outline, width: 1.5),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: AppColors.text, size: 18),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _driveWarning!,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildReadingContent(BoxConstraints box, bool compact) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_driveWarning != null) ...[
          _buildWarningBox(),
          const SizedBox(height: 16),
        ],
        if (_tags.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [for (final tag in _tags) _buildReadingTagChip(tag)],
          ),
          SizedBox(height: compact ? 18 : 24),
        ],
        _buildReadingTitleRow(compact),
        SizedBox(height: compact ? 12 : 16),
        _buildReadingMetaLine(),
        SizedBox(height: compact ? 20 : 28),
        NoteMarkdownBody(
          content: _content,
          editorial: true,
          resources: _mergedResources,
          onOpenResource: _showResourceDialog,
          imageBuilder: _buildResourceImage,
        ),
        if (_mergedResources.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(height: 2, color: AppColors.outline),
          const SizedBox(height: 18),
          Row(
            children: [
              const _EditorialSectionNumber('01'),
              const SizedBox(width: 10),
              Icon(Icons.folder_open_rounded, size: 17, color: AppColors.text),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'RECURSOS ADJUNTOS',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    letterSpacing: 0.5,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ..._buildResourceItems(),
        ],
      ],
    );
  }

  Widget _buildReadingTagChip(String tag) {
    final chip = Container(
      key: ValueKey('note-detail-tag-$tag'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.accentYellow,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Text(
        '#$tag',
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w800,
          color: AppColors.onAccent,
          letterSpacing: 0.2,
        ),
      ),
    );
    final onTap = widget.onTagTap;
    if (onTap == null) return chip;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => onTap(tag),
        child: chip,
      ),
    );
  }

  Widget _buildReadingTitleRow(bool compact) {
    return Text(
      _title,
      style: TextStyle(
        fontSize: compact ? 32 : 56,
        height: 1.02,
        fontWeight: FontWeight.w900,
        letterSpacing: compact ? -0.8 : -1.6,
        color: AppColors.text,
      ),
    );
  }

  Widget _buildReadingMetaLine() {
    final category = widget.tag.trim();
    return Row(
      children: [
        if (category.isNotEmpty) ...[
          Flexible(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.bg,
                border: Border.all(color: AppColors.outline, width: 1.5),
              ),
              child: Text(
                category.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0.4,
                  color: AppColors.text,
                ),
              ),
            ),
          ),
          const SizedBox(width: 10),
        ],
        Icon(Icons.schedule_rounded, size: 13, color: AppColors.muted),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            'Actualizado ${_fmtDate(widget.note.updatedAt)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.muted,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSheetFooter(bool compact) {
    final style = TextStyle(
      fontFamily: 'monospace',
      fontSize: compact ? 9 : 10,
      fontWeight: FontWeight.w800,
      letterSpacing: 1.0,
      color: AppColors.mutedStrong,
    );
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 4 : 8),
      child: Row(
        children: [
          Text('ARCHIVO PERSONAL', style: style),
          const Spacer(),
          Text('APUNTE', style: style),
        ],
      ),
    );
  }

  Widget _buildActionBar(bool compact) {
    final actions = <Widget>[
      _DocumentActionButton(
        icon: _liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        label: 'Me gusta',
        isActive: _liked,
        activeColor: AppColors.errorDeep,
        activeForeground: AppColors.surface,
        count: _likes,
        compact: compact,
        onTap: () {
          setState(() {
            _liked = !_liked;
            _likes += _liked ? 1 : -1;
          });
          widget.onToggleLike();
        },
      ),
      // El autor no puede guardar su propio apunte (el backend también
      // lo rechaza con cannot_save_own_note).
      if (!_canManageNoteLocally)
        _DocumentActionButton(
          icon: _saved ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
          label: 'Guardar',
          isActive: _saved,
          activeColor: AppColors.accentYellow,
          activeForeground: AppColors.onAccent,
          compact: compact,
          onTap: () {
            setState(() => _saved = !_saved);
            widget.onToggleSave();
          },
        ),
      _DocumentActionButton(
        icon: Icons.ios_share_rounded,
        label: 'Compartir',
        compact: compact,
        onTap: widget.onShare,
      ),
      // Tutor de IA (5_4_3): responde con la versión guardada en Drive.
      // Con cambios locales sin sincronizar se muestra atenuado y avisa.
      if (!_editing)
        _DocumentActionButton(
          key: const Key('note-ask-ai'),
          icon: Icons.auto_awesome_rounded,
          label: 'Preguntar a la IA',
          accent: true,
          dimmed: _tutorSyncPending,
          compact: compact,
          onTap: _openTutor,
        ),
      if (!_canManageNoteLocally)
        _DocumentActionButton(
          icon: Icons.copy_rounded,
          label: _cloning ? '…' : 'Copiar a mis apuntes',
          compact: compact,
          onTap: _cloning ? () {} : _confirmClone,
        ),
      if (_canManageNoteLocally && !_editing)
        _DocumentActionButton(
          icon: Icons.edit_outlined,
          label: 'Editar',
          compact: compact,
          onTap: _onEditTap,
        ),
    ];
    Widget? danger;
    if (_canManageNoteLocally && !_editing) {
      danger = _DocumentActionButton(
        icon: Icons.delete_outline_rounded,
        label: _deleting ? '…' : 'Eliminar',
        compact: compact,
        onTap: _deleting ? () {} : _confirmDelete,
      );
    }
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 12 : 16,
        vertical: compact ? 10 : 14,
      ),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border(
          top: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          if (!compact && box.maxWidth >= 700) {
            return Row(
              children: [
                Expanded(
                  child: Wrap(spacing: 10, runSpacing: 10, children: actions),
                ),
                if (danger != null) ...[const SizedBox(width: 12), danger],
              ],
            );
          }
          return Wrap(
            spacing: compact ? 8 : 10,
            runSpacing: compact ? 8 : 10,
            children: [...actions, ?danger],
          );
        },
      ),
    );
  }

  Widget _buildEditContent(BoxConstraints box) {
    // Editor alto (~60 % del sheet): deja visibles título, barra de adjuntos
    // y botones GUARDAR/CANCELAR en una ventana de escritorio normal.
    final editorHeight = (box.maxHeight * 0.6).clamp(320.0, double.infinity);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_driveWarning != null) ...[
          _buildWarningBox(),
          const SizedBox(height: 16),
        ],
        const AppFieldLabel('TÍTULO'),
        const SizedBox(height: 4),
        TextField(
          controller: _titleCtrl,
          decoration: appInputDecoration('Título'),
        ),
        const SizedBox(height: 12),
        _VisibilitySelector(
          value: _editVisibility,
          enabled: !_saving,
          onChanged: (v) => setState(() => _editVisibility = v),
        ),
        if (_editVisibility != _visibility) ...[
          const SizedBox(height: 6),
          _VisibilityChangeNotice(toPublic: _editVisibility == 'public'),
        ],
        const SizedBox(height: 12),
        const AppFieldLabel('ETIQUETAS'),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('edit-note-tag-input'),
                controller: _tagCtrl,
                enabled: !_saving,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _addEditTag(),
                onChanged: (_) => setState(() => _tagError = null),
                decoration: appInputDecoration(
                  'Escribe una etiqueta, ej. #ola',
                ).copyWith(errorText: _tagError),
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
            NeobrutalistIconButton(
              key: const Key('edit-note-add-tag'),
              icon: Icons.add_rounded,
              tooltip: 'Agregar etiqueta',
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _saving ? null : _addEditTag,
            ),
          ],
        ),
        if (_editTagSuggestions.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Container(
            key: const Key('edit-note-tag-suggestions'),
            padding: const EdgeInsets.all(AppDimens.spaceSm),
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              boxShadow: AppShadows.badge,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppFieldLabel('CARRERAS, CURSOS Y FACULTADES'),
                const SizedBox(height: AppDimens.spaceSm),
                for (final suggestion in _editTagSuggestions) ...[
                  NeobrutalistButton(
                    key: ValueKey('edit-note-tag-suggestion-$suggestion'),
                    label: suggestion,
                    variant: NeobrutalistButtonVariant.secondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceSm,
                      vertical: AppDimens.spaceSm,
                    ),
                    expand: true,
                    onPressed: _saving
                        ? null
                        : () => _addEditTagValue(suggestion),
                  ),
                  if (suggestion != _editTagSuggestions.last)
                    const SizedBox(height: AppDimens.spaceSm),
                ],
              ],
            ),
          ),
        ],
        if (_editTags.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              for (final tag in _editTags)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    NeobrutalistBadge(
                      label: '#$tag',
                      tone: NeobrutalistTone.accent,
                      compact: true,
                    ),
                    NeobrutalistIconButton(
                      key: ValueKey('edit-note-remove-tag-$tag'),
                      icon: Icons.close_rounded,
                      tooltip: 'Quitar #$tag',
                      size: 32,
                      onPressed: _saving
                          ? null
                          : () => setState(() {
                              _editTags.remove(tag);
                              _tagError = null;
                            }),
                    ),
                  ],
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        const AppFieldLabel('CONTENIDO MARKDOWN / LATEX'),
        const SizedBox(height: 4),
        if (_contentCtrl != null)
          SizedBox(
            height: editorHeight,
            child: MarkdownLiveEditor(
              controller: _contentCtrl!,
              expand: true,
              editor: TextField(
                controller: _contentCtrl,
                expands: true,
                minLines: null,
                maxLines: null,
                textAlignVertical: TextAlignVertical.top,
                keyboardType: TextInputType.multiline,
                style: const TextStyle(fontSize: 16, height: 1.45),
                decoration: appInputDecoration('Contenido Markdown'),
              ),
              previewBuilder: (text) => NoteMarkdownBody(
                content: text,
                resources: _mergedResources,
                onOpenResource: _showResourceDialog,
                imageBuilder: _buildResourceImage,
              ),
            ),
          ),
        const SizedBox(height: 8),
        if (_contentCtrl != null) ...[
          _AttachmentToolbar(
            controller: _contentCtrl!,
            onChanged: () => setState(() {}),
            onUploaded: _onAttachmentUploadedInEdit,
            onWarning: (message) {
              if (!mounted) return;
              setState(() {
                _attachNotice = message;
                _attachNoticeOk = false;
              });
            },
          ),
          if (_attachNotice != null) ...[
            const SizedBox(height: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              decoration: BoxDecoration(
                color: _attachNoticeOk
                    ? AppColors.subjectMint
                    : AppColors.accentYellow,
                border: Border.all(color: AppColors.outline, width: 1.5),
                borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              ),
              child: Row(
                children: [
                  Icon(
                    _attachNoticeOk
                        ? Icons.cloud_done_rounded
                        : Icons.info_outline_rounded,
                    size: 14,
                    color: AppColors.text,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _attachNotice!,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w800,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          _DetectedAttachmentsPreview(
            content: _contentCtrl!.text,
            // Borrar solo el snippet NO elimina el attachment (queda
            // en ARCHIVOS ADJUNTOS hasta pulsar su X): semántica
            // validada E2E, distinto del borrado con X.
            onRemoveSnippet: (url) {
              final matches = _attachments.where(
                (a) => urlMatchesAttachment(a, url),
              );
              if (matches.isNotEmpty) {
                _togglePendingRemove(matches.first);
              } else {
                _removeAttachmentUrl(_contentCtrl!, url);
                setState(() {});
              }
            },
            onPreviewResource: _showResourceDialog,
          ),
          _buildEditAttachments(),
        ],
        if (_editError != null) ...[
          const SizedBox(height: 8),
          Text(
            _editError!,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: AppColors.error,
            ),
          ),
        ],
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextButton(
                onPressed: _saving ? null : _cancelEdit,
                child: Text(
                  'CANCELAR',
                  style: TextStyle(
                    color: AppColors.text,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.border,
                  foregroundColor: AppColors.onPrimary,
                  shape: const RoundedRectangleBorder(
                    borderRadius: BorderRadius.zero,
                  ),
                ),
                onPressed: _saving || _linkingAttachment || _removingAttachment
                    ? null
                    : _confirmEdit,
                child: Text(
                  _saving ? 'GUARDANDO…' : 'GUARDAR',
                  style: const TextStyle(fontWeight: FontWeight.w900),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Diálogo modal neobrutalista para creación de notas con barra de adjuntos
/// y previsualización de archivos vinculados en tiempo real.
class _CreateNoteDialog extends StatefulWidget {
  final Future<void> Function(
    String title,
    String content,
    String visibility,
    List<String> tags,
    List<_DriveUploadResult> attachments,
  )
  onCreate;

  /// Título inicial (UX-05: prefijo "[CODE] " desde academic).
  final String initialTitle;

  const _CreateNoteDialog({required this.onCreate, this.initialTitle = ''});

  @override
  State<_CreateNoteDialog> createState() => _CreateNoteDialogState();
}

class _CreateNoteDialogState extends State<_CreateNoteDialog> {
  // El teclado cambia la disposición del formulario: sin estas claves los
  // campos se creaban de nuevo, perdían el foco y el teclado se cerraba.
  final _titleKey = GlobalKey();
  final _editorKey = GlobalKey();
  final _footerKey = GlobalKey();

  late final TextEditingController _titleCtrl;
  late final TextEditingController _contentCtrl;
  late final TextEditingController _tagCtrl;
  late final FocusNode _titleFocus;
  String? _titleError;
  String? _tagError;
  final List<String> _tags = [];
  String _visibility = 'private';
  bool _submitting = false;
  // Adjuntos que ya viven en Drive: se registran contra la nota cuando el
  // backend devuelve su UUID real (POST /notes/{id}/attachments).
  final List<_DriveUploadResult> _pendingAttachments = [];
  String? _attachNotice;
  bool _attachNoticeOk = false;

  @override
  void initState() {
    super.initState();
    _titleCtrl = TextEditingController(text: widget.initialTitle);
    _contentCtrl = TextEditingController();
    _tagCtrl = TextEditingController();
    _titleFocus = FocusNode();
    _titleCtrl.addListener(_onTitleChanged);
    _contentCtrl.addListener(_onContentChanged);
  }

  void _onTitleChanged() {
    // El error se limpia en cuanto el título deja de estar vacío.
    if (_titleError != null && _titleCtrl.text.trim().isNotEmpty) {
      if (mounted) setState(() => _titleError = null);
    }
  }

  void _onContentChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _titleCtrl.removeListener(_onTitleChanged);
    _contentCtrl.removeListener(_onContentChanged);
    _titleCtrl.dispose();
    _contentCtrl.dispose();
    _tagCtrl.dispose();
    _titleFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_titleCtrl.text.trim().isEmpty) {
      // Sin título no se crea: error inline junto al campo (sin cerrar).
      setState(() => _titleError = 'El título es obligatorio.');
      _titleFocus.requestFocus();
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.onCreate(
        _titleCtrl.text.trim(),
        sanitizeNoteMarkdown(_contentCtrl.text.trim()),
        _visibility,
        List.unmodifiable(_tags),
        List.unmodifiable(_pendingAttachments),
      );
    } finally {
      if (mounted) Navigator.of(context).pop();
    }
  }

  void _addTag() {
    _addTagValue(_tagCtrl.text);
  }

  void _addTagValue(String raw) {
    final tag = _normalizeNoteTagInput(raw);
    if (tag.isEmpty) return;
    if (!_isValidNoteTag(tag)) {
      setState(
        () => _tagError =
            'Usa letras, números, espacios, comas, guiones o _ '
            '(máx. 100 caracteres).',
      );
      return;
    }
    if (_tags.contains(tag)) {
      _tagCtrl.clear();
      setState(() => _tagError = null);
      return;
    }
    if (_tags.length >= 10) {
      setState(() => _tagError = 'Puedes agregar hasta 10 etiquetas.');
      return;
    }
    setState(() {
      _tags.add(tag);
      _tagCtrl.clear();
      _tagError = null;
    });
  }

  List<String> get _tagSuggestions =>
      _noteTagSuggestionsFor(_tagCtrl.text, _tags);

  void _onAttachmentUploaded(_DriveUploadResult result) {
    _pendingAttachments.add(result);
    if (!mounted) return;
    setState(() {
      _attachNotice = result.selectedFile != null
          ? 'Archivo preparado: ${result.fileName}. Se adjuntará al crear el apunte.'
          : 'Subido a Google Drive: ${result.fileName ?? 'adjunto'}';
      _attachNoticeOk = true;
    });
  }

  void _onAttachmentWarning(String message) {
    if (!mounted) return;
    setState(() {
      _attachNotice = message;
      _attachNoticeOk = false;
    });
  }

  void _showResource(Map<String, dynamic> res) {
    showNeobrutalistDialog<void>(
      context: context,
      dialog: _ResourceViewerDialog(resource: res),
    );
  }

  @override
  Widget build(BuildContext context) {
    // Acostado (o con texto ampliado) no caben fijos el título y los botones:
    // el diálogo se desplaza completo.
    final scrollsAll =
        context.isShort || (context.isCompact && context.hasLargeText);
    final editor = MarkdownLiveEditor(
      key: _editorKey,
      controller: _contentCtrl,
      expand: true,
      editor: TextField(
        controller: _contentCtrl,
        expands: true,
        minLines: null,
        maxLines: null,
        textAlignVertical: TextAlignVertical.top,
        keyboardType: TextInputType.multiline,
        style: const TextStyle(fontSize: 16, height: 1.45),
        decoration: appInputDecoration('Contenido Markdown'),
      ),
      previewBuilder: (text) => NoteMarkdownBody(
        content: text,
        onOpenResource: _showResource,
        imageBuilder: _buildResourceImage,
      ),
    );
    final header = <Widget>[
      const AppFieldLabel('TÍTULO'),
      const SizedBox(height: 4),
      TextField(
        key: _titleKey,
        controller: _titleCtrl,
        focusNode: _titleFocus,
        decoration: appInputDecoration('Título').copyWith(
          errorText: _titleError,
          errorStyle: TextStyle(
            color: AppColors.error,
            fontWeight: FontWeight.w800,
            fontSize: 12,
          ),
        ),
      ),
      const SizedBox(height: 12),
      const AppFieldLabel('CONTENIDO MARKDOWN / LATEX'),
      const SizedBox(height: 4),
    ];
    final footer = Column(
      key: _footerKey,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _AttachmentToolbar(
          queueUntilCreated: true,
          controller: _contentCtrl,
          onChanged: () => setState(() {}),
          onUploaded: _onAttachmentUploaded,
          onWarning: _onAttachmentWarning,
        ),
        if (_attachNotice != null) ...[
          const SizedBox(height: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: _attachNoticeOk
                  ? AppColors.subjectMint
                  : AppColors.accentYellow,
              border: Border.all(color: AppColors.outline, width: 1.5),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            ),
            child: Row(
              children: [
                Icon(
                  _attachNoticeOk
                      ? Icons.cloud_done_rounded
                      : Icons.info_outline_rounded,
                  size: 14,
                  color: AppColors.text,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _attachNotice!,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w800,
                      color: AppColors.text,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        _DetectedAttachmentsPreview(
          content: _contentCtrl.text,
          onRemoveSnippet: (url) {
            _removeAttachmentUrl(_contentCtrl, url);
            _pendingAttachments.removeWhere((a) => a.fileUrl == url);
            _pendingAttachmentFiles.remove(url);
            setState(() {});
          },
          onPreviewResource: _showResource,
        ),
        const SizedBox(height: 12),
        const AppFieldLabel('ETIQUETAS'),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: TextField(
                key: const Key('create-note-tag-input'),
                controller: _tagCtrl,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _addTag(),
                onChanged: (_) => setState(() => _tagError = null),
                decoration: appInputDecoration(
                  'Escribe una etiqueta, ej. #ola',
                ).copyWith(errorText: _tagError),
              ),
            ),
            const SizedBox(width: AppDimens.spaceSm),
            NeobrutalistIconButton(
              key: const Key('create-note-add-tag'),
              icon: Icons.add_rounded,
              tooltip: 'Agregar etiqueta',
              variant: NeobrutalistButtonVariant.accent,
              onPressed: _addTag,
            ),
          ],
        ),
        if (_tagSuggestions.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Container(
            key: const Key('create-note-tag-suggestions'),
            padding: const EdgeInsets.all(AppDimens.spaceSm),
            decoration: BoxDecoration(
              color: AppColors.surface,
              border: Border.all(
                color: AppColors.outline,
                width: AppDimens.borderWidth,
              ),
              boxShadow: AppShadows.badge,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const AppFieldLabel('CARRERAS, CURSOS Y FACULTADES'),
                const SizedBox(height: AppDimens.spaceSm),
                for (final suggestion in _tagSuggestions) ...[
                  NeobrutalistButton(
                    key: ValueKey('note-tag-suggestion-$suggestion'),
                    label: suggestion,
                    variant: NeobrutalistButtonVariant.secondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceSm,
                      vertical: AppDimens.spaceSm,
                    ),
                    expand: true,
                    onPressed: () => _addTagValue(suggestion),
                  ),
                  if (suggestion != _tagSuggestions.last)
                    const SizedBox(height: AppDimens.spaceSm),
                ],
              ],
            ),
          ),
        ],
        if (_tags.isNotEmpty) ...[
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: [
              for (final tag in _tags)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    NeobrutalistBadge(
                      label: '#$tag',
                      tone: NeobrutalistTone.accent,
                      compact: true,
                    ),
                    NeobrutalistIconButton(
                      key: ValueKey('create-note-remove-tag-$tag'),
                      icon: Icons.close_rounded,
                      tooltip: 'Quitar #$tag',
                      size: 32,
                      onPressed: () => setState(() => _tags.remove(tag)),
                    ),
                  ],
                ),
            ],
          ),
        ],
        const SizedBox(height: 12),
        _VisibilitySelector(
          value: _visibility,
          enabled: !_submitting,
          onChanged: (v) => setState(() => _visibility = v),
        ),
      ],
    );
    final scrollingForm = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...header,
        SizedBox(height: 320, child: editor),
        const SizedBox(height: 8),
        footer,
      ],
    );
    // SafeArea: en móvil el diálogo no tiene margen y no debe quedar bajo la
    // barra de estado o el notch.
    return SafeArea(
      child: NeobrutalistDialog(
        title: 'NUEVO APUNTE',
        // Casi pantalla completa: el ancho lo acota solo el insetPadding.
        maxWidth: double.infinity,
        expandContent: !scrollsAll,
        cancelLabel: 'CANCELAR',
        confirmLabel: _submitting ? 'GUARDANDO…' : 'GUARDAR',
        closeOnConfirm: false,
        onConfirm: _submitting ? null : _submit,
        content: scrollsAll
            ? scrollingForm
            : LayoutBuilder(
                builder: (context, constraints) {
                  if (constraints.maxHeight < _noteEditorExpandMinHeight) {
                    // Poco alto (teclado abierto, ventana baja): todo hace
                    // scroll y el editor conserva un alto cómodo fijo.
                    return SingleChildScrollView(
                      padding: _shadowRoom,
                      child: scrollingForm,
                    );
                  }
                  // El editor (Expanded) se queda con todo el alto sobrante;
                  // el pie (adjuntos, visibilidad) se acota y hace scroll si
                  // crece mucho.
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ...header,
                      Expanded(child: editor),
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxHeight: constraints.maxHeight * 0.3,
                        ),
                        child: SingleChildScrollView(
                          padding: _shadowRoom,
                          child: footer,
                        ),
                      ),
                    ],
                  );
                },
              ),
      ),
    );
  }
}

/// Inserta el fragmento Markdown en la posición actual del cursor.
void _insertSnippetAtCursor(TextEditingController controller, String snippet) {
  final text = controller.text;
  final selection = controller.selection;
  final start = selection.start;
  final end = selection.end;

  String newText;
  int newOffset;

  if (start >= 0 && end >= 0 && start <= text.length && end <= text.length) {
    final before = text.substring(0, start);
    final after = text.substring(end);
    final needsLeadingNewline = before.isNotEmpty && !before.endsWith('\n');
    final needsTrailingNewline = after.isNotEmpty && !after.startsWith('\n');
    final insertion =
        '${needsLeadingNewline ? '\n' : ''}$snippet${needsTrailingNewline ? '\n' : ''}';
    newText = '$before$insertion$after';
    newOffset = start + insertion.length;
  } else {
    final needsNewline = text.isNotEmpty && !text.endsWith('\n');
    final insertion = '${needsNewline ? '\n' : ''}$snippet\n';
    newText = '$text$insertion';
    newOffset = newText.length;
  }

  controller.value = TextEditingValue(
    text: newText,
    selection: TextSelection.collapsed(offset: newOffset),
  );
}

/// Elimina de la nota la referencia Markdown asociada a la ruta/URL indicada.
void _removeAttachmentUrl(TextEditingController controller, String url) {
  final text = controller.text;
  final escaped = RegExp.escape(url);
  final pattern = RegExp(
    r'(\n?!\[[^\]]*\]\(' +
        escaped +
        r'\)\n?|\n?\[[^\]]+\]\(' +
        escaped +
        r'\)\n?)',
  );
  final newText = text
      .replaceAll(pattern, '\n')
      .replaceAll(RegExp(r'\n{3,}'), '\n\n')
      .trim();
  controller.value = TextEditingValue(
    text: newText,
    selection: TextSelection.collapsed(offset: newText.length),
  );
}

/// Extrae {code, message} del envelope de error del backend: {"error": {...}}.
/// Marca en el resultado de [_reconcileDriveDeletions]: la cuenta no tiene
/// Google Drive conectado (403 drive_not_connected), no hubo error.
const String _kDriveNotConnected = 'drive_not_connected';

Map<String, String?> _parseBackendError(String body) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map) {
      final err = decoded['error'];
      if (err is Map) {
        return {
          'code': err['code']?.toString(),
          'message': err['message']?.toString(),
        };
      }
    }
  } catch (_) {}
  return {'code': null, 'message': null};
}

/// Cabeceras JSON con Bearer JWT cuando hay sesión activa.
Map<String, String> _notesAuthHeaders() {
  final headers = <String, String>{'Content-Type': 'application/json'};
  final token = SessionManager.token;
  if (token != null && token.isNotEmpty) {
    headers['Authorization'] = 'Bearer $token';
  }
  return headers;
}

String _withoutPendingAttachments(String content) => content.replaceAll(
  RegExp(r'!?\[[^\]]*\]\(attachment-pending://[^)]+\)'),
  '',
);

/// Adjunto ya subido a Google Drive mediante POST /notes/upload. Conserva el
/// external_file_id para poder registrarlo luego contra la nota con
/// POST /notes/{id}/attachments, además del enlace web incrustado en Markdown.
class _DriveUploadResult {
  final bool ok;
  final PickedNoteFile? selectedFile;
  final String? fileUrl;
  final String? externalFileId;
  final String? fileName;
  final String? fileType;
  final int fileSizeBytes;
  final bool isInline;
  final String? message;

  const _DriveUploadResult({
    required this.ok,
    this.selectedFile,
    this.fileUrl,
    this.externalFileId,
    this.fileName,
    this.fileType,
    this.fileSizeBytes = 0,
    this.isInline = false,
    this.message,
  });
}

/// Nombre de archivo a declarar en Drive a partir de la ruta/URL de origen: usa
/// el basename real (conejita.jpg, prueba.pdf, foto.png) para que el backend
/// resuelva el MIME por extensión; si no trae extensión añade una coherente.
String _attachmentFileNameFrom(String sourcePath, {required bool isImage}) {
  final parts = sourcePath
      .trim()
      .split(RegExp(r'[\\/]'))
      .where((p) => p.isNotEmpty)
      .toList();
  var name = parts.isEmpty ? '' : parts.last;
  if (name.isEmpty) name = isImage ? 'adjunto.png' : 'adjunto.pdf';
  if (!name.contains('.')) name = isImage ? '$name.png' : '$name.pdf';
  return name;
}

/// Traduce el fallo de POST /notes/upload a un mensaje accionable en español.
String _uploadFailureMessage(int status, Map<String, String?> parsed) {
  final backendMessage = parsed['message'];
  if (status == 401) {
    return 'Tu sesión expiró: vuelve a iniciar sesión para subir a Drive.';
  }
  if (status == 403) {
    return (backendMessage != null && backendMessage.isNotEmpty)
        ? backendMessage
        : 'Conecta tu Google Drive para subir adjuntos.';
  }
  if (status == 413) return 'El archivo supera el límite de 10 MB.';
  if (status == 400) {
    return (backendMessage != null && backendMessage.isNotEmpty)
        ? backendMessage
        : 'El archivo no es válido para subir.';
  }
  if (status == -1) {
    return 'Sin conexión con el servidor: el adjunto quedó como referencia local.';
  }
  return 'No se pudo subir el adjunto a Drive (código $status).';
}

/// Sube los bytes reales de [file] al Drive del usuario autenticado usando
/// POST /notes/upload (multipart field 'file' + Bearer JWT de SessionManager).
/// Nunca lanza: ante cualquier fallo devuelve ok=false con un mensaje amigable
/// para que el llamador conserve el fallback local sin romper la UI.
Future<_DriveUploadResult> _uploadAttachmentToDrive({
  File? file,
  List<int>? selectedBytes,
  required String fileName,
  required bool isInline,
}) async {
  final sessionToken = SessionManager.token;
  if (sessionToken == null || sessionToken.isEmpty) {
    return const _DriveUploadResult(
      ok: false,
      message: 'Sin sesión activa: el adjunto quedó como referencia local.',
    );
  }
  try {
    final List<int> bytes;
    try {
      bytes = selectedBytes ?? await file!.readAsBytes();
    } catch (_) {
      return _DriveUploadResult(
        ok: false,
        message: 'No se pudo leer el archivo local "$fileName".',
      );
    }
    if (bytes.isEmpty) {
      return const _DriveUploadResult(
        ok: false,
        message: 'El archivo está vacío: no se puede subir a Drive.',
      );
    }
    if (bytes.length > 10 * 1024 * 1024) {
      return const _DriveUploadResult(
        ok: false,
        message: 'El archivo supera el límite de 10 MB.',
      );
    }
    final res = await AuthedHttp.run(
      () => _withNotesClient((client) async {
        final request = http.MultipartRequest(
          'POST',
          Uri.parse('$notesBaseUrl/notes/upload'),
        );
        request.headers['Authorization'] = 'Bearer ${SessionManager.token}';
        request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: fileName),
        );
        final streamed = await client
            .send(request)
            .timeout(const Duration(seconds: 30));
        return http.Response.fromStream(
          streamed,
        ).timeout(const Duration(seconds: 30));
      }),
    );
    final rawBody = utf8.decode(res.bodyBytes);
    if (res.statusCode == 201) {
      final data = jsonDecode(rawBody) as Map<String, dynamic>;
      final url = (data['file_url'] as String?)?.trim() ?? '';
      final extId = (data['external_file_id'] as String?)?.trim() ?? '';
      if (url.isEmpty || extId.isEmpty) {
        return const _DriveUploadResult(
          ok: false,
          message: 'Drive no devolvió el enlace del archivo subido.',
        );
      }
      return _DriveUploadResult(
        ok: true,
        fileUrl: url,
        externalFileId: extId,
        fileName: (data['file_name'] as String?) ?? fileName,
        fileType: (data['file_type'] as String?) ?? '',
        fileSizeBytes:
            (data['file_size_bytes'] as num?)?.toInt() ?? bytes.length,
        isInline: (data['file_type'] as String?)?.isNotEmpty == true
            ? (data['file_type'] as String).toLowerCase().startsWith('image/')
            : isInline,
      );
    }
    return _DriveUploadResult(
      ok: false,
      message: _uploadFailureMessage(
        res.statusCode,
        _parseBackendError(rawBody),
      ),
    );
  } on TimeoutException {
    return const _DriveUploadResult(
      ok: false,
      message:
          'Sin conexión con el servidor: el adjunto quedó como referencia local.',
    );
  } catch (_) {
    return const _DriveUploadResult(
      ok: false,
      message:
          'No se pudo subir a Drive: el adjunto quedó como referencia local.',
    );
  }
}

/// Resultado de asociar un binario a una nota con
/// `POST /notes/{note_id}/attachments` (multipart/form-data). El backend crea
/// la fila en `notes.note_attachments` y, con Drive conectado, sube el binario
/// rellenando `external_file_id` y `file_url`.
class _BinaryAttachmentResult {
  final bool ok;
  final String? attachmentId;
  final String? fileUrl;
  final String? externalFileId;
  final String? message;

  const _BinaryAttachmentResult({
    required this.ok,
    this.attachmentId,
    this.fileUrl,
    this.externalFileId,
    this.message,
  });
}

/// Asocia los bytes reales de un adjunto a [noteId] vía
/// `POST /notes/{noteId}/attachments` en multipart/form-data (campo binario
/// `file` + `is_inline`). Nunca lanza: ante fallo devuelve ok=false con un
/// mensaje amigable para que el llamador conserve el respaldo local.
Future<_BinaryAttachmentResult> _uploadAttachmentBinary({
  required String noteId,
  required List<int> bytes,
  required String fileName,
  required bool isInline,
  String? attachmentId,
}) async {
  final sessionToken = SessionManager.token;
  if (sessionToken == null || sessionToken.isEmpty) {
    return const _BinaryAttachmentResult(
      ok: false,
      message: 'Sin sesión activa: el adjunto quedó como referencia local.',
    );
  }
  if (!_isRemoteNote(noteId)) {
    return const _BinaryAttachmentResult(
      ok: false,
      message: 'El apunte aún no tiene identificador del servidor.',
    );
  }
  if (bytes.isEmpty) {
    return const _BinaryAttachmentResult(
      ok: false,
      message: 'El archivo está vacío: no se puede adjuntar.',
    );
  }
  if (bytes.length > 10 * 1024 * 1024) {
    return const _BinaryAttachmentResult(
      ok: false,
      message: 'El archivo supera el límite de 10 MB.',
    );
  }
  try {
    final res = await AuthedHttp.run(
      () => _withNotesClient((client) async {
        final request = http.MultipartRequest(
          'POST',
          Uri.parse('$notesBaseUrl/notes/$noteId/attachments'),
        );
        request.headers['Authorization'] = 'Bearer ${SessionManager.token}';
        request.fields['is_inline'] = isInline ? 'true' : 'false';
        if (attachmentId != null) {
          request.fields['attachment_id'] = attachmentId;
        }
        request.files.add(
          http.MultipartFile.fromBytes('file', bytes, filename: fileName),
        );
        final streamed = await client
            .send(request)
            .timeout(const Duration(seconds: 30));
        return http.Response.fromStream(
          streamed,
        ).timeout(const Duration(seconds: 30));
      }),
    );
    final rawBody = utf8.decode(res.bodyBytes);
    if (res.statusCode == 201) {
      final data = jsonDecode(rawBody) as Map<String, dynamic>;
      final id = (data['attachment_id'] as String?)?.trim() ?? '';
      if (id.isEmpty) {
        return const _BinaryAttachmentResult(
          ok: false,
          message: 'El servidor no devolvió el identificador del adjunto.',
        );
      }
      return _BinaryAttachmentResult(
        ok: true,
        attachmentId: id,
        fileUrl: (data['file_url'] as String?)?.trim(),
        externalFileId: (data['external_file_id'] as String?)?.trim(),
      );
    }
    return _BinaryAttachmentResult(
      ok: false,
      message: _uploadFailureMessage(
        res.statusCode,
        _parseBackendError(rawBody),
      ),
    );
  } on TimeoutException {
    return const _BinaryAttachmentResult(
      ok: false,
      message:
          'Sin conexión con el servidor: el adjunto quedó como referencia local.',
    );
  } catch (_) {
    return const _BinaryAttachmentResult(
      ok: false,
      message:
          'No se pudo adjuntar el archivo al apunte: quedó como referencia local.',
    );
  }
}

/// Barra de botones de acción rápida para adjuntar imágenes o documentos.
class _AttachmentToolbar extends StatelessWidget {
  final bool queueUntilCreated;
  final TextEditingController controller;
  final VoidCallback onChanged;
  final ValueChanged<_DriveUploadResult>? onUploaded;
  final ValueChanged<String>? onWarning;

  const _AttachmentToolbar({
    this.queueUntilCreated = false,
    required this.controller,
    required this.onChanged,
    this.onUploaded,
    this.onWarning,
  });

  @override
  Widget build(BuildContext context) {
    // Barra de adjuntos + barra de ayuda LaTeX (ambos editores la usan).
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildAttachmentBar(context),
        const SizedBox(height: 6),
        LatexToolbar(controller: controller, onChanged: onChanged),
      ],
    );
  }

  Widget _buildAttachmentBar(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Row(
        children: [
          Icon(Icons.attachment_rounded, size: 16, color: AppColors.text),
          const SizedBox(width: 6),
          Text(
            'ADJUNTAR:',
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
              letterSpacing: 0.5,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                _AttachmentToolbarBtn(
                  icon: Icons.add_photo_alternate_rounded,
                  label: 'IMAGEN',
                  fill: AppColors.subjectMint,
                  onTap: () => _openAttachmentDialog(context, isImage: true),
                ),
                _AttachmentToolbarBtn(
                  icon: Icons.picture_as_pdf_rounded,
                  label: 'PDF',
                  fill: AppColors.accentYellow,
                  onTap: () => _openAttachmentDialog(context, isImage: false),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _openAttachmentDialog(BuildContext context, {required bool isImage}) {
    showNeobrutalistDialog<void>(
      context: context,
      dialog: _AddAttachmentDialog(
        isImage: isImage,
        queueUntilCreated: queueUntilCreated,
        onInsert: (snippet) {
          _insertSnippetAtCursor(controller, snippet);
          onChanged();
        },
        onUploaded: onUploaded,
        onWarning: onWarning,
      ),
    );
  }
}

class _AttachmentToolbarBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color fill;
  final VoidCallback onTap;

  const _AttachmentToolbarBtn({
    required this.icon,
    required this.label,
    required this.fill,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: fill,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: AppShadows.badge,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: AppColors.text),
              const SizedBox(width: 4),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Selector nativo de imágenes/PDF; conserva bytes en memoria hasta tener UUID.
/// La alternativa manual acepta enlaces web válidos.
class _AddAttachmentDialog extends StatefulWidget {
  final bool queueUntilCreated;
  final bool isImage;
  final ValueChanged<String> onInsert;
  final ValueChanged<_DriveUploadResult>? onUploaded;
  final ValueChanged<String>? onWarning;

  const _AddAttachmentDialog({
    this.queueUntilCreated = false,
    required this.isImage,
    required this.onInsert,
    this.onUploaded,
    this.onWarning,
  });

  @override
  State<_AddAttachmentDialog> createState() => _AddAttachmentDialogState();
}

class _AddAttachmentDialogState extends State<_AddAttachmentDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  bool _uploading = false;
  bool _manual = false;
  // Selección múltiple acumulada: cada IMAGEN/PDF añade sin borrar los previos.
  final List<PickedNoteFile> _selected = <PickedNoteFile>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController();
    _urlCtrl = TextEditingController();
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    super.dispose();
  }

  void _insert(String snippet) {
    widget.onInsert(snippet);
    Navigator.of(context).pop();
  }

  /// Adjunta [source]: URL remota se incrusta tal cual; archivo local se sube a
  /// Drive cuando hay JWT y el binario existe en disco; en cualquier otro caso
  /// se conserva la referencia local y se avisa al usuario sin romper el flujo.
  Future<void> _attach({
    required String name,
    required String source,
    required bool isImage,
  }) async {
    if (_uploading) return;
    final label = name.trim().isEmpty
        ? (isImage ? 'Imagen' : 'Documento')
        : name.trim();
    final sourcePath = source.trim();
    if (sourcePath.isEmpty) return;
    String snippetFor(String url) =>
        isImage ? '![$label]($url)' : '[$label]($url)';

    if (_isRemoteUrl(sourcePath)) {
      _insert(snippetFor(sourcePath));
      return;
    }

    final token = SessionManager.token;
    final local = kIsWeb ? null : _resolveLocalFile(sourcePath);
    if (token != null && token.isNotEmpty && local != null) {
      setState(() => _uploading = true);
      final result = await _uploadAttachmentToDrive(
        file: local,
        fileName: _attachmentFileNameFrom(sourcePath, isImage: isImage),
        isInline: isImage,
      );
      if (!mounted) return;
      if (result.ok && result.fileUrl != null) {
        final uploadedLabel = result.isInline
            ? label
            : (result.fileName ?? label);
        widget.onInsert(
          '${result.isInline ? '!' : ''}[$uploadedLabel](${result.fileUrl!})',
        );
        widget.onUploaded?.call(result);
        Navigator.of(context).pop();
        return;
      }
      setState(() => _uploading = false);
      widget.onInsert(snippetFor(sourcePath));
      widget.onWarning?.call(
        result.message ??
            'No se pudo subir a Drive: el adjunto quedó como referencia local.',
      );
      Navigator.of(context).pop();
      return;
    }

    widget.onInsert(snippetFor(sourcePath));
    if (local == null) {
      widget.onWarning?.call(
        'No se encontró el archivo local "$sourcePath": se guardó la ruta como referencia.',
      );
    } else {
      widget.onWarning?.call(
        'Sin sesión activa: el adjunto quedó como referencia local (no se subió a Drive).',
      );
    }
    Navigator.of(context).pop();
  }

  Future<void> _pick() async {
    try {
      final selected = await NoteFilePicker.pick(image: widget.isImage);
      if (!mounted || selected == null) return;
      setState(() {
        // Acumulación: se agrega a la lista en memoria sin descartar previos.
        final duplicate = _selected.any(
          (f) =>
              f.name == selected.name &&
              f.bytes.length == selected.bytes.length,
        );
        if (!duplicate) _selected.add(selected);
        if (_selected.length == 1) _nameCtrl.text = _selected.first.alt;
        _error = null;
      });
    } on FormatException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'No se pudo abrir el archivo. Inténtalo nuevamente.',
        );
      }
    }
  }

  Future<void> _submitSelected() async {
    final selected = List<PickedNoteFile>.from(_selected);
    if (selected.isEmpty) return;
    final manualLabel = _nameCtrl.text.trim();
    if (widget.queueUntilCreated) {
      for (final file in selected) {
        final label = (manualLabel.isEmpty || selected.length > 1)
            ? file.alt
            : manualLabel;
        final placeholder =
            'attachment-pending://${DateTime.now().microsecondsSinceEpoch}-${file.name}';
        // Conserva los bytes para previsualizar en local y reintentar la
        // subida desde REFRESCAR si el alta remota de la nota falla.
        _pendingAttachmentFiles[placeholder] = file;
        widget.onInsert(
          '${file.isImage ? '!' : ''}[${file.isImage ? label : file.name}]($placeholder)',
        );
        widget.onUploaded?.call(
          _DriveUploadResult(
            ok: true,
            selectedFile: file,
            fileUrl: placeholder,
            fileName: file.name,
            fileType: file.mime,
            isInline: file.isImage,
            fileSizeBytes: file.bytes.length,
          ),
        );
      }
      Navigator.pop(context);
      return;
    }
    setState(() => _uploading = true);
    final failed = <PickedNoteFile>[];
    for (final file in selected) {
      final label = (manualLabel.isEmpty || selected.length > 1)
          ? file.alt
          : manualLabel;
      final result = await _uploadAttachmentToDrive(
        selectedBytes: file.bytes,
        fileName: file.name,
        isInline: file.isImage,
      );
      if (!mounted) return;
      if (result.ok && result.fileUrl != null) {
        widget.onInsert(
          '${result.isInline ? '!' : ''}[$label](${result.fileUrl})',
        );
        widget.onUploaded?.call(result);
      } else {
        failed.add(file);
      }
    }
    if (!mounted) return;
    if (failed.isNotEmpty) {
      setState(() {
        _uploading = false;
        _selected
          ..clear()
          ..addAll(failed);
        _error = failed.length == selected.length
            ? 'No se pudieron subir los archivos. Inténtalo nuevamente.'
            : 'Algunos archivos no se pudieron subir: '
                  '${failed.map((f) => f.name).join(', ')}.';
      });
      return;
    }
    Navigator.pop(context);
  }

  void _onConfirm() {
    if (_uploading) return;
    final name = _nameCtrl.text.trim();
    final url = _urlCtrl.text.trim();
    if (!_manual) {
      _submitSelected();
      return;
    }
    if (url.isEmpty) return;
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !['http', 'https'].contains(uri.scheme) ||
        uri.host.isEmpty ||
        (widget.isImage && isDriveViewerUrl(url))) {
      setState(
        () => _error =
            'Usa una URL http/https de imagen directa o selecciona un archivo.',
      );
      return;
    }
    _attach(name: name, source: url, isImage: widget.isImage);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isImage ? 'ADJUNTAR IMAGEN' : 'ADJUNTAR PDF';
    final isImage = widget.isImage;

    return NeobrutalistDialog(
      title: title,
      cancelLabel: 'CANCELAR',
      confirmLabel: _uploading
          ? 'SUBIENDO…'
          : (isImage ? 'SUBIR E INSERTAR' : 'SUBIR Y ADJUNTAR'),
      closeOnConfirm: false,
      onConfirm: _uploading ? null : _onConfirm,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_manual) ...[
            NeobrutalistButton(
              label: _selected.isEmpty
                  ? (isImage ? 'SELECCIONAR IMAGEN' : 'SELECCIONAR PDF')
                  : (isImage ? 'AGREGAR OTRA IMAGEN' : 'AGREGAR OTRO PDF'),
              icon: isImage
                  ? Icons.add_photo_alternate_rounded
                  : Icons.picture_as_pdf_rounded,
              onPressed: _uploading ? null : _pick,
            ),
            if (_selected.isNotEmpty) ...[
              const SizedBox(height: 8),
              for (final file in _selected)
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    children: [
                      Icon(
                        file.isImage
                            ? Icons.image_rounded
                            : Icons.picture_as_pdf_rounded,
                        size: 14,
                        color: AppColors.text,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '${file.name} · ${file.sizeLabel}',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.text,
                          ),
                        ),
                      ),
                      if (!_uploading)
                        MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            onTap: () => setState(() => _selected.remove(file)),
                            child: Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              child: Icon(
                                Icons.close_rounded,
                                size: 14,
                                color: AppColors.text,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
            ],
            const SizedBox(height: 8),
          ],
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: _uploading
                  ? null
                  : () => setState(() => _manual = !_manual),
              child: Text(
                _manual ? 'Usar selector de archivos' : 'Usar enlace manual',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.text,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          if (_error != null)
            Text(_error!, style: TextStyle(color: AppColors.error)),
          const AppFieldLabel('NOMBRE'),
          const SizedBox(height: 4),
          TextField(
            controller: _nameCtrl,
            decoration: appInputDecoration(
              isImage ? 'Ej. Diagrama de arquitectura' : 'Ej. Guía semana 3',
            ),
          ),
          if (_manual) ...[
            const SizedBox(height: 10),
            const AppFieldLabel('ENLACE MANUAL'),
            const SizedBox(height: 4),
            TextField(
              controller: _urlCtrl,
              decoration: appInputDecoration(
                isImage ? 'https://…' : 'https://…/guia.pdf',
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Contenedor de previsualización en tiempo real para adjuntos detectados en el texto.
class _DetectedAttachmentsPreview extends StatelessWidget {
  final String content;
  final ValueChanged<String> onRemoveSnippet;
  final ValueChanged<Map<String, dynamic>> onPreviewResource;

  const _DetectedAttachmentsPreview({
    required this.content,
    required this.onRemoveSnippet,
    required this.onPreviewResource,
  });

  @override
  Widget build(BuildContext context) {
    final attachments = _resourcesFromMarkdown(content);
    if (attachments.isEmpty) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surfaceLow,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.attach_file_rounded, size: 14, color: AppColors.text),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'REFERENCIAS EN EL TEXTO (${attachments.length})',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    color: AppColors.text,
                    letterSpacing: 0.5,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                'Toca / (x)',
                style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color: AppColors.muted,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final att in attachments)
                _DetectedAttachmentChip(
                  resource: att,
                  onTap: () => onPreviewResource(att),
                  onRemove: () => onRemoveSnippet(att['url'] as String),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _DetectedAttachmentChip extends StatelessWidget {
  final Map<String, dynamic> resource;
  final VoidCallback onTap;
  final VoidCallback onRemove;

  const _DetectedAttachmentChip({
    required this.resource,
    required this.onTap,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final isImage = resource['type'] == 'image';
    return Container(
      decoration: BoxDecoration(
        color: isImage ? AppColors.subjectMint : AppColors.accentYellow,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isImage
                          ? Icons.image_rounded
                          : resource['type'] == 'pdf'
                          ? Icons.picture_as_pdf_rounded
                          : Icons.description_rounded,
                      size: 13,
                      color: AppColors.text,
                    ),
                    const SizedBox(width: 4),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 160),
                      child: Text(
                        resource['name'] as String,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w900,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Container(width: 1, height: 16, color: AppColors.border),
          MouseRegion(
            cursor: SystemMouseCursors.click,
            child: GestureDetector(
              onTap: onRemove,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: Icon(
                  Icons.close_rounded,
                  size: 13,
                  color: AppColors.text,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Chip de ARCHIVOS ADJUNTOS en modo Editar: X marca pending (no borra).
/// Key `remove-<attachment_id>` preservada para tests y accesibilidad.
/// Sin feature flag: es función normal al editar nota propia.
class _EditAttachmentChip extends StatelessWidget {
  final Map<String, dynamic> resource;
  final bool pending;
  final VoidCallback onToggle;

  const _EditAttachmentChip({
    required this.resource,
    required this.pending,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final id = resource['attachment_id'] as String?;
    final isImage = resource['type'] == 'image';
    return Opacity(
      opacity: pending ? 0.55 : 1.0,
      child: Container(
        decoration: BoxDecoration(
          color: pending
              ? AppColors.accentYellow
              : (isImage ? AppColors.subjectMint : AppColors.accentYellow),
          border: Border.all(color: AppColors.outline, width: 1.5),
          borderRadius: BorderRadius.circular(AppDimens.radiusChip),
          boxShadow: AppShadows.badge,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isImage
                        ? Icons.image_rounded
                        : resource['type'] == 'pdf'
                        ? Icons.picture_as_pdf_rounded
                        : Icons.description_rounded,
                    size: 13,
                    color: AppColors.text,
                  ),
                  const SizedBox(width: 4),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 140),
                    child: Text(
                      resource['name'] as String,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                  if (pending) ...[
                    const SizedBox(width: 4),
                    Text(
                      'SE QUITARÁ',
                      style: TextStyle(
                        fontSize: 8,
                        fontWeight: FontWeight.w900,
                        color: AppColors.text,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Container(width: 1, height: 16, color: AppColors.border),
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: id == null ? null : ValueKey('remove-$id'),
                onTap: onToggle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  child: Icon(
                    pending ? Icons.undo_rounded : Icons.close_rounded,
                    size: 13,
                    color: AppColors.text,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Detecta adjuntos desde el contenido Markdown de una nota: imágenes en
/// formato `![alt](ruta)` y documentos PDF en `[etiqueta](ruta.pdf)`.
List<Map<String, dynamic>> _resourcesFromMarkdown(String content) {
  return resourcesFromMarkdown(content);
}

/// Resolución robusta de rutas de archivo locales: directa (relativa al cwd,
/// típicamente `front/`), relativa a `../<ruta>` (raíz del repo) o absoluta.
/// Devuelve null si el archivo no existe (o en web, donde no hay dart:io).
File? _resolveLocalFile(String url) {
  if (kIsWeb) return null;
  for (final candidate in <File>[File(url), File('../$url')]) {
    try {
      if (candidate.existsSync()) return candidate;
    } catch (_) {}
  }
  return null;
}

/// Tamaño legible (B/KB/MB) para el resumen técnico del visor de documentos.
String _formatFileSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

bool _isRemoteUrl(String url) {
  final lower = url.toLowerCase();
  return lower.startsWith('http://') || lower.startsWith('https://');
}

/// Diagnóstico de un recurso documental: existencia en disco, ruta absoluta y
/// tamaño real, para el resumen técnico del visor y la ficha del adjunto.
class _ResourceFileInfo {
  final File? localFile;
  final String? absolutePath;
  final int? sizeBytes;
  final bool isRemote;

  const _ResourceFileInfo({
    required this.localFile,
    required this.absolutePath,
    required this.sizeBytes,
    required this.isRemote,
  });

  bool get exists => localFile != null;

  bool get isReady => exists || isRemote;

  factory _ResourceFileInfo.resolve(String url) {
    final local = _resolveLocalFile(url);
    int? size;
    if (local != null) {
      try {
        size = local.lengthSync();
      } catch (_) {}
    }
    return _ResourceFileInfo(
      localFile: local,
      absolutePath: local?.absolute.path,
      sizeBytes: size,
      isRemote: _isRemoteUrl(url),
    );
  }
}

/// Apertura real del documento: en Windows lanza el visor predeterminado con
/// `cmd /c start` sobre la ruta resuelta; en el resto de plataformas usa
/// url_launcher (archivo local o URL remota). Devuelve true si se lanzó.
Future<bool> _openResourceExternally(String url) async {
  final info = _ResourceFileInfo.resolve(url);
  if (!kIsWeb && Platform.isWindows && info.localFile != null) {
    try {
      // En pruebas automatizadas no se abren visores externos reales.
      if (Platform.environment.containsKey('FLUTTER_TEST')) return true;
      final res = await Process.run('cmd', <String>[
        '/c',
        'start',
        '',
        info.localFile!.absolute.path,
      ]);
      return res.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
  try {
    final Uri? target = info.localFile != null && !kIsWeb
        ? Uri.file(info.localFile!.absolute.path)
        : Uri.tryParse(url);
    if (target == null) return false;
    return await launchUrl(target, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Copia el archivo local al directorio de descargas del sistema y devuelve la
/// ruta destino (null si la plataforma no lo soporta o falla el copiado).
Future<String?> _copyLocalResourceToDownloads(File source) async {
  try {
    final dir = await getDownloadsDirectory();
    if (dir == null || dir.path.isEmpty) return null;
    final name = source.uri.pathSegments.isNotEmpty
        ? source.uri.pathSegments.last
        : 'adjunto';
    final destPath = '${dir.path}${Platform.pathSeparator}$name';
    if (destPath == source.absolute.path) return destPath;
    final dest = await source.copy(destPath);
    return dest.path;
  } catch (_) {
    return null;
  }
}

/// Imagen de recurso: endpoint autenticado `/content` si hay UUID real,
/// `Image.file` si la ruta existe en disco, `Image.network` para URLs
/// http/https y fallback neobrutalista si nada aplica o falla.
/// `debugLabel` distingue INLINE vs ATTACHMENT en logs sin exponer secretos.
Widget _buildResourceImage({
  required String url,
  Map<String, dynamic>? resource,
  required BoxFit fit,
  required Widget Function() fallback,
  Widget Function(BuildContext, Widget, ImageChunkEvent?)? loadingBuilder,
  String debugLabel = 'ATTACHMENT',
}) {
  // Copia local explícita (backup o adjunto pendiente): se pinta sin red.
  final localBytes = resource?['local_bytes'];
  if (localBytes is Uint8List && localBytes.isNotEmpty) {
    return Image.memory(
      localBytes,
      fit: fit,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
  // Adjunto en memoria de una nota local aún sin subir: se pinta el binario
  // local (no se dispara el endpoint ni el error de "IMAGEN NO DISPONIBLE").
  final pending = _pendingAttachmentFiles[url.trim()];
  if (pending != null) {
    return Image.memory(
      pending.bytes,
      fit: fit,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
  if (resource?['note_id'] is String && resource?['attachment_id'] is String) {
    final noteId = Uri.encodeComponent(resource!['note_id'] as String);
    final attachmentId = Uri.encodeComponent(
      resource['attachment_id'] as String,
    );
    return AuthenticatedAttachmentImage(
      key: ValueKey('$noteId/$attachmentId/${SessionManager.user?['id']}'),
      contentUri: Uri.parse(
        '$notesBaseUrl/notes/$noteId/attachments/$attachmentId/content',
      ),
      fit: fit,
      client: notesHttpClientOverride,
      debugLabel: debugLabel,
      externalFileId: resource['external_file_id'] as String?,
      onOpenDrive: () => _openResourceExternally(url),
    );
  }
  // Referencia inline `attachment:<uuid>` sin adjunto real resuelto:
  // no intentar Drive ni red, mostrar fallback compacto directamente.
  // Esto evita pedir un UUID stale y permite diagnosticar el mismatch.
  if (url.trim().startsWith('attachment:')) {
    debugPrint(
      '[Notes] $debugLabel attachment=${url.trim()} status=unresolved mime=-',
    );
    return fallback();
  }
  if (isDriveViewerUrl(url)) {
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Vista previa no disponible aquí.',
              textAlign: TextAlign.center,
            ),
            Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  final ok = await _openResourceExternally(url);
                  if (!ok && context.mounted) {
                    showAppErrorDialog(
                      context,
                      message:
                          'No se pudo abrir el archivo. Inténtalo de nuevo.',
                    );
                  }
                },
                child: const Text('ABRIR EN DRIVE'),
              ),
            ),
          ],
        ),
      ),
    );
  }
  final local = _resolveLocalFile(url);
  if (local != null) {
    return Image.file(
      local,
      fit: fit,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => fallback(),
    );
  }
  final lower = url.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    return Image.network(
      url,
      fit: fit,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => fallback(),
      loadingBuilder: loadingBuilder,
    );
  }
  return fallback();
}

/// Miniatura de recurso de imagen: borde de tinta de 2 px, sombra dura y
/// errorBuilder neobrutalista si la red falla. Tap abre el visor en grande.
/// Con [onRemove] muestra una X neobrutalista para quitar el adjunto.
class _ResourceImageThumb extends StatelessWidget {
  final Map<String, dynamic> resource;
  final VoidCallback onTap;
  final VoidCallback? onRemove;
  const _ResourceImageThumb({
    required this.resource,
    required this.onTap,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    Widget fallback() {
      return Container(
        color: AppColors.surfaceLow,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.broken_image_rounded, size: 20, color: AppColors.muted),
            SizedBox(height: 3),
            Text(
              'IMAGEN',
              style: TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w900,
                color: AppColors.muted,
              ),
            ),
          ],
        ),
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 120,
          height: 120,
          decoration: BoxDecoration(
            color: AppColors.border,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            borderRadius: BorderRadius.circular(AppDimens.radius),
            boxShadow: AppShadows.badge,
          ),
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                _buildResourceImage(
                  url: (resource['url'] ?? '') as String,
                  resource: resource,
                  fit: BoxFit.cover,
                  debugLabel: 'ATTACHMENT',
                  fallback: fallback,
                  loadingBuilder: (context, child, progress) {
                    if (progress == null) return child;
                    return Center(
                      child: SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.5,
                          color: AppColors.surface,
                        ),
                      ),
                    );
                  },
                ),
                // Sin franja de nombre sobre la imagen: el nombre humano se
                // muestra UNA sola vez en el pie de _readOnlyResource.
                if (onRemove != null)
                  Positioned(
                    top: AppDimens.spaceXs,
                    right: AppDimens.spaceXs,
                    child: _ResourceRemoveButton(onRemove: onRemove!),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Botón X neobrutalista reutilizable para quitar un recurso adjunto.
class _ResourceRemoveButton extends StatefulWidget {
  final VoidCallback onRemove;
  const _ResourceRemoveButton({required this.onRemove});

  @override
  State<_ResourceRemoveButton> createState() => _ResourceRemoveButtonState();
}

class _ResourceRemoveButtonState extends State<_ResourceRemoveButton> {
  bool _pressed = false;
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    const size = 24.0;
    return Semantics(
      button: true,
      label: 'Quitar adjunto',
      child: Tooltip(
        message: 'Quitar adjunto',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Focus(
            onFocusChange: (focused) => setState(() => _focused = focused),
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  (event.logicalKey == LogicalKeyboardKey.enter ||
                      event.logicalKey == LogicalKeyboardKey.space)) {
                widget.onRemove();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: GestureDetector(
              onTap: widget.onRemove,
              onTapDown: (_) => setState(() => _pressed = true),
              onTapUp: (_) => setState(() => _pressed = false),
              onTapCancel: () => setState(() => _pressed = false),
              child: AnimatedContainer(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : AppMotion.press,
                width: size,
                height: size,
                alignment: Alignment.center,
                transform: Matrix4.translationValues(
                  _pressed ? AppShadows.offsetBadge.dx : 0,
                  _pressed ? AppShadows.offsetBadge.dy : 0,
                  0,
                ),
                decoration: BoxDecoration(
                  color: _focused ? AppColors.surface : AppColors.errorDeep,
                  border: Border.all(color: AppColors.outline, width: 1.5),
                  borderRadius: BorderRadius.circular(AppDimens.radius),
                  boxShadow: _pressed ? const [] : AppShadows.badge,
                ),
                child: Icon(
                  Icons.close_rounded,
                  size: 16,
                  color: _focused ? AppColors.errorDeep : AppColors.surface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Ficha de documento (PDF/DOC): ícono de tipo, nombre, tamaño y acciones de
/// ver/descargar dentro del detalle de la nota.
class _ResourceDocTile extends StatelessWidget {
  final Map<String, dynamic> resource;
  final VoidCallback onView;
  final ValueChanged<Map<String, dynamic>> onDownload;
  final VoidCallback? onRemove;
  const _ResourceDocTile({
    required this.resource,
    required this.onView,
    required this.onDownload,
    this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final isPdf = resource['type'] == 'pdf';
    final info = _ResourceFileInfo.resolve((resource['url'] ?? '') as String);
    final sizeLabel = info.sizeBytes != null
        ? _formatFileSize(info.sizeBytes!)
        : '${resource['size'] ?? '—'}';
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        borderRadius: BorderRadius.circular(AppDimens.radius),
        boxShadow: AppShadows.badge,
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: isPdf ? AppColors.errorDeep : AppColors.accentBlueDeep,
              border: Border.all(color: AppColors.outline, width: 2),
              borderRadius: BorderRadius.circular(AppDimens.radius),
            ),
            child: Icon(
              isPdf ? Icons.picture_as_pdf_rounded : Icons.description_rounded,
              size: 20,
              color: AppColors.surface,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  resource['name'] as String,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                    color: AppColors.text,
                    height: 1.2,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${isPdf ? 'PDF' : 'DOC'} · $sizeLabel'
                  '${info.exists ? ' · DOCUMENTO LISTO' : ''}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 11,
                    color: AppColors.muted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _DocAction(label: 'VER', onTap: onView, fill: AppColors.accentYellow),
          const SizedBox(width: 6),
          _DocAction(
            label: info.localFile != null ? 'DESCARGAR' : 'ABRIR',
            onTap: () => onDownload(resource),
            fill: AppColors.border,
            foreground: AppColors.surface,
          ),
          if (onRemove != null) ...[
            const SizedBox(width: 6),
            _DocAction(
              label: 'X',
              onTap: onRemove!,
              fill: AppColors.errorDeep,
              foreground: AppColors.surface,
            ),
          ],
        ],
      ),
    );
  }
}

/// Acción compacta de las fichas de documento (borde 1.5 px + sombra dura).
class _DocAction extends StatelessWidget {
  final String label;
  final VoidCallback onTap;
  final Color? fill;
  final Color? foreground;
  const _DocAction({
    required this.label,
    required this.onTap,
    this.fill,
    this.foreground,
  });

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: (fill ?? AppColors.surface),
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: AppShadows.badge,
          ),
          child: Text(
            label,
            style: TextStyle(
              fontWeight: FontWeight.w900,
              fontSize: 9,
              color: (foreground ?? AppColors.text),
            ),
          ),
        ),
      ),
    );
  }
}

/// Fila etiqueta/valor del resumen técnico de un documento adjunto.
Widget _resourceInfoRow(String label, String value, {bool mono = false}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 76,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
              color: AppColors.muted,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              fontFamily: mono ? 'monospace' : null,
              color: AppColors.text,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Abre el visor de recursos (imagen ampliada o documento/PDF servido por el
/// endpoint autenticado de adjuntos) fuera de [AllNotesScreen], por ejemplo
/// desde la vista previa de un apunte de otro perfil.
Future<void> showNoteResourceViewer(
  BuildContext context,
  Map<String, dynamic> resource,
) => showNeobrutalistDialog<void>(
  context: context,
  dialog: _ResourceViewerDialog(resource: resource),
);

/// Visor de recurso: imagen grande (con fallback neobrutalista) o ficha técnica
/// del documento con apertura real en el visor del sistema y copia a descargas.
class _ResourceViewerDialog extends StatefulWidget {
  final Map<String, dynamic> resource;

  /// Inyectables para pruebas: evitan abrir visores reales y permiten capturar
  /// los bytes servidos por el endpoint autenticado.
  final http.Client? client;
  final Future<bool> Function(Uint8List, String, String)? openAttachment;
  final Future<String?> Function(Uint8List, String, String)? saveAttachment;

  const _ResourceViewerDialog({
    required this.resource,
    this.client,
    this.openAttachment,
    this.saveAttachment,
  });

  @override
  State<_ResourceViewerDialog> createState() => _ResourceViewerDialogState();
}

class _ResourceViewerDialogState extends State<_ResourceViewerDialog> {
  bool _busy = false;
  AttachmentContent? _content;

  Map<String, dynamic> get resource => widget.resource;
  bool get _isWindows => !kIsWeb && Platform.isWindows;
  String get _url => (resource['url'] ?? '') as String;

  String? get _noteId {
    final value = resource['note_id'];
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  String? get _attachmentId {
    final value = resource['attachment_id'];
    return value is String && value.trim().isNotEmpty ? value.trim() : null;
  }

  /// Un adjunto real siempre se sirve por el endpoint autenticado, aunque su
  /// `file_url` sea un enlace de Drive (mock o real). Así el visor no depende
  /// de que el archivo del autor siga compartido ni de que Drive exista.
  /// Si la copia local trae bytes (backup o subida pendiente), se usan directo.
  bool get _hasLocalBytes {
    final bytes = resource['local_bytes'];
    return bytes is Uint8List && bytes.isNotEmpty;
  }

  bool get _hasAttachment =>
      _hasLocalBytes || (_noteId != null && _attachmentId != null);

  Future<AttachmentContent> _loadContent() async {
    final cached = _content;
    if (cached != null) return cached;
    if (_hasLocalBytes) {
      final bytes = resource['local_bytes'] as Uint8List;
      final mime = (resource['mime'] as String?)?.trim() ?? '';
      final mimeType = mime.isEmpty ? 'application/octet-stream' : mime;
      final content = AttachmentContent(
        bytes: bytes,
        mimeType: mimeType,
        fileName: safeAttachmentFileName(
          (resource['name'] as String?) ?? 'adjunto',
          mimeType: mimeType,
        ),
      );
      if (mounted) setState(() => _content = content);
      return content;
    }
    final content = await fetchAttachmentContent(
      baseUrl: notesBaseUrl,
      noteId: _noteId!,
      attachmentId: _attachmentId!,
      fileName: (resource['name'] as String?) ?? 'adjunto',
      client: widget.client,
    );
    if (mounted) setState(() => _content = content);
    return content;
  }

  void _snack(BuildContext context, String message, {bool error = false}) {
    if (!context.mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.border,
        content: Text(
          message,
          style: TextStyle(
            color: AppColors.surface,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Future<void> _openAttachment(BuildContext context) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final content = await _loadContent();
      final opener = widget.openAttachment ?? openAttachmentBytes;
      final ok = await opener(
        content.bytes,
        content.fileName,
        content.mimeType,
      );
      if (!context.mounted) return;
      _snack(
        context,
        ok
            ? 'Abriendo ${content.fileName}…'
            : 'No se pudo abrir el documento. Usa DESCARGAR.',
        error: !ok,
      );
    } on AttachmentContentException catch (e) {
      if (!context.mounted) return;
      _snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveAttachment(BuildContext context) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final content = await _loadContent();
      final saver = widget.saveAttachment ?? saveAttachmentBytes;
      final dest = await saver(
        content.bytes,
        content.fileName,
        content.mimeType,
      );
      if (!context.mounted) return;
      _snack(
        context,
        dest != null
            ? 'Documento guardado en: $dest'
            : 'No se pudo guardar el documento.',
        error: dest == null,
      );
    } on AttachmentContentException catch (e) {
      if (!context.mounted) return;
      _snack(context, e.message, error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openInSystemViewer(BuildContext context, String url) async {
    final ok = await _openResourceExternally(url);
    if (!context.mounted) return;
    if (!ok) {
      showAppErrorDialog(
        context,
        message:
            'No se pudo abrir el archivo. Comprueba tu acceso e inténtalo de nuevo.',
      );
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.border,
        content: Text(
          'Abriendo ${resource['name']} en el visor del sistema…',
          style: TextStyle(
            color: AppColors.surface,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Future<void> _download(BuildContext context, _ResourceFileInfo info) async {
    if (_hasAttachment) {
      await _saveAttachment(context);
      return;
    }
    String message;
    var error = false;
    if (info.localFile != null) {
      final dest = await _copyLocalResourceToDownloads(info.localFile!);
      message = dest != null
          ? 'Documento copiado a descargas: $dest'
          : 'El archivo ya está en disco: ${info.localFile!.absolute.path}';
    } else if (info.isRemote) {
      final opened = await _openResourceExternally(_url);
      message = opened
          ? 'Abriendo el archivo…'
          : 'No se pudo abrir el archivo.';
      error = !opened;
    } else {
      message = 'No se encontró el archivo para descargar: ${resource['name']}';
      error = true;
    }
    if (!context.mounted) return;
    if (error) {
      showAppErrorDialog(context, message: message);
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: AppColors.border,
        content: Text(
          message,
          style: TextStyle(
            color: AppColors.surface,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  String get _primaryLabel {
    if (_hasAttachment) {
      if (resource['type'] == 'image') {
        return _busy ? 'GUARDANDO…' : 'DESCARGAR';
      }
      if (_busy) return 'ABRIENDO…';
      return resource['type'] == 'pdf' ? 'ABRIR PDF' : 'ABRIR DOCUMENTO';
    }
    final info = _ResourceFileInfo.resolve(_url);
    return info.isRemote
        ? (isDriveViewerUrl(_url) ? 'ABRIR EN DRIVE' : 'ABRIR')
        : ((resource['type'] == 'image')
              ? 'DESCARGAR'
              : (_isWindows
                    ? 'ABRIR EN VISOR DE WINDOWS'
                    : 'ABRIR EN VISOR DEL SISTEMA'));
  }

  void _onPrimary(BuildContext context) {
    if (_hasAttachment) {
      if (resource['type'] == 'image') {
        _download(context, _ResourceFileInfo.resolve(_url));
      } else {
        _openAttachment(context);
      }
      return;
    }
    final info = _ResourceFileInfo.resolve(_url);
    final isImage = resource['type'] == 'image';
    if (isImage && info.localFile != null) {
      _download(context, info);
    } else {
      _openInSystemViewer(context, _url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isImage = resource['type'] == 'image';
    final info = _ResourceFileInfo.resolve(_url);
    return NeobrutalistDialog(
      title: resource['name'] as String,
      maxWidth: 960,
      cancelLabel: 'CERRAR',
      confirmLabel: _primaryLabel,
      confirmVariant: isImage
          ? NeobrutalistButtonVariant.accent
          : NeobrutalistButtonVariant.info,
      closeOnConfirm: false,
      onConfirm: _busy ? null : () => _onPrimary(context),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isImage)
            Container(
              width: double.infinity,
              height: 480,
              constraints: const BoxConstraints(maxWidth: 900),
              clipBehavior: Clip.hardEdge,
              decoration: BoxDecoration(
                color: AppColors.surfaceLow,
                border: Border.all(
                  color: AppColors.outline,
                  width: AppDimens.borderWidth,
                ),
                borderRadius: BorderRadius.circular(AppDimens.radius),
                boxShadow: AppShadows.dialog,
              ),
              child: InteractiveViewer(
                minScale: 0.8,
                maxScale: 4.0,
                child: _buildResourceImage(
                  url: _url,
                  resource: resource,
                  fit: BoxFit.contain,
                  fallback: () => Container(
                    color: AppColors.surfaceLow,
                    alignment: Alignment.center,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.broken_image_rounded,
                          size: 40,
                          color: AppColors.muted,
                        ),
                        SizedBox(height: 8),
                        Text(
                          'IMAGEN NO DISPONIBLE',
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                            color: AppColors.muted,
                          ),
                        ),
                      ],
                    ),
                  ),
                  loadingBuilder: (context, child, progress) {
                    if (progress == null) return child;
                    return Container(
                      color: AppColors.bg,
                      alignment: Alignment.center,
                      child: CircularProgressIndicator(color: AppColors.border),
                    );
                  },
                ),
              ),
            )
          else
            _buildDocInfo(info),
          if (!isImage && (_hasAttachment || info.localFile != null)) ...[
            const SizedBox(height: 12),
            NeobrutalistButton(
              label: _busy ? 'GUARDANDO…' : 'DESCARGAR',
              variant: NeobrutalistButtonVariant.secondary,
              onPressed: _busy ? null : () => _download(context, info),
            ),
          ],
        ],
      ),
    );
  }

  /// Resumen técnico del documento: nombre, tamaño real, ruta absoluta y badge
  /// de disponibilidad, más el tipo de acceso (local verificado o remoto).
  Widget _buildDocInfo(_ResourceFileInfo info) {
    final isPdf = resource['type'] == 'pdf';
    final downloaded = _content;
    final sizeLabel = downloaded != null
        ? _formatFileSize(downloaded.bytes.length)
        : info.sizeBytes != null
        ? _formatFileSize(info.sizeBytes!)
        : (_hasAttachment || info.isRemote)
        ? 'Remoto'
        : '${resource['size'] ?? '—'}';
    final pathLabel =
        info.absolutePath ??
        (_hasAttachment
            ? 'notes/$_noteId/attachments/$_attachmentId/content'
            : (info.isRemote ? _url : 'No se encontró el archivo en disco'));
    final badgeLabel = info.exists || downloaded != null
        ? 'DOCUMENTO LISTO'
        : _hasAttachment
        ? 'DOCUMENTO ADJUNTO'
        : info.isRemote
        ? 'DOCUMENTO REMOTO'
        : 'ARCHIVO NO ENCONTRADO';
    final badgeColor = info.exists || downloaded != null
        ? AppColors.subjectMint
        : (_hasAttachment || info.isRemote)
        ? AppColors.accentYellow
        : AppColors.errorTint;

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.bg,
        border: Border.all(color: AppColors.outline, width: 2),
        borderRadius: BorderRadius.circular(AppDimens.radius),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isPdf ? AppColors.errorDeep : AppColors.accentBlueDeep,
                  border: Border.all(color: AppColors.outline, width: 2),
                  borderRadius: BorderRadius.circular(AppDimens.radius),
                ),
                child: Icon(
                  isPdf
                      ? Icons.picture_as_pdf_rounded
                      : Icons.description_rounded,
                  size: 20,
                  color: AppColors.surface,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  resource['name'] as String,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 13,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          _resourceInfoRow('TAMAÑO', sizeLabel),
          _resourceInfoRow('RUTA', pathLabel, mono: true),
          _resourceInfoRow(
            'ORIGEN',
            info.exists
                ? 'Archivo local verificado en disco'
                : _hasAttachment
                ? 'Adjunto del apunte vía endpoint autenticado'
                : info.isRemote
                ? 'URL remota (visor/descarga externa)'
                : 'Sin archivo asociado en disco',
          ),
          const SizedBox(height: 2),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: badgeColor,
              border: Border.all(color: AppColors.outline, width: 1.5),
              borderRadius: BorderRadius.circular(AppDimens.radiusChip),
              boxShadow: AppShadows.badge,
            ),
            child: Text(
              badgeLabel,
              style: TextStyle(
                fontSize: 9,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

@visibleForTesting
Widget debugBuildNoteMarkdown(String content) =>
    NoteMarkdownBody(content: content, onOpenResource: (_) {});

/// Visor de recursos para pruebas: permite inyectar el cliente HTTP del
/// endpoint autenticado y capturar los bytes entregados al abridor/descarga.
@visibleForTesting
Widget debugBuildResourceViewer(
  Map<String, dynamic> resource, {
  http.Client? client,
  Future<bool> Function(Uint8List, String, String)? openAttachment,
  Future<String?> Function(Uint8List, String, String)? saveAttachment,
}) => _ResourceViewerDialog(
  resource: resource,
  client: client,
  openAttachment: openAttachment,
  saveAttachment: saveAttachment,
);
