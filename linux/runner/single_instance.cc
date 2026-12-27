#include "single_instance.h"

#include <cctype>
#include <cerrno>
#include <cstddef>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <fcntl.h>
#include <poll.h>
#include <sys/file.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

namespace keqdroid {

namespace {

constexpr char kLockFileName[] = "instance.lock";
constexpr char kSocketFileName[] = "instance.sock";
// sockaddr_un.sun_path на Linux вмещает 108 байт с завершающим '\0', как в linux_single_instance_socket.dart
constexpr size_t kMaxSunPathBytes = 104;
constexpr size_t kMaxLinkBytes = 16 * 1024 - 5;
constexpr int kRetryDelayMs = 50;
constexpr int kCloseWaitMs = 250;

std::string TrimAsciiWhitespace(const char* raw) {
  if (raw == nullptr) return std::string();
  const size_t len = std::strlen(raw);
  size_t start = 0;
  while (start < len &&
         std::isspace(static_cast<unsigned char>(raw[start]))) {
    ++start;
  }
  size_t end = len;
  while (end > start &&
         std::isspace(static_cast<unsigned char>(raw[end - 1]))) {
    --end;
  }
  return std::string(raw + start, end - start);
}

std::string TrimTrailingSlashes(std::string path) {
  while (path.size() > 1 && path.back() == '/') {
    path.pop_back();
  }
  return path;
}

std::string ToLowerAscii(std::string s) {
  for (size_t i = 0; i < s.size(); ++i) {
    s[i] = static_cast<char>(std::tolower(static_cast<unsigned char>(s[i])));
  }
  return s;
}

int64_t MonotonicMs() {
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
  return static_cast<int64_t>(ts.tv_sec) * 1000 + ts.tv_nsec / 1000000;
}

void SleepMs(int ms) {
  if (ms <= 0) return;
  struct timespec req;
  req.tv_sec = ms / 1000;
  req.tv_nsec = static_cast<long>(ms % 1000) * 1000000L;
  while (nanosleep(&req, &req) == -1 && errno == EINTR) {
  }
}

void CloseFd(int* fd) {
  if (fd != nullptr && *fd >= 0) {
    close(*fd);
    *fd = -1;
  }
}

int OpenPrivateDir(const std::string& path, uid_t my_uid) {
  if (mkdir(path.c_str(), 0700) != 0 && errno != EEXIST) {
    return -1;
  }
  int fd = open(path.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (fd < 0) return -1;

  struct stat st;
  if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != my_uid) {
    close(fd);
    return -1;
  }
  if ((st.st_mode & 0777) != 0700) {
    if (fchmod(fd, 0700) != 0 || fstat(fd, &st) != 0 ||
        !S_ISDIR(st.st_mode) || st.st_uid != my_uid ||
        (st.st_mode & 0777) != 0700) {
      close(fd);
      return -1;
    }
  }
  return fd;
}

bool ValidateSocketPathLength(const std::string& path) {
  struct sockaddr_un addr;
  return path.size() <= kMaxSunPathBytes && path.size() < sizeof(addr.sun_path);
}

bool TryOpenXdgDir(const char* raw_xdg, uid_t my_uid, int* out_dir_fd,
                   std::string* out_socket_path) {
  std::string xdg = TrimTrailingSlashes(TrimAsciiWhitespace(raw_xdg));
  if (xdg.empty() || xdg[0] != '/') return false;
  const std::string dir_path = xdg + "/keqdroid";
  const std::string sock_path = dir_path + "/" + kSocketFileName;
  if (!ValidateSocketPathLength(sock_path)) return false;

  int xdg_fd =
      open(xdg.c_str(), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
  if (xdg_fd < 0) return false;
  struct stat xdg_st;
  const bool xdg_ok = fstat(xdg_fd, &xdg_st) == 0 &&
                      S_ISDIR(xdg_st.st_mode) && xdg_st.st_uid == my_uid &&
                      (xdg_st.st_mode & 0077) == 0;
  close(xdg_fd);
  if (!xdg_ok) return false;

  int dir_fd = OpenPrivateDir(dir_path, my_uid);
  if (dir_fd < 0) return false;
  *out_dir_fd = dir_fd;
  *out_socket_path = sock_path;
  return true;
}

bool TryOpenTmpDir(const char* raw_tmp, uid_t my_uid, int* out_dir_fd,
                   std::string* out_socket_path) {
  std::string tmp = TrimTrailingSlashes(
      TrimAsciiWhitespace(raw_tmp != nullptr ? raw_tmp : "/tmp"));
  if (tmp.empty() || tmp[0] != '/') return false;
  char name[64];
  std::snprintf(name, sizeof(name), "/keqdroid-%lu",
                static_cast<unsigned long>(my_uid));
  const std::string dir_path = tmp + name;
  const std::string sock_path = dir_path + "/" + kSocketFileName;
  if (!ValidateSocketPathLength(sock_path)) return false;

  int dir_fd = OpenPrivateDir(dir_path, my_uid);
  if (dir_fd < 0) return false;
  *out_dir_fd = dir_fd;
  *out_socket_path = sock_path;
  return true;
}

SingleInstanceRole TryLockDir(int dir_fd, uid_t my_uid, int* out_lock_fd) {
  int lock_fd = openat(dir_fd, kLockFileName,
                       O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
  if (lock_fd < 0) return SingleInstanceRole::kUnavailable;

  struct stat st;
  if (fstat(lock_fd, &st) != 0 || !S_ISREG(st.st_mode) ||
      st.st_uid != my_uid) {
    close(lock_fd);
    return SingleInstanceRole::kUnavailable;
  }
  if ((st.st_mode & 0777) != 0600) {
    if (fchmod(lock_fd, 0600) != 0 || fstat(lock_fd, &st) != 0 ||
        !S_ISREG(st.st_mode) || st.st_uid != my_uid ||
        (st.st_mode & 0777) != 0600) {
      close(lock_fd);
      return SingleInstanceRole::kUnavailable;
    }
  }

  int rc;
  do {
    rc = flock(lock_fd, LOCK_EX | LOCK_NB);
  } while (rc == -1 && errno == EINTR);

  if (rc == 0) {
    // чистим старый сокет только под удержанным flock; сам instance.lock не удаляем, чтобы не сломать гонку inode
    struct stat sock_st;
    if (fstatat(dir_fd, kSocketFileName, &sock_st, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISSOCK(sock_st.st_mode) && sock_st.st_uid == my_uid) {
      unlinkat(dir_fd, kSocketFileName, 0);
    }
    *out_lock_fd = lock_fd;
    return SingleInstanceRole::kPrimary;
  }

  const int err = errno;
  close(lock_fd);
  if (err == EWOULDBLOCK || err == EAGAIN) {
    return SingleInstanceRole::kSecondary;
  }
  return SingleInstanceRole::kUnavailable;
}

bool SendAll(int fd, const char* data, size_t len, int64_t deadline_ms) {
  size_t sent = 0;
  while (sent < len) {
    const int64_t remaining = deadline_ms - MonotonicMs();
    if (remaining <= 0) return false;
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLOUT;
    pfd.revents = 0;
    const int prc = poll(&pfd, 1, static_cast<int>(remaining));
    if (prc < 0) {
      if (errno == EINTR) continue;
      return false;
    }
    if (prc == 0) return false;
    const ssize_t n = send(fd, data + sent, len - sent, MSG_NOSIGNAL);
    if (n < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) continue;
      return false;
    }
    if (n == 0) return false;
    sent += static_cast<size_t>(n);
  }
  return true;
}

void WaitPeerClose(int fd, int timeout_ms) {
  const int64_t deadline = MonotonicMs() + timeout_ms;
  char buf[64];
  for (;;) {
    const int64_t remaining = deadline - MonotonicMs();
    if (remaining <= 0) return;
    struct pollfd pfd;
    pfd.fd = fd;
    pfd.events = POLLIN;
    pfd.revents = 0;
    const int prc = poll(&pfd, 1, static_cast<int>(remaining));
    if (prc < 0) {
      if (errno == EINTR) continue;
      return;
    }
    if (prc == 0) return;
    const ssize_t n = recv(fd, buf, sizeof(buf), 0);
    if (n == 0) return;
    if (n < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) {
      return;
    }
  }
}

void NotifyPrimary(int dir_fd, const std::string& sock_path, uid_t my_uid,
                   const std::string& message, int timeout_ms) {
  if (!ValidateSocketPathLength(sock_path)) return;

  struct sockaddr_un addr;
  std::memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  std::memcpy(addr.sun_path, sock_path.c_str(), sock_path.size());

  const int64_t deadline =
      MonotonicMs() + (timeout_ms > 0 ? timeout_ms : 1);
  for (;;) {
    struct stat st;
    const int stat_rc =
        fstatat(dir_fd, kSocketFileName, &st, AT_SYMLINK_NOFOLLOW);
    if (stat_rc != 0) {
      if (errno != ENOENT) return;
    } else {
      if (!S_ISSOCK(st.st_mode) || st.st_uid != my_uid) return;
      int fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
      if (fd < 0) return;
      int rc;
      do {
        rc = connect(fd, reinterpret_cast<struct sockaddr*>(&addr),
                     static_cast<socklen_t>(
                         offsetof(struct sockaddr_un, sun_path) +
                         sock_path.size() + 1));
      } while (rc == -1 && errno == EINTR);
      if (rc == 0) {
        SendAll(fd, message.data(), message.size(), deadline);
        shutdown(fd, SHUT_WR);
        WaitPeerClose(fd, kCloseWaitMs);
        close(fd);
        return;
      }
      const int err = errno;
      close(fd);
      if (err != ENOENT && err != ECONNREFUSED && err != EAGAIN) return;
    }
    const int64_t remaining = deadline - MonotonicMs();
    if (remaining <= 0) return;
    SleepMs(remaining < kRetryDelayMs ? static_cast<int>(remaining)
                                      : kRetryDelayMs);
  }
}

}  // namespace

std::string ExtractLaunchLink(char* const* args) {
  if (args == nullptr) return std::string();
  for (int i = 0; args[i] != nullptr; ++i) {
    const std::string arg = TrimAsciiWhitespace(args[i]);
    const size_t colon = arg.find(':');
    if (colon == std::string::npos || colon == 0) continue;
    const std::string scheme = ToLowerAscii(arg.substr(0, colon));
    if (scheme == "keqdroid" || scheme == "keqdis") {
      if (arg.size() > kMaxLinkBytes) return std::string();
      return arg;
    }
  }
  return std::string();
}

SingleInstanceRole AcquireSingleInstance(const SingleInstanceOptions& options,
                                         SingleInstanceLock* out_lock) {
  if (out_lock != nullptr) {
    out_lock->lock_fd = -1;
  }

  int dir_fd = -1;
  std::string sock_path;
  int lock_fd = -1;
  SingleInstanceRole role = SingleInstanceRole::kUnavailable;

  if (TryOpenXdgDir(options.xdg_runtime_dir, options.uid, &dir_fd,
                    &sock_path)) {
    role = TryLockDir(dir_fd, options.uid, &lock_fd);
    if (role == SingleInstanceRole::kUnavailable) {
      CloseFd(&dir_fd);
      sock_path.clear();
    }
  }

  if (role == SingleInstanceRole::kUnavailable &&
      TryOpenTmpDir(options.tmp_root, options.uid, &dir_fd, &sock_path)) {
    role = TryLockDir(dir_fd, options.uid, &lock_fd);
    if (role == SingleInstanceRole::kUnavailable) {
      CloseFd(&dir_fd);
      sock_path.clear();
    }
  }

  if (role == SingleInstanceRole::kPrimary) {
    CloseFd(&dir_fd);
    if (out_lock != nullptr) {
      out_lock->lock_fd = lock_fd;
    } else {
      CloseFd(&lock_fd);
    }
    return SingleInstanceRole::kPrimary;
  }

  if (role == SingleInstanceRole::kSecondary) {
    const std::string link = ExtractLaunchLink(options.args);
    if (!link.empty() || !options.start_in_tray) {
      const std::string message =
          link.empty() ? std::string("show") : ("link " + link);
      NotifyPrimary(dir_fd, sock_path, options.uid, message,
                    options.notify_timeout_ms);
    }
    CloseFd(&dir_fd);
    return SingleInstanceRole::kSecondary;
  }

  CloseFd(&dir_fd);
  return SingleInstanceRole::kUnavailable;
}

void ReleaseSingleInstance(SingleInstanceLock* lock) {
  if (lock == nullptr) return;
  CloseFd(&lock->lock_fd);
}

}  // namespace keqdroid
