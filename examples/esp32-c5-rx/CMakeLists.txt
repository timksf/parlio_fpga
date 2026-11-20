cmake_minimum_required(VERSION 3.16)
# keep the generated sdkconfig out of the source tree
set(SDKCONFIG "${CMAKE_BINARY_DIR}/sdkconfig")
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(parlio_rx)
