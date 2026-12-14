#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <future>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "linux_diag_reader.hpp"
#include "mpegts_inspector.hpp"
#include "rtp_probe_wire.hpp"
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

bool TestSlidingSequenceAndGilbertElliottBurstMath() {
    SlidingSequenceTracker tracker(200000000ULL);
    uint64_t t = 1000000ULL;
    auto push = [&](uint32_t seq) {
        tracker.OnPacket32(seq, t);
        t += 1000000ULL;
    };

    // 0..4 (5 ok), 5 lost (1-pkt single loss), 6..9 (4 ok)
    for (uint32_t s = 0; s <= 4; ++s) push(s);
    for (uint32_t s = 6; s <= 9; ++s) push(s);
    // Out-of-order: 12 before 10, 11 (max_reorder_dist == 2, out_of_order == 2)
    push(12);
    push(10);
    push(11);
    // Duplicate of seq 2
    push(2);
    // 13 (ok), 14..18 lost (5-pkt burst loss), 19..20 (2 ok)
    push(13);
    push(19);
    push(20);

    tracker.Finalize();

    TEST_ASSERT(tracker.UniqueRxPkts() == 15U);
    TEST_ASSERT(tracker.LostPkts() == 6U);
    TEST_ASSERT(tracker.ExpectedPkts() == 21U);
    TEST_ASSERT(tracker.DuplicatePkts() == 1U);
    TEST_ASSERT(tracker.OutOfOrderPkts() == 2U);
    TEST_ASSERT(tracker.MaxReorderDist() == 2U);
    TEST_ASSERT(tracker.BMax() == 5U);
    TEST_ASSERT(tracker.TotalLossRuns() == 2U);
    TEST_ASSERT(std::abs(tracker.BMean() - 3.0) < 1e-9);
    TEST_ASSERT(std::abs(tracker.POkToLoss() - (2.0 / 14.0)) < 1e-9);
    TEST_ASSERT(std::abs(tracker.PLossToLoss() - (4.0 / 6.0)) < 1e-9);
    return true;
}

bool TestSeq16RolloverBareRtp() {
    SlidingSequenceTracker tracker;
    uint64_t t = 1000000ULL;
    for (uint32_t i = 0; i < 70000U; ++i) {
        const uint16_t seq16 = static_cast<uint16_t>((1000U + i) & 0xFFFFU);
        tracker.OnPacket16(seq16, t);
        t += 100000ULL;
    }
    tracker.Finalize();

    TEST_ASSERT(tracker.UniqueRxPkts() == 70000U);
    TEST_ASSERT(tracker.LostPkts() == 0U);
    TEST_ASSERT(tracker.DuplicatePkts() == 0U);
    TEST_ASSERT(std::abs(tracker.PacketDeliveryRatio() - 1.0) < 1e-12);
    return true;
}

