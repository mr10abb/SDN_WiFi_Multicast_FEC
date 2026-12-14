#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

#include <array>
#include <atomic>
#include <cassert>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "rtp_probe_wire.hpp"
#include "traffic_generators.hpp"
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

bool TestRfc3550WireLayoutHexVector() {
    std::array<uint8_t, 64> buf{};
    RtpProbeMetadata meta{};
    meta.seq32 = 0x00010002U;
    meta.rtp_timestamp_90khz = ComputeRtpTimestamp90kHz(1000000000ULL);
    meta.ssrc = 0x53440000U | 1U;
    meta.payload_type = 97U;
    meta.marker = true;
    meta.has_ext = true;
    meta.ext_flags = EXT_FLAG_KEYFRAME | EXT_FLAG_CRC32_ENABLED;
    meta.frag_idx = 1U;
    meta.frag_count = 2U;
    meta.frame_id = 0x000042U;
    meta.tx_timestamp_ns = 1234567890123ULL;
    meta.prng_seed = kDefaultPrngSeed;

    const size_t n = BuildRtpProbeDatagram(buf.data(), 64U, meta);
    TEST_ASSERT(n == 64U);
    TEST_ASSERT(buf[0] == 0x90U);
    TEST_ASSERT(buf[1] == (0x80U | 97U));
    TEST_ASSERT(ReadBe16(buf.data() + 2) == 0x0002U);
    TEST_ASSERT(ReadBe32(buf.data() + 4) == 90000U);
    TEST_ASSERT(ReadBe32(buf.data() + 8) == 0x53440001U);
    TEST_ASSERT(ReadBe16(buf.data() + 12) == 0x5344U);
    TEST_ASSERT(ReadBe16(buf.data() + 14) == 5U);
    TEST_ASSERT(ReadBe16(buf.data() + 16) == 0x0001U);
    TEST_ASSERT(buf[18] == (EXT_FLAG_KEYFRAME | EXT_FLAG_CRC32_ENABLED));
    TEST_ASSERT(buf[19] == 1U);
    TEST_ASSERT(ReadBe32(buf.data() + 20) == 0x00004202U);
    TEST_ASSERT(ReadBe64(buf.data() + 24) == 1234567890123ULL);

    ParsedRtpProbePacket parsed{};
    TEST_ASSERT(ParseAndVerifyRtpProbeDatagram(buf.data(), 64U, parsed) == ParseStatus::OK);
    TEST_ASSERT(parsed.is_sd_extension);
    TEST_ASSERT(parsed.seq32 == 0x00010002U);
    TEST_ASSERT(parsed.frame_id_24 == 0x000042U);
    TEST_ASSERT(parsed.frag_idx == 1U);
    TEST_ASSERT(parsed.frag_count == 2U);
    TEST_ASSERT(parsed.rtp.marker);
    TEST_ASSERT(parsed.rtp.payload_type == 97U);
    TEST_ASSERT(parsed.tx_timestamp_ns == 1234567890123ULL);
    TEST_ASSERT(VerifySplitMix64Body(buf.data(), 64U, kRtpExtHeaderBytes,
                                     kDefaultPrngSeed, 0x53440001U, 0x00010002U));

    // Also verify rtp_ext = false emits 12 B header with buf[0] == 0x80.
    std::array<uint8_t, 64> bare_buf{};
    meta.has_ext = false;
    meta.ext_flags = 0U;
    const size_t bare_n = BuildRtpProbeDatagram(bare_buf.data(), 64U, meta);
    TEST_ASSERT(bare_n == 64U);
    TEST_ASSERT(bare_buf[0] == 0x80U);
    ParsedRtpProbePacket bare_parsed{};
    TEST_ASSERT(ParseAndVerifyRtpProbeDatagram(bare_buf.data(), 64U, bare_parsed) ==
                ParseStatus::OK);
    TEST_ASSERT(bare_parsed.hdr_len == kRtpBaseHeaderBytes);
    TEST_ASSERT(!bare_parsed.rtp.has_ext);
    TEST_ASSERT(VerifySplitMix64Body(bare_buf.data(), 64U, kRtpBaseHeaderBytes,
                                     kDefaultPrngSeed, 0x53440001U, 0x00010002U));
    return true;
}

