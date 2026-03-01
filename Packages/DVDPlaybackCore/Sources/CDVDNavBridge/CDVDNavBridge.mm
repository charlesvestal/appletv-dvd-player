#include "CDVDNavBridge.h"
#include <stdlib.h>

struct CDVDNavHandle {
    void *nav; // Will be dvdnav_t* when libraries are available
};

CDVDNavHandle *cdvdnav_open(CDVDNavStreamCallbacks callbacks) {
    // TODO: implement with real libdvdnav
    return NULL;
}

void cdvdnav_close(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    if (handle) free(handle);
}

int cdvdnav_get_next_block(CDVDNavHandle *handle, uint8_t *buf, int32_t *outEvent, int32_t *outLen) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_upper_button(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_lower_button(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_left_button(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_right_button(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_activate_button(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_call_menu(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_still_skip(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_wait_skip(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_get_angle_info(CDVDNavHandle *handle, int32_t *current, int32_t *count) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_set_angle(CDVDNavHandle *handle, int32_t angle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int8_t cdvdnav_get_active_audio(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int8_t cdvdnav_get_active_spu(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}

int cdvdnav_is_domain_menu(CDVDNavHandle *handle) {
    // TODO: implement with real libdvdnav
    return -1;
}
