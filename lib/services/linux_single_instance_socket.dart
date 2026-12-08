import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

class LinuxSingleInstanceSecurityException implements Exception {
  final String message;
  const LinuxSingleInstanceSecurityException(this.message);

  @override
  String toString() => 'LinuxSingleInstanceSecurityException: $message';
}

typedef LinuxStatxInfo = ({int mode, int uid});

abstract interface class LinuxSocketPosixOps {
  int getuid();
  int mkdir(String path, int mode);
  int chmod(String path, int mode);
  int unlink(String path);
  LinuxStatxInfo? lstatx(String path);
}

class LinuxSingleInstanceSocket {
  LinuxSingleInstanceSocket._();

  // Linux include/uapi/linux/stat.h и asm-generic/errno.h
  static const int atFdcwd = -100;
  static const int atSymlinkNofollow = 0x100;
  static const int statxType = 0x0001;
  static const int statxMode = 0x0002;
  static const int statxUid = 0x0008;
  static const int statxRequiredMask = statxType | statxMode | statxUid;

  static const int sIfmt = 0xF000;
  static const int sIfdir = 0x4000;
  static const int sIflnk = 0xA000;
  static const int sIfsock = 0xC000;

  static const int dirMode0700 = 0x1C0;
  static const int sockMode0600 = 0x180;

  static const int enoent = 2;
  static const int eexist = 17;
  static const int eaddrinuse = 98;
  static const int econnrefused = 111;

  // sockaddr_un.sun_path на Linux вмещает 108 байт вместе с завершающим '\0'
  static const int maxSunPathBytes = 104;

  static LinuxSocketPosixOps? _defaultPosix;

  static LinuxSocketPosixOps get defaultPosix =>
      _defaultPosix ??= _FfiLinuxSocketPosixOps();

  static String resolveSecureSocketPath({
    LinuxSocketPosixOps? posix,
    Map<String, String>? environment,
    String tmpRoot = '/tmp',
  }) {
    final ops = posix ?? defaultPosix;
    final env = environment ?? Platform.environment;
    final myUid = ops.getuid();

    final rawXdg = (env['XDG_RUNTIME_DIR'] ?? '').trim();
    if (rawXdg.isNotEmpty) {
      final xdg = _trimTrailingSlashes(rawXdg);
      final candidateSock = '$xdg/keqdroid/instance.sock';
      if (xdg.startsWith('/') &&
          !xdg.contains('\u0000') &&
          utf8.encode(candidateSock).length <= maxSunPathBytes) {
        final xdgStat = ops.lstatx(xdg);
        if (xdgStat != null &&
            (xdgStat.mode & sIfmt) == sIfdir &&
            xdgStat.uid == myUid &&
            (xdgStat.mode & 0x3F) == 0) {
          try {
            _ensurePrivateDir('$xdg/keqdroid', myUid, ops);
            return candidateSock;
          } on LinuxSingleInstanceSecurityException {
            // если подкаталог в XDG_RUNTIME_DIR скомпрометирован, откатываемся в /tmp
          }
        }
      }
    }

    final cleanTmp = _trimTrailingSlashes(tmpRoot);
    if (!cleanTmp.startsWith('/') || cleanTmp.contains('\u0000')) {
      throw LinuxSingleInstanceSecurityException(
        'Invalid temporary root directory: $tmpRoot',
      );
    }
    final fallbackDir = '$cleanTmp/keqdroid-$myUid';
    final fallbackSock = '$fallbackDir/instance.sock';
    if (utf8.encode(fallbackSock).length > maxSunPathBytes) {
      throw LinuxSingleInstanceSecurityException(
        'Socket path exceeds sun_path limit: $fallbackSock',
      );
    }
    _ensurePrivateDir(fallbackDir, myUid, ops);
    return fallbackSock;
  }

  static void _ensurePrivateDir(
    String dirPath,
    int myUid,
    LinuxSocketPosixOps ops,
  ) {
    final mkErr = ops.mkdir(dirPath, dirMode0700);
    if (mkErr != 0 && mkErr != eexist) {
      throw LinuxSingleInstanceSecurityException(
        'mkdir failed (errno=$mkErr) for $dirPath',
      );
    }
    final st = ops.lstatx(dirPath);
    if (st == null) {
      throw LinuxSingleInstanceSecurityException('statx failed for $dirPath');
    }
    if ((st.mode & sIfmt) != sIfdir) {
      throw LinuxSingleInstanceSecurityException(
        'Refusing non-directory socket container (mode=0x${st.mode.toRadixString(16)}): $dirPath',
      );
    }
    if (st.uid != myUid) {
      throw LinuxSingleInstanceSecurityException(
        'Socket directory $dirPath is owned by uid ${st.uid}, expected $myUid',
      );
    }
    if ((st.mode & 0x1FF) != dirMode0700) {
      final chErr = ops.chmod(dirPath, dirMode0700);
      final after = ops.lstatx(dirPath);
      if (chErr != 0 ||
          after == null ||
          (after.mode & sIfmt) != sIfdir ||
          after.uid != myUid ||
          (after.mode & 0x1FF) != dirMode0700) {
        throw LinuxSingleInstanceSecurityException(
          'Failed to enforce 0700 permissions on $dirPath',
        );
      }
    }
  }

