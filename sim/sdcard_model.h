// mach68 -- for the benches: an SD card in SPI mode at the pins, from an
// image in memory. Copied from mach65 (sim/iop_tb.cpp's Card, Machdyne's
// own, at ee790d0), made a template over the top module.
// Sources: the SD Physical Layer Simplified Specification, chapter 7 (the
// commands the firmware's sd.c uses, and their answers).
#ifndef M68_SDCARD_MODEL_H
#define M68_SDCARD_MODEL_H
#include <cstdint>
#include <cstring>
#include <vector>
#include <deque>

template <class T> struct Card {
    T *top = nullptr;
    std::vector<uint8_t> img;
    std::deque<uint8_t> out;
    uint8_t cmd[6]; int ncmd = 0;
    int sck_p = 0, bits = 0; uint8_t sh_in = 0, sh_out = 0xff;
    bool idle = true, acmd = false; int tries = 0;
    long blocks = 0, errors = 0, wblocks = 0;
    int wstate = 0, wn = 0; uint32_t wlba = 0; uint8_t wbuf[514];    // a block being written: 1 waiting for its start token, 2 taking its bytes
    void command() {
        int c = cmd[0] & 0x3f;
        uint32_t arg = ((uint32_t)cmd[1] << 24) | (cmd[2] << 16) | (cmd[3] << 8) | cmd[4];
        out.push_back(0xff);                    // a byte's pause before the answer
        if (acmd && c == 41) { if (++tries >= 3) idle = false; out.push_back(idle ? 1 : 0); acmd = false; return; }
        acmd = false;
        switch (c) {
        case 0: idle = true; tries = 0; out.push_back(1); break;
        case 8: out.push_back(1); out.push_back(0); out.push_back(0); out.push_back(1); out.push_back(cmd[4]); break;
        case 55: acmd = true; out.push_back(idle ? 1 : 0); break;
        case 58: out.push_back(idle ? 1 : 0); out.push_back(0xc0); out.push_back(0xff); out.push_back(0x80); out.push_back(0); break;
        case 16: out.push_back(0); break;
        case 9: {
            static const uint8_t csd[16] = { 0x40, 0x0e, 0, 0x32, 0x5b, 0x59, 0, 0, 0x3f, 0xff, 0x7f, 0x80, 0x0a, 0x40, 0, 1 };
            out.push_back(0); out.push_back(0xff); out.push_back(0xfe);
            for (int i = 0; i < 16; i++) out.push_back(csd[i]);
            out.push_back(0); out.push_back(0); break; }
        case 17: {
            if (idle || (size_t)arg * 512 + 512 > img.size()) { out.push_back(idle ? 5 : 0x40); errors++; break; }
            out.push_back(0); out.push_back(0xff); out.push_back(0xff); out.push_back(0xfe);
            for (int i = 0; i < 512; i++) out.push_back(img[(size_t)arg * 512 + i]);
            out.push_back(0); out.push_back(0); blocks++; break; }
        case 24:
            if (idle || (size_t)arg * 512 + 512 > img.size()) { out.push_back(idle ? 5 : 0x40); errors++; break; }
            out.push_back(0); wstate = 1; wlba = arg; break;
        default: out.push_back(idle ? 5 : 4); break;    // illegal command
        }
    }
    // after each of our clocks: the pins
    void step() {
        int sck = top->sd_sck;
        if (top->sd_ss) { ncmd = 0; bits = 0; sck_p = sck; top->sd_miso = 1; if (wstate) { errors++; wstate = 0; } return; }
        if (sck && !sck_p) {                    // rising: the card takes a bit
            sh_in = (uint8_t)((sh_in << 1) | top->sd_mosi);
            if (++bits == 8) {
                bits = 0;
                if (wstate == 1 && !ncmd) { if (sh_in == 0xfe) { wstate = 2; wn = 0; } else if (sh_in != 0xff) { errors++; wstate = 0; } }
                else if (wstate == 2) {
                    wbuf[wn++] = sh_in;
                    if (wn == 514) {        // the block and its two check bytes: accepted, busy for a while, done
                        memcpy(&img[(size_t)wlba * 512], wbuf, 512); wblocks++; wstate = 0;
                        out.push_back(0x05); for (int i = 0; i < 6; i++) out.push_back(0x00);
                    }
                }
                else if (ncmd || (sh_in & 0xc0) == 0x40) { cmd[ncmd++] = sh_in; if (ncmd == 6) { ncmd = 0; command(); } }
            }
        }
        if (!sck && sck_p) {                    // falling: the card sets the next bit
            if (bits == 0) { if (out.empty()) sh_out = 0xff; else { sh_out = out.front(); out.pop_front(); } }
            else sh_out = (uint8_t)(sh_out << 1);
        }
        top->sd_miso = (sh_out >> 7) & 1;
        sck_p = sck;
    }
};

#endif
