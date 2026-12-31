// Development tool: runs random VM commands through libdvdnav's evaluator and prints
// the results, for testing DVDKit. Not part of the app (libdvdnav is GPL).
//
// Output lines:
//   R                      reset registers: GPRM[i] = i * 0x0111, SPRM as below
//   <command> <link> <data1> <data2> <data3> <GPRM 0-15> <SPRM 1 2 3 8>   (all hex)
// link is 0 when the command does not link or jump.
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/time.h>
#include <dvdread/ifo_types.h>
#include "decoder.h"

static uint32_t state = 12345;
static uint32_t rnd(uint32_t n) { state = state * 1664525u + 1013904223u; return (state >> 8) % n; }
static uint8_t any_reg(void) {
    static const uint8_t sprm[] = {1, 2, 3, 4, 5, 6, 7, 8, 14, 20};
    return rnd(3) ? rnd(16) : 0x80 | sprm[rnd(10)];
}
static uint8_t small(void) { return rnd(3) ? rnd(20) : rnd(256); }

int main(void) {
    static const uint8_t links[] = {1, 1, 1, 4, 5, 6, 7}, jumps[] = {1, 2, 3, 5, 6, 6, 8, 8};
    static const uint8_t subs[] = {0, 1, 2, 3, 5, 6, 7, 9, 10, 11, 12, 13, 16};
    static const uint8_t ops[] = {0, 1, 2, 3, 4, 5, 6, 7, 9, 10, 11};
    registers_t r;
    for (int n = 0; n < 3000; n++) {
        if (n % 15 == 0) {
            memset(&r, 0, sizeof r);
            for (int i = 0; i < 16; i++) r.GPRM[i] = i * 0x0111;
            r.SPRM[1] = 15; r.SPRM[2] = 62; r.SPRM[3] = 1; r.SPRM[4] = 1; r.SPRM[5] = 1; r.SPRM[7] = 1;
            r.SPRM[8] = 1 << 10; r.SPRM[14] = 0x100; r.SPRM[20] = 1;
            puts("R");
        }
        vm_cmd_t c;
        uint8_t *b = c.bytes;
        for (int i = 0; i < 8; i++) b[i] = small();
        int type = 1 + rnd(6), direct = rnd(2), compare = rnd(2) ? rnd(8) : 0, compare_direct = rnd(2), sub = 0;
        b[0] = type << 5 | direct << 4;
        if (type == 1) {
            sub = direct ? jumps[rnd(8)] : links[rnd(7)];
            if (direct) {
                compare_direct = 0; b[6] = any_reg(); b[7] = any_reg();
            } else {
                b[3] = any_reg(); if (!compare_direct) b[5] = any_reg(); b[6] = rnd(8) << 2 | (b[6] & 1);
                if (sub == 1) b[7] = subs[rnd(13)];
                compare = 0;
            }
        } else if (type == 2) {
            b[0] |= rnd(3) ? 1 : 6;
            compare_direct = 0; b[6] = any_reg(); b[7] = any_reg();
            if ((b[0] & 15) == 6 && !direct) b[5] = rnd(16);
            if ((b[0] & 15) == 1) for (int i = 3; i < 6; i++) b[i] = (rnd(2) << 7) | rnd(16);
        } else if (type == 3) {
            b[0] |= ops[rnd(11)]; b[3] = rnd(16); b[2] = any_reg();
            if (!direct) b[5] = any_reg();
            if (!compare_direct) b[7] = any_reg();
            if (compare == 0 && rnd(2)) { sub = links[rnd(7)]; if (sub == 1) b[7] = subs[rnd(13)]; }
        } else {
            b[0] |= ops[rnd(11)]; sub = rnd(16);
            if (!direct) b[3] = any_reg();
            if (type == 4) { if (!compare_direct) b[5] = any_reg(); }
            else if (direct) { b[4] = any_reg(); b[5] = any_reg(); }
            else { b[2] = any_reg(); if (!compare_direct) b[5] = any_reg(); }
            b[7] = subs[rnd(13)]; b[6] = rnd(8) << 2;
        }
        b[1] = compare_direct << 7 | compare << 4 | sub;
        link_t link = {0};
        int linked = vmEval_CMD(&c, 1, &r, &link);
        for (int i = 0; i < 8; i++) printf("%02x", b[i]);
        if (linked) printf(" %x %x %x %x", link.command, link.data1, link.data2, link.data3);
        else printf(" 0 0 0 0");
        printf(" ");
        for (int i = 0; i < 16; i++) printf("%04x", r.GPRM[i]);
        printf(" %x %x %x %x\n", r.SPRM[1], r.SPRM[2], r.SPRM[3], r.SPRM[8]);
    }
    return 0;
}
