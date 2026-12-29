// The app's folder while it updates itself (lib/proto/app_update_io.dart):
//
//   update\new\      the next version, unpacked
//   update\ready     its number, written last: "new" is complete
//   update\old\      the version before, until the new one proved itself
//   update\trying    the starts of the new version that didn't reach its
//                    first screen (the app deletes it when it does)
//   update\refused   a version that didn't last: not fetched again
//
// Windows lets a running program's files be renamed, not written: each file
// or folder of the new version changes places with the old one, the program
// itself last. When the power goes halfway, the next start goes on with what
// is still in "new".
#include "app_swap.h"

#include <windows.h>

#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace {

constexpr int kTries = 2;  // starts that may fail
constexpr wchar_t kOldName[] = L"dled_app.exe";  // the program until 2.1.6, now old_name.cpp

std::string Read(const fs::path &p) {
  std::ifstream f(p);
  std::string s;
  std::getline(f, s);
  return s;
}

bool Write(const fs::path &p, const std::string &s) {
  std::ofstream f(p, std::ios::trunc);
  f << s;
  f.close();
  return !f.fail();
}

// Every entry of [from] takes its place in [app]; what was there goes to
// [aside]. The program comes last. false: an entry couldn't move.
bool Exchange(const fs::path &app, const fs::path &from, const fs::path &aside, const fs::path &program) {
  std::error_code e;
  std::vector<fs::path> names;
  for (fs::directory_iterator i(from, e), end; !e && i != end; i.increment(e)) {
    if (i->path().filename() != program) names.push_back(i->path().filename());
  }
  if (e) return false;
  if (fs::exists(from / program, e)) names.push_back(program);
  fs::create_directories(aside, e);
  for (const auto &n : names) {
    const bool had = fs::exists(app / n, e);
    if (had) {
      // left from a swap that stopped before
      if (fs::exists(aside / n, e)) fs::remove_all(aside / n, e);
      fs::rename(app / n, aside / n, e);
      if (e) return false;
    }
    fs::rename(from / n, app / n, e);
    if (e) {
      std::error_code back;
      if (had) fs::rename(aside / n, app / n, back);
      return false;
    }
  }
  return true;
}

bool Start(const fs::path &program, const wchar_t *command_line) {
  std::wstring line = L"\"" + program.wstring() + L"\" " + (command_line ? command_line : L"");
  STARTUPINFOW si = {sizeof(si)};
  PROCESS_INFORMATION pi = {};
  if (!::CreateProcessW(program.c_str(), line.data(), nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
    return false;
  }
  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return true;
}

}  // namespace

bool SwapApp(const wchar_t *command_line) {
  wchar_t self[MAX_PATH];
  const DWORD n = ::GetModuleFileNameW(nullptr, self, MAX_PATH);
  if (!n || n >= MAX_PATH) return false;
  const fs::path program(self), app = program.parent_path(), up = app / L"update";
  std::error_code e;

  // for old shortcuts only: nobody needs to see it
  ::SetFileAttributesW((app / kOldName).c_str(), FILE_ATTRIBUTE_HIDDEN);

  // Another window of this app is open: its files stay where they are. The
  // handle stays open, so the ones after this one see it.
  std::wstring name = L"Local\\wcue-app-";
  name += std::to_wstring(std::hash<std::wstring>{}(app.wstring()));
  HANDLE one = ::CreateMutexW(nullptr, FALSE, name.c_str());
  if (!one || ::GetLastError() == ERROR_ALREADY_EXISTS) return false;
  if (!fs::exists(up, e)) return false;

  bool changed = false;
  fs::path start = program;
  if (fs::exists(up / L"ready", e)) {
    const std::string version = Read(up / L"ready");
    // a swap that stopped halfway has its first files in "old" already
    if (!fs::exists(up / L"swapping", e)) {
      fs::remove_all(up / L"old", e);
      if (!fs::exists(up / L"old", e)) Write(up / L"swapping", version);
    }
    if (fs::exists(up / L"swapping", e)) {
      if (Exchange(app, up / L"new", up / L"old", program.filename())) {
        Write(up / L"trying", "0 " + version);
        changed = true;
      } else {
        // all or nothing: what had moved goes back
        Exchange(app, up / L"old", up / L"bad", program.filename());
      }
      fs::remove(up / L"ready", e);
      fs::remove(up / L"swapping", e);
      fs::remove_all(up / L"new", e);
    }
  } else if (fs::exists(up / L"trying", e)) {
    const std::string s = Read(up / L"trying");
    const size_t space = s.find(' ');
    const int tries = std::atoi(s.c_str());
    const std::string version = space == std::string::npos ? "" : s.substr(space + 1);
    if (tries < kTries) {
      Write(up / L"trying", std::to_string(tries + 1) + " " + version);
    } else {
      // the version before may be one that was called dled_app.exe
      fs::path before = program.filename();
      if (!fs::exists(up / L"old" / before, e)) before = kOldName;
      if (fs::exists(up / L"old" / before, e)) {
        Write(up / L"refused", version);
        changed = Exchange(app, up / L"old", up / L"bad", before);
        if (changed) {
          fs::remove(up / L"trying", e);
          if (before != program.filename()) fs::rename(program, up / L"bad" / program.filename(), e);
          start = app / before;
        }
      }
    }
  }
  if (!changed) return false;
  ::CloseHandle(one);  // for the process that starts now
  return Start(start, command_line);
}
