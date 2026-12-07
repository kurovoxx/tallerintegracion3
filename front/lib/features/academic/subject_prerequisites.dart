/// Lógica pura de prerrequisitos entre ramos.
///
/// Un ramo "depende" de otros: para cursarlo hay que haber aprobado sus
/// prerrequisitos. Aquí se calcula qué prerrequisitos faltan y qué cambios
/// (altas/bajas) hay que enviar al backend al editar un ramo.
library;

import 'academic_models.dart';

const String _approved = 'approved';

/// Prerrequisito de un ramo con su estado actual (para mostrarlo).
class PrerequisiteView {
  const PrerequisiteView({
    required this.linkId,
    required this.subjectId,
    required this.label,
    required this.approved,
  });

  /// Id del vínculo (para borrarlo).
  final String linkId;
  final String subjectId;

  /// "CÓD · Nombre" o solo el nombre.
  final String label;
  final bool approved;
}

String prerequisiteLabel(String name, String? code) {
  final c = code?.trim() ?? '';
  return c.isEmpty ? name : '$c · $name';
}

/// Prerrequisitos de [subjectId] con su estado. [statusById] trae el estado
/// vigente de cada ramo (más fresco que el que devolvió la API); si falta,
/// se usa el de la API.
List<PrerequisiteView> prerequisitesOf(
  String subjectId,
  Iterable<AcademicPrerequisite> links,
  Map<String, String> statusById,
) {
  return [
    for (final l in links)
      if (l.subjectId == subjectId)
        PrerequisiteView(
          linkId: l.id,
          subjectId: l.requiredSubjectId,
          label: prerequisiteLabel(
            l.requiredSubjectName,
            l.requiredSubjectCode,
          ),
          approved:
              (statusById[l.requiredSubjectId] ?? l.requiredSubjectStatus) ==
              _approved,
        ),
  ];
}

/// "REQ: —" sin prerrequisitos; si no, "REQ: A, B".
String requisiteText(List<PrerequisiteView> prerequisites) =>
    prerequisites.isEmpty
    ? 'REQ: —'
    : 'REQ: ${prerequisites.map((p) => p.label).join(', ')}';

/// Hay alerta cuando el ramo no está aprobado y algún prerrequisito
/// tampoco lo está.
bool hasUnmetPrerequisite(
  String subjectStatus,
  List<PrerequisiteView> prerequisites,
) => subjectStatus != _approved && prerequisites.any((p) => !p.approved);

/// Prerrequisitos que faltan, para el mensaje de alerta.
List<String> unmetPrerequisiteLabels(List<PrerequisiteView> prerequisites) => [
  for (final p in prerequisites)
    if (!p.approved) p.label,
];

/// Cambios para pasar de los prerrequisitos actuales a los deseados.
class PrerequisiteDiff {
  const PrerequisiteDiff({required this.toAdd, required this.toRemoveLinkIds});

  /// Ids de ramos a agregar como prerrequisito.
  final List<String> toAdd;

  /// Ids de vínculos a borrar.
  final List<String> toRemoveLinkIds;

  bool get isEmpty => toAdd.isEmpty && toRemoveLinkIds.isEmpty;
}

PrerequisiteDiff diffPrerequisites({
  required List<PrerequisiteView> current,
  required Iterable<String> desiredSubjectIds,
}) {
  final desired = desiredSubjectIds.toSet();
  final have = {for (final p in current) p.subjectId};
  return PrerequisiteDiff(
    toAdd: [
      for (final id in desired)
        if (!have.contains(id)) id,
    ],
    toRemoveLinkIds: [
      for (final p in current)
        if (!desired.contains(p.subjectId)) p.linkId,
    ],
  );
}

/// ¿Agregar "[subjectId] requiere [requiredId]" cerraría un ciclo?
/// (el backend también lo rechaza; esto evita ofrecer opciones inválidas).
bool wouldCreateCycle(
  Iterable<AcademicPrerequisite> links,
  String subjectId,
  String requiredId,
) {
  if (subjectId == requiredId) return true;
  final requires = <String, List<String>>{};
  for (final l in links) {
    requires.putIfAbsent(l.subjectId, () => []).add(l.requiredSubjectId);
  }
  final seen = <String>{};
  final stack = [requiredId];
  while (stack.isNotEmpty) {
    final cur = stack.removeLast();
    if (cur == subjectId) return true;
    if (!seen.add(cur)) continue;
    stack.addAll(requires[cur] ?? const []);
  }
  return false;
}
