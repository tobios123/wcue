// pixel_stream.h -- pixels over the network (R62, R121): DDP (UDP 4048,
// the protocol of xLights / WLED) and Art-Net (UDP 6454, 170 RGB pixels per
// universe). A node shows a stream instead of its looks while one comes in;
// the box can stream a matrix to a third-party controller.

#pragma once

#include <stdint.h>

#include <functional>
#include <vector>

namespace dled {

constexpr int kDdpPort = 4048, kArtnetPort = 6454;
constexpr int kDdpMaxData = 1440;  // 480 RGB pixels a packet

// DDP data packets for [rgb] (3 bytes a pixel, wiring order); [send] gets
// each packet. The last one has the push flag.
void ddpPackets(const uint8_t *rgb, int bytes, uint8_t seq, const std::function<void(const uint8_t *, int)> &send);
// One DDP packet: where its data goes (byte offset) and how much.
bool readDdp(const uint8_t *d, int n, int &offset, const uint8_t *&data, int &len, bool &push);

// Art-Net: [rgb] over universes from [universe0] on (510 bytes each).
void artnetPixelPackets(const uint8_t *rgb, int bytes, int universe0, uint8_t seq,
                        const std::function<void(const uint8_t *, int)> &send);

}  // namespace dled
