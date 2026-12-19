import 'dart:async';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../../core/common_widgets.dart';
import '../../core/theme/app_theme.dart';
import '../../core/widgets/neobrutalism.dart';
import 'author_code_badge.dart';
import 'note_id_search_screen.dart';
import 'notes_filter_chips.dart';
import 'note_interaction_bar.dart';
import 'notes_api.dart';

/// Filtro local de la vista de públicos: distingue los que ya guardaste.
enum PublicSavedFilter { all, saved, notSaved }

/// "Explorar apuntes públicos" de otros usuarios (GET /notes/public), con
/// like y guardar en cada tarjeta y filtro por guardados.
class PublicNotesScreen extends StatefulWidget {
  const PublicNotesScreen({
    super.key,
    this.api,
    this.onNoteCopied,
    this.imageClient,
    this.initialTag,
  });

  final NotesApi? api;
  final VoidCallback? onNoteCopied;

  /// Cliente HTTP inyectable (pruebas) para las imágenes del apunte abierto.
  final http.Client? imageClient;
  final String? initialTag;

  @override
  State<PublicNotesScreen> createState() => _PublicNotesScreenState();
}

class _PublicNotesScreenState extends State<PublicNotesScreen> {
  late final NotesApi _api = widget.api ?? NotesApi();
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;

  List<PublicNoteSummary> _items = const [];
  String _cursor = '';
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  PublicSavedFilter _filter = PublicSavedFilter.all;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    final initialTag = widget.initialTag?.trim().replaceFirst(
      RegExp(r'^#'),
      '',
    );
    if (initialTag != null && initialTag.isNotEmpty) {
      _search.text = '#${initialTag.toLowerCase()}';
    }
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    if (widget.api == null) _api.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    final seq = more ? _seq : ++_seq;
    setState(() {
      if (more) {
        _loadingMore = true;
      } else {
        _loading = true;
        _error = null;
      }
    });
    try {
      final page = await _api.listPublic(
        query: _tagFromQuery(_search.text) == null ? _search.text : '',
        tag: _tagFromQuery(_search.text),
        cursor: more ? _cursor : null,
      );
      if (!mounted || seq != _seq) return;
      setState(() {
        // El backend ya ordena por «me gusta», pero se reordena también aquí:
        // al acumular páginas o al likear sin recargar, el orden no debe
        // quedar a merced del orden de llegada. Se deduplica por id porque un
        // like entre dos páginas puede repetir una nota del borde (el keyset
        // usa likes_count, que es mutable).
        final merged = more ? [..._items, ...page.items] : page.items;
        _items = _sortedByLikes({for (final it in merged) it.id: it}.values);
        _cursor = page.nextCursor;
      });
    } on NotesApiException catch (e) {
      if (!mounted || seq != _seq) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted || seq != _seq) return;
      setState(() => _error = notesFriendlyMessage(-1, null));
    } finally {
      if (mounted && seq == _seq) {
        setState(() {
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _load);
  }

  String? _tagFromQuery(String value) {
    final query = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (!RegExp(
      r'^#[a-z0-9_áéíóúüñ](?:[a-z0-9_ ,áéíóúüñ\-–]{0,98}[a-z0-9_áéíóúüñ])?$',
      caseSensitive: false,
    ).hasMatch(query)) {
      return null;
    }
    return query.substring(1).toLowerCase();
  }

  void _selectTag(String tag) {
    _debounce?.cancel();
    _search.text = '#$tag';
    _load();
  }

  void _updateItem(PublicNoteSummary item, NoteInteractions state) {
    setState(() {
      _items = _sortedByLikes([
        for (final it in _items)
          if (it.id == item.id)
            PublicNoteSummary(
              id: it.id,
              authorPublicId: it.authorPublicId,
              title: it.title,
              tags: it.tags,
              subjectId: it.subjectId,
              createdAt: it.createdAt,
              updatedAt: it.updatedAt,
              interactions: state,
            )
          else
            it,
      ]);
    });
  }

  /// Más «me gusta» arriba. Empate: el más reciente primero y, si persiste,
  /// el id (orden estable entre páginas). Replica el ORDER BY del backend.
  List<PublicNoteSummary> _sortedByLikes(Iterable<PublicNoteSummary> items) {
    final out = items.toList();
    out.sort((a, b) {
      final byLikes = b.interactions.likesCount.compareTo(
        a.interactions.likesCount,
      );
      if (byLikes != 0) return byLikes;
      // Mismo desempate que el backend: creación, no edición.
      final aDate = a.createdAt;
      final bDate = b.createdAt;
      if (aDate != null && bDate != null) {
        final byDate = bDate.compareTo(aDate);
        if (byDate != 0) return byDate;
      } else if (aDate != null) {
        return -1;
      } else if (bDate != null) {
        return 1;
      }
      return b.id.compareTo(a.id);
    });
    return out;
  }

  List<PublicNoteSummary> get _visible {
    switch (_filter) {
      case PublicSavedFilter.saved:
        return _items.where((n) => n.interactions.isSaved).toList();
      case PublicSavedFilter.notSaved:
        return _items.where((n) => !n.interactions.isSaved).toList();
      case PublicSavedFilter.all:
        return _items;
    }
  }

  Future<void> _open(PublicNoteSummary note) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => NoteIdSearchScreen(
          api: _api,
          initialQuery: note.id,
          onNoteCopied: widget.onNoteCopied,
          imageClient: widget.imageClient,
        ),
      ),
    );
    // Al volver se relee la página: likes/guardados pudieron cambiar dentro.
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: MaxWidthContainer(
          maxWidth: 960,
          padding: EdgeInsets.zero,
          child: RefreshIndicator(
            color: AppColors.border,
            onRefresh: _load,
            child: ListView(
              padding: const EdgeInsets.all(AppDimens.gutter),
              children: <Widget>[
                Row(
                  children: <Widget>[
                    NeobrutalistIconButton(
                      icon: Icons.arrow_back_rounded,
                      tooltip: 'Volver',
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const SizedBox(width: AppDimens.spaceMd),
                    Expanded(
                      child: Text(
                        'APUNTES PÚBLICOS',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w900,
                          color: AppColors.text,
                          letterSpacing: -0.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppDimens.spaceSm),
                Text(
                  'Apuntes que otros estudiantes publicaron. Dales like o guárdalos para después.',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AppColors.muted,
                  ),
                ),
                const SizedBox(height: AppDimens.spaceLg),
                TextField(
                  key: const Key('public-notes-search'),
                  controller: _search,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) => _load(),
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: AppColors.text,
                  ),
                  decoration:
                      appInputDecoration(
                        'Buscar por título o etiqueta (#ola)…',
                      ).copyWith(
                        prefixIcon: Icon(
                          Icons.search_rounded,
                          color: AppColors.border,
                        ),
                      ),
                ),
                const SizedBox(height: AppDimens.spaceMd),
                NotesFilterChips<PublicSavedFilter>(
                  value: _filter,
                  options: const {
                    PublicSavedFilter.all: 'Todos',
                    PublicSavedFilter.saved: 'Guardados',
                    PublicSavedFilter.notSaved: 'No guardados',
                  },
                  onChanged: (v) => setState(() => _filter = v),
                ),
                const SizedBox(height: AppDimens.spaceLg),
                ..._buildContent(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildContent() {
    if (_loading) {
      return <Widget>[
        Padding(
          padding: EdgeInsets.all(AppDimens.spaceXl),
          child: Center(
            child: CircularProgressIndicator(color: AppColors.border),
          ),
        ),
      ];
    }
    if (_error != null) {
      return <Widget>[
        NeobrutalistCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                _error!,
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: AppColors.text,
                ),
              ),
              const SizedBox(height: AppDimens.spaceMd),
              NeobrutalistButton(
                label: 'Reintentar',
                icon: Icons.refresh_rounded,
                variant: NeobrutalistButtonVariant.accent,
                onPressed: _load,
              ),
            ],
          ),
        ),
      ];
    }
    final visible = _visible;
    if (visible.isEmpty) {
      return <Widget>[
        NeobrutalistCard(
          child: Text(
            'No hay apuntes públicos que coincidan.',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: AppColors.text,
            ),
          ),
        ),
      ];
    }
    return <Widget>[
      for (final note in visible)
        Padding(
          padding: const EdgeInsets.only(bottom: AppDimens.spaceLg),
          child: PublicNoteCard(
            key: ValueKey('public-${note.id}'),
            note: note,
            api: _api,
            onOpen: () => _open(note),
            onTagTap: _selectTag,
            onChanged: (s) => _updateItem(note, s),
          ),
        ),
      if (_cursor.isNotEmpty)
        Center(
          child: NeobrutalistButton(
            label: _loadingMore ? 'Cargando…' : 'Cargar más',
            icon: Icons.expand_more_rounded,
            variant: NeobrutalistButtonVariant.secondary,
            onPressed: _loadingMore ? null : () => _load(more: true),
          ),
        ),
    ];
  }
}

