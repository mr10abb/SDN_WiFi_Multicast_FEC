cmake_minimum_required(VERSION 3.20)
project(sdn_wifi_multicast_fec_testbed LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(Threads REQUIRED)

set(TESTBED_X86_ARCH "native" CACHE STRING "x86_64 -march target (e.g. native or x86-64-v3)")

if(CMAKE_SYSTEM_PROCESSOR MATCHES "aarch64")
    set(TESTBED_CXX_FLAGS -O3 -mcpu=cortex-a53 -Wall -Wextra -Wpedantic)
else()
    set(TESTBED_CXX_FLAGS -O3 -march=${TESTBED_X86_ARCH} -Wall -Wextra -Wpedantic)
endif()

add_executable(udp_tx_app
    cpp/src/udp_tx_app.cpp
)
target_include_directories(udp_tx_app PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(udp_tx_app PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(udp_tx_app PRIVATE Threads::Threads)

add_executable(test_udp_tx_app
    cpp/tests/test_udp_tx_app.cpp
)
target_include_directories(test_udp_tx_app PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(test_udp_tx_app PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(test_udp_tx_app PRIVATE Threads::Threads)

add_executable(udp_rx_app
    cpp/src/udp_rx_app.cpp
)
target_include_directories(udp_rx_app PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(udp_rx_app PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(udp_rx_app PRIVATE Threads::Threads)

add_executable(test_udp_rx_app
    cpp/tests/test_udp_rx_app.cpp
)
target_include_directories(test_udp_rx_app PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(test_udp_rx_app PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(test_udp_rx_app PRIVATE Threads::Threads)

enable_testing()
add_test(NAME udp_tx_app_suite COMMAND test_udp_tx_app)
add_test(NAME udp_rx_app_suite COMMAND test_udp_rx_app)

# Stage 2A: Native C++17 AL-FEC Codec Library (zero third-party FEC/Eigen dependencies)
add_library(sdn_fec_codecs STATIC
    cpp/src/gf256_rs_codec.cpp
    cpp/src/raptorq_rfc6330.cpp
)
target_include_directories(sdn_fec_codecs PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(sdn_fec_codecs PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(sdn_fec_codecs PUBLIC Threads::Threads)

# Test-only libRaptorQ oracle & 8-test FEC Codec verification suite (host x86_64)
if(NOT CMAKE_CROSSCOMPILING AND EXISTS "/usr/include/eigen3")
    add_library(libraptorq_oracle STATIC
        third_party/libRaptorQ/Graph.cpp
        third_party/libRaptorQ/Parameters.cpp
        third_party/libRaptorQ/Precode_Matrix.cpp
        third_party/libRaptorQ/Precode_Matrix_solver.cpp
        third_party/libRaptorQ/Rand.cpp
    )
    target_include_directories(libraptorq_oracle SYSTEM PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}/third_party/libRaptorQ
        /usr/include/eigen3
    )
    target_compile_definitions(libraptorq_oracle PUBLIC
        RQ_LITTLE_ENDIAN
        RQ_UNIX
    )
    target_compile_options(libraptorq_oracle PRIVATE
        -O3
        -march=${TESTBED_X86_ARCH}
        -Wno-deprecated-declarations
    )

    add_executable(test_fec_codecs
        cpp/tests/test_fec_codecs.cpp
    )
    target_include_directories(test_fec_codecs PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
    )
    target_compile_options(test_fec_codecs PRIVATE ${TESTBED_CXX_FLAGS})
    target_link_libraries(test_fec_codecs PRIVATE
        sdn_fec_codecs
        libraptorq_oracle
        Threads::Threads
    )
    add_test(NAME fec_codecs_suite COMMAND test_fec_codecs)
endif()

# Stage 3A: Shared C++17 v3 Control Core (static + host shared library)
add_library(sdn_v3_control_core STATIC
    cpp/src/v3_control_core.cpp
)
set_target_properties(sdn_v3_control_core PROPERTIES
    POSITION_INDEPENDENT_CODE ON
)
target_include_directories(sdn_v3_control_core PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(sdn_v3_control_core PRIVATE ${TESTBED_CXX_FLAGS})

if(NOT CMAKE_CROSSCOMPILING)
    add_library(sdn_v3_control_core_shared SHARED
        cpp/src/v3_control_core.cpp
    )
    set_target_properties(sdn_v3_control_core_shared PROPERTIES
        OUTPUT_NAME sdn_v3_control_core
        POSITION_INDEPENDENT_CODE ON
    )
    target_include_directories(sdn_v3_control_core_shared PUBLIC
        ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
    )
    target_compile_options(sdn_v3_control_core_shared PRIVATE ${TESTBED_CXX_FLAGS})
endif()

# Stage 2B: App 3 (fec_tx_labeller), App 4 (fec_rx_decoder), & Live Pipeline Suite
add_executable(fec_tx_labeller
    cpp/src/fec_tx_labeller.cpp
)
target_include_directories(fec_tx_labeller PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(fec_tx_labeller PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(fec_tx_labeller PRIVATE sdn_fec_codecs sdn_v3_control_core Threads::Threads)

add_executable(fec_rx_decoder
    cpp/src/fec_rx_decoder.cpp
)
target_include_directories(fec_rx_decoder PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(fec_rx_decoder PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(fec_rx_decoder PRIVATE sdn_fec_codecs Threads::Threads)

add_executable(test_fec_pipeline
    cpp/tests/test_fec_pipeline.cpp
)
target_include_directories(test_fec_pipeline PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(test_fec_pipeline PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(test_fec_pipeline PRIVATE sdn_fec_codecs sdn_v3_control_core Threads::Threads)

add_test(NAME fec_pipeline_suite COMMAND test_fec_pipeline)

add_executable(test_v3_control_core
    cpp/tests/test_v3_control_core.cpp
)
target_include_directories(test_v3_control_core PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
)
target_compile_options(test_v3_control_core PRIVATE ${TESTBED_CXX_FLAGS})
target_link_libraries(test_v3_control_core PRIVATE sdn_v3_control_core sdn_fec_codecs Threads::Threads)

add_test(NAME v3_control_core_suite COMMAND test_v3_control_core)

# Stage 5: Host RF USRP B210 Programmable AWGN / CTMC Generator (x86_64 host/container only)
if(NOT CMAKE_CROSSCOMPILING)
    find_package(UHD QUIET)

    add_executable(b210_awgn_generator
        cpp/src/b210_awgn_generator.cpp
        cpp/src/b210_uhd_sink.cpp
    )
    target_include_directories(b210_awgn_generator PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
    )
    target_compile_options(b210_awgn_generator PRIVATE ${TESTBED_CXX_FLAGS})
    target_link_libraries(b210_awgn_generator PRIVATE Threads::Threads)

    add_executable(test_b210_awgn
        cpp/tests/test_b210_awgn.cpp
        cpp/src/b210_uhd_sink.cpp
    )
    target_include_directories(test_b210_awgn PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/cpp/include
    )
    target_compile_options(test_b210_awgn PRIVATE ${TESTBED_CXX_FLAGS})
    target_link_libraries(test_b210_awgn PRIVATE Threads::Threads)

    if(UHD_FOUND)
        target_compile_definitions(b210_awgn_generator PRIVATE SDN_TESTBED_HAS_UHD=1)
        target_include_directories(b210_awgn_generator SYSTEM PRIVATE ${UHD_INCLUDE_DIRS})
        target_link_libraries(b210_awgn_generator PRIVATE ${UHD_LIBRARIES})

        target_compile_definitions(test_b210_awgn PRIVATE SDN_TESTBED_HAS_UHD=1)
        target_include_directories(test_b210_awgn SYSTEM PRIVATE ${UHD_INCLUDE_DIRS})
        target_link_libraries(test_b210_awgn PRIVATE ${UHD_LIBRARIES})
    else()
        target_compile_definitions(b210_awgn_generator PRIVATE SDN_TESTBED_HAS_UHD=0)
        target_compile_definitions(test_b210_awgn PRIVATE SDN_TESTBED_HAS_UHD=0)
    endif()

    add_test(NAME b210_awgn_suite COMMAND test_b210_awgn)
endif()