bool TestFrameAndKeyframeCompletionTracker() {
    FrameCompletionTracker ft;
    // Frame 0 (keyframe): omit frag 2 -> incomplete keyframe
    for (uint8_t k : {0, 1, 3}) {
        ft.OnFragment(0U, k, 4U, true, false);
    }
    // Frame 1 (non-keyframe): complete
    for (uint8_t k = 0; k < 4U; ++k) {
        ft.OnFragment(1U, k, 4U, false, false);
    }
    // Frame 2 (non-keyframe): 1 fragment corrupt -> incomplete
    for (uint8_t k = 0; k < 4U; ++k) {
        ft.OnFragment(2U, k, 4U, false, k == 1U);
    }
    // Frame 3 (keyframe): complete
    for (uint8_t k = 0; k < 4U; ++k) {
        ft.OnFragment(3U, k, 4U, true, false);
    }
    // Frame 4 arrives out-of-order: complete
    for (uint8_t k : {3, 1, 0, 2}) {
        ft.OnFragment(4U, k, 4U, false, false);
    }
    // Frame 5 (non-keyframe): complete
    for (uint8_t k = 0; k < 4U; ++k) {
        ft.OnFragment(5U, k, 4U, false, false);
    }

    ft.Finalize();
    TEST_ASSERT(ft.FramesObserved() == 6U);
    TEST_ASSERT(ft.FramesComplete() == 4U);
    TEST_ASSERT(ft.FramesIncomplete() == 2U);
    TEST_ASSERT(ft.KeyframesObserved() == 2U);
    TEST_ASSERT(ft.KeyframesComplete() == 1U);
    TEST_ASSERT(ft.KeyframesCorrupted() == 1U);

    // Sub-check A: CBR-style 1-packet frames (0..9) with frames 2 & 7 completely lost
    {
        FrameCompletionTracker cbr_ft;
        for (uint32_t f = 0U; f < 10U; ++f) {
            if (f == 2U || f == 7U) {
                continue;
            }
            cbr_ft.OnFragment(f, 0U, 1U, true, false);
        }
        cbr_ft.Finalize();
        TEST_ASSERT(cbr_ft.FramesObserved() == 10U);
        TEST_ASSERT(cbr_ft.FramesComplete() == 8U);
        TEST_ASSERT(cbr_ft.FramesIncomplete() == 2U);
        TEST_ASSERT(std::abs(cbr_ft.FrameDeliveryRatio() - 0.80) < 1e-9);
        TEST_ASSERT(cbr_ft.KeyframesObserved() == 10U);
        TEST_ASSERT(cbr_ft.KeyframesComplete() == 8U);
        TEST_ASSERT(cbr_ft.KeyframesCorrupted() == 2U);
        TEST_ASSERT(std::abs(cbr_ft.KeyframeDeliveryRatio() - 0.80) < 1e-9);
    }

    // Sub-check B: Periodic VBR GOP stride=5 with missed keyframe #5 and P-frame #7 (frames 0..16)
    {
        FrameCompletionTracker vbr_ft;
        for (uint32_t f = 0U; f < 17U; ++f) {
            if (f == 5U || f == 7U) {
                continue;
            }
            vbr_ft.OnFragment(f, 0U, 1U, (f % 5U == 0U), false);
        }
        vbr_ft.Finalize();
        TEST_ASSERT(vbr_ft.FramesObserved() == 17U);
        TEST_ASSERT(vbr_ft.FramesComplete() == 15U);
        TEST_ASSERT(vbr_ft.KeyframesObserved() == 4U);
        TEST_ASSERT(vbr_ft.KeyframesComplete() == 3U);
        TEST_ASSERT(vbr_ft.KeyframesCorrupted() == 1U);
    }
    return true;
}

std::vector<uint8_t> MakeTsPacket(uint16_t pid,
                                  bool pusi,
                                  uint8_t afc,
                                  uint8_t cc,
                                  const std::vector<uint8_t>& payload) {
    std::vector<uint8_t> pkt(kMpegTsPacketBytes, 0xFFU);
    pkt[0] = 0x47U;
    pkt[1] = static_cast<uint8_t>((pusi ? 0x40U : 0x00U) | ((pid >> 8) & 0x1FU));
    pkt[2] = static_cast<uint8_t>(pid & 0xFFU);
    pkt[3] = static_cast<uint8_t>(((afc & 0x03U) << 4) | (cc & 0x0FU));
    size_t off = 4U;
    if (afc == 2U) {
        pkt[4] = 183U;
        pkt[5] = 0x00U;
        return pkt;
    }
    if (afc == 3U) {
        pkt[4] = 1U;
        pkt[5] = 0x00U;
        off = 6U;
    }
    for (size_t i = 0; i < payload.size() && off + i < kMpegTsPacketBytes; ++i) {
        pkt[off + i] = payload[i];
    }
    return pkt;
}

std::vector<uint8_t> WrapRtpPt33(uint16_t seq16, const std::vector<uint8_t>& ts_bytes) {
    std::vector<uint8_t> dgram(kRtpBaseHeaderBytes + ts_bytes.size(), 0U);
    dgram[0] = 0x80U;
    dgram[1] = PT_MP2T;
    WriteBe16(dgram.data() + 2, seq16);
    WriteBe32(dgram.data() + 4, static_cast<uint32_t>(seq16) * 3000U);
    WriteBe32(dgram.data() + 8, 0x53440033U);
    std::memcpy(dgram.data() + kRtpBaseHeaderBytes, ts_bytes.data(), ts_bytes.size());
    return dgram;
}

