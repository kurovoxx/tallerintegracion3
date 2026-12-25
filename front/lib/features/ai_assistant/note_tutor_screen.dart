import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/common_widgets.dart';
import '../../core/services/session_manager.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_error_dialog.dart';
import '../../core/widgets/neobrutalism.dart';
import '../notes/note_markdown_body.dart';
import 'note_tutor_api.dart';
import 'note_tutor_history.dart';

/// Aviso obligatorio antes de la primera pregunta (transparencia).
const String kNoteTutorGeminiNotice =
    'El tutor de IA utilizará el contenido de este apunte para responder tus '
    'preguntas: el texto y, si lo autorizas, los PDF e imágenes que cada '
    'pregunta necesite. El contenido será procesado por Google Gemini.';

/// Aviso de consentimiento del Tutor IA para enviar los archivos del apunte
/// a un proveedor externo de IA. Neutral: informa del envío y de que se
/// aplican las condiciones de tratamiento de datos del proveedor, sin
/// prometer garantías que no dependen de Sigma Academy.
const String kNoteTutorAttachmentConsentText =
    'El Tutor IA puede leer los PDF e imágenes asociados a este apunte. '
    'Cuando una pregunta los necesite, esos archivos se enviarán a Google '
    'Gemini, un proveedor externo de inteligencia artificial, para generar '
    'la respuesta.\n\n'
    'El proveedor trata ese contenido según sus propias condiciones de uso '
    'y de tratamiento de datos, que pueden permitirle conservarlo o '
    'revisarlo para mejorar sus servicios. No incluyas datos personales o '
    'sensibles en los archivos que quieras consultar.\n\n'
    'Aceptar no envía todos los archivos del apunte en cada pregunta: solo '
    'los que la pregunta necesite. Una pregunta que usa archivos consume 2 '
    'unidades de tu cuota.\n\n'
    'Si lo rechazas, el tutor responderá solo con el texto del apunte. '
    'Puedes cambiar tu decisión o revocar la autorización cuando quieras '
    'desde el aviso del tutor.';

/// Indicación junto al campo de pregunta (solo en apuntes con archivos).
const String kNoteTutorAttachmentsHint =
    '¿Necesitas que analice un archivo adjunto? Menciona el PDF o la imagen '
    'en tu pregunta. También puedo usarlos para responder preguntas de '
    'seguimiento sobre su contenido.';

/// Aviso cuando el apunte tiene cambios locales sin sincronizar.
const String kNoteTutorSyncFirstMessage =
    'Sincroniza tu apunte antes de utilizar el tutor de IA. La IA utilizará '
    'la última versión guardada.';

/// Preguntas de ejemplo del estado vacío.
const List<String> kNoteTutorSuggestions = <String>[
  'Explícame los conceptos principales del apunte',
  'Desarrolla paso a paso el procedimiento del apunte',
  'Dame un ejemplo para entender mejor el tema',
];

/// Abre el tutor de IA de un apunte. Punto de entrada único para todas las
/// pantallas que muestran apuntes (visor de «Mis apuntes» y vista previa de
/// perfiles públicos): misma pantalla, mismo comportamiento.
///
/// Las conversaciones se guardan en el historial del apunte (Notes) hasta que
/// el usuario las elimina; al volver a entrar se pueden retomar.
Future<void> openNoteTutor(
  BuildContext context, {
  required String noteId,
  required String noteTitle,
  NoteTutorApi? api,
}) {
  return Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) =>
          NoteTutorScreen(noteId: noteId, noteTitle: noteTitle, api: api),
    ),
  );
}

enum _MessageStatus { pending, sent, failed }

class _TutorMessage {
  /// Pregunta nueva. [requestId] se reutiliza al reintentar la MISMA pregunta
  /// (idempotencia: el servidor no la responde dos veces).
  _TutorMessage.user(this.content, {String? requestId})
    : role = 'user',
      status = _MessageStatus.pending,
      reply = null,
      requestId = requestId ?? newNoteTutorRequestId();

  _TutorMessage.assistant(NoteTutorReply this.reply)
    : role = 'assistant',
      content = reply.answer,
      status = _MessageStatus.sent,
      requestId = null;

  /// Mensaje recuperado del historial guardado (con los estados de los
  /// archivos que usó, si se guardaron).
  _TutorMessage.stored(NoteTutorMessage m)
    : role = m.role,
      content = m.content,
      status = _MessageStatus.sent,
      reply = null,
      requestId = null,
      stored = m;

  final String role;
  final String content;
  _MessageStatus status;
  final NoteTutorReply? reply;
  final String? requestId;

  /// Mensaje guardado (al reabrir una conversación).
  NoteTutorMessage? stored;

  /// Archivos elegidos para esta pregunta (se conservan al reintentar con la
  /// misma clave) y si el usuario eligió responder solo con el texto.
  List<String>? attachmentIds;
  bool textOnly = false;
  bool consentAsked = false;
}

/// Archivos que una pregunta enviará, decididos antes de preguntar.
class _AttachmentPlan {
  const _AttachmentPlan({
    this.ids,
    this.textOnly = false,
    this.reading = const <NoteTutorAttachmentOption>[],
  });

  final List<String>? ids;
  final bool textOnly;
  final List<NoteTutorAttachmentOption> reading;
}

/// Pregunta en espera de que el usuario aclare a qué archivo se refiere.
class _Clarification {
  _Clarification(this.message, this.options, {this.reason = ''});

  final _TutorMessage message;
  final List<NoteTutorAttachmentOption> options;

  /// `maybe_in_files`: el dato no está en el texto; se ofrece revisar un
  /// archivo (o responder solo con el texto).
  final String reason;
  final Set<String> selected = <String>{};
}

/// Conversación con el tutor de IA sobre un apunte (5_4_3).
class NoteTutorScreen extends StatefulWidget {
  const NoteTutorScreen({
    super.key,
    required this.noteId,
    required this.noteTitle,
    this.api,
  });

  final String noteId;
  final String noteTitle;

  /// Cliente inyectable en pruebas. Por defecto [NoteTutorApi].
  final NoteTutorApi? api;

  @override
  State<NoteTutorScreen> createState() => _NoteTutorScreenState();
}

class _NoteTutorScreenState extends State<NoteTutorScreen> {
  late final NoteTutorApi _api = widget.api ?? NoteTutorApi();
  final List<_TutorMessage> _messages = <_TutorMessage>[];
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  final FocusNode _focus = FocusNode();

  bool _sending = false;
  NoteTutorException? _error;
  bool _contextTruncated = false;
  int _contextChars = 0;
  int _contextTotalChars = 0;

  // Cuota del tutor: por usuario y por hora (no por conversación). Siempre
  // viene del backend; si no se puede consultar, no se muestra ningún número.
  NoteTutorQuota? _quota;
  bool _quotaLoading = false;
  bool _quotaFailed = false;
  Timer? _quotaTimer;
  int _quotaRequest = 0;

  // Historial desplegable (oculto por defecto: el chat es lo principal).
  bool _historyOpen = false;

  // Tutor multimodal: archivos que se están leyendo, aclaración pendiente y
  // consentimiento (guardado en el backend; aquí solo se muestra).
  List<NoteTutorAttachmentOption> _reading =
      const <NoteTutorAttachmentOption>[];
  _Clarification? _clarification;
  NoteTutorConsent? _consent;

  /// Adjuntos del apunte y consentimiento (consultados al abrir el tutor).
  NoteTutorAttachmentStatus? _attachmentStatus;

  /// El usuario rechazó (o revocó) el envío de archivos en esta sesión: las
  /// preguntas que los necesiten van solo con el texto, sin volver a
  /// preguntar (puede autorizar desde el aviso del tutor).
  bool _attachmentsDeclined = false;
  bool _consentPromptShown = false;

