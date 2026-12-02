#ifndef RUNNER_SINGLE_INSTANCE_H_
#define RUNNER_SINGLE_INSTANCE_H_

#include <windows.h>

inline constexpr UINT kAutostartConnectMsg = WM_APP + 100;
inline constexpr UINT kActivateWindowMsg = WM_APP + 101;

// до перезапуска с правами, чтобы новый процесс сразу взял мьютекс
void RunnerReleaseSingleInstanceMutex();

#endif  // RUNNER_SINGLE_INSTANCE_H_
