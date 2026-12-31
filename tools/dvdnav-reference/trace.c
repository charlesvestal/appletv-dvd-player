// Development tool: plays a disc with libdvdnav and prints what was read, so the
// Swift navigator can be compared with it. libdvdnav is GPL. This tool is never
// part of the app, and only its text output is used by the tests.
//
// usage: trace VIDEO_TS-parent [step ...]
// A step is TRIGGER:COMMAND.
//   TRIGGER  still  = at an infinite still
//            navN   = after N more NAV packs and the first sector that follows
//            menuN  = the same, counting only NAV packs with buttons
// Angle commands wait until a VOBU that does not end an interleaved unit. In the last
// one libdvdnav has already chosen its next read and switches a unit later than we do.
//   COMMAND  up down left right select menu titlemenu titleN angleN
#include <dvdnav/dvdnav.h>
#include <dvdnav/dvdnav_events.h>
#include <dvdread/nav_types.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t hash = 2166136261u;
static int blocks = 0;

static void flush_blocks(void) {
    if (blocks) printf("  data %d %08x\n", blocks, hash);
    blocks = 0;
    hash = 2166136261u;
}

static const char *domain(dvdnav_t *nav) {
    if (dvdnav_is_domain_vmgm(nav)) return "vmgm";
    if (dvdnav_is_domain_vtsm(nav)) return "vtsm";
    if (dvdnav_is_domain_vts(nav)) return "title";
    return "fp";
}

static void command(dvdnav_t *nav, const char *name) {
    pci_t *pci = dvdnav_get_current_nav_pci(nav);
    int ok = 0, menu = pci->hli.hl_gi.btn_ns > 0;
    if (!strcmp(name, "up")) ok = dvdnav_upper_button_select(nav, pci);
    else if (!strcmp(name, "down")) ok = dvdnav_lower_button_select(nav, pci);
    else if (!strcmp(name, "left")) ok = dvdnav_left_button_select(nav, pci);
    else if (!strcmp(name, "right")) ok = dvdnav_right_button_select(nav, pci);
    else if (!strcmp(name, "select")) ok = dvdnav_button_activate(nav, pci);
    else if (!strcmp(name, "menu")) ok = dvdnav_menu_call(nav, DVD_MENU_Root);
    else if (!strcmp(name, "titlemenu")) ok = dvdnav_menu_call(nav, DVD_MENU_Title);
    else if (!strncmp(name, "title", 5)) ok = dvdnav_title_play(nav, atoi(name + 5));
    else if (!strncmp(name, "angle", 5)) ok = dvdnav_angle_change(nav, atoi(name + 5));
    (void)ok;
    int32_t button = 0;
    dvdnav_get_current_highlight(nav, &button);
    printf("command %s button=%d\n", name, menu ? button : 0);
}

int main(int argc, char **argv) {
    if (argc < 2) return 2;
    dvdnav_t *nav = NULL;
    if (dvdnav_open(&nav, argv[1]) != DVDNAV_STATUS_OK) return 1;
    dvdnav_set_readahead_flag(nav, 0);
    dvdnav_set_PGC_positioning_flag(nav, 1);
    dvdnav_menu_language_select(nav, "en");
    dvdnav_audio_language_select(nav, "en");
    dvdnav_spu_language_select(nav, "en");

    int step = 2, navs = 0, menus = 0, unit_end = 0, total = 0, idle = 0;
    uint8_t buffer[2048];
    while (total < 200 && idle < 1000) {
        int32_t event = 0, length = 0;
        if (dvdnav_get_next_block(nav, buffer, &event, &length) != DVDNAV_STATUS_OK) {
            flush_blocks();
            printf("error %s\n", dvdnav_err_to_string(nav));
            break;
        }
        idle++;
        if (event == DVDNAV_BLOCK_OK) {
            idle = 0;
            blocks++;
            for (int i = 0; i < 2048; i++) hash = (hash ^ buffer[i]) * 16777619u;
            if (blocks == 1 && step < argc && !(unit_end && strstr(argv[step], ":angle"))
                && ((!strncmp(argv[step], "nav", 3) && navs >= atoi(argv[step] + 3))
                    || (!strncmp(argv[step], "menu", 4) && menus >= atoi(argv[step] + 4)))) {
                command(nav, strchr(argv[step], ':') + 1);
                step++; navs = 0; menus = 0;
            }
        } else if (event == DVDNAV_NAV_PACKET) {
            idle = 0;
            flush_blocks();
            pci_t *pci = dvdnav_get_current_nav_pci(nav);
            int32_t button = 0, title = 0, part = 0;
            dvdnav_get_current_highlight(nav, &button);
            dvdnav_current_title_info(nav, &title, &part);
            printf("nav %s lbn=%u buttons=%d button=%d audio=%d\n", domain(nav), pci->pci_gi.nv_pck_lbn,
                   pci->hli.hl_gi.btn_ns, pci->hli.hl_gi.btn_ns ? button : 0,
                   dvdnav_get_active_audio_stream(nav));
            navs++; total++;
            unit_end = (dvdnav_get_current_nav_dsi(nav)->sml_pbi.category & 0x5000) == 0x5000;
            if (dvdnav_get_current_nav_pci(nav)->hli.hl_gi.btn_ns > 0) menus++;
        } else if (event == DVDNAV_STILL_FRAME) {
            flush_blocks();
            int still = ((dvdnav_still_event_t *)buffer)->length;
            printf("still %d\n", still);
            if (still != 0xff) { dvdnav_still_skip(nav); continue; }
            if (step >= argc || strncmp(argv[step], "still", 5)) { printf("end\n"); break; }
            command(nav, strchr(argv[step], ':') + 1);
            step++; navs = 0; menus = 0;
        } else if (event == DVDNAV_WAIT) {
            dvdnav_wait_skip(nav);
        } else if (event == DVDNAV_STOP) {
            flush_blocks();
            printf("stop\n");
            break;
        }
    }
    dvdnav_close(nav);
    return 0;
}
