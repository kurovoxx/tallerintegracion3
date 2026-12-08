import 'package:drift/drift.dart';

import 'app_database.dart';

class LocalUnitGradesRepository {
  LocalUnitGradesRepository(this.db);

  final AppDatabase db;

  Future<List<String>> getGradeIdsForUnit(String unitContentId) async {
    final links = await (db.select(
      db.unitGradeLinks,
    )..where((link) => link.unitContentId.equals(unitContentId))).get();
    return links.map((link) => link.gradeId).toList();
  }

  Future<void> linkGradeToUnit({
    required String unitContentId,
    required String gradeId,
  }) async {
    await db
        .into(db.unitGradeLinks)
        .insertOnConflictUpdate(
          UnitGradeLinksCompanion.insert(
            unitContentId: unitContentId,
            gradeId: gradeId,
          ),
        );
  }

  Future<void> unlinkGradeFromUnit({
    required String unitContentId,
    required String gradeId,
  }) async {
    await (db.delete(db.unitGradeLinks)..where(
          (link) =>
              link.unitContentId.equals(unitContentId) &
              link.gradeId.equals(gradeId),
        ))
        .go();
  }
}
