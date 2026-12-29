import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/update/update_proxy_dialog.dart';
import 'package:fluctio_android/update/update_service.dart';

class _FakeReleaseAdapter implements HttpClientAdapter {
  _FakeReleaseAdapter({required this.failPrefixes, required this.version});

  /// Requests whose URL starts with one of these fail immediately.
  final List<String> failPrefixes;
  final String version;
  final requested = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    final url = options.uri.toString();
    requested.add(url);
    for (final prefix in failPrefixes) {
      if (url.startsWith(prefix)) {
        throw DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          error: 'blocked in test',
        );
      }
    }
    final body = jsonEncode({
      'tag_name': 'v$version',
      'body': 'release notes',
      'assets': [
        {'name': 'fluctio.apk', 'browser_download_url': 'https://github.com/Fluctio-ai/fluctio-android/releases/download/v$version/fluctio.apk'},
      ],
    });
    return ResponseBody.fromBytes(utf8.encode(body), 200, headers: {
      Headers.contentTypeHeader: ['application/json'],
    });
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  const apkPath =
      'https://github.com/Fluctio-ai/fluctio-android/releases/download/v9.9.9/fluctio.apk';

  group('normalizeProxyPrefix', () {
    test('accepts bare host, scheme without slash, and template form', () {
      expect(normalizeProxyPrefix('gh-proxy.com'), 'https://gh-proxy.com/');
      expect(normalizeProxyPrefix(' https://gh-proxy.com '), 'https://gh-proxy.com/');
      expect(normalizeProxyPrefix('https://gh-proxy.com/https://'),
          'https://gh-proxy.com/');
      expect(normalizeProxyPrefix('http://127.0.0.1:8080/proxy'),
          'http://127.0.0.1:8080/proxy/');
    });

    test('rejects blank, malformed, credentialed or query-bearing input', () {
      expect(normalizeProxyPrefix(null), isNull);
      expect(normalizeProxyPrefix('   '), isNull);
      expect(normalizeProxyPrefix('ftp://gh-proxy.com'), isNull);
      expect(normalizeProxyPrefix('https://user:pw@gh-proxy.com'), isNull);
      expect(normalizeProxyPrefix('https://gh-proxy.com/?a=1'), isNull);
      expect(normalizeProxyPrefix('https://gh-proxy.com/#x'), isNull);
    });
  });

  test('applyUpdateProxy prefixes full URL unless proxy is null', () {
    expect(applyUpdateProxy(apkPath, null), apkPath);
    expect(applyUpdateProxy(apkPath, 'https://gh-proxy.com/'),
        'https://gh-proxy.com/$apkPath');
    expect(applyUpdateProxy(apkPath, 'gh-proxy.com'),
        'https://gh-proxy.com/$apkPath');
  });

  group('UpdateService.check', () {
    test('explicit preset rewrites both API and APK URLs', () async {
      final adapter = _FakeReleaseAdapter(failPrefixes: const [], version: '9.9.9');
      final service = UpdateService(
        const UpdateProxySetting('ghfast', null),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final info = await service.check(currentVersion: '1.0.0');
      expect(info, isNotNull);
      expect(info!.tag, 'v9.9.9');
      expect(info.proxyLabel, 'ghfast.top');
      expect(info.apkUrl, 'https://ghfast.top/$apkPath');
      expect(adapter.requested.first,
          'https://ghfast.top/${UpdateService.checkUrl}');
    });

    test('direct mode leaves both URLs untouched', () async {
      final adapter = _FakeReleaseAdapter(failPrefixes: const [], version: '9.9.9');
      final service = UpdateService(
        const UpdateProxySetting(updateProxyDirect, null),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final info = await service.check(currentVersion: '1.0.0');
      expect(info!.apkUrl, apkPath);
      expect(info.proxyLabel, isNull);
      expect(adapter.requested, [UpdateService.checkUrl]);
    });

    test('auto mode fails over to the next working preset', () async {
      final adapter = _FakeReleaseAdapter(
        failPrefixes: const ['https://gh-proxy.com/'],
        version: '9.9.9',
      );
      final service = UpdateService(
        const UpdateProxySetting(updateProxyAuto, null),
        dio: Dio()..httpClientAdapter = adapter,
      );

      final info = await service.check(currentVersion: '1.0.0');
      expect(info!.proxyLabel, 'gh-proxy.org');
      expect(info.apkUrl, 'https://gh-proxy.org/$apkPath');
      expect(adapter.requested, [
        'https://gh-proxy.com/${UpdateService.checkUrl}',
        'https://gh-proxy.org/${UpdateService.checkUrl}',
      ]);

      // Working line is remembered for the next check.
      adapter.requested.clear();
      final again = await service.check(currentVersion: '1.0.0');
      expect(again!.proxyLabel, 'gh-proxy.org');
      expect(adapter.requested,
          ['https://gh-proxy.org/${UpdateService.checkUrl}']);
    });

    test('no newer version returns null', () async {
      final adapter = _FakeReleaseAdapter(failPrefixes: const [], version: '1.0.0');
      final service = UpdateService(
        const UpdateProxySetting('ghfast', null),
        dio: Dio()..httpClientAdapter = adapter,
      );
      expect(await service.check(currentVersion: '1.0.0'), isNull);
    });
  });

  testWidgets('proxy dialog lists presets and persists custom prefix',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Consumer(
            builder: (context, ref, _) => TextButton(
              onPressed: () => showUpdateProxyDialog(context, ref),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('ghfast.top'), findsOneWidget);
    expect(find.text('gh-proxy.com'), findsOneWidget);
    expect(find.text('ghproxy.net'), findsOneWidget);

    await tester.scrollUntilVisible(find.text('Custom proxy'), 100,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Custom proxy'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'proxy.example.com');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    final setting = container.read(updateProxyProvider);
    expect(setting.id, updateProxyCustom);
    expect(setting.customPrefix, 'https://proxy.example.com/');
  });
}
