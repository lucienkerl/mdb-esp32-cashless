/*
 * Hardware test for the SIM7080G LTE add-on module on the WROOM-1U board.
 *
 * The module (kicad/lte-addon-sim7080g) plugs into the mainboard's J2:
 *   J2.1 GPIO42  DETECT  (10k pull-up on the module)
 *   J2.2 GPIO41  PWRKEY  (GPIO high = key pressed, via Q3)
 *   J2.3 GPIO40  ESP TX -> modem UART1_RXD
 *   J2.4 GPIO39  modem UART1_TXD -> ESP RX
 *
 * This firmware does not need a backend, a claim or a captive portal. At
 * boot it runs every check once and prints a PASS/FAIL report on the USB
 * console, then drops into an interactive AT terminal (type AT commands
 * directly; lines starting with '!' are commands of this tool, see !help).
 *
 * Data is tested over the modem's internal IP stack (CNACT, DNS, ping,
 * TCP), which is enough to prove supply, UART, SIM, RF and the APN. The
 * host PPP path is what the production firmware uses on top.
 *
 * Only core ESP-IDF components: builds offline, no component registry.
 * Output to the user is German (the person testing the boards is).
 */
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

#include "freertos/FreeRTOS.h"
#include "freertos/task.h"
#include "freertos/queue.h"
#include "driver/gpio.h"
#include "driver/uart.h"
#include "driver/usb_serial_jtag.h"
#include "driver/usb_serial_jtag_vfs.h"
#include "esp_timer.h"
#include "esp_system.h"
#include "nvs_flash.h"
#include "nvs.h"
#include "sdkconfig.h"

#define FW_VERSION       "1.1"

#define PIN_BOARD_ID     GPIO_NUM_3    /* 10k pull-down on the WROOM-1U PCB */
#define PIN_DETECT       GPIO_NUM_42
#define PIN_PWRKEY       GPIO_NUM_41
#define PIN_TX           GPIO_NUM_40
#define PIN_RX           GPIO_NUM_39

#define MODEM_UART       UART_NUM_2
#define MODEM_BAUD       115200
#define LINE_MAX_LEN     256

/* ------------------------------------------------------------------ */
/* State                                                               */
/* ------------------------------------------------------------------ */

static QueueHandle_t s_lines;            /* modem lines while capturing */
static volatile bool s_capture = true;   /* false = terminal mode, print */
static volatile uint32_t s_rx_bytes;     /* raw bytes from the modem */
static volatile uint32_t s_rx_bad;       /* of which not printable */
static int s_baud = MODEM_BAUD;

static char s_apn[64];
static char s_pin[16];
static int  s_mode = 3;                  /* CMNB: 1 Cat-M, 2 NB-IoT, 3 both */
static char s_cfg_source[48] = "Standard";

static int s_vbat_min = 0;               /* lowest AT+CBC seen, mV */

typedef enum { R_PASS, R_WARN, R_FAIL, R_SKIP } res_t;
typedef struct {
    char name[28];
    res_t r;
    char detail[120];
} result_t;
static result_t s_res[24];
static int s_nres;

/* ------------------------------------------------------------------ */
/* Helpers                                                             */
/* ------------------------------------------------------------------ */

static int64_t now_ms(void) { return esp_timer_get_time() / 1000; }

static void result(const char *name, res_t r, const char *fmt, ...)
{
    static const char *tag[] = { "[ OK  ]", "[WARN ]", "[FEHLER]", "[ --  ]" };
    if (s_nres < (int)(sizeof(s_res) / sizeof(s_res[0]))) {
        result_t *e = &s_res[s_nres++];
        strlcpy(e->name, name, sizeof(e->name));
        e->r = r;
        va_list ap;
        va_start(ap, fmt);
        vsnprintf(e->detail, sizeof(e->detail), fmt, ap);
        va_end(ap);
        printf("\n%s %-22s %s\n\n", tag[r], e->name, e->detail);
    }
}

static void section(const char *title)
{
    printf("\n---- %s ----\n", title);
}

/* Pointer to the text after `prefix` inside `buf`, or NULL. */
static const char *after(const char *buf, const char *prefix)
{
    const char *p = strstr(buf, prefix);
    return p ? p + strlen(prefix) : NULL;
}

/* Copies the first line of s (up to \n) into out. */
static void first_line(const char *s, char *out, size_t len)
{
    size_t i = 0;
    while (s && s[i] && s[i] != '\n' && i + 1 < len) { out[i] = s[i]; i++; }
    out[i] = 0;
}

static int csq_to_dbm(int csq)
{
    if (csq < 0 || csq == 99) return 0;
    return -113 + 2 * csq;
}

/* ------------------------------------------------------------------ */
/* Modem UART                                                          */
/* ------------------------------------------------------------------ */

