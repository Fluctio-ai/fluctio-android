import 'package:flutter_test/flutter_test.dart';
import 'package:fluctio_android/settings/settings_repo.dart';

Map<String, dynamic> _provider(String name, List<String> models) => {
      'name': name,
      'models': [for (final m in models) {'id': m}],
    };

void main() {
  group('mergeScopedProviders', () {
    test('agent 层整行遮蔽同名 system 层（models 随之替换），其余 system 行保留', () {
      final merged = mergeScopedProviders(
        system: [
          _provider('openai', ['gpt-a']),
          _provider('deepseek', ['ds-1']),
        ],
        agent: [_provider('openai', ['gpt-b'])],
      );
      expect(merged, hasLength(2));
      final openai = merged.firstWhere((p) => p['name'] == 'openai');
      expect(
        (openai['models'] as List).map((m) => m['id']),
        ['gpt-b'],
      );
      final deepseek = merged.firstWhere((p) => p['name'] == 'deepseek');
      expect(
        (deepseek['models'] as List).map((m) => m['id']),
        ['ds-1'],
      );
    });

    test('无 name 行被丢弃', () {
      final merged = mergeScopedProviders(
        system: [_provider('p', ['x']), {'scope': 'system', 'models': <Map>[]}],
        agent: const [],
      );
      expect(merged, hasLength(1));
      expect(merged.single['name'], 'p');
    });

    test('空输入', () {
      expect(mergeScopedProviders(system: const [], agent: const []), isEmpty);
    });
  });
}