bool TestMpegTsContinuityCounterAndH264IdrInspector() {
    const std::string ts_path = "/dev/shm/sdn_fec_testbed/test_rx_stripped.ts";
    std::filesystem::remove(ts_path);

    auto inspector = std::make_unique<MpegTsInspector>();
    std::string err;
    TEST_ASSERT(inspector->Init(ts_path, 4U, "", err));

    const std::vector<uint8_t> idr_payload{0x00, 0x00, 0x01, 0x65, 0x88, 0x84};
    const std::vector<uint8_t> slice_payload{0x00, 0x00, 0x01, 0x41, 0x9A, 0x22};

    std::vector<std::vector<uint8_t>> rtp_pkts;
    // 1. Sequential CC=0 (IDR) & CC=1 (slice)
    rtp_pkts.push_back(WrapRtpPt33(1U, MakeTsPacket(0x0100U, true, 1U, 0U, idr_payload)));
    rtp_pkts.push_back(WrapRtpPt33(2U, MakeTsPacket(0x0100U, false, 1U, 1U, slice_payload)));
    // 2. Null PID 0x1FFF stuffing
    rtp_pkts.push_back(WrapRtpPt33(3U, MakeTsPacket(0x1FFFU, false, 1U, 0U, {})));
    // 3. Adaptation-only packet (afc=2, CC=1 -> must NOT error)
    rtp_pkts.push_back(WrapRtpPt33(4U, MakeTsPacket(0x0100U, false, 2U, 1U, {})));
    // 4. One valid duplicate TS packet (afc=1, repeated CC=1 -> ts_dup_pkts==1, NOT cc_error)
    rtp_pkts.push_back(WrapRtpPt33(5U, MakeTsPacket(0x0100U, false, 1U, 1U, slice_payload)));
    // 5. Dropped 3 TS packets (CC jump from 1 to 5: expected 2, skipped 2,3,4 => gap=3)
    // followed by IDR (nal_type==5) and slice (nal_type==1)
    auto pkt_after_drop = MakeTsPacket(0x0100U, true, 1U, 5U, idr_payload);
    auto pkt_slice_after = MakeTsPacket(0x0100U, false, 1U, 6U, slice_payload);
    std::vector<uint8_t> combined = pkt_after_drop;
    combined.insert(combined.end(), pkt_slice_after.begin(), pkt_slice_after.end());
    rtp_pkts.push_back(WrapRtpPt33(6U, combined));

    for (const auto& dgram : rtp_pkts) {
        RtpHeaderView hdr{};
        size_t hdr_len = 0;
        TEST_ASSERT(TryParseRtpBaseHeader(dgram.data(), dgram.size(), hdr, hdr_len));
        TEST_ASSERT(hdr.payload_type == PT_MP2T);
        inspector->InspectAndForward(dgram.data() + hdr_len, dgram.size() - hdr_len);
    }

    const MpegTsStats st = inspector->Stats();
    inspector->Close();

    TEST_ASSERT(st.ts_cc_errors == 1U);
    TEST_ASSERT(st.ts_cc_est_lost_pkts == 3U);
    TEST_ASSERT(st.ts_dup_pkts == 1U);
    TEST_ASSERT(st.h264_idr_seen >= 1U);
    TEST_ASSERT(st.h264_idr_corrupted == 1U);
    TEST_ASSERT(std::filesystem::exists(ts_path));
    const uintmax_t fsz = std::filesystem::file_size(ts_path);
    TEST_ASSERT(fsz > 0U && (fsz % kMpegTsPacketBytes) == 0U);
    return true;
}

bool TestLinuxDiagAndNtpReaderNonRootSafety() {
    HostDiagSnapshot snap{};
    const std::string wireless_sample =
        "Inter-| sta-|   Quality        |   Discarded packets               | Missed | WE\n"
        " face | tus | link level noise |  nwid  crypt   frag  retry   misc | beacon | 22\n"
        "wlan0: 0000   58.  -52.  -92.       0      0      0      0     12        0\n";
    TEST_ASSERT(ParseProcNetWirelessContent(wireless_sample, "wlan0", snap));
    TEST_ASSERT(snap.wifi_stats_valid);
    TEST_ASSERT(std::abs(snap.link_quality - 58.0) < 1e-6);
    TEST_ASSERT(std::abs(snap.rssi_dbm - (-52.0)) < 1e-6);
    TEST_ASSERT(std::abs(snap.noise_dbm - (-92.0)) < 1e-6);
    TEST_ASSERT(snap.wifi_discard_misc == 12U);

    const std::string iw_sample =
        "Connected to aa:bb:cc:dd:ee:ff (on wlan0)\n"
        "\tSSID: TestLab5G\n"
        "\tfreq: 5180\n"
        "\trx bitrate: 433.3 MBit/s VHT-MCS 9 80MHz short GI VHT-NSS 1\n";
    TEST_ASSERT(ParseIwLinkOutput(iw_sample, snap));
    TEST_ASSERT(snap.bssid == "aa:bb:cc:dd:ee:ff");
    TEST_ASSERT(snap.freq_mhz == 5180U);
    TEST_ASSERT(std::abs(snap.rx_bitrate_mbps - 433.3) < 1e-6);

    LinuxDiagReader reader("", RxNowMonotonicNs());
    const HostDiagSnapshot live = reader.Poll(RxNowMonotonicNs() + 100000000ULL);
    TEST_ASSERT(live.shm_free_mb > 0.0);

    std::string notice;
    (void)ApplyRealtimeProcessTuning(10, -1, notice);
    return true;
}

