idf_component_register(SRCS "lte_addon_test.c"
                       INCLUDE_DIRS "."
                       REQUIRES esp_driver_uart esp_driver_gpio esp_driver_usb_serial_jtag
                                nvs_flash esp_timer)