bool TestCrc32AndSplitMix64Integrity() {
    const uint8_t check_vec[] = {'1', '2', '3', '4', '5', '6', '7', '8', '9'};
    TEST_ASSERT(ComputeCrc32(check_vec, sizeof(check_vec)) == 0xCBF43926U);

    std::array<uint8_t, 128> pkt{};
    RtpProbeMetadata meta{};
    meta.seq32 = 42U;
    meta.ssrc = 0x53440003U;
    meta.has_ext = true;
    meta.ext_flags = EXT_FLAG_CRC32_ENABLED;
    meta.frag_idx = 0U;
    meta.frag_count = 1U;
    meta.frame_id = 7U;
    meta.tx_timestamp_ns = 987654321ULL;
    TEST_ASSERT(BuildRtpProbeDatagram(pkt.data(), pkt.size(), meta) == pkt.size());

    const std::array<std::pair<size_t, uint8_t>, 4> flips{{
        {0U, 0x20U},  // Flip Padding bit in RTP fixed header byte 0
        {19U, 0x01U},
        {24U, 0x01U},
        {pkt.size() - 1U, 0x01U},
    }};
    for (const auto& [off, mask] : flips) {
        std::array<uint8_t, 128> corrupted = pkt;
        corrupted[off] ^= mask;
        ParsedRtpProbePacket parsed{};
        const ParseStatus st =
            ParseAndVerifyRtpProbeDatagram(corrupted.data(), corrupted.size(), parsed);
        TEST_ASSERT(st == ParseStatus::BAD_CRC32);
    }

    const std::array<size_t, 6> lengths{12U, 36U, 37U, 64U, 1316U, 1472U};
    std::array<uint8_t, 1500> body_buf{};
    for (size_t len : lengths) {
        // Test bare 12 B RTP for all lengths including 12 B
        RtpProbeMetadata bare_meta{};
        bare_meta.seq32 = static_cast<uint32_t>(len);
        bare_meta.ssrc = 0x53440009U;
        bare_meta.has_ext = false;
        bare_meta.ext_flags = 0U;
        TEST_ASSERT(BuildRtpProbeDatagram(body_buf.data(), len, bare_meta) == len);
        TEST_ASSERT(VerifySplitMix64Body(body_buf.data(), len, kRtpBaseHeaderBytes,
                                         kDefaultPrngSeed, bare_meta.ssrc, bare_meta.seq32));

        // Test 36 B extended RTP for lengths >= 36
        if (len >= kRtpExtHeaderBytes) {
            RtpProbeMetadata ext_meta = bare_meta;
            ext_meta.has_ext = true;
            ext_meta.ext_flags = EXT_FLAG_CRC32_ENABLED;
            TEST_ASSERT(BuildRtpProbeDatagram(body_buf.data(), len, ext_meta) == len);
            ParsedRtpProbePacket parsed{};
            TEST_ASSERT(ParseAndVerifyRtpProbeDatagram(body_buf.data(), len, parsed) ==
                        ParseStatus::OK);
            TEST_ASSERT(VerifySplitMix64Body(body_buf.data(), len, kRtpExtHeaderBytes,
                                             kDefaultPrngSeed, ext_meta.ssrc, ext_meta.seq32));
        }
    }
    return true;
}

