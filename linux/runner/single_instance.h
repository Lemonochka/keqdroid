#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <sys/types.h>

#include <string>

namespace keqdroid {

enum class SingleInstanceRole {
  kPrimary,
  kSecondary,
  kUnavailable,
};

// POD: структура лежит внутри GObject (g_object_new зануляет память без конструкторов C++)
struct SingleInstanceLock {
  int lock_fd;
};

struct SingleInstanceOptions {
  const char* xdg_runtime_dir = nullptr;
  const char* tmp_root = "/tmp";
  uid_t uid = 0;
  char* const* args = nullptr;
  bool start_in_tray = false;
  int notify_timeout_ms = 3000;
};

std::string ExtractLaunchLink(char* const* args);

SingleInstanceRole AcquireSingleInstance(const SingleInstanceOptions& options,
                                         SingleInstanceLock* out_lock);

void ReleaseSingleInstance(SingleInstanceLock* lock);

}  // namespace keqdroid

#endif  // RUNNER_SINGLE_INSTANCE_H_
