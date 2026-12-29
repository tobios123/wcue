#ifndef RUNNER_APP_SWAP_H_
#define RUNNER_APP_SWAP_H_

// Puts a downloaded version of the app in place, before anything of the app
// is opened (lib/proto/app_update_io.dart gets it). true: the files are
// others now and a new process of the app was started; this one ends.
bool SwapApp(const wchar_t *command_line);

#endif  // RUNNER_APP_SWAP_H_
