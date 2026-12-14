import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluctio_android/chat/chat_controller.dart';
import 'package:fluctio_android/chat/models.dart';
import 'package:fluctio_android/l10n/app_localizations.dart';
import 'package:fluctio_android/pages/app_drawer.dart';
import 'package:fluctio_android/pages/app_shell.dart';
import 'package:fluctio_android/theme/app_theme.dart';
import 'package:fluctio_android/ui/shell_drawer.dart';

/// AppShell back ladder + app-hidden behavior:
/// - the notify-service flag must be hydrated BEFORE the ladder's first
///   read, or service mode mis-took the exit-toast branch (user report
///   2026-12-14);
/// - an open drawer must stow when the app hides, so reopening shows the
///   page instead of the menu.
class _OneAgent extends AgentsController {
  @override
  AgentsState build() => const AgentsState(
        agents: [AgentInfo(id: 'a1', name: 'Agent One')],
        selectedId: 'a1',
        loaded: true,
      );
}

class _FakeChatStore extends ChatStoreController {
  @override
  ChatStore build() => const ChatStore(activeKey: 'a1|s1', chats: {});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> notifyCalls;
  late List<String> toastCalls;

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'notify.foregroundService': true,
    });
    notifyCalls = [];
    toastCalls = [];
    final messenger =
        TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('fluctio/notify'),
      (call) async {
        notifyCalls.add(call.method);
        return null;
      },
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('fluctio/toast'),
      (call) async {
        toastCalls.add(call.method);
        return null;
      },
    );
  });

  Future<ProviderContainer> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        agentsProvider.overrideWith(_OneAgent.new),
        chatStoreProvider.overrideWith(_FakeChatStore.new),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const AppShell(path: '/', child: SizedBox.expand()),
      ),
    ));
    // Flush the async flag hydration kicked off by the shell's prime.
    await tester.pump();
    return ProviderScope.containerOf(
      tester.element(find.byType(AppShell)),
      listen: false,
    );
  }

  testWidgets(
      'back at an open drawer takes the service branch (primed flag), '
      'not the exit toast', (tester) async {
    final container = await pumpShell(tester);

    container.read(shellDrawerProvider.notifier).open();
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pump();

    expect(notifyCalls, contains('moveToBack'),
        reason: 'hydrated service mode must hide to background');
    expect(toastCalls, isEmpty,
        reason: 'the exit toast must not fire in service mode');
  });

  testWidgets('app hidden stows an open drawer without animation',
      (tester) async {
    final container = await pumpShell(tester);

    container.read(shellDrawerProvider.notifier).open();
    await tester.pumpAndSettle();
    expect(container.read(shellDrawerProvider), isTrue);
    expect(find.byType(AppDrawer).hitTestable(), findsOneWidget);

    // Real Android reaches hidden via inactive (Home, moveTaskToBack);
    // the listener's state machine rejects a resumed→hidden jump.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);

    // State-level stow truth: the controller snap (→ 0, offstage at the
    // next build) and the provider close run in the same sync block, so
    // a closed provider means the drawer is stowed and the reopen will
    // render the page. (The Offstage widget flag isn't assertable here:
    // the automated harness keeps framesEnabled=false outside pumps, so
    // a lifecycle-time mark can never flush through pump. The visual
    // path is covered by the on-device run.)
    expect(container.read(shellDrawerProvider), isFalse);
  });
}
