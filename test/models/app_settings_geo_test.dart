import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/models/app_settings.dart';

void main() {
  test('geo settings round trip and participate in equality', () {
    const defaults = AppSettings();
    final settings = defaults.copyWith(
      geoipUrl: 'https://example.com/geoip.dat',
      geositeUrl: 'https://example.org/geosite.dat',
      geoAutoUpdateHours: 72,
    );
    final restored = AppSettings.fromJsonString(settings.toJsonString());
    expect(restored, settings);
    expect(restored.hashCode, settings.hashCode);
    expect(settings, isNot(defaults));
    expect(restored.copyWith(geoipUrl: '').geoipUrl, '');
    expect(restored.copyWith(geositeUrl: '').geositeUrl, '');
    expect(restored.copyWith(geoAutoUpdateHours: 0).geoAutoUpdateHours, 0);
  });

  test('old JSON defaults to bundled files and no auto-update', () {
    final settings = AppSettings.fromJson({'localPort': 10808});
    expect(settings.localPort, 10808);
    expect(settings.geoipUrl, '');
    expect(settings.geositeUrl, '');
    expect(settings.geoAutoUpdateHours, 0);
  });
}