/// Tarjeta de un apunte público con like/guardar.
class PublicNoteCard extends StatelessWidget {
  const PublicNoteCard({
    super.key,
    required this.note,
    required this.api,
    this.onOpen,
    this.onChanged,
    this.onTagTap,
  });

  final PublicNoteSummary note;
  final NotesApi api;
  final VoidCallback? onOpen;
  final ValueChanged<NoteInteractions>? onChanged;
  final ValueChanged<String>? onTagTap;

  @override
  Widget build(BuildContext context) {
    final date = note.updatedAt;
    return NeobrutalistCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            note.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w900,
              color: AppColors.text,
            ),
          ),
          const SizedBox(height: AppDimens.spaceSm),
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            children: <Widget>[
              const NeobrutalistBadge(
                label: 'Público',
                tone: NeobrutalistTone.success,
                compact: true,
              ),
              AuthorCodeBadge(authorPublicId: note.authorPublicId),
              if (date != null)
                NeobrutalistBadge(
                  label:
                      '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}',
                  compact: true,
                ),
            ],
          ),
          const SizedBox(height: AppDimens.spaceMd),
          if (note.tags.isNotEmpty) ...[
            Wrap(
              spacing: AppDimens.spaceSm,
              runSpacing: AppDimens.spaceSm,
              children: [
                for (final tag in note.tags)
                  NeobrutalistButton(
                    key: ValueKey('public-note-tag-$tag'),
                    label: '#$tag',
                    variant: NeobrutalistButtonVariant.secondary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppDimens.spaceSm,
                      vertical: AppDimens.spaceXs,
                    ),
                    onPressed: onTagTap == null ? null : () => onTagTap!(tag),
                  ),
              ],
            ),
            const SizedBox(height: AppDimens.spaceMd),
          ],
          Wrap(
            spacing: AppDimens.spaceSm,
            runSpacing: AppDimens.spaceSm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              NoteLikeSaveBar(
                api: api,
                initial: note.interactions,
                onChanged: onChanged,
                compact: true,
              ),
              if (onOpen != null)
                NeobrutalistButton(
                  label: 'Ver apunte',
                  icon: Icons.open_in_new_rounded,
                  variant: NeobrutalistButtonVariant.info,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppDimens.spaceSm,
                    vertical: AppDimens.spaceXs + 2,
                  ),
                  onPressed: onOpen,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
