/* Host test for main/ota_guard_logic.h. Build and run: ./run.sh */
#include <stdio.h>

#include "ota_guard_logic.h"

static int failures = 0;

#define CHECK(cond) do { \
    if (!(cond)) { printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #cond); failures++; } \
} while (0)

/* Boots a new image that never gets confirmed, on a bootloader without
 * rollback support. Returns the number of boots until it is given up. */
static int boots_until_give_up(void) {
    for (int boot = 1; boot < 100; boot++)
        if (ota_guard_decide(true, boot, "old", "new") == OTA_GUARD_GIVE_UP) return boot;
    return -1;
}

int main(void) {
    /* Normal boots: USB-flashed, or confirmed long ago */
    CHECK(ota_guard_decide(false, 1, "", "a") == OTA_GUARD_NONE);

    /* First boot of an update */
    CHECK(ota_guard_decide(true, 1, "old", "new") == OTA_GUARD_TRIAL);
    /* Installed by a firmware that left no id */
    CHECK(ota_guard_decide(true, 1, "", "new") == OTA_GUARD_TRIAL);
    /* The same image installed again is an update like any other */
    CHECK(ota_guard_decide(true, 1, "same", "same") == OTA_GUARD_TRIAL);

    /* A power cut or two is tolerated, a boot loop is not */
    CHECK(boots_until_give_up() == OTA_GUARD_MAX_BOOTS + 1);

    /* Back on the image that installed the update */
    CHECK(ota_guard_decide(false, 1, "old", "old") == OTA_GUARD_ROLLED_BACK);
    /* A leftover id of some other image means nothing */
    CHECK(ota_guard_decide(false, 1, "old", "other") == OTA_GUARD_NONE);

    if (failures) { printf("%d check(s) failed\n", failures); return 1; }
    printf("ota_guard: all checks passed\n");
    return 0;
}
