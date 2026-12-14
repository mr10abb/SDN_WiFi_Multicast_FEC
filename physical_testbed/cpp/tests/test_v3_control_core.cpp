#include "fec_tx_engine.hpp"
#include "v3_control_core.hpp"

#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <future>
#include <iostream>
#include <limits>
#include <numeric>
#include <thread>
#include <vector>

namespace {

using namespace sdn_testbed;
using namespace sdn_testbed::v3ctrl;

#define TEST_ASSERT(cond)                                                          \
    do {                                                                           \
        if (!(cond)) {                                                             \
            std::cerr << "[FAIL] Assertion failed at " << __FILE__ << ":"          \
                      << __LINE__ << ": " << #cond << "\n";                        \
            return false;                                                          \
        }                                                                          \
    } while (0)

bool TestLayerSchedulesAndMapperParity() {
    // 1. LOG spacing (kAlpha = 3.0) with R_max=64, L_max=8
    const auto log_sizes = MakeLayerSizes(64U, 8U, LayerScheduleKind::LOG);
    TEST_ASSERT(log_sizes.size() == 8U);
    uint32_t sum = 0U;
    for (size_t i = 0U; i < log_sizes.size(); ++i) {
        TEST_ASSERT(log_sizes[i] >= 1U);
        if (i > 0U) {
            TEST_ASSERT(log_sizes[i] >= log_sizes[i - 1U]);
        }
        sum += log_sizes[i];
    }
    TEST_ASSERT(sum == 64U);

    const auto caps = BuildCumulativeLayerCaps(64U, 8U, LayerScheduleKind::LOG);
    TEST_ASSERT(caps.size() == 9U);
    TEST_ASSERT(caps.front() == 0U && caps.back() == 64U);
    for (uint16_t idx = 0U; idx < 64U; ++idx) {
        const uint16_t layer =
            MapRepairPacketIndexToLayer1Based(idx, 64U, 8U, LayerScheduleKind::LOG);
        TEST_ASSERT(layer >= 1U && layer <= 8U);
        TEST_ASSERT(idx >= caps[layer - 1U] && idx < caps[layer]);
        TEST_ASSERT(LayerScheduleMapper::MapToLayer(
                        idx, 64U, 8U, LayerScheduleMode::LOG) == layer);
    }

    // 2. UNIT, UNIFORM, POW2 schedules
    const auto unit_sizes = MakeLayerSizes(12U, 64U, LayerScheduleKind::UNIT);
    TEST_ASSERT(unit_sizes.size() == 12U);
    for (uint16_t s : unit_sizes) {
        TEST_ASSERT(s == 1U);
    }

    const auto uni_sizes = MakeLayerSizes(19U, 4U, LayerScheduleKind::UNIFORM);
    TEST_ASSERT(uni_sizes.size() == 4U);
    TEST_ASSERT((uni_sizes == std::vector<uint16_t>{4U, 5U, 5U, 5U}));

    const auto pow2_sizes = MakeLayerSizes(30U, 4U, LayerScheduleKind::POW2);
    TEST_ASSERT(pow2_sizes.size() == 4U);
    TEST_ASSERT(std::accumulate(pow2_sizes.begin(), pow2_sizes.end(), 0U) == 30U);
    for (size_t i = 1U; i < pow2_sizes.size(); ++i) {
        TEST_ASSERT(pow2_sizes[i] >= pow2_sizes[i - 1U]);
    }
    return true;
}

bool TestProp1AlFecSizingAndCodecs() {
    FlowConfig rq_fl{};
    rq_fl.k_pkt = 20U;
    rq_fl.g_src = 4U;
    rq_fl.g_fec = 4U;
    rq_fl.r_max = 64U;
    rq_fl.eps_blk = 1e-3;
    rq_fl.kappa_fec = 1.0;
    rq_fl.beta_fec = 2.0;

    for (uint16_t r : {uint16_t(0), uint16_t(5), uint16_t(14)}) {
        const double p_asym = ComputeFecBlockFailAsym(r, 0.18, 0.18, rq_fl);
        const double p_sym = ComputeFecBlockFailSym(r, 0.18, 20U, 4U, 1.0, 2.0);
        TEST_ASSERT(std::abs(p_asym - p_sym) < 1e-12);
    }

    // RS_256 ideal MDS (beta = +inf) vs RaptorQ (beta = 2.0) when delta_sym = 0
    const double p_mds_zero_margin = ComputeFecBlockFailSym(
        18U, 0.0, 100U, 1U, 1.0, std::numeric_limits<double>::infinity());
    TEST_ASSERT(p_mds_zero_margin == 0.0);

    FlowConfig opt_b_rs{};
    opt_b_rs.k_pkt = 100U;
    opt_b_rs.g_src = 1U;
    opt_b_rs.g_fec = 1U;
    opt_b_rs.r_max = 64U;
    opt_b_rs.eps_blk = 1e-3;
    opt_b_rs.enable_option_b_codec_id = true;
    opt_b_rs.admin_codec_policy = AdminCodecPolicy::HARD_RS_256;
    opt_b_rs.rs256_max_n = 255U;
    // At l=0, RS_256 single block needs 0 repair (exact MDS), while RaptorQ needs delta_0=2
    TEST_ASSERT(ComputeMinRepairExact(0.0, 0.0, opt_b_rs) == 0U);
    FlowConfig rq_single = opt_b_rs;
    rq_single.admin_codec_policy = AdminCodecPolicy::HARD_RQ;
    TEST_ASSERT(ComputeMinRepairExact(0.0, 0.0, rq_single) == 1U);

    // Chernoff upper bound invariant: r_exact <= r_chernoff and P_fail(r_chernoff) <= eps_blk
    FlowConfig fl{};
    fl.k_pkt = 35U;
    fl.g_src = 7U;
    fl.g_fec = 7U;
    fl.r_max = 200U;
    fl.eps_blk = 1e-3;
    for (double l : {0.0, 0.02, 0.05, 0.12, 0.25, 0.40}) {
        const uint16_t r_ex = ComputeMinRepairExact(l, l, fl);
        const uint16_t r_ch = ComputeChernoffUpperBound(l, fl, 0.01);
        TEST_ASSERT(r_ex <= r_ch);
        TEST_ASSERT(ComputeFecBlockFailAsym(r_ch, l, l, fl) <= fl.eps_blk + 1e-12);
    }

    // Cold-start Beta(1, 9) prior strictly positive and finite
    const double p_cold0 = ComputeBetaBinomialFail(0U, 0U, 0U, fl);
    const double p_cold40 = ComputeBetaBinomialFail(40U, 0U, 0U, fl);
    TEST_ASSERT(p_cold0 > 0.5 && p_cold40 < p_cold0);
    return true;
}

bool TestQ1Estimators() {
    // 1. Wilks tolerance order index
    const size_t k_full = ComputeWilksConformalOrderIndex(20U, 0.90, 1.0, 0.05);
    TEST_ASSERT(k_full == 19U);
    const size_t k_wilks = ComputeWilksConformalOrderIndex(45U, 0.90, 0.5, 0.05);
    TEST_ASSERT(k_wilks > static_cast<size_t>(std::ceil(45.0 * 0.90)));
    TEST_ASSERT(k_wilks <= 45U);

    // 2. Burst-aware demand ranking (overdispersion D > 1)
    FlowConfig fl{};
    fl.k_pkt = 35U;
    fl.g_src = 7U;
    fl.g_fec = 7U;
    fl.r_max = 100U;
    fl.eps_blk = 1e-3;

    UeRecord iid_rec{};
    iid_rec.pre_fec_loss_hat = 0.12;
    iid_rec.block_erasure_var_hat = 0.0;
    UeRecord burst_rec = iid_rec;
    burst_rec.block_erasure_var_hat = 18.0;  // D > 1 vs var_iid = 35*0.12*0.88 = 3.696
    const uint16_t r_iid = ComputeBurstAwareDemand(iid_rec, fl);
    const uint16_t r_burst = ComputeBurstAwareDemand(burst_rec, fl);
    TEST_ASSERT(r_burst > r_iid);

    // 3. Harrell-Davis quantile
    const std::vector<double> vals{1.0, 2.0, 3.0, 4.0, 5.0, 6.0, 7.0, 8.0, 9.0, 10.0};
    const double q50 = ComputeHarrellDavisQuantile(vals, 0.50);
    const double q95 = ComputeHarrellDavisQuantile(vals, 0.95);
    TEST_ASSERT(std::abs(q50 - 5.5) < 0.25);
    TEST_ASSERT(q95 > 8.5 && q95 <= 10.0);
    return true;
}

bool TestProp2V2GuardedConformalAndDeadband() {
    ControllerParams params{};
    params.policy_mode = ControlPolicyMode::POLICY_CG_QC_CONGESTION_GUARDED;
    params.epoch_sec = 1.0;
    params.lookback_win_sec = 10.0;
    params.stale_timeout_sec = 17.0;
    params.hold_sec = 4.0;
    params.decay_t90_sec = 8.0;
    params.use_self_scaling = true;
    params.use_v2_guarded_conformal = true;
    params.downward_hyst_pkts = 2U;
    params.use_wilks_order_stat = false;
    params.use_burst_aware_ranking = false;
    params.domain_airtime_cap_ratio = 0.99;
    params.rho_uc_min_floor = 0.0;
    params.mu_guard_margin = 0.0;

    FlowConfig fl{};
    fl.flow_id = 1U;
    fl.k_pkt = 35U;
    fl.g_src = 7U;
    fl.g_fec = 7U;
    fl.r_max = 64U;
    fl.l_max = 64U;
    fl.schedule_kind = LayerScheduleKind::UNIT;
    fl.eps_blk = 1e-3;

    V3ControlCoreEngine eng(params, {fl});
    // Trigger failed blocks to drive delta_r up via conformal jump
    UeRecord bad{};
    bad.ue_id = 1U;
    bad.ap_id = 1U;
    bad.flow_id = 1U;
    bad.channel_id = 56U;
    bad.pre_fec_loss_hat = 0.22;
    bad.post_fec_fail_hat = 0.40;
    bad.obs_blocks = 5U;
    bad.failed_blocks = 2U;
    bad.obs_sys_pkts = 175U;
    bad.erased_sys_pkts = 38U;
    bad.min_symbol_surplus = -5.0;
    bad.last_report_sec = 1.0;

    auto r1 = eng.StepEpoch(1.0, {bad}, {{56U, 0.0, 0.0}}, false);
    TEST_ASSERT(r1.pair_decisions.size() == 1U);
    const double dr_after_fail = r1.pair_decisions[0].delta_r;
    TEST_ASSERT(dr_after_fail > 10.0);

    // Step 1a CUSUM change-point contraction when channel suddenly cleans up (0.22 -> 0.01)
    UeRecord clean = bad;
    clean.pre_fec_loss_hat = 0.01;
    clean.post_fec_fail_hat = 0.0;
    clean.failed_blocks = 0U;
    clean.erased_sys_pkts = 2U;
    clean.min_symbol_surplus = 14.0;
    clean.last_report_sec = 2.0;

    auto r2 = eng.StepEpoch(2.0, {clean}, {{56U, 0.0, 0.0}}, false);
    const double dr_after_cp = r2.pair_decisions[0].delta_r;
    TEST_ASSERT(dr_after_cp < 0.6 * dr_after_fail);

    // Step 1b: sustained clean epochs decay delta_r geometrically towards 0
    double prev_dr = dr_after_cp;
    for (int t = 3; t <= 12; ++t) {
        clean.last_report_sec = static_cast<double>(t);
        auto rt = eng.StepEpoch(static_cast<double>(t), {clean}, {{56U, 0.0, 0.0}}, false);
        TEST_ASSERT(rt.pair_decisions[0].delta_r <= prev_dr + 1e-9);
        prev_dr = rt.pair_decisions[0].delta_r;
    }
    TEST_ASSERT(prev_dr < 0.25 * dr_after_cp);

    // Anti-windup freeze test under tight domain congestion
    ControllerParams cong_params = params;
    cong_params.domain_airtime_cap_ratio = 0.10;
    cong_params.rho_uc_min_floor = 0.0;
    V3ControlCoreEngine cong_eng(cong_params, {fl});
    auto c1 = cong_eng.StepEpoch(1.0, {bad}, {{56U, 0.0, 0.0}}, false);
    TEST_ASSERT(c1.pair_decisions[0].aw_freeze);
    TEST_ASSERT(c1.pair_decisions[0].delta_r == 0.0);
    return true;
}

bool TestProp3V2CongestedMckpAndSdnVsN2Plus() {
    ControllerParams params{};
    params.policy_mode = ControlPolicyMode::POLICY_CG_QC_CONGESTION_GUARDED;
    params.rho_uc_min_floor = 0.20;
    params.mu_guard_margin = 0.08;
    params.domain_airtime_cap_ratio = 0.80;
    params.mc_phy_rate_mbps = 19.5;
    params.use_wilks_order_stat = false;
    params.use_burst_aware_ranking = false;

    FlowConfig fl{};
    fl.flow_id = 1U;
    fl.k_pkt = 35U;
    fl.g_src = 7U;
    fl.g_fec = 7U;
    fl.r_max = 64U;
    fl.l_max = 8U;
    fl.schedule_kind = LayerScheduleKind::LOG;
    fl.sender_mode1_cooperative = true;
    fl.sender_mode1_headroom = 1U;

    // Multi-AP asymmetry: AP1 clean (1%), AP2 noisy (18%)
    UeRecord ue1{};
    ue1.ue_id = 1U;
    ue1.ap_id = 1U;
    ue1.flow_id = 1U;
    ue1.channel_id = 56U;
    ue1.pre_fec_loss_hat = 0.01;
    ue1.obs_sys_pkts = 175U;
    ue1.erased_sys_pkts = 2U;
    ue1.last_report_sec = 5.0;

    UeRecord ue2{};
    ue2.ue_id = 2U;
    ue2.ap_id = 2U;
    ue2.flow_id = 1U;
    ue2.channel_id = 149U;
    ue2.pre_fec_loss_hat = 0.18;
    ue2.obs_sys_pkts = 175U;
    ue2.erased_sys_pkts = 32U;
    ue2.last_report_sec = 5.0;

    V3ControlCoreEngine sdn_eng(params, {fl});
    auto sdn_res = sdn_eng.StepEpoch(5.0, {ue1, ue2}, {{56U, 0.0, 0.0}, {149U, 0.0, 0.0}}, false);
    TEST_ASSERT(sdn_res.pair_decisions.size() == 2U);
    TEST_ASSERT(sdn_res.flow_caps.size() == 1U);
    uint16_t k_ap1 = 0U, k_ap2 = 0U;
    for (const auto& pd : sdn_res.pair_decisions) {
        if (pd.ap_id == 1U) k_ap1 = pd.selected_layer;
        if (pd.ap_id == 2U) k_ap2 = pd.selected_layer;
    }
    TEST_ASSERT(k_ap1 < k_ap2);
    TEST_ASSERT(sdn_res.flow_caps[0].max_ap_layer == k_ap2);
    TEST_ASSERT(sdn_res.flow_caps[0].tx_cap_layers ==
                std::min<uint16_t>(8U, static_cast<uint16_t>(k_ap2 + 1U)));

    // N2+ mode collapses both APs to max_j k_cg and removes headroom from tx_cap_layers
    V3ControlCoreEngine n2p_eng(params, {fl});
    auto n2p_res = n2p_eng.StepEpoch(5.0, {ue1, ue2}, {{56U, 0.0, 0.0}, {149U, 0.0, 0.0}}, true);
    TEST_ASSERT(n2p_res.pair_decisions[0].selected_layer == k_ap2);
    TEST_ASSERT(n2p_res.pair_decisions[1].selected_layer == k_ap2);
    TEST_ASSERT(n2p_res.flow_caps[0].tx_cap_layers == k_ap2);

    // Verify configurable mc_phy_rate_mbps changes PPDU duration properly
    TEST_ASSERT(ComputeHtMcs2FrameDurationSec(1320U, 24.0) <
                ComputeHtMcs2FrameDurationSec(1320U, 19.5));

    // Verify stale record eviction (> stale_timeout_sec = 17s)
    auto stale_res = sdn_eng.StepEpoch(25.0, {ue1, ue2}, {}, false);
    TEST_ASSERT(stale_res.pair_decisions.empty());
    TEST_ASSERT(stale_res.flow_caps[0].source_gated);
    return true;
}

bool TestProp4OpenFlowPrefixCompilersAndCAbi() {
    const uint32_t base = MakeAlignedIpv4Base(1U);
    for (uint16_t l_max : {uint16_t(1), uint16_t(8), uint16_t(16), uint16_t(64)}) {
        for (uint16_t kappa = 1U; kappa <= l_max; ++kappa) {
            const auto rules = CompileAlignedCidrPrefixes(base, kappa, l_max, 32U);
            size_t popcnt = 0U;
            for (uint16_t b = 0U; b < 16U; ++b) {
                if ((kappa >> b) & 1U) ++popcnt;
            }
            TEST_ASSERT(rules.size() == popcnt);
            for (const auto& r : rules) {
                TEST_ASSERT((r.val & ~r.mask) == 0U);
            }
            for (uint32_t addr = base - 2U; addr <= base + l_max + 2U; ++addr) {
                bool hit = false;
                for (const auto& r : rules) {
                    if ((addr & r.mask) == r.val) {
                        hit = true;
                        break;
                    }
                }
                const bool expected = (addr >= base) && (addr <= base + kappa - 1U);
                TEST_ASSERT(hit == expected);
            }
        }
    }

    // Unaligned dyadic cover [base+2 .. base+6]
    const auto dyadic = CompileUnalignedDyadicCover(base + 2U, base + 6U, 32U);
    TEST_ASSERT(!dyadic.empty() && dyadic.size() <= 4U);
    for (uint32_t addr = base; addr <= base + 8U; ++addr) {
        int hits = 0;
        for (const auto& r : dyadic) {
            TEST_ASSERT((r.val & ~r.mask) == 0U);
            if ((addr & r.mask) == r.val) ++hits;
        }
        const bool expected = (addr >= base + 2U) && (addr <= base + 6U);
        TEST_ASSERT(hits == (expected ? 1 : 0));
    }

    // Exact per layer
    const auto exact = CompileExactPerLayer(base, 5U, 32U);
    TEST_ASSERT(exact.size() == 5U);
    TEST_ASSERT(exact[4].val == base + 4U && exact[4].prefix_len == 32U);

    // Pure C ABI lifecycle + StepEpoch + prefix compilation
    v3_ctrl_params_t cp{};
    v3_ctrl_default_params(&cp);
    v3_ctrl_flow_config_t cf{};
    v3_ctrl_default_flow_config(&cf);
    cf.r_max = 64U;
    cf.l_max = 8U;

    v3_ctrl_engine_t* c_eng = v3_ctrl_create(&cp, &cf, 1U);
    TEST_ASSERT(c_eng != nullptr);

    v3_ctrl_ue_record_t crecs[2]{};
    crecs[0].ue_id = 1U;
    crecs[0].ap_id = 1U;
    crecs[0].flow_id = 1U;
    crecs[0].channel_id = 56U;
    crecs[0].pre_fec_loss_hat = 0.02;
    crecs[0].last_report_sec = 1.0;

    crecs[1].ue_id = 2U;
    crecs[1].ap_id = 2U;
    crecs[1].flow_id = 1U;
    crecs[1].channel_id = 149U;
    crecs[1].pre_fec_loss_hat = 0.18;
    crecs[1].last_report_sec = 1.0;

    v3_ctrl_pair_decision_t out_pairs[4]{};
    v3_ctrl_flow_cap_t out_caps[2]{};
    size_t n_pairs = 0U, n_caps = 0U;
    TEST_ASSERT(v3_ctrl_step_epoch(c_eng, 1.0, crecs, 2U, nullptr, 0U, 0U,
                                   out_pairs, 4U, &n_pairs,
                                   out_caps, 2U, &n_caps) == 0);
    TEST_ASSERT(n_pairs == 2U && n_caps == 1U);
    TEST_ASSERT(out_pairs[0].selected_layer < out_pairs[1].selected_layer);
    TEST_ASSERT(out_caps[0].tx_cap_layers == out_pairs[1].selected_layer);

    v3_ctrl_prefix_spec_t c_specs[16]{};
    size_t n_specs = 0U;
    TEST_ASSERT(v3_ctrl_compile_cidr(base, 5U, 8U, 32U, c_specs, 16U, &n_specs) == 0);
    TEST_ASSERT(n_specs == 2U);
    v3_ctrl_destroy(c_eng);
    return true;
}

uint16_t BindEphemeralLoopbackPort(int& out_fd) {
    out_fd = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    if (out_fd < 0) return 0U;
    struct sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(0);
    inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr);
    if (::bind(out_fd, reinterpret_cast<const struct sockaddr*>(&addr), sizeof(addr)) < 0) {
        ::close(out_fd);
        out_fd = -1;
        return 0U;
    }
    socklen_t alen = sizeof(addr);
    if (::getsockname(out_fd, reinterpret_cast<struct sockaddr*>(&addr), &alen) < 0) {
        ::close(out_fd);
        out_fd = -1;
        return 0U;
    }
    return ntohs(addr.sin_port);
}

