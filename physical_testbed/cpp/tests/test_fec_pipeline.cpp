#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <future>
#include <iostream>
#include <string>
#include <thread>
#include <vector>

#include "al_fec_wire.hpp"
#include "fec_rx_engine.hpp"
#include "fec_tx_engine.hpp"
#include "udp_rx_engine.hpp"
#include "udp_tx_engine.hpp"

using namespace sdn_testbed;

namespace {

#define TEST_ASSERT(cond)                                                       \
    do {                                                                        \
        if (!(cond)) {                                                          \
            std::cerr << "ASSERTION FAILED at " << __FILE__ << ":" << __LINE__  \
                      << ": " << #cond << "\n";                                 \
            return false;                                                       \
        }                                                                       \
    } while (false)

uint16_t BindEphemeralUdpSocket(int& fd_out) {
    fd_out = ::socket(AF_INET, SOCK_DGRAM, 0);
    if (fd_out < 0) return 0U;
    struct sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(0);
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
    if (::bind(fd_out, reinterpret_cast<const struct sockaddr*>(&addr), sizeof(addr)) != 0) {
        ::close(fd_out);
        fd_out = -1;
        return 0U;
    }
    struct sockaddr_in bound {};
    socklen_t blen = sizeof(bound);
    if (::getsockname(fd_out, reinterpret_cast<struct sockaddr*>(&bound), &blen) != 0) {
        ::close(fd_out);
        fd_out = -1;
        return 0U;
    }
    return ntohs(bound.sin_port);
}

// 1. Proves systematic packets pass through fec_tx_labeller (--block-ms 200) -> fec_rx_decoder
//    in < 3 ms rather than waiting 200 ms.
bool TestZeroHoldSystematicLatency() {
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.idle_exit_ms = 250U;
    rx_cfg.max_wait_sec = 5.0;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<uint16_t> app_port_p;
    auto app_port_f = app_port_p.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_sum{};
    int rx_rc = -1;
    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(rx_cfg, rx_stop,
                        [&](int /*fd*/, uint16_t port) { app_port_p.set_value(port); },
                        &rx_sum);
    });
    const uint16_t app_port = app_port_f.get();
    TEST_ASSERT(app_port > 0U);

    FecRxConfig fec_rx_cfg{};
    fec_rx_cfg.listen_ip = "127.0.0.1";
    fec_rx_cfg.listen_port = 0U;
    fec_rx_cfg.sys_group = "none";
    fec_rx_cfg.rep_group = "none";
    fec_rx_cfg.rx_mode = FecRxMode::UDP_LOOPBACK_SHIM;
    fec_rx_cfg.app_ip = "127.0.0.1";
    fec_rx_cfg.app_port = app_port;
    fec_rx_cfg.idle_exit_ms = 350U;
    fec_rx_cfg.max_wait_sec = 5.0;
    fec_rx_cfg.stats_csv = "none";
    fec_rx_cfg.quiet = true;

    std::promise<uint16_t> fec_rx_port_p;
    auto fec_rx_port_f = fec_rx_port_p.get_future();
    std::atomic<bool> fec_rx_stop{false};
    FecRxSummaryStats fec_rx_sum{};
    int fec_rx_rc = -1;
    std::thread fec_rx_thread([&]() {
        FecRxApplication app;
        fec_rx_rc = app.Run(
            fec_rx_cfg, fec_rx_stop,
            [&](uint16_t sys_p, uint16_t /*rep_p*/) { fec_rx_port_p.set_value(sys_p); },
            &fec_rx_sum);
    });
    const uint16_t fec_rx_port = fec_rx_port_f.get();
    TEST_ASSERT(fec_rx_port > 0U);

    FecTxConfig fec_tx_cfg{};
    fec_tx_cfg.in_ip = "127.0.0.1";
    fec_tx_cfg.in_port = 0U;
    fec_tx_cfg.tx_mode = FecTxMode::UDP_LOOPBACK_SHIM;
    fec_tx_cfg.sys_dst = "127.0.0.1:" + std::to_string(fec_rx_port);
    fec_tx_cfg.rep_dst = "127.0.0.1:" + std::to_string(fec_rx_port);
    fec_tx_cfg.block_ms = 200U;
    fec_tx_cfg.static_fec_pct = 20.0;
    fec_tx_cfg.idle_exit_ms = 250U;
    fec_tx_cfg.max_wait_sec = 5.0;
    fec_tx_cfg.stats_csv = "none";
    fec_tx_cfg.quiet = true;

    std::promise<uint16_t> fec_tx_in_p;
    auto fec_tx_in_f = fec_tx_in_p.get_future();
    std::atomic<bool> fec_tx_stop{false};
    FecTxSummaryStats fec_tx_sum{};
    int fec_tx_rc = -1;
    std::thread fec_tx_thread([&]() {
        FecTxApplication app;
        fec_tx_rc = app.Run(
            fec_tx_cfg, fec_tx_stop,
            [&](uint16_t in_p) { fec_tx_in_p.set_value(in_p); },
            &fec_tx_sum);
    });
    const uint16_t fec_tx_in_port = fec_tx_in_f.get();
    TEST_ASSERT(fec_tx_in_port > 0U);

    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "127.0.0.1";
    tx_cfg.dst_port = fec_tx_in_port;
    tx_cfg.profile = TrafficProfile::CBR;
    tx_cfg.rate_mbps = 4.0;
    tx_cfg.clock_source = ClockSource::REALTIME;
    tx_cfg.duration_sec = 0.45;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);

    fec_tx_thread.join();
    fec_rx_thread.join();
    rx_thread.join();

    TEST_ASSERT(tx_rc == 0 && fec_tx_rc == 0 && fec_rx_rc == 0 && rx_rc == 0);
    TEST_ASSERT(rx_sum.unique_rx_pkts > 50U);
    TEST_ASSERT(std::abs(rx_sum.pkt_delivery_ratio - 1.0) < 1e-9);
    TEST_ASSERT(fec_rx_sum.sys_passthrough_pkts == rx_sum.unique_rx_pkts);
    // Zero-hold systematic forward: p95 latency << 200 ms block window (< 3 ms = 3000 us)!
    std::cout << "  [Info] Zero-hold OWD p50=" << rx_sum.owd.p50_us
              << " us, p95=" << rx_sum.owd.p95_us << " us (block_ms=200)\n";
    TEST_ASSERT(rx_sum.owd.p95_us < 3000.0);
    return true;
}

