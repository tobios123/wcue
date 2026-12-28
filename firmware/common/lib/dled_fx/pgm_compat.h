// pgm_compat.h -- PROGMEM for the PC builds (the ESP32 maps flash into the
// address space, so on both it is a plain read).

#pragma once

#if defined(ARDUINO)
#include <pgmspace.h>
#else
#include <stdint.h>
#define PROGMEM
#define pgm_read_byte(p) (*(const uint8_t *)(p))
#define pgm_read_word(p) (*(const uint16_t *)(p))
#define pgm_read_dword(p) (*(const uint32_t *)(p))
#define pgm_read_byte_near(p) pgm_read_byte(p)
#define memcpy_P memcpy
#define sprintf_P sprintf
#define strncmp_P strncmp
#endif
