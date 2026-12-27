import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keqdroid/services/linux_background_service.dart';
import 'package:keqdroid/services/linux_single_instance_socket.dart';

class _FakePosix implements LinuxSocketPosixOps {
  _FakePosix({this.uid = 1000});

  final int uid;
  final Map<String, LinuxStatxInfo> fs = {};
  final List<String> chmodCalls = [];
  final List<String> unlinkCalls = [];

  void putDir(String path, {int perms = 0x1C0, int? owner}) {
    fs[path] = (
      mode: LinuxSingleInstanceSocket.sIfdir | perms,
      uid: owner ?? uid,
    );
  }

  void putSymlink(String path, {int? owner}) {
    fs[path] = (
      mode: LinuxSingleInstanceSocket.sIflnk | 0x1FF,
      uid: owner ?? uid,
    );
  }

  void putSocket(String path, {int perms = 0x180, int? owner}) {
    fs[path] = (
      mode: LinuxSingleInstanceSocket.sIfsock | perms,
      uid: owner ?? uid,
    );
  }

  void putRegularFile(String path, {int perms = 0x180, int? owner}) {
    fs[path] = (mode: 0x8000 | perms, uid: owner ?? uid);
  }

  @override
  int getuid() => uid;

  @override
  int mkdir(String path, int mode) {
    if (fs.containsKey(path)) return LinuxSingleInstanceSocket.eexist;
    fs[path] = (
      mode: LinuxSingleInstanceSocket.sIfdir | (mode & 0x1FF),
      uid: uid,
    );
    return 0;
  }

  @override
  int chmod(String path, int mode) {
    chmodCalls.add(path);
    final cur = fs[path];
    if (cur == null) return LinuxSingleInstanceSocket.enoent;
    fs[path] = (
      mode: (cur.mode & LinuxSingleInstanceSocket.sIfmt) | (mode & 0x1FF),
      uid: cur.uid,
    );
    return 0;
  }

  @override
  int unlink(String path) {
    unlinkCalls.add(path);
    if (!fs.containsKey(path)) return LinuxSingleInstanceSocket.enoent;
    fs.remove(path);
    return 0;
  }

  @override
  LinuxStatxInfo? lstatx(String path) => fs[path];
}