bool TestSeq32RolloverAcross65536() {
    const std::array<uint32_t, 4> seqs{65535U, 65536U, 65537U, 131075U};
    std::array<uint8_t, 64> buf{};
    for (uint32_t seq : seqs) {
        RtpProbeMetadata meta{};
        meta.seq32 = seq;
        meta.ssrc = 0x53440002U;
        meta.has_ext = true;
        meta.ext_flags = EXT_FLAG_CRC32_ENABLED;
        TEST_ASSERT(BuildRtpProbeDatagram(buf.data(), buf.size(), meta) == buf.size());
        TEST_ASSERT(ReadBe16(buf.data() + 2) == static_cast<uint16_t>(seq & 0xFFFFU));
        TEST_ASSERT(ReadBe16(buf.data() + 16) == static_cast<uint16_t>((seq >> 16) & 0xFFFFU));

        ParsedRtpProbePacket parsed{};
        TEST_ASSERT(ParseAndVerifyRtpProbeDatagram(buf.data(), buf.size(), parsed) ==
                    ParseStatus::OK);
        TEST_ASSERT(parsed.seq32 == seq);
        TEST_ASSERT(parsed.rtp.seq_lo16 == static_cast<uint16_t>(seq & 0xFFFFU));
        TEST_ASSERT(parsed.seq_hi16 == static_cast<uint16_t>((seq >> 16) & 0xFFFFU));
    }
    return true;
}

bool TestCbrGeneratorAccuracy() {
    for (RateAccountingMode mode : {RateAccountingMode::UDP_PAYLOAD, RateAccountingMode::IPV4_WIRE}) {
        TxAppConfig cfg{};
        cfg.profile = TrafficProfile::CBR;
        cfg.rate_mode = mode;
        cfg.rate_mbps = 4.0;
        cfg.pkt_bytes = 1316U;

        CbrGenerator gen(cfg);
        uint64_t total_wait_ns = 0;
        uint64_t total_acct_bytes = 0;
        const uint64_t overhead = (mode == RateAccountingMode::IPV4_WIRE) ? 28ULL : 0ULL;

        for (uint32_t i = 0; i < 2000U; ++i) {
            const PacketPlan p = gen.NextPacket(i);
            TEST_ASSERT(p.udp_payload_bytes == 1316U);
            TEST_ASSERT(p.frag_idx == 0U);
            TEST_ASSERT(p.frag_count == 1U);
            TEST_ASSERT(!p.end_of_stream);
            total_wait_ns += p.wait_after_ns;
            total_acct_bytes += static_cast<uint64_t>(p.udp_payload_bytes) + overhead;
        }
        const double avg_mbps =
            (static_cast<double>(total_acct_bytes) * 8.0) /
            (static_cast<double>(total_wait_ns) / 1e3);
        const double rel_err = std::abs(avg_mbps - 4.0) / 4.0;
        TEST_ASSERT(rel_err < 1e-5);
    }
    return true;
}

