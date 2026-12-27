# LTE-Modul-Test (SIM7080G auf J2 des WROOM-1U-Boards)

Eigenständige Test-Firmware für das LTE-Steckmodul
([`kicad/lte-addon-sim7080g`](../../../kicad/lte-addon-sim7080g/)). Sie braucht kein Backend,
keinen Claim und kein Captive Portal: nach dem Start prüft sie das Modul Schritt für Schritt,
gibt auf der USB-Konsole einen OK/FEHLER-Bericht aus und wechselt dann in ein AT-Terminal.

| # | Prüfung | Woran es hängt |
|---|---|---|
| 1 | Mainboard = WROOM-1U, DETECT (GPIO42) HIGH, RX-Ruhepegel (GPIO39) HIGH | Modul steckt, Pull-up, Pegelwandler Q2 |
| 2 | Einschalten per PWRKEY (GPIO41), AT-Antwort; sonst Baudraten-Suche | Versorgung, Q3, TX/RX, Q1/Q2 |
| 3 | Modell, Firmware, IMEI, VBAT (`AT+CBC`) | Modem bestückt/gelötet, 3V3-Schiene über R1 |
| 4 | SIM-Status, PIN, ICCID, IMSI | SIM-Halter, R12–R14 |
| 5 | Funk-Konfiguration wie die Produktiv-Firmware (LTE only, PSM/eDRX aus, APN) | |
| 6 | Netzregistrierung (`AT+CEREG?`) mit Signal-Verlauf, bis 240 s | Antenne/U.FL, HF-Leitung, Tarif |
| 7 | Betreiber, LTE-M/NB-IoT, Band, Signalstärke in dBm | |
| 8 | Datenverbindung (`AT+CNACT`), IP, DNS, Ping, TCP zu 1.1.1.1:53, VBAT unter Last | APN |

Die Datenverbindung läuft über den internen IP-Stack des Modems. Das beweist Versorgung, UART,
SIM, Funk und APN; die Produktiv-Firmware nutzt darauf aufbauend PPP über dieselbe UART.

## Bauen

Nur ESP-IDF-Kernkomponenten, also ohne Component Registry:

```bash
cd mdb-slave-esp32s3/hwtest/lte-addon
. $IDF_PATH/export.sh
idf.py build
```

## Flashen

Gleiche Partitionstabelle wie die Produktiv-Firmware: die Test-App landet in `ota_0`, der
NVS-Bereich (Claim, WLAN, APN) bleibt unberührt.

Board steckt per USB-C am Rechner, das LTE-Modul sitzt auf J2, Nano-SIM und Antenne sind dran.

**Board läuft schon mit VMflow-Firmware** (nur App + otadata, sonst nichts):

```bash
python -m esptool --chip esp32s3 -b 460800 write_flash \
  0xf000  ota_data_initial.bin \
  0x20000 lte-addon-test.bin
```

**Leeres Board:**

```bash
python -m esptool --chip esp32s3 -b 460800 write_flash --flash_mode dio --flash_size 4MB \
  0x0 bootloader.bin 0x8000 partition-table.bin 0xf000 ota_data_initial.bin 0x20000 lte-addon-test.bin
```

Aus dem Quellordner geht auch einfach `idf.py -p <PORT> flash monitor`.

Ohne Toolchain: [ESP Web Tool](https://espressif.github.io/esptool-js/) in Chrome, dieselben
Dateien mit denselben Adressen eintragen.

## Testen

1. Konsole öffnen: `idf.py -p <PORT> monitor` (oder `screen <PORT> 115200`). Nach einem Reset
   zählt die Firmware 3 s herunter, dann läuft der Test (1–4 Minuten, je nach Netzanmeldung).
2. Am Ende steht ein Block `ERGEBNIS` mit einer Zeile pro Prüfung.
3. Danach ist die Konsole ein AT-Terminal. Wichtige Befehle:
   - `!apn <name>` APN setzen (z. B. `!apn iot.1nce.net`), `!pin 1234` SIM-PIN,
     `!mode 1|2|3` (LTE-M / NB-IoT / beides). Alles wird gespeichert, dann `!test`.
   - direkt AT-Befehle eintippen, z. B. `AT+CSQ`, `AT+CPSI?`, `AT+COPS=?` (Netzsuche, dauert).
   - `!off` schaltet das Modem sauber aus, `!pwrkey` drückt die Einschalttaste.

Ein schon gespeicherter APN der Produktiv-Firmware (Captive Portal) wird automatisch benutzt.
Ohne APN nimmt das Modem den vom Netz vorgeschlagenen, das reicht bei vielen SIMs.

**NETLIGHT-LED (D1)**: schnelles Blinken = sucht Netz, langsames Blinken = registriert.

## Typische Fehlerbilder

| Meldung | Ursache |
|---|---|
| DETECT LOW | Modul nicht/verdreht gesteckt, J1 am Modul schlecht gelötet |
| keine Bytes empfangen | keine 3V3 an TP VBAT (R1), PWRKEY/Q3, TX/RX vertauscht, Modem-Lötstellen |
| Bytes, aber kein OK | Pegelwandler Q1/Q2, VDD_EXT |
| VBAT unter 3,2 V | 3V3-Schiene bricht unter Last ein: Versorgung über MDB statt nur USB testen |
| keine SIM erkannt | SIM falsch herum, SIM-Halter-Lötstellen |
| kein Signal | Antenne nicht am U.FL (J3), Pigtail, keine LTE-M-Abdeckung |
| abgelehnt | SIM nicht aktiviert oder Tarif ohne LTE-M/NB-IoT, `!mode` probieren |
| PDP-Kontext nicht aktiv | APN falsch: `!apn <name>` |
| Ping WARN, TCP OK | normal bei Tarifen ohne ICMP |

## Zurück zur Produktiv-Firmware

Normale VMflow-Firmware wieder per USB flashen (`idf.py flash` im Ordner `mdb-slave-esp32s3`
oder die Release-Dateien mit `0xf000 ota_data_initial.bin 0x20000 mdb-slave-esp32s3.bin`). OTA
geht aus der Test-Firmware nicht. Die Produktiv-Firmware erkennt das Modul beim Start selbst
(DETECT auf GPIO42) und kommt auch mit einem schon eingeschalteten Modem zurecht; wer sauber
starten will, gibt vorher `!off` ein oder trennt kurz die Versorgung.
