// psram_new.cpp -- on a board with PSRAM (the S3, 8 MB) C++ objects prefer it.
//
// The show engine's compiled cues, the protocol's strings and the web
// server's messages are many small C++ allocations; in internal RAM (about
// 240 kB) a big show used it all up. With `new` preferring PSRAM they live
// there, and internal RAM stays for the drivers: Ethernet (W5500), I2S and
// lwip are C and allocate with malloc, which keeps the IDF default
// (internal below 4 kB). The WT32 has no PSRAM: this file is empty there.

#include <sdkconfig.h>

#if CONFIG_SPIRAM_USE_MALLOC && defined(BOARD_HAS_PSRAM)
#include <esp_heap_caps.h>

#include <cstdlib>
#include <new>

// false while a driver that needs internal RAM starts (the mic's I2S)
bool psramNew = true;

static void *alloc(size_t n) {
  if (n == 0) n = 1;
  if (!psramNew) return heap_caps_malloc(n, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT);
  void *p = heap_caps_malloc_prefer(n, 2, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT, MALLOC_CAP_DEFAULT);
  return p;
}

void *operator new(size_t n) {
  void *p = alloc(n);
  if (!p) throw std::bad_alloc();
  return p;
}
void *operator new[](size_t n) {
  void *p = alloc(n);
  if (!p) throw std::bad_alloc();
  return p;
}
void *operator new(size_t n, const std::nothrow_t &) noexcept { return alloc(n); }
void *operator new[](size_t n, const std::nothrow_t &) noexcept { return alloc(n); }
void operator delete(void *p) noexcept { free(p); }
void operator delete[](void *p) noexcept { free(p); }
void operator delete(void *p, size_t) noexcept { free(p); }
void operator delete[](void *p, size_t) noexcept { free(p); }
void operator delete(void *p, const std::nothrow_t &) noexcept { free(p); }
void operator delete[](void *p, const std::nothrow_t &) noexcept { free(p); }
#endif