bool TestVbrVideoGopGeneratorBitrateAndFragments() {
    TxAppConfig cfg{};
    cfg.profile = TrafficProfile::VBR_VIDEO;
    cfg.rate_mode = RateAccountingMode::UDP_PAYLOAD;
    cfg.rate_mbps = 6.0;
    cfg.fps = 30.0;
    cfg.gop = 30U;
    cfg.iframe_ratio = 4.0;
    cfg.pframe_jitter = 0.25;
    cfg.frame_pacing_span = 0.70;
    cfg.max_payload = 1316U;
    cfg.rtp_ext = true;

    PayloadBuilder builder(PT_VBR_VIDEO_PROBE, 0x53440001U, true, true,
                           ClockSource::MONOTONIC, cfg.prng_seed);
    VbrVideoGopGenerator gen(cfg);

    uint32_t seq32 = 0;
    uint32_t frames_done = 0;
    uint64_t total_udp_bytes = 0;
    uint64_t total_wait_ns = 0;

    while (frames_done < 300U) {
        const PacketPlan first = gen.NextPacket(seq32);
        TEST_ASSERT(!first.end_of_stream);
        TEST_ASSERT(first.frame_id == frames_done);
        TEST_ASSERT(first.frag_idx == 0U);
        TEST_ASSERT(first.frag_count >= 1U);
        const bool expect_i = (frames_done % 30U == 0U);
        TEST_ASSERT(first.is_keyframe == expect_i);

        const uint32_t expected_ts = ComputeRtpTimestamp90kHz(first.frame_rel_time_ns);
        const uint8_t frag_count = first.frag_count;

        auto verify_frag = [&](const PacketPlan& plan, uint8_t expected_idx) -> bool {
            TEST_ASSERT(plan.udp_payload_bytes >= 36U && plan.udp_payload_bytes <= 1316U);
            TEST_ASSERT(plan.frame_id == frames_done);
            TEST_ASSERT(plan.frag_idx == expected_idx);
            TEST_ASSERT(plan.frag_count == frag_count);
            TEST_ASSERT(plan.is_keyframe == expect_i);

            const uint8_t* ptr = nullptr;
            const size_t n = builder.BuildDatagram(plan, seq32, 1000000ULL + seq32, &ptr);
            TEST_ASSERT(n == plan.udp_payload_bytes);

            ParsedRtpProbePacket parsed{};
            TEST_ASSERT(ParseAndVerifyRtpProbeDatagram(ptr, n, parsed) == ParseStatus::OK);
            TEST_ASSERT(parsed.rtp.marker == (expected_idx + 1U == frag_count));
            TEST_ASSERT(parsed.rtp.rtp_timestamp_90khz == expected_ts);
            TEST_ASSERT(parsed.frame_id_24 == (frames_done & 0x00FFFFFFU));
            TEST_ASSERT(parsed.frag_count == frag_count);
            TEST_ASSERT(((parsed.ext_flags & EXT_FLAG_KEYFRAME) != 0U) == expect_i);
            return true;
        };

        if (!verify_frag(first, 0U)) {
            return false;
        }
        total_udp_bytes += first.udp_payload_bytes;
        total_wait_ns += first.wait_after_ns;
        ++seq32;

        for (uint8_t k = 1U; k < frag_count; ++k) {
            const PacketPlan fk = gen.NextPacket(seq32);
            if (!verify_frag(fk, k)) {
                return false;
            }
            total_udp_bytes += fk.udp_payload_bytes;
            total_wait_ns += fk.wait_after_ns;
            ++seq32;
        }
        ++frames_done;
    }

    const double mean_mbps =
        (static_cast<double>(total_udp_bytes) * 8.0) /
        (static_cast<double>(total_wait_ns) / 1e3);
    const double rel_err = std::abs(mean_mbps - 6.0) / 6.0;
    TEST_ASSERT(rel_err <= 0.015);
    return true;
}