// Helper: run VBR_VIDEO through burst-drop proxy (drops bursts inside each block)
bool RunStaticFecRecoveryCase(OptionBCodecMode codec_mode,
                              RsMatrixType rs_matrix,
                              const char* expected_active_codec,
                              const char* label) {
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.verify_body = true;
    rx_cfg.idle_exit_ms = 700U;
    rx_cfg.max_wait_sec = 8.0;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<uint16_t> app_port_p;
    auto app_port_f = app_port_p.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_sum{};
    int rx_rc = -1;
    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(rx_cfg, rx_stop,
                        [&](int /*fd*/, uint16_t port) { app_port_p.set_value(port); },
                        &rx_sum);
    });
    const uint16_t app_port = app_port_f.get();

    FecRxConfig fec_rx_cfg{};
    fec_rx_cfg.listen_ip = "127.0.0.1";
    fec_rx_cfg.listen_port = 0U;
    fec_rx_cfg.sys_group = "none";
    fec_rx_cfg.rep_group = "none";
    fec_rx_cfg.rx_mode = FecRxMode::UDP_LOOPBACK_SHIM;
    fec_rx_cfg.app_ip = "127.0.0.1";
    fec_rx_cfg.app_port = app_port;
    fec_rx_cfg.partial_decode = true;
    fec_rx_cfg.decode_timeout_ms = 250U;
    fec_rx_cfg.idle_exit_ms = 400U;
    fec_rx_cfg.max_wait_sec = 8.0;
    fec_rx_cfg.stats_csv = "none";
    fec_rx_cfg.quiet = true;

    std::promise<uint16_t> fec_rx_port_p;
    auto fec_rx_port_f = fec_rx_port_p.get_future();
    std::atomic<bool> fec_rx_stop{false};
    FecRxSummaryStats fec_rx_sum{};
    int fec_rx_rc = -1;
    std::thread fec_rx_thread([&]() {
        FecRxApplication app;
        fec_rx_rc = app.Run(
            fec_rx_cfg, fec_rx_stop,
            [&](uint16_t sys_p, uint16_t /*rep_p*/) { fec_rx_port_p.set_value(sys_p); },
            &fec_rx_sum);
    });
    const uint16_t fec_rx_port = fec_rx_port_f.get();

    // Burst-drop proxy: drops ~15% of systematic packets in 3-packet bursts (esi % 20 in {4,5,6})
    int proxy_fd = -1;
    const uint16_t proxy_port = BindEphemeralUdpSocket(proxy_fd);
    TEST_ASSERT(proxy_port > 0U);
    struct sockaddr_in fec_rx_dst {};
    fec_rx_dst.sin_family = AF_INET;
    fec_rx_dst.sin_port = htons(fec_rx_port);
    inet_pton(AF_INET, "127.0.0.1", &fec_rx_dst.sin_addr);

    std::atomic<bool> proxy_stop{false};
    std::atomic<uint64_t> proxy_dropped{0U};
    std::thread proxy_thread([&]() {
        std::array<uint8_t, 4096> buf{};
        struct pollfd pfd {};
        pfd.fd = proxy_fd;
        pfd.events = POLLIN;
        while (!proxy_stop.load(std::memory_order_relaxed)) {
            if (::poll(&pfd, 1, 10) <= 0) continue;
            while (true) {
                const ssize_t n = ::recv(proxy_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                if (n <= 0) break;
                LoopbackShimHeader shim{};
                if (ParseLoopbackShim(buf.data(), static_cast<size_t>(n), shim) &&
                    !shim.is_repair &&
                    static_cast<size_t>(n) > kLoopbackShimBytes + kSourceFecTrailerBytes) {
                    SourceFecTrailer tr{};
                    size_t adu_len = 0U;
                    if (SplitSourcePacketWithTrailer(
                            buf.data() + kLoopbackShimBytes,
                            static_cast<size_t>(n) - kLoopbackShimBytes, adu_len, tr)) {
                        const uint16_t mod = static_cast<uint16_t>(tr.esi % 20U);
                        if (mod >= 4U && mod <= 6U) {
                            proxy_dropped.fetch_add(1U, std::memory_order_relaxed);
                            continue;
                        }
                    }
                }
                (void)::sendto(proxy_fd, buf.data(), static_cast<size_t>(n), 0,
                               reinterpret_cast<const struct sockaddr*>(&fec_rx_dst),
                               sizeof(fec_rx_dst));
            }
        }
    });

    FecTxConfig fec_tx_cfg{};
    fec_tx_cfg.in_ip = "127.0.0.1";
    fec_tx_cfg.in_port = 0U;
    fec_tx_cfg.tx_mode = FecTxMode::UDP_LOOPBACK_SHIM;
    fec_tx_cfg.sys_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.rep_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.block_ms = 120U;
    fec_tx_cfg.max_k = 60U;
    fec_tx_cfg.codec_mode = codec_mode;
    fec_tx_cfg.rs_matrix = rs_matrix;
    fec_tx_cfg.static_fec_pct = 40.0;
    fec_tx_cfg.idle_exit_ms = 250U;
    fec_tx_cfg.max_wait_sec = 8.0;
    fec_tx_cfg.stats_csv = "none";
    fec_tx_cfg.quiet = true;

    std::promise<uint16_t> fec_tx_in_p;
    auto fec_tx_in_f = fec_tx_in_p.get_future();
    std::atomic<bool> fec_tx_stop{false};
    FecTxSummaryStats fec_tx_sum{};
    int fec_tx_rc = -1;
    std::thread fec_tx_thread([&]() {
        FecTxApplication app;
        fec_tx_rc = app.Run(
            fec_tx_cfg, fec_tx_stop,
            [&](uint16_t in_p) { fec_tx_in_p.set_value(in_p); },
            &fec_tx_sum);
    });
    const uint16_t fec_tx_in_port = fec_tx_in_f.get();

    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "127.0.0.1";
    tx_cfg.dst_port = fec_tx_in_port;
    tx_cfg.profile = TrafficProfile::VBR_VIDEO;
    tx_cfg.rate_mbps = 4.0;
    tx_cfg.fps = 30.0;
    tx_cfg.gop = 10U;
    tx_cfg.iframe_ratio = 3.0;
    tx_cfg.duration_sec = 0.6;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);

    fec_tx_thread.join();
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    proxy_stop.store(true);
    proxy_thread.join();
    ::close(proxy_fd);
    fec_rx_thread.join();
    rx_thread.join();

    std::cout << "  [Info] " << label << ": dropped=" << proxy_dropped.load()
              << " recovered=" << fec_rx_sum.fec_recovered_pkts
              << " PDR=" << rx_sum.pkt_delivery_ratio
              << " FramePDR=" << rx_sum.frame_delivery_ratio << "\n";

    TEST_ASSERT(tx_rc == 0 && fec_tx_rc == 0 && fec_rx_rc == 0 && rx_rc == 0);
    TEST_ASSERT(proxy_dropped.load() > 5U);
    TEST_ASSERT(fec_rx_sum.fec_recovered_pkts == proxy_dropped.load());
    TEST_ASSERT(fec_rx_sum.blocks_zero_loss + fec_rx_sum.blocks_full_fec_recovered +
                    fec_rx_sum.blocks_partial_fec_recovered + fec_rx_sum.blocks_unrecovered ==
                fec_rx_sum.blocks_total);
    TEST_ASSERT(fec_rx_sum.pre_fec_loss_pct > 0.0);
    TEST_ASSERT(fec_rx_sum.active_codec == expected_active_codec);
    TEST_ASSERT(std::abs(rx_sum.pkt_delivery_ratio - 1.0) < 1e-9);
    TEST_ASSERT(std::abs(rx_sum.frame_delivery_ratio - 1.0) < 1e-9);
    TEST_ASSERT(rx_sum.crc_errors == 0U && rx_sum.body_verify_errors == 0U);
    return true;
}

