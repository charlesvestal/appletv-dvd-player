#include "CDVDNavBridge.h"
#include <dvdnav/dvdnav.h>
#include <stdlib.h>
#include <string.h>

struct CDVDNavHandle {
    dvdnav_t *nav;
    CDVDNavStreamCallbacks *callbacks; // heap-allocated copy
};

// Stream callbacks forwarding to the user-provided function pointers
static int stream_seek(void *p_stream, uint64_t i_pos) {
    CDVDNavStreamCallbacks *cb = (CDVDNavStreamCallbacks *)p_stream;
    return cb->seek(cb->context, i_pos);
}

static int stream_read(void *p_stream, void *buffer, int i_read) {
    CDVDNavStreamCallbacks *cb = (CDVDNavStreamCallbacks *)p_stream;
    return cb->read(cb->context, buffer, i_read);
}

CDVDNavHandle *cdvdnav_open(CDVDNavStreamCallbacks callbacks) {
    CDVDNavHandle *handle = (CDVDNavHandle *)calloc(1, sizeof(CDVDNavHandle));
    if (!handle) return NULL;

    // Copy callbacks to heap so they outlive this call
    handle->callbacks = (CDVDNavStreamCallbacks *)malloc(sizeof(CDVDNavStreamCallbacks));
    if (!handle->callbacks) { free(handle); return NULL; }
    memcpy(handle->callbacks, &callbacks, sizeof(CDVDNavStreamCallbacks));

    dvdnav_stream_cb stream_cb = {
        .pf_seek  = stream_seek,
        .pf_read  = stream_read,
        .pf_readv = NULL,
    };

    if (dvdnav_open_stream(&handle->nav, handle->callbacks, &stream_cb) != DVDNAV_STATUS_OK) {
        free(handle->callbacks);
        free(handle);
        return NULL;
    }

    // Configure for optimal playback
    dvdnav_set_readahead_flag(handle->nav, 1);
    dvdnav_set_PGC_positioning_flag(handle->nav, 1);
    dvdnav_set_region_mask(handle->nav, 0x00); // all regions
    dvdnav_menu_language_select(handle->nav, (char *)"en");
    dvdnav_audio_language_select(handle->nav, (char *)"en");
    dvdnav_spu_language_select(handle->nav, (char *)"en");

    return handle;
}

void cdvdnav_close(CDVDNavHandle *handle) {
    if (!handle) return;
    if (handle->nav) dvdnav_close(handle->nav);
    free(handle->callbacks);
    free(handle);
}

int cdvdnav_get_next_block(CDVDNavHandle *handle, uint8_t *buf, int32_t *outEvent, int32_t *outLen) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_get_next_block(handle->nav, buf, outEvent, outLen) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_upper_button(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_upper_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_lower_button(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_lower_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_left_button(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_left_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_right_button(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_right_button_select(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_activate_button(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    pci_t *pci = dvdnav_get_current_nav_pci(handle->nav);
    return dvdnav_button_activate(handle->nav, pci) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_call_menu(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_menu_call(handle->nav, DVD_MENU_Root) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_still_skip(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_still_skip(handle->nav) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_wait_skip(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_wait_skip(handle->nav) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_get_angle_info(CDVDNavHandle *handle, int32_t *current, int32_t *count) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_get_angle_info(handle->nav, current, count) == DVDNAV_STATUS_OK ? 0 : -1;
}

int cdvdnav_set_angle(CDVDNavHandle *handle, int32_t angle) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_angle_change(handle->nav, angle) == DVDNAV_STATUS_OK ? 0 : -1;
}

int8_t cdvdnav_get_active_audio(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_get_active_audio_stream(handle->nav);
}

int8_t cdvdnav_get_active_spu(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return -1;
    return dvdnav_get_active_spu_stream(handle->nav);
}

int cdvdnav_is_domain_menu(CDVDNavHandle *handle) {
    if (!handle || !handle->nav) return 0;
    return dvdnav_is_domain_vmgm(handle->nav) || dvdnav_is_domain_vtsm(handle->nav);
}