static void emit_line(const char *line)
{
    if (s_capture) {
        char buf[LINE_MAX_LEN];
        strlcpy(buf, line, sizeof(buf));
        xQueueSend(s_lines, buf, 0);
    } else {
        printf("<< %s\n", line);
    }
}

static void modem_rx_task(void *arg)
{
    uint8_t buf[128];
    char line[LINE_MAX_LEN];
    size_t len = 0;
    for (;;) {
        int n = uart_read_bytes(MODEM_UART, buf, sizeof(buf), pdMS_TO_TICKS(20));
        if (n <= 0) {
            /* A bare "> " prompt (CASEND etc.) has no line end. */
            if (len > 0 && !s_capture && line[0] == '>') {
                line[len] = 0; emit_line(line); len = 0;
            }
            continue;
        }
        for (int i = 0; i < n; i++) {
            uint8_t c = buf[i];
            s_rx_bytes++;
            if (c == '\r' || c == '\n') {
                if (len > 0) { line[len] = 0; emit_line(line); len = 0; }
                continue;
            }
            if (!(isprint(c) || c == '\t')) { s_rx_bad++; c = '?'; }
            if (len + 1 < sizeof(line)) line[len++] = (char)c;
        }
    }
}

static void modem_write(const char *s)
{
    uart_write_bytes(MODEM_UART, s, strlen(s));
}

typedef enum { AT_OK, AT_ERROR, AT_TIMEOUT } at_res_t;

/* Sends cmd, collects lines until OK / ERROR / timeout. Everything except
 * the echo and the final result code is appended to out. */
static at_res_t at(const char *cmd, int timeout_ms, char *out, size_t outlen, bool quiet)
{
    char line[LINE_MAX_LEN];
    if (out && outlen) out[0] = 0;
    xQueueReset(s_lines);
    if (!quiet) printf("  >> %s\n", cmd);
    modem_write(cmd);
    modem_write("\r");

    int64_t deadline = now_ms() + timeout_ms;
    for (;;) {
        int64_t left = deadline - now_ms();
        if (left <= 0) {
            if (!quiet) printf("  !! keine Antwort nach %d ms\n", timeout_ms);
            return AT_TIMEOUT;
        }
        if (xQueueReceive(s_lines, line, pdMS_TO_TICKS(left)) != pdTRUE) continue;
        if (strcmp(line, cmd) == 0) continue;              /* echo */
        if (!quiet) printf("  << %s\n", line);
        if (strcmp(line, "OK") == 0) return AT_OK;
        if (strcmp(line, "ERROR") == 0 || strncmp(line, "+CME ERROR", 10) == 0 ||
            strncmp(line, "+CMS ERROR", 10) == 0) {
            if (out && outlen) strlcat(out, line, outlen);
            return AT_ERROR;
        }
        if (out && outlen) {
            strlcat(out, line, outlen);
            strlcat(out, "\n", outlen);
        }
    }
}

/* Waits for a line starting with prefix (URC after OK). */
static bool wait_line(const char *prefix, char *out, size_t outlen, int timeout_ms)
{
    char line[LINE_MAX_LEN];
    int64_t deadline = now_ms() + timeout_ms;
    for (;;) {
        int64_t left = deadline - now_ms();
        if (left <= 0) return false;
        if (xQueueReceive(s_lines, line, pdMS_TO_TICKS(left)) != pdTRUE) continue;
        printf("  << %s\n", line);
        if (strncmp(line, prefix, strlen(prefix)) == 0) {
            if (out) strlcpy(out, line, outlen);
            return true;
        }
    }
}

static void modem_uart_init(int baud)
{
    if (uart_is_driver_installed(MODEM_UART)) {
        /* No uart_flush_input() here: it waits forever for the driver's RX
         * lock, which modem_rx_task (higher priority) re-takes every 20 ms.
         * Dropping the already-split lines is enough. */
        if (baud != s_baud) uart_set_baudrate(MODEM_UART, baud);
        xQueueReset(s_lines);
        s_baud = baud;
        return;
    }
    uart_config_t cfg = {
        .baud_rate  = baud,
        .data_bits  = UART_DATA_8_BITS,
        .parity     = UART_PARITY_DISABLE,
        .stop_bits  = UART_STOP_BITS_1,
        .flow_ctrl  = UART_HW_FLOWCTRL_DISABLE,
        .source_clk = UART_SCLK_DEFAULT,
    };
    ESP_ERROR_CHECK(uart_driver_install(MODEM_UART, 8192, 1024, 0, NULL, 0));
    ESP_ERROR_CHECK(uart_param_config(MODEM_UART, &cfg));
    ESP_ERROR_CHECK(uart_set_pin(MODEM_UART, PIN_TX, PIN_RX, UART_PIN_NO_CHANGE, UART_PIN_NO_CHANGE));
    s_baud = baud;
}

/* A few quiet "AT" tries; true when the modem answered OK. */
static bool at_alive(int tries, int timeout_ms)
{
    for (int i = 0; i < tries; i++) {
        if (at("AT", timeout_ms, NULL, 0, true) == AT_OK) return true;
    }
    return false;
}