  static Future<({bool isPrimary, ServerSocket? server, String? socketPath})>
  acquireOrNotifyPrimary({
    required String? launchLink,
    required bool startedInTray,
    required String peerMessage,
    required void Function(Socket peer) onPeer,
    @visibleForTesting LinuxSocketPosixOps? posix,
    @visibleForTesting Map<String, String>? environment,
    @visibleForTesting String tmpRoot = '/tmp',
    @visibleForTesting
    Future<ServerSocket> Function(InternetAddress address)? bindServer,
    @visibleForTesting
    Future<Socket> Function(InternetAddress address, Duration timeout)?
    connectPeer,
  }) async {
    final ops = posix ?? defaultPosix;
    final myUid = ops.getuid();
    final sockPath = resolveSecureSocketPath(
      posix: ops,
      environment: environment,
      tmpRoot: tmpRoot,
    );
    final address = InternetAddress(sockPath, type: InternetAddressType.unix);
    final doBind = bindServer ?? ((addr) => ServerSocket.bind(addr, 0));
    final doConnect =
        connectPeer ?? ((addr, timeout) => Socket.connect(addr, 0, timeout: timeout));

    Future<({bool isPrimary, ServerSocket? server, String? socketPath})>
    finishBind(ServerSocket server) async {
      final st = ops.lstatx(sockPath);
      if (st != null) {
        if ((st.mode & sIfmt) != sIfsock || st.uid != myUid) {
          await server.close();
          throw LinuxSingleInstanceSecurityException(
            'Bound path is not a socket owned by uid $myUid: $sockPath',
          );
        }
        ops.chmod(sockPath, sockMode0600);
      }
      server.listen(onPeer);
      return (isPrimary: true, server: server, socketPath: sockPath);
    }

    // Dart ServerSocket.bind для unix-сокета внутри SDK раскрывает симлинк через Link.targetSync()
    void rejectSymlinkTarget() {
      final pre = ops.lstatx(sockPath);
      if (pre != null && (pre.mode & sIfmt) == sIflnk) {
        throw LinuxSingleInstanceSecurityException(
          'Refusing symlink at socket path: $sockPath',
        );
      }
    }

    try {
      rejectSymlinkTarget();
      final server = await doBind(address);
      return await finishBind(server);
    } on SocketException catch (e) {
      final inProcessInUse =
          e.osError?.message.contains('shared flag to bind()') ?? false;
      if (e.osError?.errorCode != eaddrinuse && !inProcessInUse) rethrow;
    }

    try {
      final peer = await doConnect(address, const Duration(seconds: 2));
      try {
        if (launchLink != null || !startedInTray) {
          peer.add(utf8.encode(peerMessage));
          await peer.flush();
        }
        await peer.close();
        await peer
            .drain<void>()
            .timeout(const Duration(milliseconds: 250), onTimeout: () {});
      } catch (_) {
      } finally {
        peer.destroy();
      }
      return (isPrimary: false, server: null, socketPath: null);
    } on SocketException catch (ce) {
      final code = ce.osError?.errorCode;
      if (code != econnrefused && code != enoent) {
        return (isPrimary: false, server: null, socketPath: null);
      }
      if (code == econnrefused) {
        final st = ops.lstatx(sockPath);
        if (st == null || (st.mode & sIfmt) != sIfsock || st.uid != myUid) {
          throw LinuxSingleInstanceSecurityException(
            'Refusing to unlink non-socket or foreign path: $sockPath',
          );
        }
        final uErr = ops.unlink(sockPath);
        if (uErr != 0 && uErr != enoent) {
          throw LinuxSingleInstanceSecurityException(
            'Failed to unlink stale socket (errno=$uErr): $sockPath',
          );
        }
      }
    }

    rejectSymlinkTarget();
    final retryServer = await doBind(address);
    return finishBind(retryServer);
  }

  static void cleanupSocketFile(
    String? socketPath, {
    @visibleForTesting LinuxSocketPosixOps? posix,
  }) {
    if (socketPath == null || socketPath.isEmpty) return;
    try {
      final ops = posix ?? defaultPosix;
      final myUid = ops.getuid();
      final st = ops.lstatx(socketPath);
      if (st != null &&
          (st.mode & sIfmt) == sIfsock &&
          st.uid == myUid) {
        ops.unlink(socketPath);
      }
    } catch (_) {}
  }

