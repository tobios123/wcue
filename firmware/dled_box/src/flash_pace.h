// The storage (LittleFS) and the lights share one flash: while it is read or
// written, both cores wait. One long job there (LittleFS walking all its
// blocks for a free one or for the free space: 0.9 s on the S3; a web app
// file; the fixture library) kept the frames still for as long as it took.
// flash_pace.cpp puts a short pause into it every few ms, in LittleFS's own
// reads and writes (platformio.ini wraps esp_partition_read / _write /
// _erase_range), so the loop gets its turn.
#pragma once

#ifdef DLED_FLASH_PACE
// The loop is about to use the storage itself (a save): whoever is in it
// goes on without pauses, as the frames wait for the loop now.
struct FlashUrgent {
  FlashUrgent();
  ~FlashUrgent();
};
// The loop began a frame: a task that reads the storage waits when the next
// one is late (also when it is the web server's own work, a level above the
// loop, that keeps the loop waiting between two short reads).
void flashFrame();
#else
inline void flashFrame() {}
struct FlashUrgent {
  FlashUrgent() {}
  ~FlashUrgent() {}
};
#endif