bool RunTxModeCapCheck(FecTxMode tx_mode,
                       uint8_t sdn_mode,
                       uint16_t cap_layers,
                       uint16_t expected_rep_pkts) {
    int dst_fd = -1;
    const uint16_t dst_port = BindEphemeralLoopbackPort(dst_fd);
    TEST_ASSERT(dst_port > 0U);

    // Reserve an ephemeral :9102 cap port
    int tmp_cap_fd = -1;
    const uint16_t cap_port = BindEphemeralLoopbackPort(tmp_cap_fd);
    TEST_ASSERT(cap_port > 0U);
    ::close(tmp_cap_fd);

    FecTxConfig cfg{};
    cfg.in_ip = "127.0.0.1";
    cfg.in_port = 0U;
    cfg.flow_id = 1U;
    cfg.tx_mode = tx_mode;
    cfg.sdn_mode = sdn_mode;
    cfg.sys_dst = "127.0.0.1:" + std::to_string(dst_port);
    cfg.rep_dst = "127.0.0.1:" + std::to_string(dst_port);
    cfg.block_ms = 60U;
    cfg.max_k = 10U;
    cfg.r_max = 16U;
    cfg.l_max = 8U;
    cfg.layer_schedule = LayerScheduleMode::LOG;
    cfg.vbr3_m_pack = 1U;
    cfg.cap_port = cap_port;
    cfg.cap_lease_ms = 2000U;
    cfg.idle_exit_ms = 120U;
    cfg.max_wait_sec = 3.0;
    cfg.stats_csv = "none";
    cfg.quiet = true;

    std::promise<uint16_t> in_port_p;
    auto in_port_f = in_port_p.get_future();
    std::atomic<bool> stop_flag{false};
    FecTxSummaryStats summary{};
    int rc = -1;
    std::thread tx_thr([&]() {
        FecTxApplication app;
        rc = app.Run(cfg, stop_flag, [&](uint16_t p) { in_port_p.set_value(p); }, &summary);
    });
    const uint16_t in_port = in_port_f.get();
    TEST_ASSERT(in_port > 0U);

    // Send Northbound :9102 cap header before ADUs arrive
    int sender_fd = ::socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    TEST_ASSERT(sender_fd >= 0);

    NorthboundCapControlHeader cap{};
    cap.flow_id = 1U;
    cap.capped_repair_layers = cap_layers;
    cap.tx_headroom = 0U;
    std::array<uint8_t, kNorthboundCapControlBytes> cap_buf{};
    PackNorthboundCapControl(cap_buf.data(), cap);

    struct sockaddr_in cap_dst {};
    cap_dst.sin_family = AF_INET;
    cap_dst.sin_port = htons(cap_port);
    inet_pton(AF_INET, "127.0.0.1", &cap_dst.sin_addr);
    (void)::sendto(sender_fd, cap_buf.data(), cap_buf.size(), 0,
                   reinterpret_cast<const struct sockaddr*>(&cap_dst), sizeof(cap_dst));
    std::this_thread::sleep_for(std::chrono::milliseconds(20));

    // Send exactly 10 ADUs (1 full block)
    struct sockaddr_in in_dst {};
    in_dst.sin_family = AF_INET;
    in_dst.sin_port = htons(in_port);
    inet_pton(AF_INET, "127.0.0.1", &in_dst.sin_addr);
    std::array<uint8_t, 200> adu{};
    for (int i = 0; i < 10; ++i) {
        adu[0] = static_cast<uint8_t>(i);
        (void)::sendto(sender_fd, adu.data(), adu.size(), 0,
                       reinterpret_cast<const struct sockaddr*>(&in_dst), sizeof(in_dst));
    }

    tx_thr.join();
    ::close(sender_fd);
    ::close(dst_fd);

    TEST_ASSERT(rc == 0);
    TEST_ASSERT(summary.blocks_encoded == 1U);
    TEST_ASSERT(summary.sys_pkts_sent == 10U);
    TEST_ASSERT(summary.rep_pkts_sent == expected_rep_pkts);
    return true;
}