  static String _trimTrailingSlashes(String path) {
    var out = path;
    while (out.length > 1 && out.endsWith('/')) {
      out = out.substring(0, out.length - 1);
    }
    return out;
  }
}

typedef _GetUidNative = Uint32 Function();
typedef _GetUidDart = int Function();

typedef _MkdirNative = Int32 Function(Pointer<Utf8> path, Uint32 mode);
typedef _MkdirDart = int Function(Pointer<Utf8> path, int mode);

typedef _ChmodNative = Int32 Function(Pointer<Utf8> path, Uint32 mode);
typedef _ChmodDart = int Function(Pointer<Utf8> path, int mode);

typedef _UnlinkNative = Int32 Function(Pointer<Utf8> path);
typedef _UnlinkDart = int Function(Pointer<Utf8> path);

typedef _StatxNative =
    Int32 Function(
      Int32 dirfd,
      Pointer<Utf8> pathname,
      Int32 flags,
      Uint32 mask,
      Pointer<Uint8> statxbuf,
    );
typedef _StatxDart =
    int Function(
      int dirfd,
      Pointer<Utf8> pathname,
      int flags,
      int mask,
      Pointer<Uint8> statxbuf,
    );

typedef _ErrnoLocationNative = Pointer<Int32> Function();
typedef _ErrnoLocationDart = Pointer<Int32> Function();

class _FfiLinuxSocketPosixOps implements LinuxSocketPosixOps {
  _FfiLinuxSocketPosixOps() {
    DynamicLibrary lib;
    try {
      lib = DynamicLibrary.open('libc.so.6');
    } catch (_) {
      lib = DynamicLibrary.process();
    }
    _getuid = lib.lookupFunction<_GetUidNative, _GetUidDart>('getuid');
    _mkdir = lib.lookupFunction<_MkdirNative, _MkdirDart>('mkdir');
    _chmod = lib.lookupFunction<_ChmodNative, _ChmodDart>('chmod');
    _unlink = lib.lookupFunction<_UnlinkNative, _UnlinkDart>('unlink');
    _statx = lib.lookupFunction<_StatxNative, _StatxDart>('statx');
    _errnoLocation = lib
        .lookupFunction<_ErrnoLocationNative, _ErrnoLocationDart>(
          '__errno_location',
        );
  }

  late final _GetUidDart _getuid;
  late final _MkdirDart _mkdir;
  late final _ChmodDart _chmod;
  late final _UnlinkDart _unlink;
  late final _StatxDart _statx;
  late final _ErrnoLocationDart _errnoLocation;

  int get _errno => _errnoLocation().value;

  @override
  int getuid() => _getuid();

  @override
  int mkdir(String path, int mode) {
    final cPath = path.toNativeUtf8();
    try {
      final rc = _mkdir(cPath, mode);
      return rc == 0 ? 0 : (_errno != 0 ? _errno : -1);
    } finally {
      malloc.free(cPath);
    }
  }

  @override
  int chmod(String path, int mode) {
    final cPath = path.toNativeUtf8();
    try {
      final rc = _chmod(cPath, mode);
      return rc == 0 ? 0 : (_errno != 0 ? _errno : -1);
    } finally {
      malloc.free(cPath);
    }
  }

  @override
  int unlink(String path) {
    final cPath = path.toNativeUtf8();
    try {
      final rc = _unlink(cPath);
      return rc == 0 ? 0 : (_errno != 0 ? _errno : -1);
    } finally {
      malloc.free(cPath);
    }
  }

  @override
  LinuxStatxInfo? lstatx(String path) {
    final cPath = path.toNativeUtf8();
    final buf = calloc<Uint8>(256);
    try {
      final rc = _statx(
        LinuxSingleInstanceSocket.atFdcwd,
        cPath,
        LinuxSingleInstanceSocket.atSymlinkNofollow,
        LinuxSingleInstanceSocket.statxRequiredMask,
        buf,
      );
      if (rc != 0) return null;
      final bd = ByteData.sublistView(buf.asTypedList(256));
      final mask = bd.getUint32(0, Endian.host);
      if ((mask & LinuxSingleInstanceSocket.statxRequiredMask) !=
          LinuxSingleInstanceSocket.statxRequiredMask) {
        return null;
      }
      final uid = bd.getUint32(20, Endian.host);
      final mode = bd.getUint16(28, Endian.host);
      return (mode: mode, uid: uid);
    } finally {
      calloc.free(buf);
      malloc.free(cPath);
    }
  }
}
