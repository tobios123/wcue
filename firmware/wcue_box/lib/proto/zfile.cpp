// zfile.cpp -- see zfile.h.

#include "zfile.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <new>

#include "miniz.h"  // the ROM's on the ESP32 (lib_ignore = miniz), else lib/miniz

#ifdef ARDUINO
#include <esp_heap_caps.h>
#endif

namespace wcue {

namespace {

const char kMark[4] = {'\0', 'D', 'Z', '1'};
const size_t kHead = 8;  // the mark and the length

// the compressor's tables (~320 kB) and the inflater's: PSRAM on the S3
void *big(size_t n) {
#ifdef ARDUINO
  if (void *p = heap_caps_malloc(n, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT)) return p;
#endif
  return std::malloc(n);
}

struct Out {
  std::string *s;
  bool ok;
};

// tdefl's output: no exception may go through the ROM's C code
mz_bool put(const void *buf, int len, void *user) {
  Out *o = (Out *)user;
  try {
    o->s->append((const char *)buf, (size_t)len);
  } catch (const std::bad_alloc &) {
    o->ok = false;
    return MZ_FALSE;
  }
  return MZ_TRUE;
}

}  // namespace

bool zpack(const std::string &plain, std::string &out, const std::function<void()> &tick) {
  out.assign(kMark, sizeof kMark);
  uint32_t n = (uint32_t)plain.size();
  for (int i = 0; i < 4; i++) out += (char)(n >> (8 * i));
  tdefl_compressor *c = (tdefl_compressor *)big(sizeof(tdefl_compressor));
  if (!c) return false;
  Out o{&out, true};
  // zlib's level 6: 128 probes, lazy matching
  tdefl_status st = tdefl_init(c, put, &o, TDEFL_WRITE_ZLIB_HEADER | 128);
  const size_t kStep = 65536;
  for (size_t at = 0; st == TDEFL_STATUS_OKAY;) {
    size_t step = std::min(kStep, plain.size() - at);
    bool last = at + step == plain.size();
    st = tdefl_compress_buffer(c, plain.data() + at, step, last ? TDEFL_FINISH : TDEFL_NO_FLUSH);
    at += step;
    if (last) break;
    if (tick) tick();
  }
  std::free(c);
  return o.ok && st == TDEFL_STATUS_DONE;
}

bool zunpack(const std::string &file, std::string &out) {
  if (file.size() < kHead || std::memcmp(file.data(), kMark, sizeof kMark) != 0) {
    out = file;
    return true;
  }
  uint32_t n = 0;
  for (int i = 0; i < 4; i++) n |= (uint32_t)(uint8_t)file[4 + i] << (8 * i);
  out.assign(n, '\0');
  if (n == 0) return true;
  tinfl_decompressor *d = (tinfl_decompressor *)big(sizeof(tinfl_decompressor));
  if (!d) return false;
  tinfl_init(d);
  size_t inSize = file.size() - kHead, outSize = n;
  tinfl_status st = tinfl_decompress(d, (const mz_uint8 *)file.data() + kHead, &inSize, (mz_uint8 *)&out[0],
                                     (mz_uint8 *)&out[0], &outSize,
                                     TINFL_FLAG_PARSE_ZLIB_HEADER | TINFL_FLAG_USING_NON_WRAPPING_OUTPUT_BUF);
  std::free(d);
  if (st == TINFL_STATUS_DONE && outSize == n) return true;
  out.clear();
  return false;
}

}  // namespace wcue