static void pwrkey_press(int ms)
{
    printf("  PWRKEY: GPIO%d fuer %d ms auf HIGH (Taste gedrueckt)\n", PIN_PWRKEY, ms);
    gpio_set_level(PIN_PWRKEY, 1);
    vTaskDelay(pdMS_TO_TICKS(ms));
    gpio_set_level(PIN_PWRKEY, 0);
}

static int read_vbat(bool quiet)
{
    char out[128];
    if (at("AT+CBC", 3000, out, sizeof(out), quiet) != AT_OK) return 0;
    const char *p = after(out, "+CBC:");
    if (!p) return 0;
    const char *last = strrchr(p, ',');
    int mv = atoi(last ? last + 1 : p);
    if (mv > 0 && (s_vbat_min == 0 || mv < s_vbat_min)) s_vbat_min = mv;
    return mv;
}

/* ------------------------------------------------------------------ */
/* Settings (APN / PIN / mode)                                         */
/* ------------------------------------------------------------------ */

static bool nvs_str(nvs_handle_t h, const char *key, char *out, size_t len)
{
    size_t l = len;
    return nvs_get_str(h, key, out, &l) == ESP_OK && out[0];
}

static void settings_load(void)
{
    nvs_handle_t h;
    s_apn[0] = s_pin[0] = 0;
    strlcpy(s_apn, CONFIG_LTE_TEST_APN, sizeof(s_apn));
    if (s_apn[0]) strlcpy(s_cfg_source, "Build-Standard", sizeof(s_cfg_source));

    /* Read-only: what the production firmware stored via the captive portal. */
    if (nvs_open("vmflow", NVS_READONLY, &h) == ESP_OK) {
        char tmp[64];
        if (nvs_str(h, "apn", tmp, sizeof(tmp))) {
            strlcpy(s_apn, tmp, sizeof(s_apn));
            strlcpy(s_cfg_source, "Produktiv-Firmware (NVS vmflow)", sizeof(s_cfg_source));
        }
        if (nvs_str(h, "sim_pin", tmp, sizeof(tmp))) strlcpy(s_pin, tmp, sizeof(s_pin));
        uint8_t m;
        if (nvs_get_u8(h, "lte_mode", &m) == ESP_OK && m >= 1 && m <= 3) s_mode = m;
        nvs_close(h);
    }
    /* Own namespace wins: set with !apn / !pin / !mode. */
    if (nvs_open("ltetest", NVS_READONLY, &h) == ESP_OK) {
        char tmp[64];
        bool any = false;
        size_t l = sizeof(tmp);
        if (nvs_get_str(h, "apn", tmp, &l) == ESP_OK) { strlcpy(s_apn, tmp, sizeof(s_apn)); any = true; }
        l = sizeof(tmp);
        if (nvs_get_str(h, "pin", tmp, &l) == ESP_OK) { strlcpy(s_pin, tmp, sizeof(s_pin)); any = true; }
        uint8_t m;
        if (nvs_get_u8(h, "mode", &m) == ESP_OK && m >= 1 && m <= 3) { s_mode = m; any = true; }
        if (any) strlcpy(s_cfg_source, "Test-Firmware (!apn/!pin/!mode)", sizeof(s_cfg_source));
        nvs_close(h);
    }
}

static void settings_save_str(const char *key, const char *val)
{
    nvs_handle_t h;
    if (nvs_open("ltetest", NVS_READWRITE, &h) != ESP_OK) return;
    nvs_set_str(h, key, val);
    nvs_commit(h);
    nvs_close(h);
}

static void settings_save_mode(int m)
{
    nvs_handle_t h;
    if (nvs_open("ltetest", NVS_READWRITE, &h) != ESP_OK) return;
    nvs_set_u8(h, "mode", (uint8_t)m);
    nvs_commit(h);
    nvs_close(h);
}

static const char *mode_name(int m)
{
    return m == 1 ? "LTE-M" : m == 2 ? "NB-IoT" : "LTE-M + NB-IoT";
}

/* ------------------------------------------------------------------ */
/* Test steps                                                          */
/* ------------------------------------------------------------------ */

static bool s_board_checked;
static int  s_rx_idle_level = -1;

/* Before the UART owns GPIO39: its idle level tells whether the level
 * shifter's pull-up is there (HIGH expected, modem on or off). */
static void check_pins_once(void)
{
    gpio_config_t in = {
        .pin_bit_mask = (1ULL << PIN_BOARD_ID),
        .mode = GPIO_MODE_INPUT,
        .pull_up_en = GPIO_PULLUP_ENABLE,
    };
    gpio_config(&in);
    in.pin_bit_mask = (1ULL << PIN_DETECT);
    in.pull_up_en = GPIO_PULLUP_DISABLE;
    in.pull_down_en = GPIO_PULLDOWN_ENABLE;
    gpio_config(&in);
    in.pin_bit_mask = (1ULL << PIN_RX);
    in.pull_down_en = GPIO_PULLDOWN_DISABLE;
    gpio_config(&in);
    vTaskDelay(pdMS_TO_TICKS(5));
    s_rx_idle_level = gpio_get_level(PIN_RX);
    s_board_checked = true;
}