// 2. Tests VBR_VIDEO 40% recovery over 15% burst loss with both RS_256 and RaptorQ.
bool TestLiveStaticFecRecoveryRs256AndRaptorQ() {
    if (!RunStaticFecRecoveryCase(OptionBCodecMode::HARD_RS_256,
                                  RsMatrixType::RFC6865_VANDERMONDE,
                                  "RS_256",
                                  "RFC6865-RS256")) {
        return false;
    }
    if (!RunStaticFecRecoveryCase(OptionBCodecMode::HARD_RAPTORQ,
                                  RsMatrixType::RFC6865_VANDERMONDE,
                                  "RAPTORQ",
                                  "RFC6330-RaptorQ")) {
        return false;
    }
    return true;
}

// Helper for Test 3: Severe loss (> R missing) comparing partial_decode on vs off
bool RunSevereLossCase(bool partial_decode,
                       uint64_t& out_unique_rx,
                       uint64_t& out_salvaged,
                       uint64_t& out_crc_err,
                       uint8_t* out_max_failed_blocks = nullptr) {
    int fb_fd = -1;
    uint16_t fb_port = 0U;
    std::vector<std::vector<uint8_t>> fb_pkts;
    std::atomic<bool> fb_stop{false};
    std::thread fb_thread;
    if (out_max_failed_blocks != nullptr) {
        *out_max_failed_blocks = 0U;
        fb_port = BindEphemeralUdpSocket(fb_fd);
        TEST_ASSERT(fb_port > 0U);
        fb_thread = std::thread([&]() {
            std::array<uint8_t, 512> buf{};
            struct pollfd pfd {};
            pfd.fd = fb_fd;
            pfd.events = POLLIN;
            while (!fb_stop.load(std::memory_order_relaxed)) {
                if (::poll(&pfd, 1, 10) <= 0) continue;
                while (true) {
                    const ssize_t n = ::recv(fb_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                    if (n <= 0) break;
                    fb_pkts.emplace_back(buf.data(), buf.data() + n);
                }
            }
        });
    }
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.verify_body = true;
    rx_cfg.idle_exit_ms = 700U;
    rx_cfg.max_wait_sec = 8.0;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<uint16_t> app_port_p;
    auto app_port_f = app_port_p.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_sum{};
    int rx_rc = -1;
    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(rx_cfg, rx_stop,
                        [&](int /*fd*/, uint16_t port) { app_port_p.set_value(port); },
                        &rx_sum);
    });
    const uint16_t app_port = app_port_f.get();

    FecRxConfig fec_rx_cfg{};
    fec_rx_cfg.listen_ip = "127.0.0.1";
    fec_rx_cfg.listen_port = 0U;
    fec_rx_cfg.sys_group = "none";
    fec_rx_cfg.rep_group = "none";
    fec_rx_cfg.rx_mode = FecRxMode::UDP_LOOPBACK_SHIM;
    fec_rx_cfg.app_ip = "127.0.0.1";
    fec_rx_cfg.app_port = app_port;
    fec_rx_cfg.partial_decode = partial_decode;
    fec_rx_cfg.decode_timeout_ms = 120U;
    fec_rx_cfg.idle_exit_ms = 250U;
    fec_rx_cfg.max_wait_sec = 8.0;
    fec_rx_cfg.stats_csv = "none";
    fec_rx_cfg.quiet = true;
    if (out_max_failed_blocks != nullptr) {
        fec_rx_cfg.feedback_mode = FeedbackMode::COMPACT_ET_UDP;
        fec_rx_cfg.fb_ip = "127.0.0.1";
        fec_rx_cfg.fb_port = fb_port;
        fec_rx_cfg.fb_min_ms = 60U;
        fec_rx_cfg.fb_max_ms = 100U;
        fec_rx_cfg.fb_dither_ms = 0U;
    }

    std::promise<uint16_t> fec_rx_port_p;
    auto fec_rx_port_f = fec_rx_port_p.get_future();
    std::atomic<bool> fec_rx_stop{false};
    FecRxSummaryStats fec_rx_sum{};
    int fec_rx_rc = -1;
    std::thread fec_rx_thread([&]() {
        FecRxApplication app;
        fec_rx_rc = app.Run(
            fec_rx_cfg, fec_rx_stop,
            [&](uint16_t sys_p, uint16_t /*rep_p*/) { fec_rx_port_p.set_value(sys_p); },
            &fec_rx_sum);
    });
    const uint16_t fec_rx_port = fec_rx_port_f.get();

    // Severe drop proxy on N=300 RS_256 (K=200, R=100 => B_sub=2 interleaved sub-blocks):
    // drops 60 even ESIs (sub-block 0 > 50 capacity => fails) and 10 odd ESIs (sub-block 1 <= 50 =>
    // recovers all 10 odd packets cleanly iff partial_decode=on!).
    int proxy_fd = -1;
    const uint16_t proxy_port = BindEphemeralUdpSocket(proxy_fd);
    TEST_ASSERT(proxy_port > 0U);
    struct sockaddr_in fec_rx_dst {};
    fec_rx_dst.sin_family = AF_INET;
    fec_rx_dst.sin_port = htons(fec_rx_port);
    inet_pton(AF_INET, "127.0.0.1", &fec_rx_dst.sin_addr);

    std::atomic<bool> proxy_stop{false};
    std::thread proxy_thread([&]() {
        std::array<uint8_t, 4096> buf{};
        struct pollfd pfd {};
        pfd.fd = proxy_fd;
        pfd.events = POLLIN;
        while (!proxy_stop.load(std::memory_order_relaxed)) {
            if (::poll(&pfd, 1, 10) <= 0) continue;
            while (true) {
                const ssize_t n = ::recv(proxy_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                if (n <= 0) break;
                LoopbackShimHeader shim{};
                if (ParseLoopbackShim(buf.data(), static_cast<size_t>(n), shim) &&
                    !shim.is_repair &&
                    static_cast<size_t>(n) > kLoopbackShimBytes + kSourceFecTrailerBytes) {
                    SourceFecTrailer tr{};
                    size_t adu_len = 0U;
                    if (SplitSourcePacketWithTrailer(
                            buf.data() + kLoopbackShimBytes,
                            static_cast<size_t>(n) - kLoopbackShimBytes, adu_len, tr)) {
                        if (((tr.esi % 2U) == 0U && tr.esi < 120U) ||
                            ((tr.esi % 2U) == 1U && tr.esi < 20U)) {
                            continue;
                        }
                    }
                }
                (void)::sendto(proxy_fd, buf.data(), static_cast<size_t>(n), 0,
                               reinterpret_cast<const struct sockaddr*>(&fec_rx_dst),
                               sizeof(fec_rx_dst));
            }
        }
    });

    FecTxConfig fec_tx_cfg{};
    fec_tx_cfg.in_ip = "127.0.0.1";
    fec_tx_cfg.in_port = 0U;
    fec_tx_cfg.tx_mode = FecTxMode::UDP_LOOPBACK_SHIM;
    fec_tx_cfg.sys_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.rep_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.block_ms = 250U;
    fec_tx_cfg.max_k = 200U;
    fec_tx_cfg.codec_mode = OptionBCodecMode::HARD_RS_256;
    fec_tx_cfg.static_repair_pkts = 100;
    fec_tx_cfg.idle_exit_ms = 120U;
    fec_tx_cfg.max_wait_sec = 8.0;
    fec_tx_cfg.stats_csv = "none";
    fec_tx_cfg.quiet = true;

    std::promise<uint16_t> fec_tx_in_p;
    auto fec_tx_in_f = fec_tx_in_p.get_future();
    std::atomic<bool> fec_tx_stop{false};
    int fec_tx_rc = -1;
    std::thread fec_tx_thread([&]() {
        FecTxApplication app;
        fec_tx_rc = app.Run(
            fec_tx_cfg, fec_tx_stop,
            [&](uint16_t in_p) { fec_tx_in_p.set_value(in_p); },
            nullptr);
    });
    const uint16_t fec_tx_in_port = fec_tx_in_f.get();

    // Send exact 200 deterministic CBR packets (1 block)
    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "127.0.0.1";
    tx_cfg.dst_port = fec_tx_in_port;
    tx_cfg.profile = TrafficProfile::CBR;
    tx_cfg.pkt_bytes = 600U;
    tx_cfg.pps = 2000.0;
    tx_cfg.max_packets = 200U;
    tx_cfg.duration_sec = 5.0;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);

    fec_tx_thread.join();
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    proxy_stop.store(true);
    proxy_thread.join();
    ::close(proxy_fd);
    fec_rx_thread.join();
    rx_thread.join();
    if (out_max_failed_blocks != nullptr) {
        fb_stop.store(true);
        fb_thread.join();
        ::close(fb_fd);
        for (const auto& pkt : fb_pkts) {
            if (DetectUplinkFeedbackKind(pkt.data(), pkt.size()) ==
                UplinkFeedbackKind::COMPACT_DIAGNOSTIC) {
                CompactDiagReport rep{};
                if (ParseCompactDiagReport(pkt.data(), pkt.size(), rep) && !rep.items.empty()) {
                    *out_max_failed_blocks =
                        std::max(*out_max_failed_blocks, rep.items[0].failed_blocks);
                }
            }
        }
    }

    TEST_ASSERT(tx_rc == 0 && fec_tx_rc == 0 && fec_rx_rc == 0 && rx_rc == 0);
    TEST_ASSERT(fec_rx_sum.blocks_zero_loss + fec_rx_sum.blocks_full_fec_recovered +
                    fec_rx_sum.blocks_partial_fec_recovered + fec_rx_sum.blocks_unrecovered ==
                fec_rx_sum.blocks_total);
    out_unique_rx = rx_sum.unique_rx_pkts;
    out_salvaged = fec_rx_sum.partial_salvaged_pkts;
    out_crc_err = rx_sum.crc_errors + rx_sum.body_verify_errors;
    return true;
}