bool TestAncillaryRecvmsgDscpTtlTimestamp() {
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.stats_csv = "none";

    UdpMulticastReceiver rx;
    std::string err;
    TEST_ASSERT(rx.Open(rx_cfg, err));
    const uint16_t port = rx.LocalPort();
    TEST_ASSERT(port > 0U);

    const int tx_fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    TEST_ASSERT(tx_fd >= 0);
    const int tos = 32 << 2;  // 0x80
    const int ttl = 11;
    TEST_ASSERT(::setsockopt(tx_fd, IPPROTO_IP, IP_TOS, &tos, sizeof(tos)) == 0);
    TEST_ASSERT(::setsockopt(tx_fd, IPPROTO_IP, IP_TTL, &ttl, sizeof(ttl)) == 0);

    struct sockaddr_in dst {};
    dst.sin_family = AF_INET;
    dst.sin_port = htons(port);
    TEST_ASSERT(inet_pton(AF_INET, "127.0.0.1", &dst.sin_addr) == 1);

    const std::array<uint8_t, 64> payload{};
    TEST_ASSERT(::sendto(tx_fd, payload.data(), payload.size(), 0,
                         reinterpret_cast<const struct sockaddr*>(&dst), sizeof(dst)) == 64);

    struct pollfd pfd {};
    pfd.fd = rx.Fd();
    pfd.events = POLLIN;
    TEST_ASSERT(::poll(&pfd, 1, 1000) == 1);

    std::array<uint8_t, 256> buf{};
    AncillaryPacketMeta meta{};
    const ssize_t n = rx.RecvOne(buf.data(), buf.size(), meta);
    ::close(tx_fd);
    rx.Close();

    TEST_ASSERT(n == 64);
    TEST_ASSERT(meta.has_dscp && meta.rx_dscp == 32U);
    TEST_ASSERT(meta.has_ttl && meta.rx_ttl == 11U);
    TEST_ASSERT(meta.has_kernel_ts && meta.rx_kernel_realtime_ns > 0ULL);
    TEST_ASSERT(meta.sock_ovfl_drops == 0U);
    return true;
}

bool TestEndToEndCbrLiveTxToRx() {
    const std::string rx_csv = "/dev/shm/sdn_fec_testbed/test_e2e_cbr_rx.csv";
    const std::string rx_json = "/dev/shm/sdn_fec_testbed/test_e2e_cbr_rx.json";
    std::filesystem::remove(rx_csv);
    std::filesystem::remove(rx_json);

    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.ue_id = 2U;
    rx_cfg.flow_id = 3U;
    rx_cfg.verify_body = true;
    rx_cfg.expected_dscp = 32;
    rx_cfg.idle_exit_ms = 200U;
    rx_cfg.max_wait_sec = 5.0;
    rx_cfg.interval_ms = 100U;
    rx_cfg.stats_csv = rx_csv;
    rx_cfg.summary_json = rx_json;
    rx_cfg.quiet = true;

    std::promise<uint16_t> port_promise;
    std::future<uint16_t> port_future = port_promise.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_summary{};
    int rx_rc = -1;

    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(
            rx_cfg, rx_stop,
            [&](int /*fd*/, uint16_t bound_port) { port_promise.set_value(bound_port); },
            &rx_summary);
    });

    const uint16_t rx_port = port_future.get();
    TEST_ASSERT(rx_port > 0U);

    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "127.0.0.1";
    tx_cfg.dst_port = rx_port;
    tx_cfg.flow_id = 3U;
    tx_cfg.profile = TrafficProfile::CBR;
    tx_cfg.rate_mbps = 5.0;
    tx_cfg.dscp = 32U;
    tx_cfg.clock_source = ClockSource::REALTIME;
    tx_cfg.duration_sec = 0.25;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);
    rx_thread.join();

    TEST_ASSERT(tx_rc == 0);
    TEST_ASSERT(rx_rc == 0);
    TEST_ASSERT(rx_summary.unique_rx_pkts > 20U);
    TEST_ASSERT(std::abs(rx_summary.pkt_delivery_ratio - 1.0) < 1e-12);
    TEST_ASSERT(rx_summary.crc_errors == 0U);
    TEST_ASSERT(rx_summary.body_verify_errors == 0U);
    TEST_ASSERT(rx_summary.dscp_bleach_count == 0U);
    TEST_ASSERT(rx_summary.last_rx_dscp == 32U);
    TEST_ASSERT(rx_summary.goodput_mbps > 4.5 && rx_summary.goodput_mbps < 6.0);
    TEST_ASSERT(rx_summary.active_stream_sec > 0.0 &&
                rx_summary.active_stream_sec < rx_summary.elapsed_sec);
    TEST_ASSERT(rx_summary.owd.p99_us < 20000.0);
    TEST_ASSERT(std::filesystem::exists(rx_csv));
    TEST_ASSERT(std::filesystem::exists(rx_json));
    return true;
}

