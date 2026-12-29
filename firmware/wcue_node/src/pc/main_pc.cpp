// A WCUE LED Node as a Windows program (env:pc): connects to a box (or the PC
// box) on ws://<box>/node, takes its matrix setup and looks, renders them
// with the same code as the ESP32 node (common/lib/wcue_node) and sends the
// live view when asked. No LEDs: it prints what it does. For trying MATRIX,
// segments, effects on screens and the live view without a node board.
//
//   python -m platformio run -e pc
//   .pio/build/pc/program.exe [--box localhost:8080] [--id pc-node-1]

#include <winsock2.h>
#include <ws2tcpip.h>

#include <chrono>
#include <cstdio>
#include <cstring>
#include <random>
#include <string>
#include <thread>

#include "audio.h"
#include "node_client.h"
#include "pixel_stream.h"

namespace {

uint32_t nowMs() {
  using namespace std::chrono;
  static const auto t0 = steady_clock::now();
  return (uint32_t)duration_cast<milliseconds>(steady_clock::now() - t0).count();
}

SOCKET sock = INVALID_SOCKET;

bool sendAll(const char *d, size_t n) {
  while (n) {
    int k = send(sock, d, (int)n, 0);
    if (k <= 0) return false;
    d += k, n -= (size_t)k;
  }
  return true;
}

// A client frame (always masked).
bool wsSend(uint8_t op, const uint8_t *d, size_t n) {
  std::string f;
  f += (char)(0x80 | op);
  if (n < 126) {
    f += (char)(0x80 | n);
  } else if (n < 65536) {
    f += (char)(0x80 | 126);
    f += (char)(n >> 8), f += (char)(n & 255);
  } else {
    f += (char)(0x80 | 127);
    for (int i = 7; i >= 0; i--) f += (char)((uint64_t)n >> (8 * i));
  }
  uint8_t mask[4] = {0x12, 0x34, 0x56, 0x78};
  f.append((const char *)mask, 4);
  for (size_t i = 0; i < n; i++) f += (char)(d[i] ^ mask[i & 3]);
  return sendAll(f.data(), f.size());
}

struct Link : wcue::NodeClient::Link {
  void text(const std::string &m) override { wsSend(1, (const uint8_t *)m.data(), m.size()); }
  void binary(const uint8_t *d, size_t n) override { wsSend(2, d, n); }
};

bool connectBox(const std::string &host, int port) {
  addrinfo hints{}, *res = nullptr;
  hints.ai_family = AF_INET;
  hints.ai_socktype = SOCK_STREAM;
  if (getaddrinfo(host.c_str(), std::to_string(port).c_str(), &hints, &res) || !res) return false;
  sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  bool ok = connect(sock, res->ai_addr, (int)res->ai_addrlen) == 0;
  freeaddrinfo(res);
  if (!ok) return false;
  std::string req = "GET /node HTTP/1.1\r\nHost: " + host + "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                    "Sec-WebSocket-Key: ZGxlZC1ub2RlLWtleS0xMg==\r\nSec-WebSocket-Version: 13\r\n\r\n";
  if (!sendAll(req.data(), req.size())) return false;
  std::string head;
  char c;
  while (head.find("\r\n\r\n") == std::string::npos) {
    if (recv(sock, &c, 1, 0) != 1) return false;
    head += c;
  }
  return head.find(" 101 ") != std::string::npos;
}

}  // namespace