bool TestDigitalTwinAndCsvTraceGenerators() {
    // Part A: DigitalTwinGenerator
    {
        TxAppConfig dt_cfg{};
        dt_cfg.profile = TrafficProfile::DIGITAL_TWIN;
        dt_cfg.update_hz = 100.0;
        dt_cfg.min_bytes = 48U;
        dt_cfg.max_bytes = 320U;
        dt_cfg.snapshot_every = 5U;
        dt_cfg.snapshot_bytes = 1200U;
        dt_cfg.max_payload = 500U;
        dt_cfg.rtp_ext = true;

        DigitalTwinGenerator dt(dt_cfg);
        uint32_t seq = 0;
        // Message 0: snapshot (1200 B across max_payload=500 => 3 fragments)
        for (uint8_t k = 0; k < 3U; ++k) {
            const PacketPlan p = dt.NextPacket(seq++);
            TEST_ASSERT(p.frame_id == 0U);
            TEST_ASSERT(p.frag_count == 3U);
            TEST_ASSERT(p.frag_idx == k);
            TEST_ASSERT(p.is_keyframe);
            TEST_ASSERT(p.udp_payload_bytes >= 36U && p.udp_payload_bytes <= 500U);
        }
        // Messages 1..4: small updates
        for (uint32_t m = 1U; m <= 4U; ++m) {
            const PacketPlan p = dt.NextPacket(seq++);
            TEST_ASSERT(p.frame_id == m);
            TEST_ASSERT(p.frag_count == 1U);
            TEST_ASSERT(!p.is_keyframe);
            TEST_ASSERT(p.udp_payload_bytes >= 48U && p.udp_payload_bytes <= 320U);
        }
        // Message 5: snapshot again
        const PacketPlan snap2 = dt.NextPacket(seq++);
        TEST_ASSERT(snap2.frame_id == 5U);
        TEST_ASSERT(snap2.frag_count == 3U);
        TEST_ASSERT(snap2.is_keyframe);
    }

    // Part B: CsvTraceGenerator
    {
        const std::string trace_path = "/dev/shm/sdn_fec_testbed/test_trace.csv";
        std::filesystem::create_directories("/dev/shm/sdn_fec_testbed");
        {
            std::ofstream ofs(trace_path, std::ios::out | std::ios::trunc);
            TEST_ASSERT(ofs.is_open());
            ofs << "# test trace\n"
                << "delta_us,payload_bytes,frame_id,is_keyframe\n"
                << "1000,200,10,0\n"
                << "2000,2500,11,1\n"
                << "1500,300,12,0\n";
        }

        TxAppConfig tr_cfg{};
        tr_cfg.profile = TrafficProfile::CSV_TRACE;
        tr_cfg.trace_csv = trace_path;
        tr_cfg.max_payload = 1000U;
        tr_cfg.rtp_ext = true;
        tr_cfg.loop_trace = false;

        std::string err;
        TEST_ASSERT(ValidateTxConfig(tr_cfg, err));

        CsvTraceGenerator tr_once(tr_cfg);
        // Row 0: 200 B -> 1 frag
        PacketPlan p = tr_once.NextPacket(0U);
        TEST_ASSERT(!p.end_of_stream && p.frame_id == 10U && p.frag_count == 1U &&
                    p.udp_payload_bytes == 200U && !p.is_keyframe);
        // Row 1: 2500 B at max_payload 1000 -> 3 frags summing to 2500
        uint64_t row1_sum = 0;
        for (uint8_t k = 0; k < 3U; ++k) {
            p = tr_once.NextPacket(1U + k);
            TEST_ASSERT(!p.end_of_stream && p.frame_id == 11U && p.frag_count == 3U &&
                        p.frag_idx == k && p.is_keyframe);
            row1_sum += p.udp_payload_bytes;
        }
        TEST_ASSERT(row1_sum == 2500U);
        // Row 2: 300 B -> 1 frag
        p = tr_once.NextPacket(4U);
        TEST_ASSERT(!p.end_of_stream && p.frame_id == 12U && p.frag_count == 1U &&
                    p.udp_payload_bytes == 300U);
        // EOF
        p = tr_once.NextPacket(5U);
        TEST_ASSERT(p.end_of_stream);

        // Looping mode
        tr_cfg.loop_trace = true;
        CsvTraceGenerator tr_loop(tr_cfg);
        for (int i = 0; i < 5; ++i) {
            p = tr_loop.NextPacket(static_cast<uint32_t>(i));
            TEST_ASSERT(!p.end_of_stream);
        }
        // Packet 5 wraps back to row 0 (frame_id 10)
        p = tr_loop.NextPacket(5U);
        TEST_ASSERT(!p.end_of_stream && p.frame_id == 10U && p.udp_payload_bytes == 200U);
    }
    return true;
}