static void test_board(void)
{
    section("1. Hardware-Erkennung");
    bool wroom = gpio_get_level(PIN_BOARD_ID) == 0;
    if (wroom) result("Mainboard", R_PASS, "WROOM-1U erkannt (GPIO3 LOW)");
    else       result("Mainboard", R_WARN, "kein WROOM-1U (GPIO3 HIGH) - Pins gelten nur fuer das WROOM-1U-Board");

    bool det = gpio_get_level(PIN_DETECT) == 1;
    if (det) result("Modul auf J2", R_PASS, "DETECT (GPIO42) HIGH - Modul steckt");
    else     result("Modul auf J2", R_FAIL, "DETECT (GPIO42) LOW - Modul nicht erkannt: sitzt es richtig/verdreht auf J2? 10k-Pull-up R? bestueckt?");

    if (s_rx_idle_level == 1) result("RX-Leitung", R_PASS, "GPIO39 Ruhepegel HIGH (Pull-up/Pegelwandler ok)");
    else if (s_rx_idle_level == 0) result("RX-Leitung", R_WARN, "GPIO39 Ruhepegel LOW - Pegelwandler Q2 / Pull-up pruefen");
}

static bool try_bauds(void)
{
    static const int bauds[] = { 115200, 9600, 19200, 38400, 57600, 230400, 460800, 921600 };
    for (size_t i = 0; i < sizeof(bauds) / sizeof(bauds[0]); i++) {
        modem_uart_init(bauds[i]);
        printf("  Versuche %d Baud ...\n", bauds[i]);
        if (at_alive(4, 400)) return true;
    }
    modem_uart_init(MODEM_BAUD);
    return false;
}

static bool test_power_on(void)
{
    section("2. Einschalten / AT-Kommunikation");
    if (s_baud != MODEM_BAUD) modem_uart_init(MODEM_BAUD);
    uint32_t rx_before = s_rx_bytes;

    if (at_alive(3, 400)) {
        result("Modem antwortet", R_PASS, "Modem war bereits eingeschaltet (115200 Baud)");
        return true;
    }
    pwrkey_press(1200);
    int64_t t0 = now_ms();
    printf("  Warte auf Antwort (bis 20 s) ...\n");
    while (now_ms() - t0 < 20000) {
        if (at_alive(1, 500)) {
            result("Modem antwortet", R_PASS, "nach %.1f s auf 115200 Baud", (now_ms() - t0) / 1000.0);
            return true;
        }
        vTaskDelay(pdMS_TO_TICKS(300));
    }
    printf("  Keine Antwort auf 115200, pruefe andere Baudraten ...\n");
    if (try_bauds()) {
        result("Modem antwortet", R_WARN, "antwortet nur auf %d Baud (Produktiv-Firmware erwartet 115200: AT+IPR=115200 senden)", s_baud);
        return true;
    }
    uint32_t got = s_rx_bytes - rx_before;
    if (got == 0) {
        result("Modem antwortet", R_FAIL,
               "keine Bytes empfangen. Pruefen: 3V3 an TP VBAT, NETLIGHT-LED, PWRKEY (Q3), TX/RX vertauscht?");
    } else {
        result("Modem antwortet", R_FAIL,
               "%lu Bytes empfangen, aber kein OK (%lu unlesbar) - Pegelwandler/Baudrate?",
               (unsigned long)got, (unsigned long)s_rx_bad);
    }
    return false;
}

static void test_identity(void)
{
    section("3. Modem-Identitaet und Versorgung");
    char out[256], model[64] = "?", rev[64] = "?", imei[32] = "?";
    at("ATE0", 2000, NULL, 0, false);
    at("AT+CMEE=2", 2000, NULL, 0, false);
    if (at("AT+CGMM", 2000, out, sizeof(out), false) == AT_OK) first_line(out, model, sizeof(model));
    if (at("AT+CGMR", 2000, out, sizeof(out), false) == AT_OK) {
        const char *p = after(out, "Revision:");
        first_line(p ? p : out, rev, sizeof(rev));
    }
    if (at("AT+CGSN", 2000, out, sizeof(out), false) == AT_OK) first_line(out, imei, sizeof(imei));
    bool is7080 = strstr(model, "7080") != NULL;
    result("Modem-Typ", is7080 ? R_PASS : R_WARN, "%s, FW %s, IMEI %s", model, rev, imei);

    int mv = read_vbat(false);
    if (mv == 0)        result("Versorgung (VBAT)", R_WARN, "AT+CBC lieferte keinen Wert");
    else if (mv >= 3200) result("Versorgung (VBAT)", R_PASS, "%d mV in Ruhe", mv);
    else if (mv >= 3000) result("Versorgung (VBAT)", R_WARN, "%d mV in Ruhe - knapp, R1 / 3V3-Schiene pruefen", mv);
    else                 result("Versorgung (VBAT)", R_FAIL, "%d mV in Ruhe - zu niedrig", mv);
}

