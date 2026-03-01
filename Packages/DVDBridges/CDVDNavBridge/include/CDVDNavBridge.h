#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CDVDNavHandle CDVDNavHandle;

typedef struct {
    void *context;
    int (*seek)(void *context, uint64_t offset);
    int (*read)(void *context, void *buffer, int count);
} CDVDNavStreamCallbacks;

CDVDNavHandle *cdvdnav_open(CDVDNavStreamCallbacks callbacks);
void cdvdnav_close(CDVDNavHandle *handle);
int cdvdnav_get_next_block(CDVDNavHandle *handle, uint8_t *buf, int32_t *outEvent, int32_t *outLen);
int cdvdnav_upper_button(CDVDNavHandle *handle);
int cdvdnav_lower_button(CDVDNavHandle *handle);
int cdvdnav_left_button(CDVDNavHandle *handle);
int cdvdnav_right_button(CDVDNavHandle *handle);
int cdvdnav_activate_button(CDVDNavHandle *handle);
int cdvdnav_call_menu(CDVDNavHandle *handle);
int cdvdnav_still_skip(CDVDNavHandle *handle);
int cdvdnav_wait_skip(CDVDNavHandle *handle);
int cdvdnav_get_angle_info(CDVDNavHandle *handle, int32_t *current, int32_t *count);
int cdvdnav_set_angle(CDVDNavHandle *handle, int32_t angle);
int8_t cdvdnav_get_active_audio(CDVDNavHandle *handle);
int8_t cdvdnav_get_active_spu(CDVDNavHandle *handle);
int cdvdnav_is_domain_menu(CDVDNavHandle *handle);

#ifdef __cplusplus
}
#endif
