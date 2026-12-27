#include "ota_guard.h"
#include "ota_guard_logic.h"

#include <esp_app_desc.h>
#include <esp_log.h>
#include <esp_ota_ops.h>
#include <esp_timer.h>
#include <freertos/FreeRTOS.h>
#include <freertos/task.h>
#include <nvs.h>

#include "restart.h"

#define TAG "ota_guard"

#define K_PREV   "ota_prev"    /* image that installed the pending update */
#define K_BOOTS  "ota_boots"   /* boots of the unconfirmed image */

#define CONFIRM_AFTER_US   (60 * 1000000LL)
#define ONLINE_DEADLINE_US (15 * 60 * 1000000LL)
#define RETRY_US           (30 * 1000000LL)

static bool (*s_busy)(void) = NULL;
static volatile bool s_trial = false;
static esp_timer_handle_t s_confirm_timer = NULL;
static esp_timer_handle_t s_deadline_timer = NULL;

static void image_id(char *dst, size_t len) {
    esp_app_get_elf_sha256(dst, len);
}

static void clear_keys(void) {
    nvs_handle_t h;
    if (nvs_open("vmflow", NVS_READWRITE, &h) != ESP_OK) return;
    nvs_erase_key(h, K_PREV);
    nvs_erase_key(h, K_BOOTS);
    nvs_commit(h);
    nvs_close(h);
}

/* Own task: checking the previous image needs more stack than the esp_timer
 * and main tasks have. */
static void roll_back_task(void *arg) {
    ESP_LOGE(TAG, "%s: returning to the previous firmware", (const char *) arg);
    esp_err_t err = esp_ota_mark_app_invalid_rollback();
    if (err == ESP_OK) tracked_restart("ota_rollback");

    /* No other bootable image: keep this one. */
    ESP_LOGE(TAG, "rollback not possible: %s", esp_err_to_name(err));
    ota_guard_confirm();
    vTaskDelete(NULL);
}

static bool roll_back(const char *why) {
    return xTaskCreate(roll_back_task, "ota_rollback", 6144, (void *) why, 5, NULL) == pdPASS;
}

void ota_guard_confirm(void) {
    if (!s_trial) return;
    esp_err_t err = esp_ota_mark_app_valid_cancel_rollback();
    if (err != ESP_OK) {
        /* Carry on: the image works, a reboot now would not help it. */
        ESP_LOGE(TAG, "confirming the firmware failed: %s", esp_err_to_name(err));
    }
    s_trial = false;
    if (s_confirm_timer) esp_timer_stop(s_confirm_timer);
    if (s_deadline_timer) esp_timer_stop(s_deadline_timer);
    clear_keys();
    ESP_LOGW(TAG, "new firmware confirmed");
}

static void confirm_cb(void *arg) {
    ota_guard_confirm();
}

static void deadline_cb(void *arg) {
    if (!s_trial) return;
    if (esp_timer_is_active(s_confirm_timer) || (s_busy && s_busy())) {
        esp_timer_start_once(s_deadline_timer, RETRY_US);
        return;
    }
    if (!roll_back("no MQTT connection since the update")) {
        esp_timer_start_once(s_deadline_timer, RETRY_US);
    }
}

void ota_guard_online(void) {
    /* From the first connect on; a later disconnect is not held against it. */
    if (s_trial && !esp_timer_is_active(s_confirm_timer)) {
        esp_timer_start_once(s_confirm_timer, CONFIRM_AFTER_US);
    }
}

void ota_guard_update_installed(void) {
    char id[17];
    image_id(id, sizeof(id));
    nvs_handle_t h;
    if (nvs_open("vmflow", NVS_READWRITE, &h) != ESP_OK) return;
    nvs_set_str(h, K_PREV, id);
    nvs_erase_key(h, K_BOOTS);
    nvs_commit(h);
    nvs_close(h);
}

void ota_guard_boot(bool (*busy)(void)) {
    s_busy = busy;

    /* PENDING_VERIFY: set by a bootloader with rollback support.
     * NEW: still untouched, so the bootloader has none. */
    esp_ota_img_states_t state;
    bool unconfirmed = esp_ota_get_state_partition(esp_ota_get_running_partition(), &state) == ESP_OK
                       && (state == ESP_OTA_IMG_PENDING_VERIFY || state == ESP_OTA_IMG_NEW);

    char prev[17] = "", running[17];
    uint32_t boots = 1;
    image_id(running, sizeof(running));

    nvs_handle_t h;
    if (nvs_open("vmflow", NVS_READWRITE, &h) == ESP_OK) {
        size_t len = sizeof(prev);
        if (nvs_get_str(h, K_PREV, prev, &len) != ESP_OK) prev[0] = '\0';
        if (unconfirmed) {
            uint32_t n = 0;
            nvs_get_u32(h, K_BOOTS, &n);
            boots = n + 1;
            nvs_set_u32(h, K_BOOTS, boots);
            nvs_commit(h);
        }
        nvs_close(h);
    }

    switch (ota_guard_decide(unconfirmed, boots, prev, running)) {
    case OTA_GUARD_NONE:
        return;

    case OTA_GUARD_ROLLED_BACK:
        ESP_LOGE(TAG, "the last update was rolled back");
        clear_keys();
        if (nvs_open("vmflow", NVS_READWRITE, &h) == ESP_OK) {
            nvs_set_str(h, "restart_reason", "ota_rollback");
            nvs_commit(h);
            nvs_close(h);
        }
        return;

    case OTA_GUARD_GIVE_UP:
        s_trial = true;
        /* Wait here, the rest of the boot is what may be crashing. Returns
         * only when there is nothing to go back to. */
        if (roll_back("too many restarts since the update")) {
            while (s_trial) vTaskDelay(pdMS_TO_TICKS(100));
        }
        s_trial = false;
        return;

    case OTA_GUARD_TRIAL:
        break;
    }

    ESP_LOGW(TAG, "new firmware on trial (boot %u)", (unsigned) boots);
    const esp_timer_create_args_t confirm_args  = { .callback = confirm_cb,  .name = "ota_confirm" };
    const esp_timer_create_args_t deadline_args = { .callback = deadline_cb, .name = "ota_deadline" };
    if (esp_timer_create(&confirm_args, &s_confirm_timer) != ESP_OK ||
        esp_timer_create(&deadline_args, &s_deadline_timer) != ESP_OK) {
        ESP_LOGE(TAG, "no memory for the trial timers");
        return;
    }
    s_trial = true;
    esp_timer_start_once(s_deadline_timer, ONLINE_DEADLINE_US);
}