static bool test_sim(void)
{
    section("4. SIM-Karte");
    char out[256];
    at_res_t r = AT_TIMEOUT;
    /* The SIM needs a few seconds after power-on. */
    for (int i = 0; i < 10; i++) {
        r = at("AT+CPIN?", 5000, out, sizeof(out), false);
        if (r == AT_OK) break;
        if (strstr(out, "not inserted") || strstr(out, "SIM failure")) break;
        vTaskDelay(pdMS_TO_TICKS(1000));
    }
    if (r == AT_OK && strstr(out, "SIM PIN") && s_pin[0]) {
        char cmd[40];
        snprintf(cmd, sizeof(cmd), "AT+CPIN=\"%s\"", s_pin);
        printf("  SIM verlangt PIN, sende gespeicherte PIN ...\n");
        at(cmd, 10000, NULL, 0, false);
        vTaskDelay(pdMS_TO_TICKS(2000));
        r = at("AT+CPIN?", 5000, out, sizeof(out), false);
    }
    if (r == AT_OK && strstr(out, "READY")) {
        char iccid[40] = "?", imsi[24] = "?";
        if (at("AT+CCID", 3000, out, sizeof(out), false) == AT_OK) first_line(out, iccid, sizeof(iccid));
        if (at("AT+CIMI", 3000, out, sizeof(out), false) == AT_OK) first_line(out, imsi, sizeof(imsi));
        result("SIM-Karte", R_PASS, "bereit, ICCID %s, IMSI %s", iccid, imsi);
        return true;
    }
    if (strstr(out, "SIM PIN"))
        result("SIM-Karte", R_FAIL, "SIM verlangt eine PIN: im Terminal  !pin 1234  eingeben, dann  !test");
    else if (strstr(out, "SIM PUK"))
        result("SIM-Karte", R_FAIL, "SIM ist gesperrt (PUK noetig) - in einem Handy entsperren");
    else if (strstr(out, "not inserted"))
        result("SIM-Karte", R_FAIL, "keine SIM erkannt - richtig herum eingesteckt? SIM-Halter pruefen");
    else
        result("SIM-Karte", R_FAIL, "Status unklar: %s", out[0] ? out : "keine Antwort");
    return false;
}

static void radio_config(void)
{
    section("5. Funk-Konfiguration");
    char cmd[96];
    printf("  Modus %s, APN \"%s\" (Quelle: %s)\n", mode_name(s_mode), s_apn[0] ? s_apn : "(vom Netz)", s_cfg_source);
    at("AT+CFUN=1", 10000, NULL, 0, false);
    at("AT+CNMP=38", 5000, NULL, 0, false);           /* LTE only */
    snprintf(cmd, sizeof(cmd), "AT+CMNB=%d", s_mode);
    at(cmd, 5000, NULL, 0, false);
    at("AT+CPSMS=0", 5000, NULL, 0, false);           /* PSM off, like production */
    at("AT+CEDRXS=0,4", 5000, NULL, 0, false);
    at("AT+CEDRXS=0,5", 5000, NULL, 0, false);
    at("AT+CNETLIGHT=1", 3000, NULL, 0, false);       /* NETLIGHT LED D1 */
    if (s_apn[0]) {
        snprintf(cmd, sizeof(cmd), "AT+CGDCONT=1,\"IP\",\"%s\"", s_apn);
        at(cmd, 5000, NULL, 0, false);
        snprintf(cmd, sizeof(cmd), "AT+CNCFG=0,1,\"%s\"", s_apn);
        at(cmd, 5000, NULL, 0, false);
    }
}

static const char *cereg_text(int st)
{
    switch (st) {
    case 0: return "nicht registriert, sucht nicht";
    case 1: return "registriert (Heimnetz)";
    case 2: return "sucht Netz";
    case 3: return "Registrierung abgelehnt";
    case 5: return "registriert (Roaming)";
    default: return "unbekannt";
    }
}

static int query_cereg(void)
{
    char out[128];
    if (at("AT+CEREG?", 3000, out, sizeof(out), true) != AT_OK) return -1;
    const char *p = after(out, "+CEREG:");
    if (!p) return -1;
    const char *c = strchr(p, ',');
    return c ? atoi(c + 1) : -1;
}

static int query_csq(void)
{
    char out[64];
    if (at("AT+CSQ", 3000, out, sizeof(out), true) != AT_OK) return -1;
    const char *p = after(out, "+CSQ:");
    return p ? atoi(p) : -1;
}

