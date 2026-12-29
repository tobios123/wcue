# miniz 3.0.2

[miniz](https://github.com/richgel999/miniz) (MIT, `LICENSE`), release 3.0.2
(commit 293d4db): deflate and inflate for the fixture library's files
(`lib/proto/zfile.cpp`) in the PC builds (`pc`, `native`). The ESP32 boards
use the copy of miniz in the chip's ROM instead (`lib_ignore = miniz`).

Only the deflate / inflate files are here (no ZIP archive code:
`miniz_zip.h` is the header `miniz.h` includes); `miniz_export.h` is
written by hand (miniz's CMake build makes it).