  // Indicación de teclado: solo con teclado físico (escritorio o un teclado
  // conectado detectado por sus pulsaciones), nunca por el ancho.
  bool _sawHardwareKeyboard = false;

  /// Generación de la conversación: una respuesta que llega después de
  /// cambiar de conversación o de sesión no se mezcla con la vista actual.
  int _generation = 0;

  // Historial persistente del apunte.
  final List<NoteTutorConversation> _conversations = <NoteTutorConversation>[];
  bool _historyLoading = false;
  String? _historyError;
  String? _currentConversationId;
  bool _conversationLoading = false;
  NoteTutorException? _conversationError;
  String? _pendingConversationId;
  String? _deletingId;
  // Paginación: historial (más antiguas) y mensajes (anteriores).
  String? _historyCursor;
  bool _historyLoadingMore = false;
  String? _messagesBeforeCursor;
  bool _loadingOlder = false;

  @override
  void initState() {
    super.initState();
    SessionManager.revision.addListener(_onSessionChanged);
    _input.addListener(_onInputChanged);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    _loadHistory();
    _loadQuota();
    _loadConsent();
    _loadAttachmentStatus();
  }

  Future<void> _loadConsent() async {
    try {
      final c = await _api.getConsent();
      if (mounted) setState(() => _consent = c);
    } catch (_) {
      // Sin dato: el backend pedirá el consentimiento si hace falta.
    }
  }

  /// Al abrir el tutor sobre un apunte con archivos: si el usuario no aceptó
  /// la versión vigente del aviso, se le pide una vez (aceptar o solo texto).
  Future<void> _loadAttachmentStatus() async {
    final NoteTutorAttachmentStatus status;
    try {
      status = await _api.getAttachmentStatus(widget.noteId);
    } catch (_) {
      return; // sin dato: se pedirá al preguntar, si hace falta
    }
    if (!mounted) return;
    setState(() => _attachmentStatus = status);
    if (status.available > 0 &&
        status.featureAvailable &&
        !status.consentGranted &&
        !_consentPromptShown) {
      _consentPromptShown = true;
      final ok = await _askConsent(const [], status.consentVersion);
      if (!mounted) return;
      setState(() => _attachmentsDeclined = !ok);
    }
  }

  /// Autorizar desde el aviso (después de haber rechazado o revocado).
  Future<void> _grantFromNotice() async {
    final version =
        _attachmentStatus?.consentVersion ?? _consent?.version ?? '';
    final ok = await _askConsent(const [], version);
    if (mounted) setState(() => _attachmentsDeclined = !ok);
  }

  Future<void> _revokeConsent() async {
    try {
      final c = await _api.revokeConsent();
      if (!mounted) return;
      setState(() {
        _consent = c;
        _attachmentsDeclined = true; // bloquea el envío sin volver a preguntar
      });
      _snack(
        'Autorización revocada: el tutor ya no enviará archivos a Gemini.',
      );
    } on NoteTutorException catch (e) {
      if (mounted) _snack(e.message, error: true);
    } catch (_) {
      if (mounted) _snack('No se pudo revocar la autorización.', error: true);
    }
  }