static bool test_register(void)
{
    section("6. Netzregistrierung");
    int timeout_s = CONFIG_LTE_TEST_REG_TIMEOUT_S;
    printf("  Warte bis zu %d s auf das Netz (erste Anmeldung einer neuen SIM kann 1-3 min dauern) ...\n", timeout_s);
    int64_t t0 = now_ms();
    int st = -1, denied = 0, best_csq = -1;
    while (now_ms() - t0 < timeout_s * 1000LL) {
        st = query_cereg();
        int csq = query_csq();
        if (csq >= 0 && csq != 99 && csq > best_csq) best_csq = csq;
        int dbm = csq_to_dbm(csq);
        printf("  t=%3llds  CEREG=%d (%s)  CSQ=%d%s", (now_ms() - t0) / 1000, st, cereg_text(st), csq,
               dbm ? "" : " (kein Signal)\n");
        if (dbm) printf(" (%d dBm)\n", dbm);
        if (st == 1 || st == 5) {
            result("Netzregistrierung", R_PASS, "%s nach %lld s", cereg_text(st), (now_ms() - t0) / 1000);
            return true;
        }
        if (st == 3 && ++denied >= 5) break;
        vTaskDelay(pdMS_TO_TICKS(3000));
    }
    if (st == 3)
        result("Netzregistrierung", R_FAIL, "vom Netz abgelehnt - SIM aktiviert? LTE-M/NB-IoT im Tarif? Modus mit !mode wechseln");
    else if (best_csq < 0)
        result("Netzregistrierung", R_FAIL, "kein Signal in %d s - Antenne an U.FL (J3) angeschlossen? LTE-M-Abdeckung?", timeout_s);
    else
        result("Netzregistrierung", R_FAIL, "Signal da (CSQ %d), aber keine Registrierung in %d s - SIM/Tarif/APN, !mode probieren", best_csq, timeout_s);
    return false;
}

static void test_network_info(void)
{
    section("7. Netz und Signal");
    char out[256], op[64] = "?", psi[160] = "?";
    if (at("AT+COPS?", 5000, out, sizeof(out), false) == AT_OK) {
        const char *q = strchr(out, '"');
        if (q) { strlcpy(op, q + 1, sizeof(op)); char *e = strchr(op, '"'); if (e) *e = 0; }
    }
    if (at("AT+CPSI?", 5000, out, sizeof(out), false) == AT_OK) {
        const char *p = after(out, "+CPSI:");
        first_line(p ? p + 1 : out, psi, sizeof(psi));
    }
    at("AT+CGNAPN", 3000, NULL, 0, false);               /* network-provided APN */
    int csq = query_csq();
    int dbm = csq_to_dbm(csq);
    /* RAT + band are the first and the "EUTRAN-BANDx" fields of CPSI. */
    char rat[32] = "?", band[24] = "";
    first_line(psi, rat, sizeof(rat));
    char *comma = strchr(rat, ','); if (comma) *comma = 0;
    const char *b = strstr(psi, "EUTRAN-BAND");
    if (b) { strlcpy(band, b + 7, sizeof(band)); char *e = strchr(band, ','); if (e) *e = 0; }
    result("Netzbetreiber", R_PASS, "%s, %s %s", op, rat, band);
    if (!dbm)            result("Signalstaerke", R_WARN, "CSQ unbekannt (99)");
    else if (dbm >= -85) result("Signalstaerke", R_PASS, "%d dBm (CSQ %d) - gut", dbm, csq);
    else if (dbm >= -97) result("Signalstaerke", R_PASS, "%d dBm (CSQ %d) - ausreichend", dbm, csq);
    else                 result("Signalstaerke", R_WARN, "%d dBm (CSQ %d) - schwach, Antenne/Standort pruefen", dbm, csq);
    printf("  CPSI komplett: %s\n", psi);
}

