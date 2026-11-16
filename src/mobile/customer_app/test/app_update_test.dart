import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/core/update/app_update_service.dart';

void main() {
  parseLookupResultTests();

  test('isNewerVersion compares dotted versions numerically', () {
    expect(isNewerVersion('1.0.2', '1.0.1'), isTrue);
    expect(isNewerVersion('1.1.0', '1.0.9'), isTrue);
    expect(isNewerVersion('2.0', '1.9.9'), isTrue);
    expect(isNewerVersion('1.0.10', '1.0.9'), isTrue);
    expect(isNewerVersion('1.0.1', '1.0.1'), isFalse);
    expect(isNewerVersion('1.0.0', '1.0.1'), isFalse);
    expect(isNewerVersion('1.0.1+5', '1.0.1'), isFalse);
  });
}

void parseLookupResultTests() {
  group('parseLookupResult', () {
    test('raw text reply (what Apple sends as text/javascript)', () {
      final r = parseLookupResult(
        '\n\n{\n "resultCount":1,\n "results": [{"version":"1.0.3",'
        '"trackViewUrl":"https://apps.apple.com/gb/app/x/id1"}]\n}\n',
      );
      expect(r?['version'], '1.0.3');
      expect(r?['trackViewUrl'], 'https://apps.apple.com/gb/app/x/id1');
    });

    test('already-decoded map also works', () {
      final r = parseLookupResult({
        'results': [
          {'version': '2.0.0'},
        ],
      });
      expect(r?['version'], '2.0.0');
    });

    test('app not live (no results), junk and null return null', () {
      expect(parseLookupResult('{"resultCount":0,"results":[]}'), isNull);
      expect(parseLookupResult('not json'), isNull);
      expect(parseLookupResult('[1,2]'), isNull);
      expect(parseLookupResult('{"results":["x"]}'), isNull);
      expect(parseLookupResult(null), isNull);
      expect(parseLookupResult(42), isNull);
    });
  });
}
