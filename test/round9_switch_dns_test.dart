import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/utils/doh_lookup.dart';

void main() {
  test('no direct DoH or implicit OS lookup when the local proxy port is missing', () async {
    final old = DohLookup.debugDohQuery;
    addTearDown(() {
      DohLookup.debugDohQuery = old;
      DohLookup.resetCooldownForTesting();
    });
    DohLookup.resetCooldownForTesting();
    var dohCalls = 0;
    DohLookup.debugDohQuery = (_) async {
      dohCalls++;
      return null;
    };
    var calls = 0;
    Future<List<InternetAddress>> lookup(String _) async {
      calls++;
      return [InternetAddress('1.1.1.1')];
    }

    expect(
      await DohLookup.resolveServerAddress(
        'candidate.invalid',
        allowDirectFallback: false,
        systemLookup: lookup,
      ),
      isNull,
    );
    expect(dohCalls, 0);
    expect(calls, 0);
    expect(
      await DohLookup.resolveServerAddress(
        'candidate.invalid',
        systemLookup: lookup,
      ),
      '1.1.1.1',
    );
    expect(dohCalls, 1);
    expect(calls, 1);
  });
}