// 3. Severe drop > R: partial_decode=on salvages strictly more packets with 0 CRC errors
//    and signals failed_blocks > 0 in uplink diagnostic feedback.
bool TestLivePartialDecodeRecoveryOnPipeline() {
    uint64_t rx_off = 0U, salv_off = 0U, err_off = 0U;
    uint64_t rx_on = 0U, salv_on = 0U, err_on = 0U;
    uint8_t failed_blocks_on = 0U;
    TEST_ASSERT(RunSevereLossCase(false, rx_off, salv_off, err_off));
    TEST_ASSERT(RunSevereLossCase(true, rx_on, salv_on, err_on, &failed_blocks_on));

    std::cout << "  [Info] PartialDecode=OFF rx=" << rx_off << " salvaged=" << salv_off
              << " | PartialDecode=ON rx=" << rx_on << " salvaged=" << salv_on
              << " fb_failed_blocks=" << static_cast<unsigned int>(failed_blocks_on) << "\n";
    TEST_ASSERT(err_off == 0U && err_on == 0U);
    TEST_ASSERT(salv_off == 0U);
    TEST_ASSERT(salv_on > 0U);
    TEST_ASSERT(rx_on > rx_off);
    TEST_ASSERT(failed_blocks_on > 0U);
    return true;
}

