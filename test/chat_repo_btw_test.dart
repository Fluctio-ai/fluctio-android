import 'package:flutter_test/flutter_test.dart';

import 'package:fluctio_android/chat/chat_repo.dart';

/// Flat-frame parsing for the /btw side-question stream (contract §4
/// POST /api/chat/btw — delta/error/done, no seq, no data envelope).
void main() {
  group('parseBtwFrame', () {
    test('delta carries the increment', () {
      final f = parseBtwFrame('{"type":"delta","delta":"Hel"}');
      expect(f, isA<BtwDelta>().having((f) => f.delta, 'delta', 'Hel'));
    });

    test('error carries the server message', () {
      final f = parseBtwFrame('{"type":"error","error":"session not found"}');
      expect(f,
          isA<BtwError>().having((f) => f.error, 'error', 'session not found'));
    });

    test('done carries the full answer', () {
      final f = parseBtwFrame('{"type":"done","answer":"full text"}');
      expect(f, isA<BtwDone>().having((f) => f.answer, 'answer', 'full text'));
    });

    test('an empty delta is skipped', () {
      expect(parseBtwFrame('{"type":"delta","delta":""}'), isNull);
    });

    test('missing fields degrade to empty strings, not crashes', () {
      expect(parseBtwFrame('{"type":"error"}'),
          isA<BtwError>().having((f) => f.error, 'error', ''));
      expect(parseBtwFrame('{"type":"done"}'),
          isA<BtwDone>().having((f) => f.answer, 'answer', ''));
    });

    test('malformed JSON, non-objects and unknown types are skipped', () {
      expect(parseBtwFrame('not json'), isNull);
      expect(parseBtwFrame('[]'), isNull);
      expect(parseBtwFrame('{"type":"ping"}'), isNull);
      expect(parseBtwFrame('{"seq":1,"type":"content","data":{}}'), isNull,
          reason: 'main-stream shapes never leak into the btw stream');
    });
  });
}