bool TestEndToEndVbrGopWithBurstDropProxy() {
    // 1. Start UdpRxApplication
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "127.0.0.1";
    rx_cfg.listen_port = 0U;
    rx_cfg.idle_exit_ms = 200U;
    rx_cfg.max_wait_sec = 5.0;
    rx_cfg.block_window_ms = 50U;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<uint16_t> rx_port_promise;
    std::future<uint16_t> rx_port_future = rx_port_promise.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_summary{};
    int rx_rc = -1;

    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(
            rx_cfg, rx_stop,
            [&](int /*fd*/, uint16_t bound_port) { rx_port_promise.set_value(bound_port); },
            &rx_summary);
    });
    const uint16_t rx_port = rx_port_future.get();

    // 2. Start localhost UDP drop proxy (drops seq32 10..13)
    const int proxy_fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    TEST_ASSERT(proxy_fd >= 0);
    struct sockaddr_in proxy_bind {};
    proxy_bind.sin_family = AF_INET;
    proxy_bind.sin_port = htons(0);
    TEST_ASSERT(inet_pton(AF_INET, "127.0.0.1", &proxy_bind.sin_addr) == 1);
    TEST_ASSERT(::bind(proxy_fd, reinterpret_cast<const struct sockaddr*>(&proxy_bind),
                       sizeof(proxy_bind)) == 0);
    struct sockaddr_in proxy_actual {};
    socklen_t alen = sizeof(proxy_actual);
    TEST_ASSERT(::getsockname(proxy_fd, reinterpret_cast<struct sockaddr*>(&proxy_actual),
                              &alen) == 0);
    const uint16_t proxy_port = ntohs(proxy_actual.sin_port);

    struct sockaddr_in rx_dst {};
    rx_dst.sin_family = AF_INET;
    rx_dst.sin_port = htons(rx_port);
    TEST_ASSERT(inet_pton(AF_INET, "127.0.0.1", &rx_dst.sin_addr) == 1);

    std::atomic<bool> proxy_stop{false};
    std::thread proxy_thread([&]() {
        std::array<uint8_t, 4096> buf{};
        struct pollfd pfd {};
        pfd.fd = proxy_fd;
        pfd.events = POLLIN;
        while (!proxy_stop.load(std::memory_order_relaxed)) {
            if (::poll(&pfd, 1, 20) <= 0) {
                continue;
            }
            while (true) {
                const ssize_t n = ::recv(proxy_fd, buf.data(), buf.size(), MSG_DONTWAIT);
                if (n <= 0) {
                    break;
                }
                ParsedRtpProbePacket parsed{};
                if (ParseAndVerifyRtpProbeDatagram(buf.data(), static_cast<size_t>(n), parsed) ==
                    ParseStatus::OK) {
                    if (parsed.seq32 >= 10U && parsed.seq32 <= 13U) {
                        continue;  // Exact 4-packet consecutive burst drop
                    }
                }
                (void)::sendto(proxy_fd, buf.data(), static_cast<size_t>(n), 0,
                               reinterpret_cast<const struct sockaddr*>(&rx_dst), sizeof(rx_dst));
            }
        }
    });

    // 3. Run UdpTxApplication (VBR_VIDEO)
    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "127.0.0.1";
    tx_cfg.dst_port = proxy_port;
    tx_cfg.profile = TrafficProfile::VBR_VIDEO;
    tx_cfg.rate_mbps = 4.0;
    tx_cfg.fps = 30.0;
    tx_cfg.gop = 10U;
    tx_cfg.iframe_ratio = 4.0;
    tx_cfg.duration_sec = 0.35;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);

    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    proxy_stop.store(true);
    proxy_thread.join();
    ::close(proxy_fd);
    rx_thread.join();

    TEST_ASSERT(tx_rc == 0);
    TEST_ASSERT(rx_rc == 0);
    TEST_ASSERT(rx_summary.lost_pkts == 4U);
    TEST_ASSERT(rx_summary.b_max == 4U);
    TEST_ASSERT(rx_summary.frames_observed >= 1U);
    TEST_ASSERT((rx_summary.frames_observed - rx_summary.frames_complete) >= 1U);
    TEST_ASSERT(rx_summary.virtual_blk_windows >= 1U);
    return true;
}

