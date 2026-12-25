import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:taller_integracion_front/core/services/session_manager.dart';
import 'package:taller_integracion_front/core/theme/app_theme.dart';
import 'package:taller_integracion_front/features/academic/academic_api.dart';
import 'package:taller_integracion_front/features/academic/academic_models.dart';
import 'package:taller_integracion_front/features/study/study_api.dart';
import 'package:taller_integracion_front/features/study/study_models.dart';
import 'package:taller_integracion_front/features/study/study_zone_screen.dart';

import 'support/service_uri.dart';

class _FakeStudyApi extends StudyApi {
  _FakeStudyApi({required this.sets, this.error})
    : super(baseUrl: 'http://test');

  final List<StudySet> sets;
  final StudyApiException? error;
  int shareCalls = 0;

  @override
  Future<List<StudyTimer>> listTimers() async => const [];

  @override
  Future<List<StudySession>> listSessions({int days = 7}) async => const [];

  @override
  Future<List<StudySet>> listSets({
    String? subjectId,
    String query = '',
  }) async => sets;

  @override
  Future<StudyShareLink> createShareLink(String setId) async {
    shareCalls++;
    if (error != null) throw error!;
    return const StudyShareLink(
      token: 'tok123',
      url: 'https://viewer.test/f/tok123',
    );
  }

  @override
  void dispose() {}
}

class _FakeAcademicApi extends AcademicApi {
  _FakeAcademicApi() : super(baseUrl: 'http://acad');

  @override
  Future<List<AcademicCurriculum>> listCurricula() async => const [];

  @override
  void dispose() {}
}

Widget _harness(StudyApi api) {
  return MaterialApp(
    theme: AppTheme.light,
    home: Scaffold(
      body: StudyZoneScreen(api: api, academicApi: _FakeAcademicApi()),
    ),
  );
}

Future<void> _openShare(WidgetTester tester, StudyApi api) async {
  await tester.binding.setSurfaceSize(const Size(1200, 900));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(_harness(api));
  await tester.pumpAndSettle();
  await tester.tap(find.text('FLASHCARDS'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Compartir enlace público'));
  await tester.pumpAndSettle();
}

void main() {
  test('createShareLink hace POST y parsea el enlace público', () async {
    SharedPreferences.setMockInitialValues({});
    await SessionManager.saveSession('jwt-test', {'id': 'u'});
    addTearDown(SessionManager.clear);
    final api = StudyApi(
      baseUrl: 'http://notes',
      client: MockClient((request) async {
        expect(request.method, 'POST');
        expect(request.url.servicePath, '/study/sets/set-1/share-link');
        expect(request.headers['Authorization'], 'Bearer jwt-test');
        return http.Response(
          jsonEncode({
            'token': 'tok123',
            'url': 'https://viewer.test/f/tok123',
            'created_at': '2026-12-21T12:00:00Z',
          }),
          201,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    addTearDown(api.dispose);

    final link = await api.createShareLink('set-1');
    expect(link.token, 'tok123');
    expect(link.url, 'https://viewer.test/f/tok123');
    expect(link.createdAt, isNotNull);
  });

  testWidgets('comparte un set desde la Zona de estudio', (tester) async {
    final api = _FakeStudyApi(
      sets: const [StudySet(id: 'set-1', name: 'Cálculo', cardCount: 2)],
    );
    await _openShare(tester, api);

    expect(api.shareCalls, 1);
    expect(find.text('ENLACE PÚBLICO'), findsOneWidget);
    expect(find.text('https://viewer.test/f/tok123'), findsOneWidget);
    expect(find.text('COPIAR ENLACE'), findsOneWidget);
  });

  testWidgets('muestra el error al crear el enlace público', (tester) async {
    final api = _FakeStudyApi(
      sets: const [StudySet(id: 'set-1', name: 'Cálculo', cardCount: 2)],
      error: StudyApiException(
        'El set no tiene tarjetas para compartir',
        statusCode: 400,
      ),
    );
    await _openShare(tester, api);

    expect(
      find.text('El set no tiene tarjetas para compartir'),
      findsOneWidget,
    );
    expect(find.text('ENLACE PÚBLICO'), findsNothing);
  });
}
