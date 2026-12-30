// The pair of sockets on the own address that libcurl makes to look up a name, and the UDP socket of a game (w64/net.c).
#include "../../w64/net.c"
#define OK(e) do { if (!(e)) { printf("failed: %s (%d)\n", #e, w_wsock32_WSAGetLastError()); return 1; } } while (0)
int main(void) {
    // Negotiated version, highest version and x64 WSADATA fields from Windows.
    const uint16_t versions[][2] = {{1, 1}, {0x101, 0x101}, {0x201, 0x101}, {2, 2},
                                     {0x102, 0x102}, {0x202, 0x202}, {0x302, 0x202}, {3, 0x202}, {0, 0x202}};
    for (unsigned i = 0; i < sizeof versions / sizeof *versions; i++) {
        uint8_t data[409] = {[408] = 0x7f};
        uint16_t v = versions[i][0], selected = versions[i][1];
        OK(w_wsock32_WSAStartup(v, data) == (v ? 0 : 10092));
        OK(!memcmp(data, &selected, 2) && data[2] == 2 && data[3] == 2);
        OK(!memcmp(data + 4, (selected & 255) == 1 ? "\xff\x7f\xbb\xff" : "\0\0\0\0", 4));
        OK(!strcmp((char *)data + 16, "WinSock 2.0") && !strcmp((char *)data + 273, "Running"));
        OK(data[408] == 0x7f);
        if (v) OK(!w_wsock32_WSACleanup());
    }
    uint8_t a[16] = {2, 0, 0, 0, 127, 0, 0, 1}, any[16] = {2}; int n = 16; uint32_t on = 1; char got[4] = {0};
    uint64_t l = w_wsock32_socket(2, 1, 6), c = w_wsock32_socket(2, 1, 6), s, u = w_wsock32_socket(2, 2, 17); OK(l != ~0ull && c != ~0ull && u != ~0ull);
    OK(!w_wsock32_setsockopt(l, 0xffff, ~4, &on, 4));                /* SO_EXCLUSIVEADDRUSE */
    OK(!w_wsock32_bind(l, a, 16)); OK(!w_wsock32_getsockname(l, a, &n)); OK(!w_wsock32_listen(l, 1)); OK(!w_wsock32_connect(c, a, 16));
    OK(!w_wsock32_ioctlsocket(l, 0x8004667e, &on)); wpoll p = {.fd = l, .ev = 0x100}; OK(w_wsock32_WSAPoll(&p, 1, 1000) == 1);
    OK((s = w_wsock32_accept(l, 0, 0)) != ~0ull); OK(w_wsock32_send(c, "abc", 3, 0) == 3); OK(w_wsock32_recv(s, got, 3, 0) == 3 && !memcmp(got, "abc", 3));
    OK(!w_wsock32_bind(u, any, 16)); puts("passed"); return 0; }