// Helper for Test 4: Verify VBR-3 recovery + each uplink feedback mode
bool RunVbr3AndFeedbackCase(FeedbackMode fb_mode,
                            bool inject_loss,
                            uint16_t vbr3_sym_bytes,
                            uint16_t m_pack,
                            std::vector<std::vector<uint8_t>>& out_fb_pkts) {
    out_fb_pkts.clear();
    int fb_fd = -1;
    const uint16_t fb_port = BindEphemeralUdpSocket(fb_fd);
    TEST_ASSERT(fb_port > 0U);

    std::atomic<bool> fb_stop{false};
    std::thread fb_thread([&]() {
        std::array<uint8_t, 512> buf{};
        struct pollfd pfd {};
        pfd.fd = fb_fd;
        pfd.events = POLLIN;
        while (!fb_stop.load(std::memory_order_relaxed)) {
            if (::poll(&pfd, 1, 10) <= 0) continue;
            while (true) {
                const ssize_t n = ::recv(fb_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                if (n <= 0) break;
                out_fb_pkts.emplace_back(buf.data(), buf.data() + n);
            }
        }
    });

    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.verify_body = true;
    rx_cfg.idle_exit_ms = 700U;
    rx_cfg.max_wait_sec = 8.0;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<uint16_t> app_port_p;
    auto app_port_f = app_port_p.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_sum{};
    int rx_rc = -1;
    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(rx_cfg, rx_stop,
                        [&](int /*fd*/, uint16_t port) { app_port_p.set_value(port); },
                        &rx_sum);
    });
    const uint16_t app_port = app_port_f.get();

    FecRxConfig fec_rx_cfg{};
    fec_rx_cfg.listen_ip = "127.0.0.1";
    fec_rx_cfg.listen_port = 0U;
    fec_rx_cfg.sys_group = "none";
    fec_rx_cfg.rep_group = "none";
    fec_rx_cfg.rx_mode = FecRxMode::UDP_LOOPBACK_SHIM;
    fec_rx_cfg.app_ip = "127.0.0.1";
    fec_rx_cfg.app_port = app_port;
    fec_rx_cfg.vbr3_sym_bytes = vbr3_sym_bytes;
    fec_rx_cfg.decode_timeout_ms = 150U;
    fec_rx_cfg.feedback_mode = fb_mode;
    fec_rx_cfg.fb_ip = "127.0.0.1";
    fec_rx_cfg.fb_port = fb_port;
    fec_rx_cfg.fb_min_ms = 80U;
    fec_rx_cfg.fb_max_ms = 120U;
    fec_rx_cfg.fb_dither_ms = 0U;
    fec_rx_cfg.idle_exit_ms = 380U;
    fec_rx_cfg.max_wait_sec = 8.0;
    fec_rx_cfg.stats_csv = "none";
    fec_rx_cfg.quiet = true;

    std::promise<uint16_t> fec_rx_port_p;
    auto fec_rx_port_f = fec_rx_port_p.get_future();
    std::atomic<bool> fec_rx_stop{false};
    FecRxSummaryStats fec_rx_sum{};
    int fec_rx_rc = -1;
    std::thread fec_rx_thread([&]() {
        FecRxApplication app;
        fec_rx_rc = app.Run(
            fec_rx_cfg, fec_rx_stop,
            [&](uint16_t sys_p, uint16_t /*rep_p*/) { fec_rx_port_p.set_value(sys_p); },
            &fec_rx_sum);
    });
    const uint16_t fec_rx_port = fec_rx_port_f.get();

    int proxy_fd = -1;
    const uint16_t proxy_port = BindEphemeralUdpSocket(proxy_fd);
    TEST_ASSERT(proxy_port > 0U);
    struct sockaddr_in fec_rx_dst {};
    fec_rx_dst.sin_family = AF_INET;
    fec_rx_dst.sin_port = htons(fec_rx_port);
    inet_pton(AF_INET, "127.0.0.1", &fec_rx_dst.sin_addr);

    std::atomic<bool> proxy_stop{false};
    std::atomic<uint64_t> sys_seen{0U};
    std::thread proxy_thread([&]() {
        std::array<uint8_t, 4096> buf{};
        struct pollfd pfd {};
        pfd.fd = proxy_fd;
        pfd.events = POLLIN;
        while (!proxy_stop.load(std::memory_order_relaxed)) {
            if (::poll(&pfd, 1, 10) <= 0) continue;
            while (true) {
                const ssize_t n = ::recv(proxy_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                if (n <= 0) break;
                LoopbackShimHeader shim{};
                if (inject_loss &&
                    ParseLoopbackShim(buf.data(), static_cast<size_t>(n), shim) &&
                    !shim.is_repair) {
                    const uint64_t idx = sys_seen.fetch_add(1U, std::memory_order_relaxed);
                    if ((idx % 12U) == 3U || (idx % 12U) == 4U) {
                        continue;
                    }
                }
                (void)::sendto(proxy_fd, buf.data(), static_cast<size_t>(n), 0,
                               reinterpret_cast<const struct sockaddr*>(&fec_rx_dst),
                               sizeof(fec_rx_dst));
            }
        }
    });

    FecTxConfig fec_tx_cfg{};
    fec_tx_cfg.in_ip = "127.0.0.1";
    fec_tx_cfg.in_port = 0U;
    fec_tx_cfg.tx_mode = FecTxMode::UDP_LOOPBACK_SHIM;
    fec_tx_cfg.sys_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.rep_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.block_ms = 100U;
    fec_tx_cfg.max_k = 120U;
    fec_tx_cfg.vbr3_sym_bytes = vbr3_sym_bytes;
    fec_tx_cfg.vbr3_m_pack = m_pack;
    fec_tx_cfg.codec_mode = OptionBCodecMode::HARD_RAPTORQ;
    fec_tx_cfg.static_fec_pct = 50.0;
    fec_tx_cfg.idle_exit_ms = 220U;
    fec_tx_cfg.max_wait_sec = 8.0;
    fec_tx_cfg.stats_csv = "none";
    fec_tx_cfg.quiet = true;

    std::promise<uint16_t> fec_tx_in_p;
    auto fec_tx_in_f = fec_tx_in_p.get_future();
    std::atomic<bool> fec_tx_stop{false};
    int fec_tx_rc = -1;
    std::thread fec_tx_thread([&]() {
        FecTxApplication app;
        fec_tx_rc = app.Run(
            fec_tx_cfg, fec_tx_stop,
            [&](uint16_t in_p) { fec_tx_in_p.set_value(in_p); },
            nullptr);
    });
    const uint16_t fec_tx_in_port = fec_tx_in_f.get();

    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "127.0.0.1";
    tx_cfg.dst_port = fec_tx_in_port;
    tx_cfg.profile = TrafficProfile::DIGITAL_TWIN;
    tx_cfg.update_hz = 100.0;
    tx_cfg.min_bytes = 60U;
    tx_cfg.max_bytes = 300U;
    tx_cfg.snapshot_every = 10U;
    tx_cfg.snapshot_bytes = 900U;
    tx_cfg.duration_sec = 0.45;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);

    fec_tx_thread.join();
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    proxy_stop.store(true);
    proxy_thread.join();
    ::close(proxy_fd);
    fec_rx_thread.join();
    rx_thread.join();
    fb_stop.store(true);
    fb_thread.join();
    ::close(fb_fd);

    TEST_ASSERT(tx_rc == 0 && fec_tx_rc == 0 && fec_rx_rc == 0 && rx_rc == 0);
    if (vbr3_sym_bytes > 0U && inject_loss) {
        TEST_ASSERT(std::abs(rx_sum.pkt_delivery_ratio - 1.0) < 1e-9);
        TEST_ASSERT(fec_rx_sum.fec_recovered_pkts > 0U);
    }
    return true;
}