bool TestFecTxLabellerMode0Mode1N2PlusCaps() {
    // BuildCumulativeLayerCaps(16, 8, LOG): check exact C[3] vs full C[8]=16
    const auto c_vec = BuildCumulativeLayerCaps(16U, 8U, LayerScheduleKind::LOG);
    TEST_ASSERT(c_vec.size() == 9U);
    const uint16_t c3 = c_vec[3];
    TEST_ASSERT(c3 > 0U && c3 < 16U);

    // Mode 0 (sdn_raw_cidr, sdn_mode=0) ignores :9102 cap=3 and encodes full r_max=16
    TEST_ASSERT(RunTxModeCapCheck(FecTxMode::SDN_RAW_CIDR, 0U, 3U, 16U));
    // Mode 1 (sdn_raw_cidr, sdn_mode=1) scales r_tx to C[3] BEFORE encoding
    TEST_ASSERT(RunTxModeCapCheck(FecTxMode::SDN_RAW_CIDR, 1U, 3U, c3));
    // N2+ (n2plus_nonsdn) scales r_tx to C[3] BEFORE encoding
    TEST_ASSERT(RunTxModeCapCheck(FecTxMode::N2PLUS_NONSDN, 0U, 3U, c3));
    return true;
}

}  // namespace

int main() {
    struct TestEntry {
        const char* name;
        bool (*fn)();
    };

    const std::array<TestEntry, 6> tests{{
        {"TestLayerSchedulesAndMapperParity", TestLayerSchedulesAndMapperParity},
        {"TestProp1AlFecSizingAndCodecs", TestProp1AlFecSizingAndCodecs},
        {"TestQ1Estimators", TestQ1Estimators},
        {"TestProp2V2GuardedConformalAndDeadband", TestProp2V2GuardedConformalAndDeadband},
        {"TestProp3V2CongestedMckpAndSdnVsN2Plus", TestProp3V2CongestedMckpAndSdnVsN2Plus},
        {"TestProp4OpenFlowPrefixCompilersAndCAbi", TestProp4OpenFlowPrefixCompilersAndCAbi},
    }};
    // Also run Mode0/Mode1/N2+ cap test cleanly
    int passed = 0;
    const int total = static_cast<int>(tests.size()) + 1;
    for (const auto& t : tests) {
        std::cout << "[RUN ] " << t.name << "\n";
        const bool ok = t.fn();
        std::cout << (ok ? "[PASS] " : "[FAIL] ") << t.name << "\n";
        if (ok) ++passed;
    }

    std::cout << "[RUN ] TestFecTxLabellerMode0Mode1N2PlusCaps\n";
    const bool ok_tx = TestFecTxLabellerMode0Mode1N2PlusCaps();
    std::cout << (ok_tx ? "[PASS] " : "[FAIL] ") << "TestFecTxLabellerMode0Mode1N2PlusCaps\n";
    if (ok_tx) ++passed;

    std::cout << passed << "/" << total << " v3 control core tests passed\n";
    return (passed == total) ? 0 : 1;
}
