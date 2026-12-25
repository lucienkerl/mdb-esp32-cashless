# MDB ESP32 Cashless Devices

This repository contains open hardware projects for MDB-based cashless devices built around the ESP32 platform.

## Assembled board
👉 MDB ESP32-S3-WROOM-1U, assembled, flashed and tested (ships within the EU): https://store.gsto.be

## Build it yourself: PCBWay
You can view and order the PCBs directly from PCBWay using the links below:

👉 MDB ESP32-S3-WROOM-1U board: https://www.pcbway.com/project/shareproject/MDB_Slave_ESP32_S3_WROOM_1U_4_layer_cashless_telemetry_board_for_vending_mac_cb2e3ef8.html

👉 Other boards: https://www.pcbway.com/project/member/?bmbno=1B3B95CB-4E28-4D

---

### MDB ESP32-S3-WROOM-1U Cashless Device
![MDB ESP32-S3-WROOM-1U — top](mdb_slave_esp32s3-wroom-1u/mdb_slave_esp32s3-wroom-1u.png)
![MDB ESP32-S3-WROOM-1U — bottom](mdb_slave_esp32s3-wroom-1u/mdb_slave_esp32s3-wroom-1u_back.png)

4-layer board with external antenna, relays and sensor I/O — see [`mdb_slave_esp32s3-wroom-1u/`](mdb_slave_esp32s3-wroom-1u/) for sources, gerbers and the interactive BOM.

### LTE add-on module (SIM7080G) for the WROOM-1U board
![LTE add-on — top](lte-addon-sim7080g/lte-addon-sim7080g.png)

Plugs into the WROOM-1U board's J2 socket and adds LTE-M / NB-IoT — see [`lte-addon-sim7080g/`](lte-addon-sim7080g/).

### MDB ESP32 Cashless Device
![MDB Cashless](mdb-slave-esp32s3/mdb-slave-esp32s3.png)

### MDB ESP32 GPS/LTE-M/NB-IoT Cashless Device
![MDB Cashless](mdb-slave-esp32s3-sim7080g/mdb-slave-esp32s3-sim7080g.png)