  /// Aviso de consentimiento. Devuelve true solo si el usuario acepta y el
  /// backend lo registra; false si lo rechaza (responderá solo con texto).
  Future<bool> _askConsent(
    List<NoteTutorAttachmentOption> files,
    String version,
  ) async {
    final accepted = await showNeobrutalistDialog<bool>(
      context: context,
      barrierDismissible: false,
      dialog: NeobrutalistDialog(
        key: const Key('note-tutor-consent-dialog'),
        title: 'Leer PDF e imágenes del apunte',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              kNoteTutorAttachmentConsentText,
              style: TextStyle(color: AppColors.text, height: 1.35),
            ),
            if (files.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppDimens.spaceMd),
              Text(
                'Para esta pregunta se enviarían:',
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  color: AppColors.text,
                ),
              ),
              for (final f in files)
                Text(
                  '• ${f.label} «${f.name}»',
                  style: TextStyle(color: AppColors.text),
                ),
            ],
          ],
        ),
        cancelLabel: 'Solo texto',
        confirmLabel: 'Aceptar',
        onConfirm: () => Navigator.of(context).pop(true),
        closeOnConfirm: false,
      ),
    );
    if (accepted != true || !mounted) return false;
    try {
      final c = await _api.grantConsent(version);
      if (mounted) {
        setState(() {
          _consent = c;
          final st = _attachmentStatus;
          if (st != null) {
            _attachmentStatus = NoteTutorAttachmentStatus(
              available: st.available,
              featureAvailable: st.featureAvailable,
              consentGranted: c.granted,
              consentVersion: st.consentVersion,
            );
          }
        });
      }
      return c.granted;
    } on NoteTutorException catch (e) {
      if (mounted) _snack(e.message, error: true);
      return false;
    } catch (_) {
      if (mounted) {
        _snack('No se pudo guardar la autorización.', error: true);
      }
      return false;
    }
  }

  @override
  void dispose() {
    SessionManager.revision.removeListener(_onSessionChanged);
    _input.removeListener(_onInputChanged);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _quotaTimer?.cancel();
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    if (widget.api == null) _api.dispose();
    super.dispose();
  }

  void _onInputChanged() => setState(() {});

  /// Un teclado en pantalla escribe por el IME (sin eventos de tecla de
  /// letras o números); una pulsación física de esas teclas revela un
  /// teclado conectado (p. ej., tablet con teclado).
  bool _onHardwareKey(KeyEvent event) {
    if (_sawHardwareKeyboard || event is! KeyDownEvent) return false;
    final label = event.logicalKey.keyLabel;
    final printable =
        label.length == 1 && RegExp(r'[A-Za-z0-9]').hasMatch(label);
    if (printable && mounted) setState(() => _sawHardwareKeyboard = true);
    return false;
  }

  static bool get _desktopPlatform {
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
      case TargetPlatform.macOS:
      case TargetPlatform.linux:
        return true;
      case TargetPlatform.android:
      case TargetPlatform.iOS:
      case TargetPlatform.fuchsia:
        return false;
    }
  }

  bool get _showKeyboardHint => _desktopPlatform || _sawHardwareKeyboard;

  /// Consulta la cuota real al backend. [silent]: sin estado de carga (para
  /// refrescos tras una pregunta o al cambiar de conversación).
  Future<void> _loadQuota({bool silent = false}) async {
    final request = ++_quotaRequest;
    _quotaTimer?.cancel();
    if (!silent) {
      setState(() {
        _quotaLoading = true;
      });
    }
    try {
      final quota = await _api.getQuota(widget.noteId);
      if (!mounted || request != _quotaRequest) return;
      setState(() {
        _quota = quota;
        _quotaFailed = false;
        _quotaLoading = false;
      });
      _scheduleQuotaRefresh(quota);
    } catch (_) {
      if (!mounted || request != _quotaRequest) return;
      setState(() {
        // Sin dato fiable: no se muestra el valor anterior como si fuera exacto.
        _quota = null;
        _quotaFailed = true;
        _quotaLoading = false;
      });
    }
  }

  /// Vuelve a consultar cuando se libere un cupo (la cuota se renueva sola).
  void _scheduleQuotaRefresh(NoteTutorQuota quota) {
    _quotaTimer?.cancel();
    final secs = quota.exhausted
        ? quota.retryAfterSeconds
        : quota.nextSlotSeconds;
    if (secs <= 0) return;
    _quotaTimer = Timer(
      Duration(seconds: secs + 1),
      () => _loadQuota(silent: true),
    );
  }

  bool get _quotaExhausted => !_quotaFailed && (_quota?.exhausted ?? false);

  void _setHistoryOpen(bool open) {
    if (_historyOpen == open) return;
    setState(() => _historyOpen = open);
  }

  /// Cambiar de cuenta: se limpia la vista y se carga el historial de la
  /// cuenta nueva (las conversaciones siguen guardadas en el servidor).
  void _onSessionChanged() {
    if (!mounted) return;
    _resetConversation();
    setState(() {
      _conversations.clear();
      _quota = null;
      _quotaFailed = false;
    });
    if (SessionManager.token != null) {
      _loadHistory();
      _loadQuota();
    }
  }

  /// «Nueva conversación»: chat vacío; la conversación se crea en el servidor
  /// con la primera pregunta (no quedan conversaciones vacías duplicadas).
  /// La anterior queda intacta en el historial.
  void _resetConversation() {
    setState(() {
      _generation++;
      _messages.clear();
      _error = null;
      _sending = false;
      _contextTruncated = false;
      _currentConversationId = null;
      _clarification = null;
      _reading = const [];
      _pendingConversationId = null;
      _conversationLoading = false;
      _conversationError = null;
      _messagesBeforeCursor = null;
      _loadingOlder = false;
    });
  }

  Future<void> _loadHistory() async {
    setState(() {
      _historyLoading = true;
      _historyError = null;
    });
    try {
      final page = await _api.listConversations(widget.noteId);
      if (!mounted) return;
      setState(() {
        _conversations
          ..clear()
          ..addAll(page.conversations);
        _historyCursor = page.nextCursor;
        _historyLoading = false;
      });
    } on NoteTutorException catch (e) {
      if (!mounted) return;
      setState(() {
        _historyLoading = false;
        _historyError = e.message;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _historyLoading = false;
        _historyError = 'No se pudo cargar el historial del tutor.';
      });
    }
  }

  /// Siguiente página del historial (conversaciones más antiguas).
  Future<void> _loadMoreHistory() async {
    final cursor = _historyCursor;
    if (cursor == null || _historyLoadingMore) return;
    setState(() => _historyLoadingMore = true);
    try {
      final page = await _api.listConversations(widget.noteId, cursor: cursor);
      if (!mounted) return;
      setState(() {
        final known = _conversations.map((c) => c.id).toSet();
        _conversations.addAll(
          page.conversations.where((c) => !known.contains(c.id)),
        );
        _historyCursor = page.nextCursor;
        _historyLoadingMore = false;
      });
    } on NoteTutorException catch (e) {
      if (!mounted) return;
      setState(() => _historyLoadingMore = false);
      _snack(e.message, error: true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _historyLoadingMore = false);
      _snack('No se pudo cargar más historial.', error: true);
    }
  }

  /// Mensajes anteriores de la conversación actual (no se oculta ninguno:
  /// se cargan por páginas).
  Future<void> _loadOlderMessages() async {
    final cursor = _messagesBeforeCursor;
    final convId = _currentConversationId;
    if (cursor == null || convId == null || _loadingOlder) return;
    final generation = _generation;
    setState(() => _loadingOlder = true);
    try {
      final detail = await _api.getConversation(
        widget.noteId,
        convId,
        before: cursor,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _messages.insertAll(0, detail.messages.map(_TutorMessage.stored));
        _messagesBeforeCursor = detail.hasMoreBefore
            ? detail.beforeCursor
            : null;
        _loadingOlder = false;
      });
    } on NoteTutorException catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() => _loadingOlder = false);
      _snack(e.message, error: true);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() => _loadingOlder = false);
      _snack('No se pudieron cargar los mensajes anteriores.', error: true);
    }
  }

  /// Inserta o actualiza una conversación y la deja primera (más reciente).
  void _upsertConversation(NoteTutorConversation c) {
    _conversations.removeWhere((x) => x.id == c.id);
    _conversations.insert(0, c);
  }

  /// Recupera una conversación guardada y la muestra para continuarla.
  Future<void> _openConversation(NoteTutorConversation c) async {
    if (_sending || c.id == _currentConversationId) return;
    final generation = ++_generation;
    setState(() {
      _messages.clear();
      _error = null;
      _contextTruncated = false;
      _currentConversationId = null;
      _messagesBeforeCursor = null;
      _pendingConversationId = c.id;
      _conversationLoading = true;
      _conversationError = null;
    });
    // La cuota es del usuario, no de la conversación: se refresca sin cambiarla.
    _loadQuota(silent: true);
    try {
      final detail = await _api.getConversation(widget.noteId, c.id);
      if (!mounted || generation != _generation) return;
      setState(() {
        _conversationLoading = false;
        _pendingConversationId = null;
        _currentConversationId = detail.conversation.id;
        _messages.addAll(detail.messages.map(_TutorMessage.stored));
        _messagesBeforeCursor = detail.hasMoreBefore
            ? detail.beforeCursor
            : null;
      });
      _scrollToEnd();
    } on NoteTutorException catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _conversationLoading = false;
        _conversationError = e;
      });
      if (e.code == 'conversation_not_found') _loadHistory();
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        _conversationLoading = false;
        _conversationError = NoteTutorException(
          'No se pudo recuperar la conversación. Inténtalo de nuevo.',
        );
      });
    }
  }

  /// Elimina una conversación (y sus mensajes) tras confirmar.
  Future<void> _deleteConversation(NoteTutorConversation c) async {
    if (_deletingId != null) return;
    final ok = await showNeobrutalistDialog<bool>(
      context: context,
      dialog: NeobrutalistDialog(
        key: const Key('note-tutor-delete-dialog'),
        title: 'Eliminar conversación',
        content: Text(
          '¿Eliminar «${c.title}» y todos sus mensajes? Esta acción no se '
          'puede deshacer. El apunte no se modifica.',
          style: TextStyle(color: AppColors.text),
        ),
        cancelLabel: 'Cancelar',
        confirmLabel: 'Eliminar',
        confirmVariant: NeobrutalistButtonVariant.danger,
        onConfirm: () => Navigator.of(context).pop(true),
        closeOnConfirm: false,
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _deletingId = c.id);
    try {
      await _api.deleteConversation(widget.noteId, c.id);
      if (!mounted) return;
      final wasCurrent =
          c.id == _currentConversationId || c.id == _pendingConversationId;
      setState(() {
        _deletingId = null;
        _conversations.removeWhere((x) => x.id == c.id);
      });
      if (wasCurrent) _resetConversation();
      _snack('Conversación eliminada.');
    } on NoteTutorException catch (e) {
      if (!mounted) return;
      setState(() => _deletingId = null);
      if (e.code == 'conversation_not_found') {
        setState(() => _conversations.removeWhere((x) => x.id == c.id));
        if (c.id == _currentConversationId) _resetConversation();
        return;
      }
      _snack(e.message, error: true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _deletingId = null);
      _snack('No se pudo eliminar la conversación.', error: true);
    }
  }

  void _snack(String message, {bool error = false}) {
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

  Future<void> _showHistorySheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheet) => Padding(
          padding:
              const EdgeInsets.all(AppDimens.gutter) +
              EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.7,
            ),
            child: _buildHistoryPanel(
              afterAction: () => Navigator.of(sheetContext).maybePop(),
            ),
          ),
        ),
      ),
    );
  }

  /// [afterAction]: al elegir una conversación o «Nueva» (cierra el panel o
  /// la hoja). [closeOnDelete]: la hoja se cierra para mostrar el diálogo; el
  /// panel lateral se queda abierto al eliminar.
  Widget _buildHistoryPanel({
    VoidCallback? afterAction,
    VoidCallback? onClose,
    bool closeOnDelete = true,
  }) {
    return NoteTutorHistoryPanel(
      conversations: _conversations,
      currentId: _currentConversationId ?? _pendingConversationId,
      loading: _historyLoading,
      error: _historyError,
      onRetry: _loadHistory,
      deletingId: _deletingId,
      enabled: !_sending,
      hasMore: _historyCursor != null,
      loadingMore: _historyLoadingMore,
      onLoadMore: _loadMoreHistory,
      onClose: onClose,
      onSelect: (c) {
        afterAction?.call();
        _openConversation(c);
      },
      onDelete: (c) {
        if (closeOnDelete) afterAction?.call();
        _deleteConversation(c);
      },
      onNew: () {
        afterAction?.call();
        _resetConversation();
      },
    );
  }

  bool get _blocked => _error != null && !_error!.retryable;

  bool get _canSend =>
      !_sending &&
      !_blocked &&
      !_quotaExhausted &&
      !_conversationLoading &&
      _conversationError == null &&
      _input.text.trim().isNotEmpty;

  /// Envía una pregunta a la conversación actual (o crea una nueva con ella).
  /// [retryOf] reintenta una pregunta fallida con su misma clave.
  Future<void> _send([_TutorMessage? retryOf]) async {
    final question = (retryOf?.content ?? _input.text).trim();
    if (question.isEmpty || _sending || _blocked || _quotaExhausted) return;
    final message = _TutorMessage.user(question, requestId: retryOf?.requestId)
      ..attachmentIds = retryOf?.attachmentIds
      ..textOnly = retryOf?.textOnly ?? false;
    final generation = _generation;
    if (retryOf == null) _input.clear();
    setState(() {
      _messages.add(message);
      _error = null;
      _sending = true;
      _clarification = null;
    });
    _scrollToEnd();
    if (retryOf == null) {
      final plan = await _planAttachments(message);
      if (!mounted || generation != _generation) return;
      if (plan == null) {
        setState(() => _sending = false); // espera la aclaración
        _scrollToEnd();
        return;
      }
      message
        ..attachmentIds = plan.ids
        ..textOnly = plan.textOnly;
      setState(() => _reading = plan.reading);
    }
    await _ask(message);
  }

  /// Decide qué archivos usará la pregunta ANTES de enviarla: pide aclarar
  /// (devuelve null) o el consentimiento si hace falta. Notes vuelve a
  /// decidir y validar todo al preguntar; esto solo evita sorpresas.
  Future<_AttachmentPlan?> _planAttachments(_TutorMessage message) async {
    final NoteTutorAttachmentPreview preview;
    try {
      preview = await _api.previewAttachments(
        widget.noteId,
        message.content,
        conversationId: _currentConversationId,
      );
    } catch (_) {
      return const _AttachmentPlan(); // el servidor decidirá al preguntar
    }
    if (!mounted) return const _AttachmentPlan();
    if (preview.needsClarification && preview.options.isNotEmpty) {
      setState(
        () => _clarification = _Clarification(
          message,
          preview.options,
          reason: preview.reason,
        ),
      );
      return null;
    }
    if (preview.selected.isEmpty || !preview.featureAvailable) {
      return const _AttachmentPlan();
    }
    if (!preview.consentGranted) {
      if (_attachmentsDeclined) return const _AttachmentPlan(textOnly: true);
      message.consentAsked = true;
      final ok = await _askConsent(preview.selected, preview.consentVersion);
      if (!ok) {
        setState(() => _attachmentsDeclined = true);
        return const _AttachmentPlan(textOnly: true);
      }
    }
    return _AttachmentPlan(
      ids: preview.selected.map((o) => o.id).toList(),
      reading: preview.selected,
    );
  }

  /// Envía una pregunta ya preparada (archivos decididos).
  Future<void> _ask(_TutorMessage message) async {
    final question = message.content;
    final conversationId = _currentConversationId;
    final generation = _generation;
    if (!_sending) setState(() => _sending = true);
    try {
      final reply = await _api.ask(
        noteId: widget.noteId,
        question: question,
        conversationId: conversationId,
        requestId: message.requestId,
        attachmentIds: message.attachmentIds,
        textOnly: message.textOnly,
      );
      if (!mounted) return;
      if (generation != _generation) {
        // El usuario cambió de conversación: el intercambio ya quedó
        // guardado en la suya; solo se refresca el historial.
        _loadHistory();
        return;
      }
      setState(() {
        message.status = _MessageStatus.sent;
        _messages.add(_TutorMessage.assistant(reply));
        final remaining = reply.remaining;
        final limit = reply.limit ?? _quota?.limit;
        if (remaining != null && limit != null && remaining <= limit) {
          // Valor exacto del backend tras la pregunta.
          _quota = NoteTutorQuota(limit: limit, remaining: remaining);
          _quotaFailed = false;
        }
        final conv = reply.conversation;
        if (conv != null) {
          _currentConversationId = conv.id;
          _upsertConversation(conv);
        }
        if (reply.contextTruncated) {
          _contextTruncated = true;
          _contextChars = reply.contextChars;
          _contextTotalChars = reply.contextTotalChars;
        }
      });
      // Refresco silencioso: momento de renovación y repeticiones idempotentes
      // (que no traen cuota).
      _loadQuota(silent: true);
    } on NoteTutorException catch (e) {
      if (!mounted || generation != _generation) return;
      // El backend exige el consentimiento (p. ej. se revocó en otro
      // dispositivo): se pregunta una sola vez y se reintenta.
      if (e.code == 'attachment_consent_required' && !message.consentAsked) {
        message.consentAsked = true;
        final files = e.attachmentOptions;
        final ok = await _askConsent(
          files,
          e.details['consent_version']?.toString() ?? '',
        );
        if (!mounted || generation != _generation) return;
        message
          ..textOnly = !ok
          ..attachmentIds = ok ? files.map((o) => o.id).toList() : null;
        setState(() => _reading = ok ? files : const []);
        return _ask(message);
      }
      if (e.code == 'attachment_clarification_required' &&
          e.attachmentOptions.isNotEmpty) {
        setState(() {
          _clarification = _Clarification(
            message,
            e.attachmentOptions,
            reason: e.details['reason']?.toString() ?? '',
          );
          _sending = false;
          _reading = const [];
        });
        return;
      }
      setState(() {
        message.status = _MessageStatus.failed;
        _error = e;
      });
      if (e.code == 'conversation_not_found') _loadHistory();
      if (e.code == 'rate_limited') _loadQuota(silent: true);
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        message.status = _MessageStatus.failed;
        _error = NoteTutorException(
          'No se pudo consultar al tutor de IA. Inténtalo de nuevo.',
        );
      });
    } finally {
      if (mounted && generation == _generation && _clarification == null) {
        setState(() {
          _sending = false;
          _reading = const [];
        });
      }
    }
    _scrollToEnd();
  }

  /// Confirma la aclaración: pregunta con los archivos elegidos o solo con
  /// el texto.
  void _resolveClarification({required bool textOnly}) {
    final c = _clarification;
    if (c == null) return;
    final chosen = c.options.where((o) => c.selected.contains(o.id)).toList();
    if (!textOnly && chosen.isEmpty) return;
    c.message
      ..attachmentIds = textOnly ? null : chosen.map((o) => o.id).toList()
      ..textOnly = textOnly;
    setState(() {
      _clarification = null;
      _reading = textOnly ? const [] : chosen;
      _sending = true;
    });
    _ask(c.message);
  }

  void _cancelClarification() {
    final c = _clarification;
    if (c == null) return;
    setState(() {
      _clarification = null;
      _messages.remove(c.message);
    });
    _input.text = c.message.content;
  }

  _TutorMessage? get _failedMessage {
    if (_messages.isEmpty) return null;
    final last = _messages.last;
    return last.status == _MessageStatus.failed ? last : null;
  }

  /// Reintenta la pregunta fallida (se conserva en la conversación).
  void _retry() {
    final failed = _failedMessage;
    if (failed == null) return;
    setState(() => _messages.remove(failed));
    _send(failed);
  }

  /// Devuelve la pregunta fallida al campo para corregirla.
  void _editFailed() {
    final failed = _failedMessage;
    if (failed == null) return;
    setState(() {
      _messages.remove(failed);
      _error = null;
    });
    _input.text = failed.content;
    _input.selection = TextSelection.collapsed(offset: _input.text.length);
    _focus.requestFocus();
  }

  void _useSuggestion(String text) {
    _input.text = text;
    _input.selection = TextSelection.collapsed(offset: text.length);
    _focus.requestFocus();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: AppMotion.medium,
        curve: AppMotion.standard,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final wide = box.maxWidth >= kNoteTutorWideLayout;
            // Celular acostado con el teclado abierto: solo cabe la pregunta.
            final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
            final tight = typing && box.maxHeight < 240 * scale;
            final chat = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (!tight) _buildHeader(wide: wide),
                Expanded(child: _buildConversation()),
                // Una pregunta larga se desplaza dentro del campo en vez de
                // salirse de la pantalla.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: math.max(0, box.maxHeight - 1),
                  ),
                  child: _buildComposer(tight: tight),
                ),
              ],
            );
            if (!wide) {
              return MaxWidthContainer(
                maxWidth: 860,
                padding: EdgeInsets.zero,
                child: chat,
              );
            }
            final open = _historyOpen;
            return MaxWidthContainer(
              maxWidth: 1180,
              padding: EdgeInsets.zero,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  // Panel desplegable: se abre/cierra con una animación
                  // discreta y, cerrado, no ocupa espacio.
                  ClipRect(
                    child: AnimatedSize(
                      duration: AppMotion.expand,
                      curve: AppMotion.standard,
                      alignment: Alignment.centerLeft,
                      child: open
                          ? SizedBox(
                              key: const Key('note-tutor-history-drawer'),
                              width: 300,
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  AppDimens.gutter,
                                  AppDimens.gutter,
                                  0,
                                  AppDimens.gutter,
                                ),
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: _buildHistoryPanel(
                                    afterAction: () => _setHistoryOpen(false),
                                    onClose: () => _setHistoryOpen(false),
                                    closeOnDelete: false,
                                  ),
                                ),
                              ),
                            )
                          : const SizedBox(height: double.infinity),
                    ),
                  ),
                  // Con el panel cerrado, el chat recupera el espacio (con un
                  // ancho de lectura cómodo).
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 900),
                        child: chat,
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader({required bool wide}) {
    // Pantallas estrechas: la cuota pasa a una línea propia, compacta.
    final compact = MediaQuery.sizeOf(context).width < 600;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppDimens.gutter,
        AppDimens.gutter,
        AppDimens.gutter,
        AppDimens.spaceSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              NeobrutalistIconButton(
                icon: Icons.arrow_back_rounded,
                tooltip: 'Volver al apunte',
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              const SizedBox(width: AppDimens.spaceMd),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _Tag(
                      label: 'TUTOR IA',
                      icon: Icons.school_rounded,
                      background: AppColors.accentYellow,
                      foreground: AppColors.text,
                    ),
                    const SizedBox(height: AppDimens.spaceXs),
                    Text(
                      widget.noteTitle.trim().isEmpty
                          ? 'Apunte sin título'
                          : widget.noteTitle,
                      key: const Key('note-tutor-title'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w900,
                        letterSpacing: -0.5,
                        color: AppColors.text,
                      ),
                    ),
                  ],
                ),
              ),
              if (!compact) ...<Widget>[
                const SizedBox(width: AppDimens.spaceSm),
                _buildQuota(compact: false),
              ],
              const SizedBox(width: AppDimens.spaceSm),
              NeobrutalistIconButton(
                key: const Key('note-tutor-history-button'),
                icon: Icons.history_rounded,
                tooltip: wide && _historyOpen
                    ? 'Ocultar historial'
                    : 'Historial de conversaciones',
                variant: wide && _historyOpen
                    ? NeobrutalistButtonVariant.accent
                    : NeobrutalistButtonVariant.secondary,
                onPressed: wide
                    ? () => _setHistoryOpen(!_historyOpen)
                    : _showHistorySheet,
              ),
              if (_messages.isNotEmpty ||
                  _currentConversationId != null ||
                  _conversationError != null) ...<Widget>[
                const SizedBox(width: AppDimens.spaceSm),
                NeobrutalistIconButton(
                  key: const Key('note-tutor-reset'),
                  icon: Icons.add_comment_rounded,
                  tooltip: 'Nueva conversación',
                  onPressed: _sending ? null : _resetConversation,
                ),
              ],
            ],
          ),
          if (compact) ...<Widget>[
            const SizedBox(height: AppDimens.spaceSm),
            Align(
              alignment: Alignment.centerLeft,
              child: _buildQuota(compact: true),
            ),
          ],
          if (_messages.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppDimens.spaceSm),
            Row(
              children: <Widget>[
                Icon(
                  Icons.info_outline_rounded,
                  size: 14,
                  color: AppColors.mutedStrong,
                ),
                const SizedBox(width: AppDimens.spaceXs),
                Expanded(
                  child: Text(
                    'Procesado por Google Gemini con la última versión guardada del apunte '
                    '(texto y, con tu autorización, los PDF e imágenes que la pregunta necesite). '
                    'La conversación se guarda en el historial de este apunte.',
                    key: const Key('note-tutor-gemini-reminder'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: AppColors.mutedStrong,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuota({required bool compact}) {
    return _QuotaIndicator(
      quota: _quotaFailed ? null : _quota,
      loading: _quotaLoading && _quota == null,
      failed: _quotaFailed,
      compact: compact,
      onRetry: _loadQuota,
    );
  }

  Widget _buildConversation() {
    final children = <Widget>[
      if (_conversationLoading) const _LoadingConversation(),
      if (_conversationError != null)
        _buildConversationError(_conversationError!),
      if (_messages.isEmpty &&
          !_conversationLoading &&
          _conversationError == null)
        _buildEmptyState(),
      if (_contextTruncated) _buildPartialContextNotice(),
      if (_messagesBeforeCursor != null)
        Align(
          child: NeobrutalistButton(
            key: const Key('note-tutor-load-older'),
            label: _loadingOlder ? 'Cargando…' : 'Cargar mensajes anteriores',
            icon: Icons.expand_less_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _loadingOlder ? null : _loadOlderMessages,
          ),
        ),
      for (final m in _messages)
        m.role == 'user'
            ? _UserBubble(message: m)
            : _AssistantBubble(
                content: m.content,
                mock: m.reply?.provider == 'mock',
                answerTruncated: m.reply?.answerTruncated ?? false,
                // Respuesta recién recibida o guardada en el historial:
                // mismos estados de los archivos.
                attachments:
                    m.reply?.attachments ??
                    m.stored?.neededAttachments ??
                    const <NoteTutorAttachmentUse>[],
                attachmentsNotUsed:
                    m.reply?.attachmentsNotUsed ??
                    m.stored?.attachmentsNotUsed ??
                    0,
                quotaCost: m.reply?.quotaCost ?? m.stored?.quotaCost,
              ),
      if (_clarification != null) _buildClarification(_clarification!),
      if (_sending) _ThinkingBubble(reading: _reading),
      if (_error != null) _buildError(_error!),
    ];
    return ListView.separated(
      key: const Key('note-tutor-conversation'),
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(
        AppDimens.gutter,
        AppDimens.spaceSm,
        AppDimens.gutter,
        AppDimens.spaceXl,
      ),
      itemCount: children.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppDimens.spaceLg),
      itemBuilder: (_, i) => children[i],
    );
  }

  /// Tarjeta para elegir a qué archivo se refiere la pregunta.
  Widget _buildClarification(_Clarification c) {
    return NeobrutalistCard(
      key: const Key('note-tutor-clarification'),
      title: c.reason == 'maybe_in_files'
          ? '¿Reviso algún archivo del apunte?'
          : '¿A qué archivo te refieres?',
      backgroundColor: AppColors.infoTint,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            c.reason == 'maybe_in_files'
                ? 'Ese dato no aparece en el texto del apunte. Elige un archivo '
                      'para que el tutor lo revise, o responde solo con el texto.'
                : 'El apunte tiene varios archivos que podrían servir. Elige uno '
                      'o varios para que el tutor los lea.',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          for (final o in c.options)
            InkWell(
              key: Key('note-tutor-clarify-option-${o.id}'),
              onTap: () => setState(() {
                if (!c.selected.remove(o.id)) c.selected.add(o.id);
              }),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  vertical: AppDimens.spaceXs,
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      c.selected.contains(o.id)
                          ? Icons.check_box_rounded
                          : Icons.check_box_outline_blank_rounded,
                      size: 20,
                      color: AppColors.text,
                    ),
                    const SizedBox(width: AppDimens.spaceSm),
                    Icon(
                      o.mimeType == 'application/pdf'
                          ? Icons.picture_as_pdf_rounded
                          : Icons.image_outlined,
                      size: 18,
                      color: AppColors.mutedStrong,
                    ),
                    const SizedBox(width: AppDimens.spaceXs),
                    Expanded(
                      child: Text(
                        '${o.label} · ${o.name}',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            'Una pregunta que usa archivos consume 2 unidades de cuota.',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedStrong,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: <Widget>[
              NeobrutalistButton(
                key: const Key('note-tutor-clarify-confirm'),
                label: 'Preguntar con estos archivos',
                icon: Icons.attach_file_rounded,
                onPressed: c.selected.isEmpty
                    ? null
                    : () => _resolveClarification(textOnly: false),
              ),
              NeobrutalistButton(
                key: const Key('note-tutor-clarify-text-only'),
                label: 'Solo el texto',
                icon: Icons.notes_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: () => _resolveClarification(textOnly: true),
              ),
              NeobrutalistButton(
                key: const Key('note-tutor-clarify-cancel'),
                label: 'Cancelar',
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _cancelClarification,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildConversationError(NoteTutorException e) {
    final pending = _pendingConversationId;
    return Container(
      key: const Key('note-tutor-conversation-error'),
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: BoxDecoration(
        color: AppColors.errorTint,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'NO SE PUDO RECUPERAR LA CONVERSACIÓN',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.6,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            e.message,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceMd),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: <Widget>[
              if (e.retryable && pending != null)
                NeobrutalistButton(
                  key: const Key('note-tutor-conversation-retry'),
                  label: 'Reintentar',
                  icon: Icons.refresh_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  onPressed: () {
                    final c = _conversations.where((x) => x.id == pending);
                    if (c.isNotEmpty) {
                      setState(() => _pendingConversationId = null);
                      _openConversation(c.first);
                    }
                  },
                ),
              NeobrutalistButton(
                label: 'Nueva conversación',
                icon: Icons.add_comment_rounded,
                variant: NeobrutalistButtonVariant.secondary,
                onPressed: _resetConversation,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        NeobrutalistCard(
          key: const Key('note-tutor-gemini-notice'),
          title: 'Antes de preguntar',
          backgroundColor: AppColors.infoTint,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(Icons.shield_outlined, size: 20, color: AppColors.text),
                  const SizedBox(width: AppDimens.spaceSm),
                  Expanded(
                    child: Text(
                      kNoteTutorGeminiNotice,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        height: 1.35,
                        color: AppColors.text,
                      ),
                    ),
                  ),
                ],
              ),
              if (_consent?.available ?? false) ...<Widget>[
                const SizedBox(height: AppDimens.spaceMd),
                Row(
                  key: const Key('note-tutor-consent-status'),
                  children: <Widget>[
                    Icon(
                      Icons.attach_file_rounded,
                      size: 16,
                      color: AppColors.text,
                    ),
                    const SizedBox(width: AppDimens.spaceXs),
                    Expanded(
                      child: Text(
                        _consent!.granted
                            ? 'Lectura de PDF e imágenes: autorizada.'
                            : _attachmentsDeclined
                            ? 'Lectura de PDF e imágenes: no autorizada. El '
                                  'tutor responderá solo con el texto.'
                            : 'Lectura de PDF e imágenes: se te pedirá '
                                  'autorización cuando una pregunta la '
                                  'necesite.',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: AppColors.text,
                        ),
                      ),
                    ),
                    if (_consent!.granted)
                      TextButton(
                        key: const Key('note-tutor-consent-revoke'),
                        onPressed: _revokeConsent,
                        child: const Text('Revocar'),
                      )
                    else
                      TextButton(
                        key: const Key('note-tutor-consent-grant'),
                        onPressed: _grantFromNotice,
                        child: const Text('Autorizar'),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: AppDimens.spaceMd),
              Text(
                'Responde a partir de la última versión guardada del apunte. '
                'Si algo no está en el apunte, lo indicará como explicación '
                'complementaria. Tus conversaciones se guardan en el historial '
                'de este apunte hasta que las elimines.',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                  color: AppColors.mutedStrong,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppDimens.spaceXl),
        Text(
          'PRUEBA CON',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w900,
            letterSpacing: 0.6,
            color: AppColors.mutedStrong,
          ),
        ),
        const SizedBox(height: AppDimens.spaceSm),
        Wrap(
          spacing: AppDimens.spaceSm,
          runSpacing: AppDimens.spaceSm,
          children: <Widget>[
            for (final s in kNoteTutorSuggestions)
              _SuggestionChip(
                label: s,
                onTap: _blocked ? null : () => _useSuggestion(s),
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildPartialContextNotice() {
    return Container(
      key: const Key('note-tutor-partial-context'),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.warningTint,
        border: Border.all(color: AppColors.outline, width: 1.5),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.warning_amber_rounded, size: 18, color: AppColors.text),
          const SizedBox(width: AppDimens.spaceSm),
          Expanded(
            child: Text(
              'Este apunte es muy extenso: el tutor está trabajando con una '
              'versión parcial del contenido (primeros $_contextChars de '
              '$_contextTotalChars caracteres). Lo que esté más adelante puede '
              'no considerarse.',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w800,
                height: 1.35,
                color: AppColors.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildError(NoteTutorException e) {
    final failed = _failedMessage;
    return Container(
      key: const Key('note-tutor-error'),
      padding: const EdgeInsets.all(AppDimens.spaceLg),
      decoration: BoxDecoration(
        color: AppColors.errorTint,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
        boxShadow: AppShadows.badge,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.error_outline_rounded,
                size: 18,
                color: AppColors.text,
              ),
              const SizedBox(width: AppDimens.spaceSm),
              Expanded(
                child: Text(
                  e.retryable ? 'NO SE PUDO RESPONDER' : 'TUTOR NO DISPONIBLE',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Text(
            e.message,
            key: const Key('note-tutor-error-message'),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.35,
              color: AppColors.text,
            ),
          ),
          if (failed != null && e.retryable) ...<Widget>[
            const SizedBox(height: AppDimens.spaceMd),
            Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              children: <Widget>[
                NeobrutalistButton(
                  key: const Key('note-tutor-retry'),
                  label: 'Reintentar',
                  icon: Icons.refresh_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  onPressed: _sending ? null : _retry,
                ),
                NeobrutalistButton(
                  key: const Key('note-tutor-edit-question'),
                  label: 'Editar pregunta',
                  icon: Icons.edit_rounded,
                  variant: NeobrutalistButtonVariant.secondary,
                  onPressed: _sending ? null : _editFailed,
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildComposer({required bool tight}) {
    final length = _input.text.characters.length;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border(
          top: BorderSide(
            color: AppColors.outline,
            width: AppDimens.borderWidth,
          ),
        ),
      ),
      padding: const EdgeInsets.fromLTRB(
        AppDimens.gutter,
        AppDimens.spaceMd,
        AppDimens.gutter,
        AppDimens.spaceMd,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Flexible(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  child: CallbackShortcuts(
                    // Enter envía; Shift+Enter inserta un salto de línea.
                    bindings: <ShortcutActivator, VoidCallback>{
                      const SingleActivator(LogicalKeyboardKey.enter): () {
                        if (_canSend) _send();
                      },
                      const SingleActivator(
                        LogicalKeyboardKey.numpadEnter,
                      ): () {
                        if (_canSend) _send();
                      },
                    },
                    child: TextField(
                      key: const Key('note-tutor-input'),
                      controller: _input,
                      focusNode: _focus,
                      enabled: !_blocked,
                      minLines: 1,
                      maxLines: 5,
                      maxLength: kNoteTutorMaxQuestionChars,
                      maxLengthEnforcement: MaxLengthEnforcement.enforced,
                      keyboardType: TextInputType.multiline,
                      textInputAction: TextInputAction.newline,
                      buildCounter:
                          (
                            _, {
                            required int currentLength,
                            required bool isFocused,
                            required int? maxLength,
                          }) => null,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: AppColors.text,
                      ),
                      decoration: appInputDecoration(
                        _blocked
                            ? 'El tutor no está disponible para este apunte'
                            : 'Pregunta sobre este apunte…',
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AppDimens.spaceSm),
                NeobrutalistButton(
                  key: const Key('note-tutor-send'),
                  label: _sending
                      ? (_reading.isNotEmpty
                            ? 'Leyendo adjuntos…'
                            : 'Pensando…')
                      : 'Preguntar',
                  icon: Icons.send_rounded,
                  semanticLabel: 'Enviar pregunta al tutor de IA',
                  onPressed: _canSend ? () => _send() : null,
                ),
              ],
            ),
          ),
          // Indicación discreta: cómo pedir que lea los archivos del apunte.
          if (!tight && (_attachmentStatus?.available ?? 0) > 0) ...<Widget>[
            const SizedBox(height: AppDimens.spaceXs),
            Row(
              key: const Key('note-tutor-attachments-hint'),
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.attach_file_rounded,
                  size: 14,
                  color: AppColors.mutedStrong,
                ),
                const SizedBox(width: AppDimens.spaceXs),
                Expanded(
                  child: Text(
                    kNoteTutorAttachmentsHint,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      height: 1.3,
                      color: AppColors.mutedStrong,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (!tight &&
              (_showKeyboardHint ||
                  length > kNoteTutorMaxQuestionChars * 0.8)) ...<Widget>[
            const SizedBox(height: AppDimens.spaceXs),
            Row(
              children: <Widget>[
                Expanded(
                  child: _showKeyboardHint
                      ? Text(
                          'Enter para enviar · Shift + Enter para nueva línea',
                          key: const Key('note-tutor-hint'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppColors.mutedStrong,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                if (length > kNoteTutorMaxQuestionChars * 0.8)
                  Text(
                    '$length/$kNoteTutorMaxQuestionChars',
                    key: const Key('note-tutor-counter'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      color: length >= kNoteTutorMaxQuestionChars
                          ? AppColors.errorInk
                          : AppColors.mutedStrong,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Indicador permanente de preguntas disponibles al tutor (por usuario y
/// hora). Sin dato fiable no muestra ningún número.
class _QuotaIndicator extends StatelessWidget {
  const _QuotaIndicator({
    required this.quota,
    required this.loading,
    required this.failed,
    required this.compact,
    required this.onRetry,
  });

  final NoteTutorQuota? quota;
  final bool loading;
  final bool failed;
  final bool compact;
  final VoidCallback onRetry;

  static String _minutes(int seconds) {
    final m = (seconds / 60).ceil();
    return m <= 1 ? '1 min' : '$m min';
  }

  @override
  Widget build(BuildContext context) {
    final q = quota;
    final exhausted = q != null && q.exhausted;
    final String label;
    String? detail;
    if (q != null) {
      if (exhausted) {
        label = compact
            ? '0/${q.limit} preguntas'
            : '0 / ${q.limit} preguntas disponibles';
        detail = q.retryAfterSeconds > 0
            ? 'Podrás volver a preguntar en ${_minutes(q.retryAfterSeconds)}'
            : 'Límite por hora alcanzado';
      } else {
        label = compact
            ? '${q.remaining}/${q.limit} preguntas'
            : '${q.remaining} / ${q.limit} preguntas disponibles';
      }
    } else if (failed) {
      label = 'Cuota no disponible';
    } else {
      label = 'Consultando cuota…';
    }
    final background = exhausted ? AppColors.errorTint : AppColors.surface;
    final foreground = exhausted ? AppColors.errorInk : AppColors.text;

    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              exhausted
                  ? Icons.hourglass_bottom_rounded
                  : failed
                  ? Icons.sync_problem_rounded
                  : Icons.bolt_rounded,
              size: 16,
              color: foreground,
            ),
            const SizedBox(width: AppDimens.spaceXs),
            Flexible(
              child: Text(
                label,
                key: const Key('note-tutor-quota-label'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w900,
                  color: foreground,
                ),
              ),
            ),
            if (failed) ...<Widget>[
              const SizedBox(width: AppDimens.spaceXs),
              InkWell(
                key: const Key('note-tutor-quota-retry'),
                onTap: onRetry,
                child: Icon(
                  Icons.refresh_rounded,
                  size: 16,
                  color: foreground,
                  semanticLabel: 'Reintentar consulta de cuota',
                ),
              ),
            ],
          ],
        ),
        if (q != null && !compact) ...<Widget>[
          const SizedBox(height: AppDimens.spaceXs),
          // Barra de progreso: cupo restante sobre el límite.
          Container(
            width: 168,
            height: 6,
            decoration: BoxDecoration(
              color: AppColors.bg,
              border: Border.all(color: AppColors.outline, width: 1),
            ),
            child: FractionallySizedBox(
              key: const Key('note-tutor-quota-bar'),
              alignment: Alignment.centerLeft,
              widthFactor: q.remaining / q.limit,
              child: ColoredBox(
                color: exhausted ? AppColors.errorInk : AppColors.accentBlue,
              ),
            ),
          ),
        ],
        if (detail != null) ...<Widget>[
          const SizedBox(height: AppDimens.spaceXs),
          Text(
            detail,
            key: const Key('note-tutor-quota-detail'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: foreground,
            ),
          ),
        ],
      ],
    );

    return Tooltip(
      message:
          'Límite por usuario y por hora (no por conversación). '
          'Cada pregunta respondida descuenta una.',
      child: Semantics(
        container: true,
        label: detail == null ? label : '$label. $detail',
        child: AnimatedContainer(
          key: const Key('note-tutor-quota'),
          duration: AppMotion.medium,
          curve: AppMotion.standard,
          constraints: BoxConstraints(maxWidth: compact ? 320 : 220),
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.spaceSm,
            vertical: AppDimens.spaceXs + 2,
          ),
          decoration: BoxDecoration(
            color: background,
            border: Border.all(
              color: exhausted ? AppColors.errorInk : AppColors.outline,
              width: 1.5,
            ),
            borderRadius: BorderRadius.circular(4),
          ),
          child: ExcludeSemantics(child: content),
        ),
      ),
    );
  }
}

/// Etiqueta tipo sello (badge) del sistema: borde 1.5 px, radio 4, sombra dura.
class _Tag extends StatelessWidget {
  const _Tag({
    required this.label,
    required this.background,
    required this.foreground,
    this.icon,
  });

  final String label;
  final IconData? icon;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: background,
        border: Border.all(color: AppColors.outline, width: 1.5),
        borderRadius: BorderRadius.circular(AppDimens.radiusChip),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 12, color: foreground),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              fontSize: 10,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.5,
              color: foreground,
            ),
          ),
        ],
      ),
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({required this.label, this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return ClickCursor(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppDimens.spaceMd,
            vertical: AppDimens.spaceSm,
          ),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(color: AppColors.outline, width: 1.5),
            borderRadius: BorderRadius.circular(AppDimens.radiusChip),
            boxShadow: AppShadows.badge,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.north_east_rounded, size: 14, color: AppColors.text),
              const SizedBox(width: AppDimens.spaceXs),
              Flexible(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: AppColors.text,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

double _bubbleMaxWidth(BuildContext context, double desktop) {
  final width = MediaQuery.sizeOf(context).width;
  return width < AppDimens.breakpointCompact ? width * 0.9 : desktop;
}

class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.message});

  final _TutorMessage message;

  @override
  Widget build(BuildContext context) {
    final failed = message.status == _MessageStatus.failed;
    final pending = message.status == _MessageStatus.pending;
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: _bubbleMaxWidth(context, 560)),
        child: Container(
          key: const Key('note-tutor-user-message'),
          padding: const EdgeInsets.all(AppDimens.spaceMd),
          decoration: BoxDecoration(
            color: AppColors.accentYellow,
            border: Border.all(
              color: failed ? AppColors.error : AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: AppShadows.button,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'TÚ',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                      color: AppColors.text,
                    ),
                  ),
                  if (failed || pending) ...<Widget>[
                    const SizedBox(width: AppDimens.spaceSm),
                    _Tag(
                      label: failed ? 'NO ENVIADA' : 'ENVIANDO…',
                      background: failed
                          ? AppColors.errorDeep
                          : AppColors.surface,
                      foreground: failed ? AppColors.surface : AppColors.text,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppDimens.spaceXs),
              SelectableText(
                message.content,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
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

class _AssistantBubble extends StatelessWidget {
  const _AssistantBubble({
    required this.content,
    this.mock = false,
    this.answerTruncated = false,
    this.attachments = const <NoteTutorAttachmentUse>[],
    this.attachmentsNotUsed = 0,
    this.quotaCost,
  });

  final String content;
  final bool mock;
  final bool answerTruncated;
  final List<NoteTutorAttachmentUse> attachments;
  final int attachmentsNotUsed;
  final int? quotaCost;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: _bubbleMaxWidth(context, 720)),
        child: Container(
          key: const Key('note-tutor-assistant-message'),
          padding: const EdgeInsets.all(AppDimens.spaceLg),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: AppShadows.card,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                children: <Widget>[
                  _Tag(
                    label: 'TUTOR IA',
                    icon: Icons.school_rounded,
                    background: AppColors.accentYellow,
                    foreground: AppColors.text,
                  ),
                  if (mock) ...<Widget>[
                    const SizedBox(width: AppDimens.spaceSm),
                    _Tag(
                      label: 'SIMULADO',
                      background: AppColors.pendingLight,
                      foreground: AppColors.text,
                    ),
                  ],
                ],
              ),
              const SizedBox(height: AppDimens.spaceMd),
              NoteMarkdownBody(content: content),
              if (attachments.isNotEmpty || attachmentsNotUsed > 0) ...<Widget>[
                const SizedBox(height: AppDimens.spaceMd),
                _AttachmentStatusList(
                  attachments: attachments,
                  notUsed: attachmentsNotUsed,
                  quotaCost: quotaCost,
                ),
              ],
              if (answerTruncated) ...<Widget>[
                const SizedBox(height: AppDimens.spaceSm),
                Text(
                  'La respuesta se cortó por su extensión. Pídele al tutor que continúe.',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ThinkingBubble extends StatelessWidget {
  const _ThinkingBubble({this.reading = const <NoteTutorAttachmentOption>[]});

  /// Archivos que el tutor está leyendo (vacío: solo el texto).
  final List<NoteTutorAttachmentOption> reading;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: _bubbleMaxWidth(context, 360)),
        child: Container(
          key: const Key('note-tutor-thinking'),
          padding: const EdgeInsets.all(AppDimens.spaceMd),
          decoration: BoxDecoration(
            color: AppColors.surface,
            border: Border.all(
              color: AppColors.outline,
              width: AppDimens.borderWidth,
            ),
            boxShadow: AppShadows.card,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Text(
                reading.isEmpty
                    ? 'El tutor está leyendo el apunte…'
                    : 'Leyendo adjuntos…',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w800,
                  color: AppColors.text,
                ),
              ),
              if (reading.isNotEmpty) ...<Widget>[
                const SizedBox(height: AppDimens.spaceXs),
                Text(
                  reading.map((o) => '${o.label} «${o.name}»').join(' · '),
                  key: const Key('note-tutor-reading'),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                  ),
                ),
                Text(
                  'Esta pregunta consume 2 unidades de cuota.',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                  ),
                ),
              ],
              const SizedBox(height: AppDimens.spaceSm),
              LinearProgressIndicator(
                color: AppColors.text,
                backgroundColor: AppColors.bg,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Ancho a partir del cual el historial se muestra como panel lateral.
const double kNoteTutorWideLayout = 900;

class _LoadingConversation extends StatelessWidget {
  const _LoadingConversation();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('note-tutor-conversation-loading'),
      padding: const EdgeInsets.all(AppDimens.spaceMd),
      decoration: BoxDecoration(
        color: AppColors.surface,
        border: Border.all(
          color: AppColors.outline,
          width: AppDimens.borderWidth,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Recuperando conversación…',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w800,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          LinearProgressIndicator(
            color: AppColors.text,
            backgroundColor: AppColors.bg,
          ),
        ],
      ),
    );
  }
}

/// Qué pasó con cada archivo que la pregunta necesitaba: leído, no se pudo
/// leer, no enviado por límites o sin autorización, y cuántos no hicieron
/// falta. Nunca muestra un archivo como leído si no llegó a Gemini.
class _AttachmentStatusList extends StatelessWidget {
  const _AttachmentStatusList({
    required this.attachments,
    required this.notUsed,
    this.quotaCost,
  });

  final List<NoteTutorAttachmentUse> attachments;
  final int notUsed;
  final int? quotaCost;

  static String _verdict(NoteTutorAttachmentUse a) {
    if (a.read) return 'Leído';
    if (a.failed) return 'No se pudo leer';
    if (a.overLimit) return 'No enviado (límite)';
    switch (a.status) {
      case 'not_sent_no_consent':
        return 'No enviado (sin autorización)';
      case 'not_sent_declined':
        return 'No enviado (elegiste solo texto)';
      case 'not_sent_unavailable':
        return 'No disponible';
    }
    return 'No enviado';
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('note-tutor-attachment-statuses'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final a in attachments)
          Padding(
            padding: const EdgeInsets.only(bottom: AppDimens.spaceXs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  a.read
                      ? Icons.check_circle_outline_rounded
                      : Icons.error_outline_rounded,
                  size: 16,
                  color: a.read ? AppColors.successDeep : AppColors.errorInk,
                ),
                const SizedBox(width: AppDimens.spaceXs),
                Expanded(
                  child: Text(
                    '${_verdict(a)}: ${a.label} «${a.name}»'
                    '${a.pages != null && a.read ? ' (${a.pages} págs.)' : ''}'
                    '${!a.read && (a.reason ?? '').isNotEmpty ? ' — ${a.reason}' : ''}',
                    key: Key('note-tutor-attachment-status-${a.id}'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                      color: AppColors.text,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (notUsed > 0)
          Text(
            notUsed == 1
                ? 'Otro archivo del apunte no fue necesario para esta pregunta.'
                : 'Otros $notUsed archivos del apunte no fueron necesarios para esta pregunta.',
            key: const Key('note-tutor-attachments-not-used'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedStrong,
            ),
          ),
        if ((quotaCost ?? 1) > 1)
          Text(
            'Esta respuesta usó $quotaCost unidades de cuota (lectura de archivos).',
            key: const Key('note-tutor-quota-cost'),
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: AppColors.mutedStrong,
            ),
          ),
      ],
    );
  }
}