bool TestMulticastJoinAndLeaveLoopback() {
    const uint16_t mcast_port = 55299U;
    RxAppConfig rx_cfg{};
    rx_cfg.listen_ip = "0.0.0.0";
    rx_cfg.listen_port = mcast_port;
    rx_cfg.multicast_group = "239.192.1.1";
    rx_cfg.iface = "127.0.0.1";
    rx_cfg.bind_device = BindDeviceMode::OFF;
    rx_cfg.max_packets = 50U;
    rx_cfg.idle_exit_ms = 300U;
    rx_cfg.max_wait_sec = 5.0;
    rx_cfg.stats_csv = "none";
    rx_cfg.quiet = true;

    std::promise<void> rx_ready_promise;
    std::future<void> rx_ready_future = rx_ready_promise.get_future();
    std::atomic<bool> rx_stop{false};
    RxSummaryStats rx_summary{};
    int rx_rc = -1;

    std::thread rx_thread([&]() {
        UdpRxApplication app;
        rx_rc = app.Run(
            rx_cfg, rx_stop,
            [&](int /*fd*/, uint16_t /*port*/) { rx_ready_promise.set_value(); },
            &rx_summary);
    });
    rx_ready_future.get();

    TxAppConfig tx_cfg{};
    tx_cfg.dst_ip = "239.192.1.1";
    tx_cfg.dst_port = mcast_port;
    tx_cfg.iface = "127.0.0.1";
    tx_cfg.mcast_loop = true;
    tx_cfg.profile = TrafficProfile::CBR;
    tx_cfg.rate_mbps = 5.0;
    tx_cfg.max_packets = 50U;
    tx_cfg.duration_sec = 5.0;
    tx_cfg.stats_csv = "none";
    tx_cfg.quiet = true;

    std::atomic<bool> tx_stop{false};
    UdpTxApplication tx_app;
    const int tx_rc = tx_app.Run(tx_cfg, tx_stop);
    rx_thread.join();

    TEST_ASSERT(tx_rc == 0);
    TEST_ASSERT(rx_rc == 0);
    TEST_ASSERT(rx_summary.unique_rx_pkts == 50U);
    TEST_ASSERT(rx_summary.lost_pkts == 0U);
    return true;
}

}  // namespace

int main() {
    struct TestEntry {
        const char* name;
        bool (*fn)();
    };

    const std::array<TestEntry, 9> tests{{
        {"TestSlidingSequenceAndGilbertElliottBurstMath", TestSlidingSequenceAndGilbertElliottBurstMath},
        {"TestSeq16RolloverBareRtp", TestSeq16RolloverBareRtp},
        {"TestFrameAndKeyframeCompletionTracker", TestFrameAndKeyframeCompletionTracker},
        {"TestMpegTsContinuityCounterAndH264IdrInspector", TestMpegTsContinuityCounterAndH264IdrInspector},
        {"TestLinuxDiagAndNtpReaderNonRootSafety", TestLinuxDiagAndNtpReaderNonRootSafety},
        {"TestAncillaryRecvmsgDscpTtlTimestamp", TestAncillaryRecvmsgDscpTtlTimestamp},
        {"TestEndToEndCbrLiveTxToRx", TestEndToEndCbrLiveTxToRx},
        {"TestEndToEndVbrGopWithBurstDropProxy", TestEndToEndVbrGopWithBurstDropProxy},
        {"TestMulticastJoinAndLeaveLoopback", TestMulticastJoinAndLeaveLoopback},
    }};

    int passed = 0;
    for (const auto& t : tests) {
        const bool ok = t.fn();
        std::cout << (ok ? "[PASS] " : "[FAIL] ") << t.name << "\n";
        if (ok) {
            ++passed;
        }
    }
    std::cout << passed << "/" << tests.size() << " tests passed\n";
    return (passed == static_cast<int>(tests.size())) ? 0 : 1;
}