int main(int argc, char **argv) {
  std::string box = "localhost:8080", id = "pc-node-1";
  for (int i = 1; i + 1 < argc; i += 2) {
    if (!std::strcmp(argv[i], "--box")) box = argv[i + 1];
    if (!std::strcmp(argv[i], "--id")) id = argv[i + 1];
  }
  std::string host = box.substr(0, box.find(':'));
  int port = box.find(':') == std::string::npos ? 80 : std::atoi(box.substr(box.find(':') + 1).c_str());
  WSADATA wsa;
  WSAStartup(MAKEWORD(2, 2), &wsa);
  Link link;
  wcue::NodeClient client(link, id, "2.0.0-dev (PC)");
  client.link = "cable (PC)";  // OPTIONS > BOX & NODES: LINK
  std::printf("WCUE LED Node (PC build) '%s' for box %s\n", id.c_str(), box.c_str());
  std::string in;
  uint32_t nextFrame = 0, lastLog = 0;
  // pixel streams in (R121): DDP 4048, Art-Net 6454
  auto udpIn = [](int p) {
    SOCKET so = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    BOOL yes = TRUE;
    setsockopt(so, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof yes);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons((u_short)p);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    bind(so, (sockaddr *)&a, sizeof a);
    u_long nb = 1;
    ioctlsocket(so, FIONBIO, &nb);
    return so;
  };
  SOCKET ddpIn = udpIn(wcue::kDdpPort), artIn = udpIn(wcue::kArtnetPort);
  // the box's sound (UDP 21332)
  SOCKET audio = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
  {
    BOOL yes = TRUE;
    setsockopt(audio, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof yes);
    sockaddr_in a{};
    a.sin_family = AF_INET;
    a.sin_port = htons(wcue::kAudioPort);
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    bind(audio, (sockaddr *)&a, sizeof a);
    u_long nb = 1;
    ioctlsocket(audio, FIONBIO, &nb);
  }
  for (;;) {
    if (!client.isConnected()) {
      if (sock != INVALID_SOCKET) closesocket(sock), sock = INVALID_SOCKET;
      if (!connectBox(host, port)) {
        std::printf("box %s not there; again in 2 s\n", box.c_str());
        std::fflush(stdout);
        std::this_thread::sleep_for(std::chrono::seconds(2));
        continue;
      }
      u_long nb = 1;
      ioctlsocket(sock, FIONBIO, &nb);
      in.clear();
      client.connected(nowMs());
      std::printf("connected to the box\n");
      std::fflush(stdout);
    }
    char buf[8192];
    int k = recv(sock, buf, sizeof buf, 0);
    if (k == 0 || (k < 0 && WSAGetLastError() != WSAEWOULDBLOCK)) {
      client.disconnected();
      std::printf("box gone: keeping the last look\n");
      continue;
    }
    if (k > 0) in.append(buf, (size_t)k);
    for (;;) {  // server frames: not masked
      if (in.size() < 2) break;
      const uint8_t *b = (const uint8_t *)in.data();
      uint8_t op = b[0] & 15;
      uint64_t n = b[1] & 127;
      size_t pos = 2;
      if (n == 126) {
        if (in.size() < 4) break;
        n = (uint64_t)b[2] << 8 | b[3], pos = 4;
      } else if (n == 127) {
        if (in.size() < 10) break;
        n = 0;
        for (int i = 0; i < 8; i++) n = n << 8 | b[2 + i];
        pos = 10;
      }
      if (in.size() < pos + n) break;
      std::string payload = in.substr(pos, (size_t)n);
      in.erase(0, pos + (size_t)n);
      if (op == 1) client.onText(payload.data(), payload.size(), nowMs());
      else if (op == 8) client.disconnected();
      else if (op == 9) wsSend(10, (const uint8_t *)payload.data(), payload.size());
    }
    uint32_t now = nowMs();
    {
      uint8_t pk[64];
      int k2 = recv(audio, (char *)pk, sizeof pk, 0);
      wcue::AudioFrame af;
      if (k2 > 0 && wcue::readAudioPacket(pk, k2, af)) {
        uint8_t b[16];
        for (int i = 0; i < 16; i++) b[i] = (uint8_t)(af.bands[i] * 255);
        wcue::setAudio(af.level * 255, b, af.beat, af.majorPeakHz, client.boxNow(now));
      }
    }
    for (int k3 = 0; k3 < 16; k3++) {  // pixel streams
      static uint8_t pk[1500];
      int n = recv(ddpIn, (char *)pk, sizeof pk, 0);
      int off, len;
      bool push;
      const uint8_t *data;
      if (n > 0 && wcue::readDdp(pk, n, off, data, len, push)) client.core().streamPixels(off, data, len, now);
      n = recv(artIn, (char *)pk, sizeof pk, 0);
      if (n >= 18 && !std::memcmp(pk, "Art-Net", 7) && pk[8] == 0 && pk[9] == 0x50) {
        int u = pk[14] | (pk[15] & 0x7f) << 8, cnt = pk[16] << 8 | pk[17];
        int start = client.core().streamUniverse();
        if (start >= 0 && u >= start && n >= 18 + cnt) client.core().streamPixels((u - start) * 510, pk + 18, cnt > 510 ? 510 : cnt, now);
      }
      if (n <= 0) break;
    }
    if ((int32_t)(now - nextFrame) >= 0) {  // 40 frames / s, as a node
      nextFrame = now + 25;
      client.frame(now);
    }
    if (now - lastLog >= 5000) {
      lastLog = now;
      const auto &f = client.core().frame();
      std::printf("matrix %d  %dx%d  %d LEDs  %d fps  %d mA%s  first LED %06lx\n", client.matrix(),
                  client.core().width(), client.core().height(), (int)f.size(), client.fps(), client.core().currentMa(),
                  client.core().limited() ? " (limited)" : "", f.empty() ? 0ul : (unsigned long)(f[0] & 0xffffff));
      std::fflush(stdout);
    }
    std::this_thread::sleep_for(std::chrono::milliseconds(2));
  }
}
