// dled_app.exe, the program's name until 2.1.6: starts wcue_led.exe next to
// it, with the same command line. For shortcuts to the old name, and for an
// app of 2.1.6 or before, which starts it after an update (app_swap.cpp).
#include <windows.h>

#include <string>

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  wchar_t self[MAX_PATH];
  const DWORD n = ::GetModuleFileNameW(nullptr, self, MAX_PATH);
  if (!n || n >= MAX_PATH) return EXIT_FAILURE;
  std::wstring program(self);
  program = program.substr(0, program.find_last_of(L'\\') + 1) + L"wcue_led.exe";
  std::wstring line = L"\"" + program + L"\" " + (command_line ? command_line : L"");
  STARTUPINFOW si = {sizeof(si)};
  PROCESS_INFORMATION pi = {};
  if (!::CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
    return EXIT_FAILURE;
  }
  // the new window may come to the front, as this one would have
  ::AllowSetForegroundWindow(pi.dwProcessId);
  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return EXIT_SUCCESS;
}
