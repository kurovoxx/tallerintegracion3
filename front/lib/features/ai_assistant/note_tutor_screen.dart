import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/common_widgets.dart';
import '../../core/services/session_manager.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import '../notes/note_markdown_body.dart';
import 'note_tutor_api.dart';

/// Aviso obligatorio antes de la primera pregunta (transparencia).
const String kNoteTutorGeminiNotice =
    'El tutor de IA utilizará el contenido de este apunte para responder tus '
    'preguntas. El contenido será procesado por Google Gemini.';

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
/// La conversación vive solo en esta pantalla: al salir se descarta y al
/// volver a entrar empieza una nueva.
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
  _TutorMessage.user(this.content)
    : role = 'user',
      status = _MessageStatus.pending,
      reply = null;

  _TutorMessage.assistant(NoteTutorReply this.reply)
    : role = 'assistant',
      content = reply.answer,
      status = _MessageStatus.sent;

  final String role;
  final String content;
  _MessageStatus status;
  final NoteTutorReply? reply;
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
  int? _remaining;

  /// Generación de la conversación: una respuesta que llega después de
  /// «Nueva conversación» o de un cambio de sesión se descarta.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    SessionManager.revision.addListener(_onSessionChanged);
    _input.addListener(_onInputChanged);
  }

  @override
  void dispose() {
    SessionManager.revision.removeListener(_onSessionChanged);
    _input.removeListener(_onInputChanged);
    _input.dispose();
    _scroll.dispose();
    _focus.dispose();
    if (widget.api == null) _api.dispose();
    super.dispose();
  }

  void _onInputChanged() => setState(() {});

  /// Cerrar sesión o cambiar de cuenta descarta la conversación: el historial
  /// pertenece solo a la sesión y al apunte actuales.
  void _onSessionChanged() {
    if (!mounted) return;
    _resetConversation();
  }

  void _resetConversation() {
    setState(() {
      _generation++;
      _messages.clear();
      _error = null;
      _sending = false;
      _contextTruncated = false;
      _remaining = null;
    });
  }

  /// Intercambios completos (pregunta respondida + respuesta) en orden.
  List<NoteTutorTurn> _completedHistory() {
    final out = <NoteTutorTurn>[];
    for (var i = 0; i + 1 < _messages.length; i++) {
      final q = _messages[i];
      final a = _messages[i + 1];
      if (q.role == 'user' &&
          q.status == _MessageStatus.sent &&
          a.role == 'assistant') {
        out
          ..add(NoteTutorTurn(role: 'user', content: q.content))
          ..add(NoteTutorTurn(role: 'assistant', content: a.content));
        i++;
      }
    }
    return out;
  }

  bool get _blocked => _error != null && !_error!.retryable;

  bool get _canSend => !_sending && !_blocked && _input.text.trim().isNotEmpty;

  Future<void> _send([String? retryText]) async {
    final question = (retryText ?? _input.text).trim();
    if (question.isEmpty || _sending || _blocked) return;
    final history = _completedHistory();
    final message = _TutorMessage.user(question);
    final generation = _generation;
    if (retryText == null) _input.clear();
    setState(() {
      _messages.add(message);
      _error = null;
      _sending = true;
    });
    _scrollToEnd();
    try {
      final reply = await _api.ask(
        noteId: widget.noteId,
        question: question,
        history: history,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        message.status = _MessageStatus.sent;
        _messages.add(_TutorMessage.assistant(reply));
        _remaining = reply.remaining;
        if (reply.contextTruncated) {
          _contextTruncated = true;
          _contextChars = reply.contextChars;
          _contextTotalChars = reply.contextTotalChars;
        }
      });
    } on NoteTutorException catch (e) {
      if (!mounted || generation != _generation) return;
      setState(() {
        message.status = _MessageStatus.failed;
        _error = e;
      });
    } catch (_) {
      if (!mounted || generation != _generation) return;
      setState(() {
        message.status = _MessageStatus.failed;
        _error = NoteTutorException(
          'No se pudo consultar al tutor de IA. Inténtalo de nuevo.',
        );
      });
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _sending = false);
      }
    }
    _scrollToEnd();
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
    _send(failed.content);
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
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: MaxWidthContainer(
          maxWidth: 860,
          padding: EdgeInsets.zero,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _buildHeader(),
              Expanded(child: _buildConversation()),
              _buildComposer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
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
              if (_messages.isNotEmpty) ...<Widget>[
                const SizedBox(width: AppDimens.spaceSm),
                NeobrutalistIconButton(
                  key: const Key('note-tutor-reset'),
                  icon: Icons.restart_alt_rounded,
                  tooltip: 'Nueva conversación',
                  onPressed: _sending ? null : _resetConversation,
                ),
              ],
            ],
          ),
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
                    'Procesado por Google Gemini con la última versión guardada del apunte. '
                    'La conversación se borra al salir.',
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

  Widget _buildConversation() {
    final children = <Widget>[
      if (_messages.isEmpty) _buildEmptyState(),
      if (_contextTruncated) _buildPartialContextNotice(),
      for (final m in _messages)
        m.role == 'user'
            ? _UserBubble(message: m)
            : _AssistantBubble(reply: m.reply!),
      if (_sending) const _ThinkingBubble(),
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
              const SizedBox(height: AppDimens.spaceMd),
              Text(
                'Responde a partir de la última versión guardada del apunte. '
                'Si algo no está en el apunte, lo indicará como explicación '
                'complementaria. La conversación es temporal: se borra al salir.',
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

  Widget _buildComposer() {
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
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Expanded(
                child: CallbackShortcuts(
                  // Enter envía; Shift+Enter inserta un salto de línea.
                  bindings: <ShortcutActivator, VoidCallback>{
                    const SingleActivator(LogicalKeyboardKey.enter): () {
                      if (_canSend) _send();
                    },
                    const SingleActivator(LogicalKeyboardKey.numpadEnter): () {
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
                label: _sending ? 'Pensando…' : 'Preguntar',
                icon: Icons.send_rounded,
                semanticLabel: 'Enviar pregunta al tutor de IA',
                onPressed: _canSend ? () => _send() : null,
              ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceXs),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  _remaining == null
                      ? 'Enter para enviar · Shift+Enter para nueva línea'
                      : 'Te quedan $_remaining preguntas al tutor en esta hora',
                  key: const Key('note-tutor-hint'),
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.mutedStrong,
                  ),
                ),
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
  const _AssistantBubble({required this.reply});

  final NoteTutorReply reply;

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
                  if (reply.provider == 'mock') ...<Widget>[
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
              NoteMarkdownBody(content: reply.answer),
              if (reply.answerTruncated) ...<Widget>[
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
  const _ThinkingBubble();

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
                'El tutor está leyendo el apunte…',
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
        ),
      ),
    );
  }
}
