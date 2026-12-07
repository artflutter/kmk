import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:kmk/engine/kumiko_grid.dart';
import 'package:kmk/engine/panel_image_renderer.dart';
import 'package:kmk/models/kumiko_project.dart';
import 'package:kmk/storage/supabase_connection_service.dart';
import 'package:kmk/supabase_schema.g.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _fakeJwt(Map<String, dynamic> payload) {
  final header = base64Url.encode(utf8.encode(jsonEncode({'alg': 'HS256', 'typ': 'JWT'})));
  final body = base64Url.encode(utf8.encode(jsonEncode(payload)));
  return '$header.$body.signature_placeholder_xyz';
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SupabaseConnectionService key filtering & manual validation', () {
    test('prefers modern sb_publishable_ key and strips secret/service_role keys', () {
      final serviceJwt = _fakeJwt({'role': 'service_role'});
      final anonJwt = _fakeJwt({'role': 'anon'});

      final key = SupabaseConnectionService.extractSafePublishableKey([
        {'name': 'service_role', 'type': 'legacy', 'api_key': serviceJwt},
        {'name': 'secret', 'type': 'secret', 'api_key': 'sb_secret_super_dangerous_1234567890'},
        {'name': 'anon', 'type': 'legacy', 'api_key': anonJwt},
        {'name': 'default', 'type': 'publishable', 'api_key': 'sb_publishable_valid_public_key_12345'},
      ]);

      expect(key, equals('sb_publishable_valid_public_key_12345'));
    });

    test('falls back to verified legacy anon JWT and rejects spoofed service_role JWT labeled anon', () {
      final spoofed = _fakeJwt({'role': 'service_role'});
      final validAnon = _fakeJwt({'role': 'anon'});

      expect(
        SupabaseConnectionService.extractSafePublishableKey([
          {'name': 'anon', 'type': 'legacy', 'api_key': spoofed},
        ]),
        isNull,
      );

      expect(
        SupabaseConnectionService.extractSafePublishableKey([
          {'name': 'anon', 'type': 'legacy', 'api_key': validAnon},
        ]),
        equals(validAnon),
      );
    });

    test('manual credential validator enforces HTTPS and rejects privileged keys', () {
      expect(
        () => SupabaseConnectionService.validateManualCredentials(
          rawUrl: 'http://example.supabase.co',
          rawKey: 'sb_publishable_12345678901234567890',
        ),
        throwsA(isA<SupabaseConnectionException>()),
      );

      expect(
        () => SupabaseConnectionService.validateManualCredentials(
          rawUrl: 'https://ektswbbeenmkreaoejpn.supabase.co',
          rawKey: 'sb_secret_1234567890123456789012345',
        ),
        throwsA(isA<SupabaseConnectionException>()),
      );

      final cfg = SupabaseConnectionService.validateManualCredentials(
        rawUrl: 'https://ektswbbeenmkreaoejpn.supabase.co/',
        rawKey: 'sb_publishable_12345678901234567890',
      );
      expect(cfg.projectUrl, equals('https://ektswbbeenmkreaoejpn.supabase.co'));
      expect(cfg.projectRef, equals('ektswbbeenmkreaoejpn'));
      expect(cfg.projectName, equals('ektswbbeenmkreaoejpn'));
    });
  });

  group('SupabaseConnectionService proxy discovery & error mapping', () {
    test('discovers projects and resolves credentials cleanly via x-supabase-pat', () async {
      final mockClient = MockClient((req) async {
        expect(req.headers['x-supabase-pat'], equals('sbp_test_token_1234567890'));
        if (req.url.path.endsWith('/v1/projects')) {
          return http.Response(
            jsonEncode([
              {
                'id': 'ektswbbeenmkreaoejpn',
                'ref': 'ektswbbeenmkreaoejpn',
                'name': 'kmk-studio',
                'region': 'eu-west-2',
                'status': 'ACTIVE_HEALTHY',
              },
            ]),
            200,
          );
        }
        if (req.url.path.endsWith('/v1/projects/ektswbbeenmkreaoejpn/api-keys')) {
          expect(req.url.queryParameters['reveal'], equals('true'));
          return http.Response(
            jsonEncode([
              {
                'name': 'default',
                'type': 'publishable',
                'api_key': 'sb_publishable_live_key_abcdef123456',
              },
            ]),
            200,
          );
        }
        return http.Response('Not Found', 404);
      });

      final svc = SupabaseConnectionService(httpClient: mockClient);
      final projects = await svc.fetchProjects('sbp_test_token_1234567890');
      expect(projects.length, 1);
      expect(projects.first.ref, 'ektswbbeenmkreaoejpn');
      expect(projects.first.isLikelyPaused, isFalse);

      final cfg = await svc.resolveProjectCredentials(
        rawPat: 'sbp_test_token_1234567890',
        projectRef: projects.first.ref,
        projectName: projects.first.name,
      );
      expect(cfg.projectUrl, 'https://ektswbbeenmkreaoejpn.supabase.co');
      expect(cfg.publishableKey, 'sb_publishable_live_key_abcdef123456');
      expect(cfg.projectName, 'kmk-studio');
    });

    test('maps 401 -> invalidPat and 503 -> proxyUnreachable', () async {
      final svc401 = SupabaseConnectionService(
        httpClient: MockClient((_) async => http.Response('{"error":"Unauthorized"}', 401)),
      );
      await expectLater(
        svc401.fetchProjects('sbp_invalid_token_1234567890'),
        throwsA(
          isA<SupabaseConnectionException>()
              .having((e) => e.kind, 'kind', SupabaseErrorKind.invalidPat),
        ),
      );

      final svc503 = SupabaseConnectionService(
        httpClient: MockClient((_) async => http.Response('Service Unavailable', 503)),
      );
      await expectLater(
        svc503.fetchProjects('sbp_valid_token_1234567890'),
        throwsA(
          isA<SupabaseConnectionException>()
              .having((e) => e.kind, 'kind', SupabaseErrorKind.proxyUnreachable),
        ),
      );
    });

    test('persists & wipes connection without disturbing local project keys', () async {
      SharedPreferences.setMockInitialValues({
        'kmk_v1_project_ids': ['local-1'],
      });
      final svc = SupabaseConnectionService();
      final cfg = SupabaseConnectionConfig(
        projectUrl: 'https://ektswbbeenmkreaoejpn.supabase.co',
        publishableKey: 'sb_publishable_12345678901234567890',
        projectRef: 'ektswbbeenmkreaoejpn',
        projectName: 'kmk-studio',
        connectedAt: DateTime.utc(2026, 12, 7),
      );
      await svc.saveConnection(cfg);
      final loaded = await svc.loadSavedConnection();
      expect(loaded?.projectUrl, equals(cfg.projectUrl));
      expect(loaded?.publishableKey, equals(cfg.publishableKey));

      await svc.clearConnection();
      expect(await svc.loadSavedConnection(), isNull);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('kmk_v1_project_ids'), equals(['local-1']));
    });
  });

  group('Generated Supabase v3 types & Offscreen Panel PNG renderer', () {
    test('KumikoProjectsInsert / Update / Row serialize cleanly', () {
      final now = DateTime.utc(2026, 12, 7, 12, 0);
      final insert = KumikoProjectsInsert(
        id: '11111111-1111-1111-1111-111111111111',
        name: 'Typed Test Panel',
        widthTriangles: 8,
        heightTriangles: 8,
        bedPreset: 'medium250',
        configJson: const {'widthTriangles': 8, 'heightTriangles': 8},
        cellsJson: const <String, dynamic>{},
        completedPlates: const ['packed_plate_1'],
        assemblyStepIndex: 2,
        createdAt: now,
        updatedAt: now,
      );
      final map = insert.toJson();
      expect(map['name'], 'Typed Test Panel');
      expect(map.containsKey('rendered_panel_url'), isFalse);

      final row = KumikoProjectsRow({
        ...map,
        'rendered_panel_path': '11111111-1111-1111-1111-111111111111/panel_1.png',
        'rendered_panel_url': 'https://example.supabase.co/storage/v1/object/public/kmk-renders/panel_1.png',
      });
      expect(row.id, '11111111-1111-1111-1111-111111111111');
      expect(row.widthTriangles, 8);
      expect(row.renderedPanelUrl, contains('kmk-renders'));
    });

    test('KumikoPanelImageRenderer produces valid PNG bytes', () async {
      const cfg = PanelConfig(widthTriangles: 5, heightTriangles: 4);
      final grid = KumikoGrid.fromConfig(cfg);
      final cells = <String, TriangleCellDesign>{
        grid.cells.first.key: const TriangleCellDesign(
          patternId: 'asanoha',
          color: Color(0xFFD3B7A7),
        ),
      };
      final png = await KumikoPanelImageRenderer.renderPng(
        grid: grid,
        cells: cells,
        maxDimensionPx: 400,
      );
      expect(png.length, greaterThan(500));
      // Valid PNG magic header: 0x89 P N G
      expect(png.sublist(0, 4), equals([0x89, 0x50, 0x4E, 0x47]));
    });
  });
}
