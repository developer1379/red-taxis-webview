import 'package:flutter_test/flutter_test.dart';

import 'package:customer_app/core/domain/place.dart';
import 'package:customer_app/core/domain/place_label.dart';

void main() {
  test('repeated street with Rd/Road spelling is shown once', () {
    const p = Place(
      description: '32 Ridgeway Rd, Gillingham',
      addressLine: '32 Ridgeway Road, Gillingham, 32 Ridgeway Road',
    );
    expect(placeLabel(p), '32 Ridgeway Rd, Gillingham');
  });

  test('distinct description and address line are both kept', () {
    const p = Place(
      description: 'The Town Hall',
      addressLine: 'Gillingham, England, SP8 4QT',
    );
    expect(placeLabel(p), 'The Town Hall, Gillingham, England, SP8 4QT');
  });

  test('empty address line returns the description only', () {
    const p = Place(description: 'Gillingham Station (Stop A), Gillingham');
    expect(placeLabel(p), 'Gillingham Station (Stop A), Gillingham');
  });

  test('description repeated inside the address line is not doubled', () {
    const p = Place(
      description: 'Gillingham',
      addressLine: 'Gillingham',
    );
    expect(placeLabel(p), 'Gillingham');
  });
}
