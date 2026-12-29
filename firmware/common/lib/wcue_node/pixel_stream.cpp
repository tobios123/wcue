// pixel_stream.cpp -- see pixel_stream.h. DDP header (10 bytes): flags
// (version 1, push 0x01), sequence, data type (0x0B = RGB 8 bit), id (1 =
// display), offset (u32 BE), length (u16 BE).

#include "pixel_stream.h"

#include <cstring>

namespace wcue {

void ddpPackets(const uint8_t *rgb, int bytes, uint8_t seq, const std::function<void(const uint8_t *, int)> &send) {
  uint8_t p[10 + kDdpMaxData];
  for (int off = 0; off < bytes; off += kDdpMaxData) {
    int len = bytes - off < kDdpMaxData ? bytes - off : kDdpMaxData;
    bool last = off + len >= bytes;
    p[0] = 0x40 | (last ? 0x01 : 0);
    p[1] = seq & 0x0f;
    p[2] = 0x0B;
    p[3] = 1;
    p[4] = (uint8_t)(off >> 24), p[5] = (uint8_t)(off >> 16), p[6] = (uint8_t)(off >> 8), p[7] = (uint8_t)off;
    p[8] = (uint8_t)(len >> 8), p[9] = (uint8_t)len;
    std::memcpy(p + 10, rgb + off, (size_t)len);
    send(p, 10 + len);
  }
}

bool readDdp(const uint8_t *d, int n, int &offset, const uint8_t *&data, int &len, bool &push) {
  if (n < 10 || (d[0] & 0xC0) != 0x40) return false;
  int head = (d[0] & 0x10) ? 14 : 10;  // the time code flag adds 4 bytes
  if (d[3] != 1 && d[3] != 255) return false;  // display / all
  offset = d[4] << 24 | d[5] << 16 | d[6] << 8 | d[7];
  len = d[8] << 8 | d[9];
  if (offset < 0 || n < head + len) return false;
  data = d + head;
  push = d[0] & 0x01;
  return true;
}

void artnetPixelPackets(const uint8_t *rgb, int bytes, int universe0, uint8_t seq,
                        const std::function<void(const uint8_t *, int)> &send) {
  uint8_t p[18 + 512];
  int u = universe0;
  for (int off = 0; off < bytes; off += 510, u++) {
    int len = bytes - off < 510 ? bytes - off : 510;
    int even = len + (len & 1);
    std::memcpy(p, "Art-Net\0", 8);
    p[8] = 0x00, p[9] = 0x50;  // OpDmx
    p[10] = 0, p[11] = 14;
    p[12] = seq, p[13] = 0;
    p[14] = (uint8_t)(u & 0xff), p[15] = (uint8_t)((u >> 8) & 0x7f);
    p[16] = (uint8_t)(even >> 8), p[17] = (uint8_t)even;
    std::memset(p + 18, 0, (size_t)even);
    std::memcpy(p + 18, rgb + off, (size_t)len);
    send(p, 18 + even);
  }
}

}  // namespace wcue