static bool test_data(void)
{
    section("8. Datenverbindung (internes IP des Modems)");
    char out[256], line[LINE_MAX_LEN];
    at("AT+CNACT=0,0", 10000, NULL, 0, false);           /* clean start */
    vTaskDelay(pdMS_TO_TICKS(500));
    at_res_t r = at("AT+CNACT=0,1", 30000, out, sizeof(out), false);
    bool active = false;
    if (r == AT_OK) {
        if (strstr(out, "ACTIVE") && !strstr(out, "DEACTIVE")) active = true;
        else if (wait_line("+APP PDP: 0,", line, sizeof(line), 30000)) active = strstr(line, "DEACTIVE") == NULL;
    }
    char ip[48] = "?";
    if (at("AT+CNACT?", 5000, out, sizeof(out), false) == AT_OK) {
        const char *p = strstr(out, "+CNACT: 0,1,\"");
        if (p) {
            active = true;
            strlcpy(ip, p + 13, sizeof(ip));
            char *e = strchr(ip, '"'); if (e) *e = 0;
        }
    }
    if (!active) {
        result("Datenverbindung", R_FAIL, "PDP-Kontext nicht aktiv - APN falsch? Mit  !apn <name>  setzen, dann !test");
        return false;
    }
    result("Datenverbindung", R_PASS, "aktiv, IP %s", ip);

    int mv = read_vbat(false);
    if (mv) printf("  VBAT mit aktiver Verbindung: %d mV\n", mv);

    /* DNS */
    if (at("AT+CDNSGIP=\"google.com\",1,10000", 5000, out, sizeof(out), false) == AT_OK &&
        (strstr(out, "+CDNSGIP:") || wait_line("+CDNSGIP:", out, sizeof(out), 15000)) &&
        strstr(out, "+CDNSGIP: 1")) {
        const char *last = strrchr(out, ',');
        result("DNS", R_PASS, "google.com -> %s", last ? last + 1 : "?");
    } else {
        result("DNS", R_FAIL, "Namensaufloesung fehlgeschlagen");
    }

    /* Ping */
    int replies = 0, rtt_sum = 0;
    if (at("AT+SNPING4=\"8.8.8.8\",4,16,3000", 20000, out, sizeof(out), false) == AT_OK) {
        for (const char *p = out; (p = strstr(p, "+SNPING4:")) != NULL; p++) {
            const char *last = strchr(p, '\n');
            const char *c = p;
            const char *lastc = NULL;
            while ((c = strchr(c, ',')) != NULL && (!last || c < last)) { lastc = c; c++; }
            int ms = lastc ? atoi(lastc + 1) : -1;
            if (ms >= 0 && ms < 60000) { replies++; rtt_sum += ms; }
        }
    }
    if (replies > 0) result("Ping 8.8.8.8", R_PASS, "%d/4 Antworten, Mittel %d ms", replies, rtt_sum / replies);
    else             result("Ping 8.8.8.8", R_WARN, "keine Antwort (manche IoT-Tarife blocken ICMP)");

    /* TCP */
    bool tcp = false;
    r = at("AT+CAOPEN=0,0,\"TCP\",\"1.1.1.1\",53", 30000, out, sizeof(out), false);
    if (r == AT_OK) {
        if (!strstr(out, "+CAOPEN:")) wait_line("+CAOPEN:", out, sizeof(out), 20000);
        tcp = strstr(out, "+CAOPEN: 0,0") != NULL;
    }
    at("AT+CACLOSE=0", 5000, NULL, 0, false);
    if (tcp) result("TCP-Verbindung", R_PASS, "1.1.1.1:53 erreichbar");
    else     result("TCP-Verbindung", R_FAIL, "TCP-Verbindung zu 1.1.1.1:53 fehlgeschlagen");

    at("AT+CNACT=0,0", 10000, NULL, 0, false);
    return tcp;
}

static void print_summary(void)
{
    static const char *tag[] = { " OK ", "WARN", "FEHL", " -- " };
    int fails = 0, warns = 0;
    printf("\n==================== ERGEBNIS ====================\n");
    for (int i = 0; i < s_nres; i++) {
        printf(" [%s] %-22s %s\n", tag[s_res[i].r], s_res[i].name, s_res[i].detail);
        if (s_res[i].r == R_FAIL) fails++;
        if (s_res[i].r == R_WARN) warns++;
    }
    if (s_vbat_min) printf("\n Niedrigste gemessene VBAT: %d mV\n", s_vbat_min);
    printf("\n %s\n", fails == 0 ? (warns ? "BESTANDEN mit Hinweisen" : "ALLES BESTANDEN - das Modul funktioniert.")
                                 : "NICHT BESTANDEN - siehe [FEHL] oben.");
    printf("==================================================\n");
}

static void run_tests(void)
{
    s_nres = 0;
    s_vbat_min = 0;
    s_capture = true;
    printf("\n=========== LTE-Modul-Test (SIM7080G) v%s ===========\n", FW_VERSION);
    test_board();
    if (test_power_on()) {
        test_identity();
        if (test_sim()) {
            radio_config();
            if (test_register()) {
                test_network_info();
                test_data();
                int mv = read_vbat(true);
                (void)mv;
            }
        }
    }
    print_summary();
    s_capture = false;
}

/* ------------------------------------------------------------------ */
/* Interactive terminal                                                */
/* ------------------------------------------------------------------ */

static void print_help(void)
{
    printf("\n--- AT-Terminal ---\n"
           " Eingaben ohne '!' gehen direkt ans Modem (z.B. AT+CSQ, AT+CPSI?, AT+COPS=?).\n"
           " !test           kompletten Test erneut ausfuehren\n"
           " !apn <name>     APN setzen und speichern (!apn -  = vom Netz)\n"
           " !pin <pin>      SIM-PIN setzen und speichern (!pin -  = keine)\n"
           " !mode 1|2|3     1 = LTE-M, 2 = NB-IoT, 3 = beides\n"
           " !pwrkey         PWRKEY 1,2 s druecken (schaltet ein ODER aus)\n"
           " !off            Modem sauber ausschalten (AT+CPOWD=1)\n"
           " !info           aktuelle Einstellungen\n"
           " !reboot         ESP neu starten\n"
           " !help           diese Hilfe\n"
           " Aktuell: APN \"%s\", PIN %s, Modus %s, %d Baud\n\n",
           s_apn[0] ? s_apn : "(vom Netz)", s_pin[0] ? "gesetzt" : "keine", mode_name(s_mode), s_baud);
}