bool TestLiveUdpLoopbackAndDscpSocket() {
    const int rx_fd = ::socket(AF_INET, SOCK_DGRAM, 0);
    TEST_ASSERT(rx_fd >= 0);

    struct timeval tv {};
    tv.tv_sec = 0;
    tv.tv_usec = 100000;
    TEST_ASSERT(::setsockopt(rx_fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv)) == 0);

    struct sockaddr_in bind_addr {};
    bind_addr.sin_family = AF_INET;
    bind_addr.sin_port = htons(0);
    TEST_ASSERT(inet_pton(AF_INET, "127.0.0.1", &bind_addr.sin_addr) == 1);
    TEST_ASSERT(::bind(rx_fd, reinterpret_cast<const struct sockaddr*>(&bind_addr),
                       sizeof(bind_addr)) == 0);

    struct sockaddr_in bound_addr {};
    socklen_t addr_len = sizeof(bound_addr);
    TEST_ASSERT(::getsockname(rx_fd, reinterpret_cast<struct sockaddr*>(&bound_addr),
                              &addr_len) == 0);
    const uint16_t rx_port = ntohs(bound_addr.sin_port);
    TEST_ASSERT(rx_port > 0U);

    const std::string csv_path = "/dev/shm/sdn_fec_testbed/test_udp_tx_live.csv";
    const std::string json_path = "/dev/shm/sdn_fec_testbed/test_udp_tx_live.json";
    std::filesystem::remove(csv_path);
    std::filesystem::remove(json_path);

    TxAppConfig cfg{};
    cfg.dst_ip = "127.0.0.1";
    cfg.dst_port = rx_port;
    cfg.flow_id = 7U;
    cfg.dscp = 32U;
    cfg.rate_mbps = 5.0;
    cfg.duration_sec = 0.25;
    cfg.interval_ms = 100U;
    cfg.stats_csv = csv_path;
    cfg.summary_json = json_path;
    cfg.quiet = true;

    std::atomic<bool> tx_done{false};
    std::atomic<bool> stop_flag{false};
    std::vector<uint32_t> rx_seqs;
    std::atomic<bool> rx_ok{true};

    std::thread rx_thread([&]() {
        std::array<uint8_t, 4096> rx_buf{};
        int idle_timeouts = 0;
        while (true) {
            const ssize_t n = ::recvfrom(rx_fd, rx_buf.data(), rx_buf.size(), 0, nullptr, nullptr);
            if (n < 0) {
                if (errno == EINTR) {
                    continue;
                }
                if (errno == EAGAIN || errno == EWOULDBLOCK) {
                    if (tx_done.load() && ++idle_timeouts >= 2) {
                        break;
                    }
                    continue;
                }
                rx_ok.store(false);
                break;
            }
            idle_timeouts = 0;
            ParsedRtpProbePacket parsed{};
            if (ParseAndVerifyRtpProbeDatagram(rx_buf.data(), static_cast<size_t>(n), parsed) !=
                ParseStatus::OK) {
                rx_ok.store(false);
                break;
            }
            if (!VerifySplitMix64Body(rx_buf.data(), static_cast<size_t>(n),
                                      parsed.hdr_len, cfg.prng_seed,
                                      parsed.rtp.ssrc, parsed.seq32)) {
                rx_ok.store(false);
                break;
            }
            rx_seqs.push_back(parsed.seq32);
        }
    });

    int observed_tos = -1;
    UdpTxApplication app;
    const int rc = app.Run(cfg, stop_flag, [&](int sock_fd) {
        socklen_t opt_len = sizeof(observed_tos);
        if (::getsockopt(sock_fd, IPPROTO_IP, IP_TOS, &observed_tos, &opt_len) != 0) {
            observed_tos = -1;
        }
    });
    tx_done.store(true);
    rx_thread.join();
    ::close(rx_fd);

    TEST_ASSERT(rc == 0);
    TEST_ASSERT(observed_tos == 0x80);
    TEST_ASSERT(rx_ok.load());
    TEST_ASSERT(rx_seqs.size() > 10U);
    for (size_t i = 0; i < rx_seqs.size(); ++i) {
        TEST_ASSERT(rx_seqs[i] == static_cast<uint32_t>(i));
    }

    TEST_ASSERT(std::filesystem::exists(csv_path));
    TEST_ASSERT(std::filesystem::exists(json_path));
    {
        std::ifstream csv_ifs(csv_path);
        std::string hdr;
        std::string row;
        TEST_ASSERT(std::getline(csv_ifs, hdr));
        TEST_ASSERT(hdr ==
                    "interval_idx,elapsed_sec,interval_pkts,interval_udp_bytes,"
                    "interval_mbps,cum_pkts,cum_udp_bytes,cum_frames,cum_keyframes,"
                    "send_errors,max_pacing_lateness_us");
        TEST_ASSERT(std::getline(csv_ifs, row));
        TEST_ASSERT(!row.empty());
    }
    {
        std::ifstream json_ifs(json_path);
        std::stringstream ss;
        ss << json_ifs.rdbuf();
        const std::string j = ss.str();
        TEST_ASSERT(j.find("\"flow_id\": 7") != std::string::npos);
        TEST_ASSERT(j.find("\"ssrc\": \"0x53440007\"") != std::string::npos);
        TEST_ASSERT(j.find("\"total_pkts\": " + std::to_string(rx_seqs.size())) !=
                    std::string::npos);
        TEST_ASSERT(j.find("\"send_errors\": 0") != std::string::npos);
    }
    return true;
}

