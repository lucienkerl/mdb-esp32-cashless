#ifndef OTA_GUARD_LOGIC_H
#define OTA_GUARD_LOGIC_H

#include <stdbool.h>
#include <stdint.h>
#include <string.h>

/* Boot decision of ota_guard.c. No ESP-IDF in here, so the host test
 * (test/ota_guard) runs the real code. */

/* Boots an unconfirmed image gets before it is given up. Only reached with a
 * bootloader that has no rollback support (boards flashed before it was
 * enabled): the current one already returns to the old image on the second
 * boot. More than one, because a power cut is not the firmware's fault. */
#define OTA_GUARD_MAX_BOOTS 3

typedef enum {
    OTA_GUARD_NONE,         /* nothing to do */
    OTA_GUARD_TRIAL,        /* new image: confirm it or roll back */
    OTA_GUARD_GIVE_UP,      /* new image keeps rebooting: roll back now */
    OTA_GUARD_ROLLED_BACK,  /* the image before the update runs again */
} ota_guard_action_t;

/* unconfirmed: the running image was installed by OTA and never confirmed.
 * boots:       boots of that image so far, this one included.
 * prev:        id of the image that installed the last update, "" if none is
 *              pending.
 * running:     id of the running image. */
static inline ota_guard_action_t ota_guard_decide(bool unconfirmed, uint32_t boots,
                                                  const char *prev, const char *running) {
    if (unconfirmed) return boots > OTA_GUARD_MAX_BOOTS ? OTA_GUARD_GIVE_UP : OTA_GUARD_TRIAL;
    if (prev[0] && strcmp(prev, running) == 0) return OTA_GUARD_ROLLED_BACK;
    return OTA_GUARD_NONE;
}

#endif
