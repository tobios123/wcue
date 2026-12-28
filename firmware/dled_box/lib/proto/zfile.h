// zfile.h -- a file's bytes packed with deflate (zlib), for the fixture
// library's files (fixlib.h): "\0DZ1", the unpacked length (4 bytes, low
// byte first), then the zlib stream (its Adler-32 checks the bytes). The
// ESP32 uses the miniz in its ROM, the PC builds lib/miniz.

#pragma once

#include <functional>
#include <string>

namespace dled {

// [plain] packed into [out]; [tick] runs after every 64 kB (the box feeds
// its watchdog: on the S3 a 100 kB add that repacks its shared files takes
// ~6 s, up to 16 s, flash writes included). The ROM's deflate takes ~6.5 kB
// of stack: run it in a task with 16 kB. False when out of memory.
bool zpack(const std::string &plain, std::string &out, const std::function<void()> &tick = nullptr);

// A file as written by zpack unpacked into [out]; a file without the mark
// is plain and comes out as it is. False when it is broken.
bool zunpack(const std::string &file, std::string &out);

}  // namespace dled
