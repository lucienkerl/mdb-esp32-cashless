# Hardware test for the SIM7080G LTE add-on on the WROOM-1U board's J2.
# Standalone ESP-IDF project: only core IDF components, no managed
# components, so it builds offline (e.g. in the espressif/idf image).
cmake_minimum_required(VERSION 3.16)
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(lte-addon-test)
