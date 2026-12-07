import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/app_logger.dart';
import '../utils/geo_asset_index.dart';
import '../utils/local_vpn_proxy.dart';
import 'geo_asset_service.dart';
import 'geo_custom_service.dart';
import 'release_signature.dart';
import 'update_service.dart';

class GeoBaseDownloader {
  GeoBaseDownloader._();

  static const _owner = 'Lemonochka';
  static const _repo = 'keqdroid';

  static const assetName = 'geoip.dat';

  static bool isFullBase(GeoAssetIndex index) => index.hasFullGeoip;

  static bool get isSupported => Platform.isAndroid;

  @visibleForTesting
  static Dio buildDio({bool viaLocalProxy = false, int httpPort = 2081}) {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 60),
        headers: {'User-Agent': '$_repo-updater'},
      ),
    );
    configureDioForActiveVpn(
      dio,
      useLocalProxy: viaLocalProxy,
      httpPort: httpPort,
    );
    return dio;
  }

  static Future<void> install({
    void Function(double progress)? onProgress,
    Dio? client,
    bool viaLocalProxy = false,
    int httpPort = 2081,
  }) async {
    final ownsDio = client == null;
    final dio =
        client ?? buildDio(viaLocalProxy: viaLocalProxy, httpPort: httpPort);
    try {
      final (url, sumsUrl, signatureUrl) = await _resolveUrls(dio);

      try {
        await GeoCustomService.instance.installOfficialGeoip((temp) async {
          await dio.download(
            url,
            temp.path,
            onReceiveProgress: (received, total) {
              if (total > 0) onProgress?.call(received / total);
            },
          );

          final expected = await _expectedSha256(dio, sumsUrl, signatureUrl);
          final actual = (await sha256.bind(temp.openRead()).first).toString();
          if (expected.toLowerCase() != actual.toLowerCase()) {
            throw GeoBaseDownloadException(
              'checksum mismatch: expected $expected, got $actual',
            );
          }
        });
        GeoAssetService.invalidate();
        AppLogger.instance.info('Full geoip base installed from $url');
      } catch (e) {
        if (e is GeoBaseDownloadException) rethrow;
        throw GeoBaseDownloadException('$e');
      }
    } finally {
      if (ownsDio) dio.close(force: true);
    }
  }

  static Future<(String, String, String)> _resolveUrls(Dio dio) async {
    final Response<dynamic> res;
    try {
      res = await dio.get<dynamic>(
        'https://api.github.com/repos/$_owner/$_repo/releases/latest',
        options: Options(headers: {'Accept': 'application/vnd.github+json'}),
      );
    } catch (e) {
      throw GeoBaseDownloadException('release lookup failed: $e');
    }

    final assets = (res.data is Map ? res.data['assets'] : null);
    if (assets is! List) {
      throw const GeoBaseDownloadException('release has no assets');
    }

    final urls = urlsFromAssets(assets);
    if (urls == null) {
      throw const GeoBaseDownloadException(
        'the latest release does not carry geoip.dat with a signed checksum',
      );
    }
    return urls;
  }

  @visibleForTesting
  static (String, String, String)? urlsFromAssets(List<dynamic> assets) {
    String? urlOf(Object? asset) {
      if (asset is! Map) return null;
      final url = asset['browser_download_url'];
      return url is String && url.isNotEmpty ? url : null;
    }

    String? baseUrl;
    for (final a in assets) {
      if (a is Map && a['name'] == assetName) baseUrl = urlOf(a);
    }
    final sumsUrl = urlOf(ReleaseSignature.sumsAsset(assets));
    final signatureUrl = urlOf(ReleaseSignature.signatureAsset(assets));
    if (baseUrl == null || sumsUrl == null || signatureUrl == null) {
      return null;
    }
    return (baseUrl, sumsUrl, signatureUrl);
  }

  static Future<String> _expectedSha256(
    Dio dio,
    String sumsUrl,
    String signatureUrl,
  ) async {
    final manifest = await ReleaseSignature.fetchVerifiedSums(
      dio,
      sumsUrl: sumsUrl,
      signatureUrl: signatureUrl,
    );
    final hash = UpdateService.extractSha256(manifest, assetName);
    if (hash == null) {
      throw const GeoBaseDownloadException('checksum file is unreadable');
    }
    return hash;
  }
}

class GeoBaseDownloadException implements Exception {
  const GeoBaseDownloadException(this.message);
  final String message;

  @override
  String toString() => message;
}
