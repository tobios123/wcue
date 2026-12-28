// msvc_compat.h -- forced into every file of dled_local by MSVC (CMakeLists.txt):
// the box's effect code (from WLED / FastLED) is written for GCC.
#pragma once
#define __attribute__(x)
#include <iso646.h>  // and, or, not