void main() {
  group('LinuxSingleInstanceSocket.resolveSecureSocketPath', () {
    test(
      'uses private XDG_RUNTIME_DIR (0700, same uid) and creates 0700 subdir',
      () {
        final posix = _FakePosix(uid: 1000)..putDir('/run/user/1000');
        final path = LinuxSingleInstanceSocket.resolveSecureSocketPath(
          posix: posix,
          environment: {'XDG_RUNTIME_DIR': '/run/user/1000'},
        );
        expect(path, '/run/user/1000/keqdroid/instance.sock');
        final sub = posix.lstatx('/run/user/1000/keqdroid');
        expect(sub, isNotNull);
        expect(
          sub!.mode & LinuxSingleInstanceSocket.sIfmt,
          LinuxSingleInstanceSocket.sIfdir,
        );
        expect(sub.mode & 0x1FF, 0x1C0);
      },
    );

    test(
      'falls back to /tmp/keqdroid-<uid>/instance.sock when XDG_RUNTIME_DIR is missing, relative, 0777, foreign, or symlink',
      () {
        for (final env in <Map<String, String>>[
          const {},
          const {'XDG_RUNTIME_DIR': 'relative/runtime'},
          const {'XDG_RUNTIME_DIR': '/run/shared'},
          const {'XDG_RUNTIME_DIR': '/run/foreign'},
          const {'XDG_RUNTIME_DIR': '/run/symlink'},
        ]) {
          final posix = _FakePosix(uid: 1000)
            ..putDir('/tmp', perms: 0x1FF)
            ..putDir('/run/shared', perms: 0x1FF)
            ..putDir('/run/foreign', perms: 0x1C0, owner: 0)
            ..putSymlink('/run/symlink');
          final path = LinuxSingleInstanceSocket.resolveSecureSocketPath(
            posix: posix,
            environment: env,
          );
          expect(path, '/tmp/keqdroid-1000/instance.sock');
          final dir = posix.lstatx('/tmp/keqdroid-1000');
          expect(dir, isNotNull);
          expect(dir!.mode & 0x1FF, 0x1C0);
        }
      },
    );

    test(
      'rejects symlink or foreign directory at /tmp/keqdroid-<uid> without calling chmod',
      () {
        final symlinkPosix = _FakePosix(uid: 1000)
          ..putSymlink('/tmp/keqdroid-1000');
        expect(
          () => LinuxSingleInstanceSocket.resolveSecureSocketPath(
            posix: symlinkPosix,
            environment: const {},
          ),
          throwsA(isA<LinuxSingleInstanceSecurityException>()),
        );
        expect(symlinkPosix.chmodCalls, isEmpty);

        final foreignPosix = _FakePosix(uid: 1000)
          ..putDir('/tmp/keqdroid-1000', perms: 0x1FF, owner: 2000);
        expect(
          () => LinuxSingleInstanceSocket.resolveSecureSocketPath(
            posix: foreignPosix,
            environment: const {},
          ),
          throwsA(isA<LinuxSingleInstanceSecurityException>()),
        );
        expect(foreignPosix.chmodCalls, isEmpty);
      },
    );
  });

  group('LinuxSingleInstanceSocket.acquireOrNotifyPrimary', () {
    test(
      'live primary receives deep link from secondary instance over socket',
      () async {
        final posix = _FakePosix(uid: 1000)..putDir('/run/user/1000');
        ServerSocket? tcpBacking;
        addTearDown(() async => await tcpBacking?.close());

        final received = Completer<String>();
        final primary = await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
          launchLink: null,
          startedInTray: false,
          peerMessage: 'show',
          posix: posix,
          environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
          bindServer: (addr) async {
            tcpBacking = await ServerSocket.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            posix.putSocket(addr.address, perms: 0x1ED);
            return tcpBacking!;
          },
          onPeer: (socket) {
            final buf = <int>[];
            socket.listen(
              buf.addAll,
              onDone: () {
                socket.destroy();
                if (!received.isCompleted) {
                  received.complete(utf8.decode(buf));
                }
              },
            );
          },
        );

        expect(primary.isPrimary, isTrue);
        expect(primary.socketPath, '/run/user/1000/keqdroid/instance.sock');
        expect(
          posix.lstatx(primary.socketPath!)!.mode & 0x1FF,
          LinuxSingleInstanceSocket.sockMode0600,
        );

        final secondary =
            await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
              launchLink: 'keqdroid://install-config?url=https://sub.example/a',
              startedInTray: false,
              peerMessage:
                  'link keqdroid://install-config?url=https://sub.example/a',
              posix: posix,
              environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
              bindServer: (_) async => throw const SocketException(
                'Address already in use',
                osError: OSError(
                  'EADDRINUSE',
                  LinuxSingleInstanceSocket.eaddrinuse,
                ),
              ),
              connectPeer: (_, timeout) => Socket.connect(
                InternetAddress.loopbackIPv4,
                tcpBacking!.port,
                timeout: timeout,
              ),
              onPeer: (_) {},
            );

        expect(secondary.isPrimary, isFalse);
        expect(
          await received.future.timeout(const Duration(seconds: 3)),
          'link keqdroid://install-config?url=https://sub.example/a',
        );
      },
    );

    test(
      'recovers from stale socket on ECONNREFUSED after verifying S_IFSOCK and uid',
      () async {
        final posix = _FakePosix(uid: 1000)
          ..putDir('/run/user/1000')
          ..putDir('/run/user/1000/keqdroid')
          ..putSocket('/run/user/1000/keqdroid/instance.sock');

        ServerSocket? retryBacking;
        addTearDown(() async => await retryBacking?.close());
        var bindAttempts = 0;

        final acquired = await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
          launchLink: null,
          startedInTray: false,
          peerMessage: 'show',
          posix: posix,
          environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
          bindServer: (addr) async {
            bindAttempts++;
            if (bindAttempts == 1) {
              throw const SocketException(
                'Address already in use',
                osError: OSError(
                  'EADDRINUSE',
                  LinuxSingleInstanceSocket.eaddrinuse,
                ),
              );
            }
            retryBacking = await ServerSocket.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            posix.putSocket(addr.address);
            return retryBacking!;
          },
          connectPeer: (_, _) async => throw const SocketException(
            'Connection refused',
            osError: OSError(
              'ECONNREFUSED',
              LinuxSingleInstanceSocket.econnrefused,
            ),
          ),
          onPeer: (_) {},
        );

        expect(acquired.isPrimary, isTrue);
        expect(bindAttempts, 2);
        expect(posix.unlinkCalls, ['/run/user/1000/keqdroid/instance.sock']);
      },
    );

    test(
      'refuses to unlink non-socket file on ECONNREFUSED',
      () async {
        final posix = _FakePosix(uid: 1000)
          ..putDir('/run/user/1000')
          ..putDir('/run/user/1000/keqdroid')
          ..putRegularFile('/run/user/1000/keqdroid/instance.sock');

        await expectLater(
          LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
            launchLink: null,
            startedInTray: false,
            peerMessage: 'show',
            posix: posix,
            environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
            bindServer: (_) async => throw const SocketException(
              'Address already in use',
              osError: OSError(
                'EADDRINUSE',
                LinuxSingleInstanceSocket.eaddrinuse,
              ),
            ),
            connectPeer: (_, _) async => throw const SocketException(
              'Connection refused',
              osError: OSError(
                'ECONNREFUSED',
                LinuxSingleInstanceSocket.econnrefused,
              ),
            ),
            onPeer: (_) {},
          ),
          throwsA(isA<LinuxSingleInstanceSecurityException>()),
        );
        expect(posix.unlinkCalls, isEmpty);
      },
    );

    test(
      'rejects symlink at socket path before ServerSocket.bind can dereference it',
      () async {
        final posix = _FakePosix(uid: 1000)
          ..putDir('/run/user/1000')
          ..putDir('/run/user/1000/keqdroid')
          ..putSymlink('/run/user/1000/keqdroid/instance.sock');
        var bindCalled = false;

        await expectLater(
          LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
            launchLink: null,
            startedInTray: false,
            peerMessage: 'show',
            posix: posix,
            environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
            bindServer: (_) async {
              bindCalled = true;
              throw StateError('must not bind when socket path is a symlink');
            },
            onPeer: (_) {},
          ),
          throwsA(isA<LinuxSingleInstanceSecurityException>()),
        );
        expect(bindCalled, isFalse);
      },
    );

    test(
      'native Linux statx + AF_UNIX end-to-end when running on Linux',
      () async {
        if (!Platform.isLinux) return;
        final temp = await Directory.systemTemp.createTemp('keq_sock_');
        addTearDown(() async {
          if (temp.existsSync()) await temp.delete(recursive: true);
        });
        LinuxSingleInstanceSocket.defaultPosix.chmod(temp.path, 0x1C0);

        final got = Completer<String>();
        final p1 = await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
          launchLink: null,
          startedInTray: false,
          peerMessage: 'show',
          environment: {'XDG_RUNTIME_DIR': temp.path},
          onPeer: (s) {
            final b = <int>[];
            s.listen(
              b.addAll,
              onDone: () {
                s.destroy();
                if (!got.isCompleted) got.complete(utf8.decode(b));
              },
            );
          },
        );
        addTearDown(() async {
          await p1.server?.close();
          LinuxSingleInstanceSocket.cleanupSocketFile(p1.socketPath);
        });
        expect(p1.isPrimary, isTrue);

        final p2 = await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
          launchLink: 'keqdroid://install-config?url=https://x.test/s',
          startedInTray: false,
          peerMessage: 'link keqdroid://install-config?url=https://x.test/s',
          environment: {'XDG_RUNTIME_DIR': temp.path},
          onPeer: (_) {},
        );
        expect(p2.isPrimary, isFalse);
        expect(
          await got.future.timeout(const Duration(seconds: 3)),
          'link keqdroid://install-config?url=https://x.test/s',
        );
      },
    );

    test(
      'secondary instance started in tray without deep link sends empty payload and does not wake primary window',
      () async {
        final posix = _FakePosix(uid: 1000)..putDir('/run/user/1000');
        ServerSocket? tcpBacking;
        addTearDown(() async => await tcpBacking?.close());

        final received = Completer<String>();
        await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
          launchLink: null,
          startedInTray: true,
          peerMessage: 'show',
          posix: posix,
          environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
          bindServer: (addr) async {
            tcpBacking = await ServerSocket.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            posix.putSocket(addr.address);
            return tcpBacking!;
          },
          onPeer: (socket) {
            final buf = <int>[];
            socket.listen(
              buf.addAll,
              onDone: () {
                socket.destroy();
                if (!received.isCompleted) {
                  received.complete(utf8.decode(buf));
                }
              },
            );
          },
        );

        final secondary = await LinuxSingleInstanceSocket.acquireOrNotifyPrimary(
          launchLink: null,
          startedInTray: true,
          peerMessage: 'show',
          posix: posix,
          environment: const {'XDG_RUNTIME_DIR': '/run/user/1000'},
          bindServer: (_) async => throw const SocketException(
            'Address already in use',
            osError: OSError(
              'EADDRINUSE',
              LinuxSingleInstanceSocket.eaddrinuse,
            ),
          ),
          connectPeer: (_, timeout) => Socket.connect(
            InternetAddress.loopbackIPv4,
            tcpBacking!.port,
            timeout: timeout,
          ),
          onPeer: (_) {},
        );
        expect(secondary.isPrimary, isFalse);
        final payload = await received.future.timeout(
          const Duration(seconds: 3),
        );
        expect(payload, isEmpty);

        LinuxBackgroundService.instance.uiVisible.value = false;
        LinuxBackgroundService.instance.handlePeerMessage(payload);
        expect(LinuxBackgroundService.instance.uiVisible.value, isFalse);
      },
    );
  });

  group('native Linux runner single-instance guard', () {
    test('runner builds flock guard, initializes fd to -1, and gates before register', () {
      final cmake = File('linux/runner/CMakeLists.txt').readAsStringSync();
      expect(cmake, contains('"single_instance.cc"'));

      final runner = File('linux/runner/my_application.cc').readAsStringSync();
      expect(runner, contains('self->single_instance.lock_fd = -1;'));
      final acquirePos = runner.indexOf('keqdroid::AcquireSingleInstance(');
      final registerPos = runner.indexOf('g_application_register(');
      expect(acquirePos, greaterThan(0));
      expect(registerPos, greaterThan(acquirePos));
      expect(runner, contains('SingleInstanceRole::kSecondary'));
      expect(runner, contains('keqdroid::ReleaseSingleInstance(&self->single_instance);'));
    });

    test('main.dart enables file log before Dart single-instance check and flushes on exit', () {
      final mainSource = File('lib/main.dart').readAsStringSync();
      final logPos = mainSource.indexOf('await AppLogger.instance.enableFileLog();');
      final lockPos = mainSource.indexOf('ensureSingleInstance()');
      expect(logPos, greaterThan(0));
      expect(lockPos, greaterThan(logPos));
      expect(mainSource, contains('await AppLogger.instance.flush();'));
    });

    test('single_instance.h keeps SingleInstanceLock a C POD safe for GObject zero-init', () {
      final header = File('linux/runner/single_instance.h').readAsStringSync();
      expect(header, contains('struct SingleInstanceLock {'));
      expect(header, isNot(contains('std::string socket_path')));
      final impl = File('linux/runner/single_instance.cc').readAsStringSync();
      expect(impl, contains('O_NOFOLLOW | O_CLOEXEC'));
      expect(impl, contains('flock(lock_fd, LOCK_EX | LOCK_NB)'));
      expect(impl, contains('AT_SYMLINK_NOFOLLOW'));
      expect(impl, contains('MSG_NOSIGNAL'));
    });
  });
}