// 4. Tests VBR-3 T=160, m_pack=4 live socket recovery AND all 3 feedback modes.
bool TestLiveVbr3ChunkedAndFeedbackModes() {
    // Case A: VBR-3 T=160, m_pack=4 with loss + COMPACT_ET_UDP (40 B diag expected)
    std::vector<std::vector<uint8_t>> diag_fb;
    TEST_ASSERT(RunVbr3AndFeedbackCase(
        FeedbackMode::COMPACT_ET_UDP, true, 160U, 4U, diag_fb));
    TEST_ASSERT(!diag_fb.empty());
    bool saw_40b = false;
    for (const auto& pkt : diag_fb) {
        const auto kind = DetectUplinkFeedbackKind(pkt.data(), pkt.size());
        if (kind == UplinkFeedbackKind::COMPACT_DIAGNOSTIC) {
            TEST_ASSERT(pkt.size() == 40U);
            CompactDiagReport rep{};
            TEST_ASSERT(ParseCompactDiagReport(pkt.data(), pkt.size(), rep));
            saw_40b = true;
        }
    }
    TEST_ASSERT(saw_40b);

    // Case B: Zero-loss COMPACT_ET_UDP -> exact 14 B quiet heartbeats
    std::vector<std::vector<uint8_t>> hb_fb;
    TEST_ASSERT(RunVbr3AndFeedbackCase(
        FeedbackMode::COMPACT_ET_UDP, false, 160U, 4U, hb_fb));
    TEST_ASSERT(!hb_fb.empty());
    for (const auto& pkt : hb_fb) {
        TEST_ASSERT(pkt.size() == 14U);
        TEST_ASSERT(DetectUplinkFeedbackKind(pkt.data(), pkt.size()) ==
                    UplinkFeedbackKind::COMPACT_HEARTBEAT_14B);
    }

    // Case C: RFC3611_RTCP_XR -> exact 96 B Compound RTCP XR
    std::vector<std::vector<uint8_t>> xr_fb;
    TEST_ASSERT(RunVbr3AndFeedbackCase(
        FeedbackMode::RFC3611_RTCP_XR, true, 0U, 1U, xr_fb));
    TEST_ASSERT(!xr_fb.empty());
    for (const auto& pkt : xr_fb) {
        TEST_ASSERT(pkt.size() == 96U);
        TEST_ASSERT(DetectUplinkFeedbackKind(pkt.data(), pkt.size()) ==
                    UplinkFeedbackKind::RFC3611_COMPOUND_RTCP_XR);
        CompoundRtcpXrReport parsed{};
        TEST_ASSERT(ParseCompoundRtcpXr96B(pkt.data(), pkt.size(), parsed));
    }

    // Case D: Feedback OFF -> 0 packets emitted
    std::vector<std::vector<uint8_t>> off_fb;
    TEST_ASSERT(RunVbr3AndFeedbackCase(FeedbackMode::OFF, true, 0U, 1U, off_fb));
    TEST_ASSERT(off_fb.empty());

    // Case E: RFC3611_RTCP_XR rolling interval reset regression
    // Interval 1 sees an unrecovered block (discard_rate > 0), then Interval 2 sees clean
    // blocks and MUST report discard_rate == 0 && loss_rate == 0 (no lifetime windup!).
    {
        int fb_fd = -1;
        const uint16_t fb_port = BindEphemeralUdpSocket(fb_fd);
        TEST_ASSERT(fb_port > 0U);
        std::vector<CompoundRtcpXrReport> xr_reports;
        std::atomic<bool> fb_stop{false};
        std::thread fb_thread([&]() {
            std::array<uint8_t, 512> buf{};
            struct pollfd pfd {};
            pfd.fd = fb_fd;
            pfd.events = POLLIN;
            while (!fb_stop.load(std::memory_order_relaxed)) {
                if (::poll(&pfd, 1, 10) <= 0) continue;
                while (true) {
                    const ssize_t n = ::recv(fb_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                    if (n <= 0) break;
                    CompoundRtcpXrReport parsed{};
                    if (n == static_cast<ssize_t>(kCompoundRtcpXrBytes) &&
                        ParseCompoundRtcpXr96B(buf.data(), static_cast<size_t>(n), parsed)) {
                        xr_reports.push_back(parsed);
                    }
                }
            }
        });

        int sink_fd = -1;
        const uint16_t sink_port = BindEphemeralUdpSocket(sink_fd);
        TEST_ASSERT(sink_port > 0U);

        FecRxConfig fec_rx_cfg{};
        fec_rx_cfg.listen_ip = "127.0.0.1";
        fec_rx_cfg.listen_port = 0U;
        fec_rx_cfg.sys_group = "none";
        fec_rx_cfg.rep_group = "none";
        fec_rx_cfg.rx_mode = FecRxMode::UDP_LOOPBACK_SHIM;
        fec_rx_cfg.app_ip = "127.0.0.1";
        fec_rx_cfg.app_port = sink_port;
        fec_rx_cfg.partial_decode = false;
        fec_rx_cfg.decode_timeout_ms = 50U;
        fec_rx_cfg.feedback_mode = FeedbackMode::RFC3611_RTCP_XR;
        fec_rx_cfg.fb_ip = "127.0.0.1";
        fec_rx_cfg.fb_port = fb_port;
        fec_rx_cfg.fb_min_ms = 60U;
        fec_rx_cfg.fb_max_ms = 120U;
        fec_rx_cfg.idle_exit_ms = 400U;
        fec_rx_cfg.max_wait_sec = 5.0;
        fec_rx_cfg.stats_csv = "none";
        fec_rx_cfg.quiet = true;

        std::promise<uint16_t> fec_rx_port_p;
        auto fec_rx_port_f = fec_rx_port_p.get_future();
        std::atomic<bool> fec_rx_stop{false};
        int fec_rx_rc = -1;
        std::thread fec_rx_thread([&]() {
            FecRxApplication app;
            fec_rx_rc = app.Run(
                fec_rx_cfg, fec_rx_stop,
                [&](uint16_t sys_p, uint16_t /*rep_p*/) { fec_rx_port_p.set_value(sys_p); },
                nullptr);
        });
        const uint16_t fec_rx_port = fec_rx_port_f.get();

        const int raw_tx = ::socket(AF_INET, SOCK_DGRAM, 0);
        TEST_ASSERT(raw_tx >= 0);
        struct sockaddr_in dst {};
        dst.sin_family = AF_INET;
        dst.sin_port = htons(fec_rx_port);
        inet_pton(AF_INET, "127.0.0.1", &dst.sin_addr);

        auto send_sys = [&](uint16_t sbn, uint16_t esi) {
            std::vector<uint8_t> pkt(kLoopbackShimBytes + 64U + kSourceFecTrailerBytes, 0U);
            PackLoopbackShim(pkt.data(), false, 0U);
            pkt[kLoopbackShimBytes] = static_cast<uint8_t>(esi);
            PackSourceFecTrailer(pkt.data() + kLoopbackShimBytes + 64U, sbn, esi);
            (void)::sendto(raw_tx, pkt.data(), pkt.size(), 0,
                           reinterpret_cast<const struct sockaddr*>(&dst), sizeof(dst));
        };

        // Block 0: drop ESIs 2,3,4,5 (gap -> unrecovered)
        for (uint16_t esi = 0U; esi < 10U; ++esi) {
            if (esi >= 2U && esi <= 5U) continue;
            send_sys(0U, esi);
        }
        // Wait > 2*decode_timeout_ms + fb_min_ms so Block 0 retires and XR interval 1 fires
        std::this_thread::sleep_for(std::chrono::milliseconds(180));

        // Block 1: completely clean (0..9 all delivered), wait so Block 1 retires & XR interval 2 fires
        for (uint16_t esi = 0U; esi < 10U; ++esi) {
            send_sys(1U, esi);
        }
        std::this_thread::sleep_for(std::chrono::milliseconds(220));

        ::close(raw_tx);
        fec_rx_thread.join();
        fb_stop.store(true);
        fb_thread.join();
        ::close(fb_fd);
        ::close(sink_fd);

        TEST_ASSERT(fec_rx_rc == 0);
        bool saw_nonzero_discard = false;
        bool saw_clean_after_loss = false;
        for (const auto& r : xr_reports) {
            if (r.discard_rate > 0U && r.loss_rate > 0U) {
                saw_nonzero_discard = true;
            } else if (saw_nonzero_discard && r.discard_rate == 0U && r.loss_rate == 0U) {
                saw_clean_after_loss = true;
            }
        }
        TEST_ASSERT(saw_nonzero_discard);
        TEST_ASSERT(saw_clean_after_loss);
    }
    return true;
}

bool RunFfmpegStream(uint16_t dst_port) {
    const pid_t pid = ::fork();
    if (pid < 0) return false;
    if (pid == 0) {
        const std::string url = "rtp://127.0.0.1:" + std::to_string(dst_port);
        char arg0[] = "/usr/bin/ffmpeg";
        char arg1[] = "-loglevel";
        char arg2[] = "error";
        char arg3[] = "-re";
        char arg4[] = "-f";
        char arg5[] = "lavfi";
        char arg6[] = "-i";
        char arg7[] = "testsrc=size=320x240:rate=25";
        char arg8[] = "-t";
        char arg9[] = "2.5";
        char arg10[] = "-c:v";
        char arg11[] = "libx264";
        char arg12[] = "-preset";
        char arg13[] = "ultrafast";
        char arg14[] = "-tune";
        char arg15[] = "zerolatency";
        char arg16[] = "-g";
        char arg17[] = "25";
        char arg18[] = "-f";
        char arg19[] = "rtp_mpegts";
        std::string url_copy = url;
        char* const argv_exec[] = {
            arg0, arg1, arg2, arg3, arg4, arg5, arg6, arg7, arg8, arg9,
            arg10, arg11, arg12, arg13, arg14, arg15, arg16, arg17, arg18, arg19,
            &url_copy[0], nullptr
        };
        ::execvp(arg0, argv_exec);
        ::_exit(127);
    }
    int status = 0;
    while (::waitpid(pid, &status, 0) < 0 && errno == EINTR) {}
    return WIFEXITED(status) && WEXITSTATUS(status) == 0;
}

bool RunFfmpegCase(bool with_fec, RxSummaryStats& out_rx_sum) {
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.mode = PayloadDetectMode::RTP_MPEGTS;
    rx_cfg.idle_exit_ms = 400U;
    rx_cfg.max_wait_sec = 8.0;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<uint16_t> app_port_p;
    auto app_port_f = app_port_p.get_future();
    std::atomic<bool> rx_stop{false};
    int rx_rc = -1;
    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(rx_cfg, rx_stop,
                        [&](int /*fd*/, uint16_t port) { app_port_p.set_value(port); },
                        &out_rx_sum);
    });
    const uint16_t app_port = app_port_f.get();

    if (!with_fec) {
        // Direct ffmpeg -> 10% burst-drop proxy -> udp_rx_app
        int proxy_fd = -1;
        const uint16_t proxy_port = BindEphemeralUdpSocket(proxy_fd);
        TEST_ASSERT(proxy_port > 0U);
        struct sockaddr_in app_dst {};
        app_dst.sin_family = AF_INET;
        app_dst.sin_port = htons(app_port);
        inet_pton(AF_INET, "127.0.0.1", &app_dst.sin_addr);

        std::atomic<bool> proxy_stop{false};
        std::atomic<uint64_t> cnt{0U};
        std::thread proxy_thread([&]() {
            std::array<uint8_t, 4096> buf{};
            struct pollfd pfd {};
            pfd.fd = proxy_fd;
            pfd.events = POLLIN;
            while (!proxy_stop.load(std::memory_order_relaxed)) {
                if (::poll(&pfd, 1, 10) <= 0) continue;
                while (true) {
                    const ssize_t n = ::recv(proxy_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                    if (n <= 0) break;
                    const uint64_t i = cnt.fetch_add(1U, std::memory_order_relaxed);
                    if ((i % 20U) == 5U || (i % 20U) == 6U) {
                        continue;
                    }
                    (void)::sendto(proxy_fd, buf.data(), static_cast<size_t>(n), 0,
                                   reinterpret_cast<const struct sockaddr*>(&app_dst),
                                   sizeof(app_dst));
                }
            }
        });

        TEST_ASSERT(RunFfmpegStream(proxy_port));
        std::this_thread::sleep_for(std::chrono::milliseconds(50));
        proxy_stop.store(true);
        proxy_thread.join();
        ::close(proxy_fd);
        rx_thread.join();
        TEST_ASSERT(rx_rc == 0);
        return true;
    }

    FecRxConfig fec_rx_cfg{};
    fec_rx_cfg.listen_ip = "127.0.0.1";
    fec_rx_cfg.listen_port = 0U;
    fec_rx_cfg.sys_group = "none";
    fec_rx_cfg.rep_group = "none";
    fec_rx_cfg.rx_mode = FecRxMode::UDP_LOOPBACK_SHIM;
    fec_rx_cfg.app_ip = "127.0.0.1";
    fec_rx_cfg.app_port = app_port;
    fec_rx_cfg.decode_timeout_ms = 200U;
    fec_rx_cfg.idle_exit_ms = 400U;
    fec_rx_cfg.max_wait_sec = 8.0;
    fec_rx_cfg.stats_csv = "none";
    fec_rx_cfg.quiet = true;

    std::promise<uint16_t> fec_rx_port_p;
    auto fec_rx_port_f = fec_rx_port_p.get_future();
    std::atomic<bool> fec_rx_stop{false};
    int fec_rx_rc = -1;
    std::thread fec_rx_thread([&]() {
        FecRxApplication app;
        fec_rx_rc = app.Run(
            fec_rx_cfg, fec_rx_stop,
            [&](uint16_t sys_p, uint16_t /*rep_p*/) { fec_rx_port_p.set_value(sys_p); },
            nullptr);
    });
    const uint16_t fec_rx_port = fec_rx_port_f.get();

    int proxy_fd = -1;
    const uint16_t proxy_port = BindEphemeralUdpSocket(proxy_fd);
    TEST_ASSERT(proxy_port > 0U);
    struct sockaddr_in fec_rx_dst {};
    fec_rx_dst.sin_family = AF_INET;
    fec_rx_dst.sin_port = htons(fec_rx_port);
    inet_pton(AF_INET, "127.0.0.1", &fec_rx_dst.sin_addr);

    std::atomic<bool> proxy_stop{false};
    std::atomic<uint64_t> sys_cnt{0U};
    std::thread proxy_thread([&]() {
        std::array<uint8_t, 4096> buf{};
        struct pollfd pfd {};
        pfd.fd = proxy_fd;
        pfd.events = POLLIN;
        while (!proxy_stop.load(std::memory_order_relaxed)) {
            if (::poll(&pfd, 1, 10) <= 0) continue;
            while (true) {
                const ssize_t n = ::recv(proxy_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                if (n <= 0) break;
                LoopbackShimHeader shim{};
                if (ParseLoopbackShim(buf.data(), static_cast<size_t>(n), shim) &&
                    !shim.is_repair) {
                    const uint64_t i = sys_cnt.fetch_add(1U, std::memory_order_relaxed);
                    if ((i % 20U) == 5U || (i % 20U) == 6U) {
                        continue;
                    }
                }
                (void)::sendto(proxy_fd, buf.data(), static_cast<size_t>(n), 0,
                               reinterpret_cast<const struct sockaddr*>(&fec_rx_dst),
                               sizeof(fec_rx_dst));
            }
        }
    });

    FecTxConfig fec_tx_cfg{};
    fec_tx_cfg.in_ip = "127.0.0.1";
    fec_tx_cfg.in_port = 0U;
    fec_tx_cfg.tx_mode = FecTxMode::UDP_LOOPBACK_SHIM;
    fec_tx_cfg.sys_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.rep_dst = "127.0.0.1:" + std::to_string(proxy_port);
    fec_tx_cfg.block_ms = 150U;
    fec_tx_cfg.max_k = 100U;
    fec_tx_cfg.codec_mode = OptionBCodecMode::AUTO;
    fec_tx_cfg.static_fec_pct = 40.0;
    fec_tx_cfg.idle_exit_ms = 300U;
    fec_tx_cfg.max_wait_sec = 8.0;
    fec_tx_cfg.stats_csv = "none";
    fec_tx_cfg.quiet = true;

    std::promise<uint16_t> fec_tx_in_p;
    auto fec_tx_in_f = fec_tx_in_p.get_future();
    std::atomic<bool> fec_tx_stop{false};
    int fec_tx_rc = -1;
    std::thread fec_tx_thread([&]() {
        FecTxApplication app;
        fec_tx_rc = app.Run(
            fec_tx_cfg, fec_tx_stop,
            [&](uint16_t in_p) { fec_tx_in_p.set_value(in_p); },
            nullptr);
    });
    const uint16_t fec_tx_in_port = fec_tx_in_f.get();

    TEST_ASSERT(RunFfmpegStream(fec_tx_in_port));

    fec_tx_thread.join();
    std::this_thread::sleep_for(std::chrono::milliseconds(60));
    proxy_stop.store(true);
    proxy_thread.join();
    ::close(proxy_fd);
    fec_rx_thread.join();
    rx_thread.join();

    TEST_ASSERT(fec_tx_rc == 0 && fec_rx_rc == 0 && rx_rc == 0);
    return true;
}

// 5. Real /usr/bin/ffmpeg rtp_mpegts over 10% burst-drop proxy: ts_cc_errors == 0 with FEC vs > 0 without FEC.
bool TestFfmpegMpegTsOverFecPipeline() {
    if (!std::filesystem::exists("/usr/bin/ffmpeg")) {
        std::cerr << "[SKIP] /usr/bin/ffmpeg not found\n";
        return false;
    }
    RxSummaryStats no_fec_sum{};
    RxSummaryStats with_fec_sum{};
    TEST_ASSERT(RunFfmpegCase(false, no_fec_sum));
    TEST_ASSERT(RunFfmpegCase(true, with_fec_sum));

    std::cout << "  [Info] FFmpeg PT=33 No-FEC: ts_pkts=" << no_fec_sum.ts.ts_pkts_total
              << " cc_err=" << no_fec_sum.ts.ts_cc_errors
              << " | With-FEC: ts_pkts=" << with_fec_sum.ts.ts_pkts_total
              << " cc_err=" << with_fec_sum.ts.ts_cc_errors << "\n";

    TEST_ASSERT(no_fec_sum.ts.ts_pkts_total > 100U);
    TEST_ASSERT(no_fec_sum.ts.ts_cc_errors > 0U);
    TEST_ASSERT(with_fec_sum.ts.ts_pkts_total > 100U);
    TEST_ASSERT(with_fec_sum.ts.ts_cc_errors == 0U);
    TEST_ASSERT(std::abs(with_fec_sum.pkt_delivery_ratio - 1.0) < 1e-9);
    return true;
}

}  // namespace

int main() {
    struct TestEntry {
        const char* name;
        bool (*fn)();
    };

    const std::array<TestEntry, 5> tests{{
        {"TestZeroHoldSystematicLatency", TestZeroHoldSystematicLatency},
        {"TestLiveStaticFecRecoveryRs256AndRaptorQ", TestLiveStaticFecRecoveryRs256AndRaptorQ},
        {"TestLivePartialDecodeRecoveryOnPipeline", TestLivePartialDecodeRecoveryOnPipeline},
        {"TestLiveVbr3ChunkedAndFeedbackModes", TestLiveVbr3ChunkedAndFeedbackModes},
        {"TestFfmpegMpegTsOverFecPipeline", TestFfmpegMpegTsOverFecPipeline},
    }};

    int passed = 0;
    for (const auto& t : tests) {
        std::cout << "[RUN ] " << t.name << "\n";
        const bool ok = t.fn();
        std::cout << (ok ? "[PASS] " : "[FAIL] ") << t.name << "\n";
        if (ok) {
            ++passed;
        }
    }
    std::cout << passed << "/" << tests.size() << " FEC pipeline tests passed\n";
    return (passed == static_cast<int>(tests.size())) ? 0 : 1;
}