bool TestMulticastSocketConfig() {
    TxAppConfig cfg{};
    cfg.dst_ip = "239.192.1.1";
    cfg.dst_port = 5001U;
    cfg.ttl = 8U;
    cfg.mcast_loop = false;
    cfg.dscp = 32U;

    UdpTransportSender sender;
    std::string err;
    TEST_ASSERT(sender.Open(cfg, err));
    TEST_ASSERT(sender.IsMulticast());
    TEST_ASSERT(sender.Fd() >= 0);

    int ttl_out = -1;
    socklen_t opt_len = sizeof(ttl_out);
    TEST_ASSERT(::getsockopt(sender.Fd(), IPPROTO_IP, IP_MULTICAST_TTL, &ttl_out, &opt_len) == 0);
    TEST_ASSERT(ttl_out == 8);

    int loop_out = -1;
    opt_len = sizeof(loop_out);
    TEST_ASSERT(::getsockopt(sender.Fd(), IPPROTO_IP, IP_MULTICAST_LOOP, &loop_out, &opt_len) == 0);
    TEST_ASSERT(loop_out == 0);

    int tos_out = -1;
    opt_len = sizeof(tos_out);
    TEST_ASSERT(::getsockopt(sender.Fd(), IPPROTO_IP, IP_TOS, &tos_out, &opt_len) == 0);
    TEST_ASSERT(tos_out == 0x80);

    sender.Close();
    return true;
}

}  // namespace

int main() {
    struct TestEntry {
        const char* name;
        bool (*fn)();
    };

    const std::array<TestEntry, 8> tests{{
        {"TestRfc3550WireLayoutHexVector", TestRfc3550WireLayoutHexVector},
        {"TestCrc32AndSplitMix64Integrity", TestCrc32AndSplitMix64Integrity},
        {"TestSeq32RolloverAcross65536", TestSeq32RolloverAcross65536},
        {"TestCbrGeneratorAccuracy", TestCbrGeneratorAccuracy},
        {"TestVbrVideoGopGeneratorBitrateAndFragments", TestVbrVideoGopGeneratorBitrateAndFragments},
        {"TestDigitalTwinAndCsvTraceGenerators", TestDigitalTwinAndCsvTraceGenerators},
        {"TestLiveUdpLoopbackAndDscpSocket", TestLiveUdpLoopbackAndDscpSocket},
        {"TestMulticastSocketConfig", TestMulticastSocketConfig},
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
