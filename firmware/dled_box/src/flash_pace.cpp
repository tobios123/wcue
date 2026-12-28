#ifdef DLED_FLASH_PACE
#include "flash_pace.h"

#include <Arduino.h>
#include <esp_partition.h>
#include <esp_task_wdt.h>
#include <esp_timer.h>

#include <atomic>

extern TaskHandle_t loopTaskHandle;  // Arduino's

static constexpr int64_t kWorkUs = 6000;  // then a pause
static constexpr int kRestMs = 8;         // a frame takes ~5 ms of the 25
static constexpr int kRestMaxMs = 40;     // after a sector erased and written: as long as that took
static constexpr int64_t kGapUs = 3000;   // the job let go by itself

static std::atomic<int> urgent{0};
FlashUrgent::FlashUrgent() { urgent++; }
FlashUrgent::~FlashUrgent() { urgent--; }

static constexpr uint32_t kLateMs = 32;    // 25 ms a frame
static constexpr int64_t kAgainUs = 2000;  // a frame that stays late (the loop waits for something else): not after every read
static std::atomic<uint32_t> frameAt{0};
void flashFrame() { frameAt = millis(); }
static std::atomic<uint32_t> busyAt{0};
uint32_t flashBusyAt() { return busyAt; }

// After each piece of work on the storage. LittleFS lets one task in at a
// time, so one clock does for all; the loop's own saves don't pause.
static void pace(const esp_partition_t *p, int64_t from) {
  static int64_t begun = 0, last = 0;
  if (!p || p->type != ESP_PARTITION_TYPE_DATA ||
      (p->subtype != ESP_PARTITION_SUBTYPE_DATA_SPIFFS && p->subtype != ESP_PARTITION_SUBTYPE_DATA_LITTLEFS))
    return;
  if (urgent || !loopTaskHandle || xTaskGetCurrentTaskHandle() == loopTaskHandle) return;
  if (from - last > kGapUs) begun = from;
  last = esp_timer_get_time();
  static int64_t rested = 0;
  uint32_t frame = frameAt;
  bool late = frame && millis() - frame > kLateMs && last - rested > kAgainUs;
  if (last - begun < kWorkUs && !late) return;
  int work = (int)((last - begun) / 1000);
  vTaskDelay(pdMS_TO_TICKS(work < kRestMs ? kRestMs : work > kRestMaxMs ? kRestMaxMs : work));
  // with the pauses one library file can take longer than the watchdog's 15 s
  // (it restarted the box in a big load, 2026-12-28); it does go on, piece by piece
  if (esp_task_wdt_status(nullptr) == ESP_OK) {
    esp_task_wdt_reset();
    busyAt = millis();
  }
  begun = last = rested = esp_timer_get_time();
}

extern "C" {
esp_err_t __real_esp_partition_read(const esp_partition_t *p, size_t at, void *to, size_t n);
esp_err_t __real_esp_partition_write(const esp_partition_t *p, size_t at, const void *from, size_t n);
esp_err_t __real_esp_partition_erase_range(const esp_partition_t *p, size_t at, size_t n);

esp_err_t __wrap_esp_partition_read(const esp_partition_t *p, size_t at, void *to, size_t n) {
  int64_t t = esp_timer_get_time();
  esp_err_t e = __real_esp_partition_read(p, at, to, n);
  pace(p, t);
  return e;
}
esp_err_t __wrap_esp_partition_write(const esp_partition_t *p, size_t at, const void *from, size_t n) {
  int64_t t = esp_timer_get_time();
  esp_err_t e = __real_esp_partition_write(p, at, from, n);
  pace(p, t);
  return e;
}
esp_err_t __wrap_esp_partition_erase_range(const esp_partition_t *p, size_t at, size_t n) {
  int64_t t = esp_timer_get_time();
  esp_err_t e = __real_esp_partition_erase_range(p, at, n);
  pace(p, t);
  return e;
}
}
#endif
