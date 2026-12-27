#ifndef OTA_GUARD_H
#define OTA_GUARD_H

#include <stdbool.h>

/* Returns to the previous firmware when an OTA update turns out to be broken.
 *
 * A new image runs on trial until it has been up for a minute after its first
 * MQTT connect: from then on another update can reach it. Until then
 *  - any reboot (crash, watchdog, power cut) makes the bootloader start the
 *    previous image again. Bootloaders flashed before rollback was enabled
 *    cannot do that, OTA does not replace them; there the image itself gives
 *    up after a few boots, which covers everything but a crash before
 *    ota_guard_boot();
 *  - no MQTT within 15 minutes rolls back as well.
 * The previous image then reports restart reason "ota_rollback".
 *
 * Images flashed over USB are never on trial. */

/* Call once, after NVS is up and before restart_reason is read. busy() delays
 * a rollback, e.g. during a vend. May not return (rollback). */
void ota_guard_boot(bool (*busy)(void));

/* MQTT is connected. */
void ota_guard_online(void);

/* Ends the trial now. An unconfirmed image must not start another update. */
void ota_guard_confirm(void);

/* An update was written and the device is about to reboot into it. */
void ota_guard_update_installed(void);

#endif