static void handle_command(char *line)
{
    char *arg = strchr(line, ' ');
    if (arg) { *arg++ = 0; while (*arg == ' ') arg++; }
    if (!strcmp(line, "!test")) {
        run_tests();
        print_help();
    } else if (!strcmp(line, "!apn") && arg) {
        strlcpy(s_apn, strcmp(arg, "-") ? arg : "", sizeof(s_apn));
        settings_save_str("apn", s_apn);
        strlcpy(s_cfg_source, "Test-Firmware (!apn/!pin/!mode)", sizeof(s_cfg_source));
        printf("APN = \"%s\" gespeichert. Mit !test neu pruefen.\n", s_apn);
    } else if (!strcmp(line, "!pin") && arg) {
        strlcpy(s_pin, strcmp(arg, "-") ? arg : "", sizeof(s_pin));
        settings_save_str("pin", s_pin);
        printf("PIN %s gespeichert. Mit !test neu pruefen.\n", s_pin[0] ? "" : "(keine)");
    } else if (!strcmp(line, "!mode") && arg && atoi(arg) >= 1 && atoi(arg) <= 3) {
        s_mode = atoi(arg);
        settings_save_mode(s_mode);
        printf("Modus = %s gespeichert. Mit !test neu pruefen.\n", mode_name(s_mode));
    } else if (!strcmp(line, "!pwrkey")) {
        pwrkey_press(1200);
    } else if (!strcmp(line, "!off")) {
        modem_write("AT+CPOWD=1\r");
        printf("Ausschaltbefehl gesendet (Antwort: NORMAL POWER DOWN).\n");
    } else if (!strcmp(line, "!info") || !strcmp(line, "!help")) {
        print_help();
    } else if (!strcmp(line, "!reboot")) {
        esp_restart();
    } else {
        printf("Unbekannter Befehl. !help zeigt alle.\n");
    }
}

static void terminal_loop(void)
{
    char line[200];
    size_t len = 0;
    uint8_t prev = 0;
    print_help();
    printf("> ");
    fflush(stdout);
    for (;;) {
        uint8_t c;
        if (usb_serial_jtag_read_bytes(&c, 1, portMAX_DELAY) != 1) continue;
        bool crlf = (c == '\n' && prev == '\r');   /* CR LF = one Enter */
        prev = c;
        if (crlf) continue;
        if (c == '\r' || c == '\n') {
            printf("\n");
            line[len] = 0;
            if (len > 0) {
                if (line[0] == '!') handle_command(line);
                else { modem_write(line); modem_write("\r"); }
            }
            len = 0;
            printf("> ");
            fflush(stdout);
        } else if (c == 0x08 || c == 0x7f) {
            if (len) { len--; printf("\b \b"); fflush(stdout); }
        } else if (isprint(c) && len + 1 < sizeof(line)) {
            line[len++] = (char)c;
            putchar(c);
            fflush(stdout);
        }
    }
}

/* ------------------------------------------------------------------ */

void app_main(void)
{
    /* PWRKEY first: idle LOW (Q3 off). R7 already holds it during reset. */
    gpio_reset_pin(PIN_PWRKEY);
    gpio_set_direction(PIN_PWRKEY, GPIO_MODE_OUTPUT);
    gpio_set_level(PIN_PWRKEY, 0);

    usb_serial_jtag_driver_config_t ucfg = USB_SERIAL_JTAG_DRIVER_CONFIG_DEFAULT();
    usb_serial_jtag_driver_install(&ucfg);
    usb_serial_jtag_vfs_use_driver();
    setvbuf(stdout, NULL, _IONBF, 0);

    esp_err_t err = nvs_flash_init();
    if (err != ESP_OK) printf("NVS nicht lesbar (%s) - nutze Standardwerte\n", esp_err_to_name(err));
    settings_load();

    check_pins_once();

    s_lines = xQueueCreate(48, LINE_MAX_LEN);
    modem_uart_init(MODEM_BAUD);
    xTaskCreate(modem_rx_task, "modem_rx", 4096, NULL, 10, NULL);

    /* Give the USB console a moment to be opened after reset. */
    for (int i = 3; i > 0; i--) {
        printf("LTE-Modul-Test startet in %d s ...\n", i);
        vTaskDelay(pdMS_TO_TICKS(1000));
    }
    run_tests();
    terminal_loop();
}
