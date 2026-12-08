import 'dart:io';

// env: в xray читает os.LookupEnv, а CLASH_* и SAFE_PATHS меняют флаги mihomo
Map<String, String> buildCleanCoreEnvironment({
  required String tempOrHomeDir,
  Map<String, String> extra = const {},
  bool? isWindows,
  Map<String, String>? hostEnvironment,
  bool Function(String path)? fileExists,
  bool Function(String path)? directoryExists,
}) {
  final env = hostEnvironment ?? Platform.environment;
  if (isWindows ?? Platform.isWindows) {
    final sysRoot =
        _nonEmpty(env['SystemRoot']) ??
        _nonEmpty(env['WINDIR']) ??
        _nonEmpty(env['windir']) ??
        r'C:\Windows';
    final sysDrive = _nonEmpty(env['SystemDrive']) ?? 'C:';
    return <String, String>{
      'SystemRoot': sysRoot,
      'windir': sysRoot,
      'SystemDrive': sysDrive,
      'PATH': '$sysRoot\\System32;$sysRoot',
      'TEMP': tempOrHomeDir,
      'TMP': tempOrHomeDir,
      'USERPROFILE': tempOrHomeDir,
      ...extra,
    };
  }

  final checkFile = fileExists ?? (path) => File(path).existsSync();
  final checkDir = directoryExists ?? (path) => Directory(path).existsSync();
  final certFile = _nonEmpty(env['SSL_CERT_FILE']);
  final rawCertDir = _nonEmpty(env['SSL_CERT_DIR']);
  String? certDir;
  if (rawCertDir != null) {
    final validDirs = [
      for (final part in rawCertDir.split(':'))
        if (part.trim().isNotEmpty && checkDir(part.trim())) part.trim(),
    ];
    if (validDirs.isNotEmpty) {
      certDir = validDirs.join(':');
    }
  }

  return <String, String>{
    'PATH': '/usr/sbin:/usr/bin:/sbin:/bin',
    'HOME': tempOrHomeDir,
    'TMPDIR': tempOrHomeDir,
    if (certFile != null && checkFile(certFile)) 'SSL_CERT_FILE': certFile,
    'SSL_CERT_DIR': ?certDir,
    ...extra,
  };
}

String? _nonEmpty(String? value) {
  final trimmed = value?.trim();
  return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
}
