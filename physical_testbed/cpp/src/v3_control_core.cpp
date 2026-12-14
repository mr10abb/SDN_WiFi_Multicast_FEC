#include "v3_control_core.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <limits>
#include <numeric>
#include <stdexcept>

namespace sdn_testbed {
namespace v3ctrl {

namespace {

std::pair<double, double> EffectiveCodecParams(const FlowConfig& flow,
                                               uint16_t r_pkts,
                                               int codec_override = -1) {
    if (std::isinf(flow.beta_fec) || flow.beta_fec >= 1e9) {
        return {flow.kappa_fec, std::numeric_limits<double>::infinity()};
    }
    if (!flow.enable_option_b_codec_id) {
        return {flow.kappa_fec, flow.beta_fec};
    }

    const uint32_t g_src = std::max<uint32_t>(1U, flow.g_src);
    const uint32_t g_fec = std::max<uint32_t>(1U, flow.g_fec);
    const uint32_t n_sym =
        static_cast<uint32_t>(flow.k_pkt) * g_src + static_cast<uint32_t>(r_pkts) * g_fec;

    bool use_rs_mds = false;
    if (codec_override == 1 || flow.admin_codec_policy == AdminCodecPolicy::HARD_RQ) {
        use_rs_mds = false;
    } else if (codec_override == 0 ||
               flow.admin_codec_policy == AdminCodecPolicy::HARD_RS_256 ||
               flow.admin_codec_policy == AdminCodecPolicy::AUTO_EWMA_SWITCH) {
        use_rs_mds = (n_sym <= flow.rs256_max_n);
    }

    if (use_rs_mds) {
        return {1.0, std::numeric_limits<double>::infinity()};
    }
    return {flow.kappa_fec, flow.beta_fec};
}

std::vector<double> ComputeBinomPmf(uint32_t n, double p_surv) {
    std::vector<double> pmf(static_cast<size_t>(n) + 1U, 0.0);
    if (n == 0U) {
        pmf[0] = 1.0;
        return pmf;
    }
    if (p_surv >= 1.0) {
        pmf[n] = 1.0;
        return pmf;
    }
    if (p_surv <= 0.0) {
        pmf[0] = 1.0;
        return pmf;
    }

    const double log_p = std::log(p_surv);
    const double log_q = std::log(1.0 - p_surv);
    const double log_fact_n = std::lgamma(static_cast<double>(n) + 1.0);

    for (uint32_t m = 0U; m <= n; ++m) {
        const double log_prob = log_fact_n - std::lgamma(static_cast<double>(m) + 1.0) -
                                std::lgamma(static_cast<double>(n - m) + 1.0) +
                                static_cast<double>(m) * log_p +
                                static_cast<double>(n - m) * log_q;
        pmf[m] = std::exp(log_prob);
    }
    return pmf;
}

double ComputeFecBlockFailAsymWithCodec(uint16_t r,
                                        double l_src,
                                        double l_fec,
                                        const FlowConfig& flow,
                                        int codec_override = -1) {
    const auto [kappa_eff, beta_eff] = EffectiveCodecParams(flow, r, codec_override);
    if (flow.g_src == flow.g_fec && std::abs(l_src - l_fec) < 1e-15) {
        return ComputeFecBlockFailSym(r, l_src, flow.k_pkt, flow.g_src, kappa_eff, beta_eff);
    }

    const double p_src = std::clamp(1.0 - l_src, 0.0, 1.0);
    const double p_fec = std::clamp(1.0 - l_fec, 0.0, 1.0);
    const std::vector<double> pmf_s = ComputeBinomPmf(flow.k_pkt, p_src);
    const std::vector<double> pmf_f = ComputeBinomPmf(r, p_fec);

    const int32_t k_sym =
        static_cast<int32_t>(flow.g_src) * static_cast<int32_t>(flow.k_pkt);
    double p_blk = 0.0;
    for (uint32_t ms = 0U; ms <= flow.k_pkt; ++ms) {
        if (pmf_s[ms] <= 0.0) {
            continue;
        }
        for (uint32_t mf = 0U; mf <= r; ++mf) {
            if (pmf_f[mf] <= 0.0) {
                continue;
            }
            const int32_t delta_sym =
                static_cast<int32_t>(flow.g_src) * static_cast<int32_t>(ms) +
                static_cast<int32_t>(flow.g_fec) * static_cast<int32_t>(mf) - k_sym;
            p_blk += pmf_s[ms] * pmf_f[mf] * FecFailKernel(delta_sym, kappa_eff, beta_eff);
        }
    }
    return std::clamp(p_blk, 0.0, 1.0);
}

double ComputeBetaBinomialFailWithCodec(uint16_t r,
                                        uint32_t e_obs,
                                        uint32_t n_obs,
                                        const FlowConfig& flow,
                                        int codec_override = -1) {
    const auto [kappa_eff, beta_eff] = EffectiveCodecParams(flow, r, codec_override);
    const uint32_t n_pkt = static_cast<uint32_t>(flow.k_pkt) + static_cast<uint32_t>(r);
    const double alpha_post = flow.alpha0_beta + static_cast<double>(e_obs);
    const double beta_post =
        flow.beta0_beta + static_cast<double>(n_obs > e_obs ? (n_obs - e_obs) : 0U);

    const double log_beta_prior = std::lgamma(alpha_post) + std::lgamma(beta_post) -
                                  std::lgamma(alpha_post + beta_post);
    const double log_fact_n = std::lgamma(static_cast<double>(n_pkt) + 1.0);

    double p_bb = 0.0;
    for (uint32_t m = 0U; m <= n_pkt; ++m) {
        const double log_choose = log_fact_n - std::lgamma(static_cast<double>(m) + 1.0) -
                                  std::lgamma(static_cast<double>(n_pkt - m) + 1.0);
        const double a_m = alpha_post + static_cast<double>(n_pkt - m);
        const double b_m = beta_post + static_cast<double>(m);
        const double log_beta_ratio =
            (std::lgamma(a_m) + std::lgamma(b_m) - std::lgamma(a_m + b_m)) - log_beta_prior;
        const double pmf_bb = std::exp(log_choose + log_beta_ratio);

        const int32_t delta_sym =
            static_cast<int32_t>(flow.g_src) *
            (static_cast<int32_t>(m) - static_cast<int32_t>(flow.k_pkt));
        p_bb += pmf_bb * FecFailKernel(delta_sym, kappa_eff, beta_eff);
    }
    return std::clamp(p_bb, 0.0, 1.0);
}

uint16_t ComputeMinRepairExactWithCodec(double l_src,
                                        double l_fec,
                                        const FlowConfig& flow,
                                        int codec_override = -1) {
    for (uint16_t r = 0U; r <= flow.r_max; ++r) {
        if (ComputeFecBlockFailAsymWithCodec(r, l_src, l_fec, flow, codec_override) <=
            flow.eps_blk) {
            return r;
        }
    }
    return flow.r_max;
}

uint16_t ComputeBurstAwareDemandWithCodec(const UeRecord& rec,
                                          const FlowConfig& flow,
                                          int codec_override = -1) {
    const double l = std::clamp(rec.pre_fec_loss_hat, 0.0, 1.0);
    const uint16_t r_iid = ComputeMinRepairExactWithCodec(l, l, flow, codec_override);
    if (rec.block_erasure_var_hat <= 0.0 || l <= 0.0 || l >= 1.0) {
        return r_iid;
    }
    const double var_iid = std::max(1e-9, static_cast<double>(flow.k_pkt) * l * (1.0 - l));
    const double disp_idx = std::max(1.0, rec.block_erasure_var_hat / var_iid);
    const double z_tail = std::sqrt(std::max(1.0, -2.0 * std::log(std::max(1e-12, flow.eps_blk))));
    const double r_margin =
        std::ceil(std::max(0.0, (std::sqrt(disp_idx) - 1.0) * std::sqrt(var_iid) * z_tail));
    return static_cast<uint16_t>(
        std::min<uint32_t>(flow.r_max, static_cast<uint32_t>(r_iid) + static_cast<uint32_t>(r_margin)));
}

FlowConfig FlowConfigFromC(const v3_ctrl_flow_config_t& c) {
    FlowConfig fl{};
    fl.flow_id = c.flow_id;
    fl.block_window_sec = c.block_window_sec;
    fl.k_pkt = c.k_pkt;
    fl.g_src = c.g_src;
    fl.g_fec = c.g_fec;
    fl.symbol_size_bits = c.symbol_size_bits;
    fl.hdr_src_bits = c.hdr_src_bits;
    fl.hdr_fec_bits = c.hdr_fec_bits;
    fl.r_max = c.r_max;
    fl.r_static = c.r_static;
    fl.eps_blk = c.eps_blk;
    fl.gamma_quantile = c.gamma_quantile;
    fl.kappa_fec = c.kappa_fec;
    fl.beta_fec = c.beta_fec;
    fl.alpha0_beta = c.alpha0_beta;
    fl.beta0_beta = c.beta0_beta;
    fl.priority_weight = c.priority_weight;
    fl.l_max = c.l_max;
    fl.schedule_kind = static_cast<LayerScheduleKind>(c.schedule_kind);
    fl.aligned_ipv4_base = c.aligned_ipv4_base;
    fl.aligned_port_base = c.aligned_port_base;
    fl.sender_mode1_cooperative = (c.sender_mode1_cooperative != 0U);
    fl.sender_mode1_headroom = c.sender_mode1_headroom;
    fl.enable_option_b_codec_id = (c.enable_option_b_codec_id != 0U);
    fl.admin_codec_policy = static_cast<AdminCodecPolicy>(c.admin_codec_policy);
    fl.rs256_max_n = c.rs256_max_n;
    fl.vbr3_pack_factor = c.vbr3_pack_factor;
    return fl;
}

ControllerParams ParamsFromC(const v3_ctrl_params_t& c) {
    ControllerParams p{};
    p.policy_mode = static_cast<ControlPolicyMode>(c.policy_mode);
    p.compression_mode = static_cast<RuleCompressionMode>(c.compression_mode);
    p.mask_width_bits = c.mask_width_bits;
    p.egress_rewrite = (c.egress_rewrite != 0U);
    p.epoch_sec = c.epoch_sec;
    p.lookback_win_sec = c.lookback_win_sec;
    p.stale_timeout_sec = c.stale_timeout_sec;
    p.k_min_floor = c.k_min_floor;
    p.kappa_conf = c.kappa_conf;
    p.r_trim = c.r_trim;
    p.rho_max_domain = c.rho_max_domain;
    p.delta_rho_quantum = c.delta_rho_quantum;
    p.lambda_air = c.lambda_air;
    p.xi_hysteresis = c.xi_hysteresis;
    p.use_chernoff_fast = (c.use_chernoff_fast != 0U);
    p.use_legacy_mean_sizing = (c.use_legacy_mean_sizing != 0U);
    p.use_v2_guarded_conformal = (c.use_v2_guarded_conformal != 0U);
    p.hold_sec = c.hold_sec;
    p.decay_t90_sec = c.decay_t90_sec;
    p.eta_up_scale = c.eta_up_scale;
    p.use_self_scaling = (c.use_self_scaling != 0U);
    p.delta_l_cp_min = c.delta_l_cp_min;
    p.z_false_alarm = c.z_false_alarm;
    p.z_surplus = c.z_surplus;
    p.rho_uc_min_floor = c.rho_uc_min_floor;
    p.mu_guard_margin = c.mu_guard_margin;
    p.domain_airtime_cap_ratio = c.domain_airtime_cap_ratio;
    p.use_wilks_order_stat = (c.use_wilks_order_stat != 0U);
    p.delta_sub_conf = c.delta_sub_conf;
    p.feedback_sample_prob = c.feedback_sample_prob;
    p.use_burst_aware_ranking = (c.use_burst_aware_ranking != 0U);
    p.use_harrell_davis = (c.use_harrell_davis != 0U);
    p.downward_hyst_pkts = c.downward_hyst_pkts;
    p.min_early_epoch_gap_sec = c.min_early_epoch_gap_sec;
    p.enable_silent_lease_pruning = (c.enable_silent_lease_pruning != 0U);
    p.mc_phy_rate_mbps = c.mc_phy_rate_mbps;
    return p;
}

UeRecord UeRecordFromC(const v3_ctrl_ue_record_t& c) {
    UeRecord r{};
    r.ue_id = c.ue_id;
    r.ap_id = c.ap_id;
    r.flow_id = c.flow_id;
    r.channel_id = c.channel_id;
    r.pre_fec_loss_hat = c.pre_fec_loss_hat;
    r.post_fec_fail_hat = c.post_fec_fail_hat;
    r.obs_blocks = c.obs_blocks;
    r.failed_blocks = c.failed_blocks;
    r.obs_sys_pkts = c.obs_sys_pkts;
    r.erased_sys_pkts = c.erased_sys_pkts;
    r.block_erasure_var_hat = c.block_erasure_var_hat;
    r.min_symbol_surplus = c.min_symbol_surplus;
    r.last_report_sec = c.last_report_sec;
    r.active_codec_id = c.active_codec_id;
    return r;
}

}  // namespace

std::vector<uint16_t> MakeLayerSizes(uint16_t r_max, uint16_t l_max, LayerScheduleKind kind) {
    if (r_max == 0U) {
        return {};
    }
    if (kind == LayerScheduleKind::UNIT) {
        return std::vector<uint16_t>(r_max, 1U);
    }
    if (l_max == 0U || l_max >= r_max) {
        return std::vector<uint16_t>(r_max, 1U);
    }
    if (l_max == 1U) {
        return {r_max};
    }

    if (kind == LayerScheduleKind::UNIFORM) {
        const uint16_t q = static_cast<uint16_t>(r_max / l_max);
        const uint16_t rem = static_cast<uint16_t>(r_max % l_max);
        std::vector<uint16_t> sizes(l_max, q);
        for (uint16_t k = static_cast<uint16_t>(l_max - rem); k < l_max; ++k) {
            sizes[k] = static_cast<uint16_t>(q + 1U);
        }
        return sizes;
    }

    if (kind == LayerScheduleKind::POW2) {
        std::vector<uint16_t> sizes(l_max, 1U);
        uint32_t rem_sum = r_max;
        for (uint16_t k = 0U; k < l_max; ++k) {
            const uint32_t rem_layers = static_cast<uint32_t>(l_max - k);
            const uint32_t max_allowed = rem_sum / rem_layers;
            const uint32_t pow2_val =
                (k < 15U) ? (1UL << k) : static_cast<uint32_t>(r_max);
            uint16_t step = static_cast<uint16_t>(
                std::max<uint32_t>(1U, std::min<uint32_t>(pow2_val, max_allowed)));
            if (k > 0U && step < sizes[k - 1U]) {
                step = sizes[k - 1U];
            }
            if (k + 1U == l_max) {
                step = static_cast<uint16_t>(rem_sum);
            }
            sizes[k] = step;
            rem_sum -= step;
        }
        return sizes;
    }

    // Default: LayerScheduleKind::LOG (exact NS-3 MakeLogSpacedLayerSizes with kAlpha = 3.0)
    const uint16_t l_eff = l_max;
    const uint16_t r_rem = static_cast<uint16_t>(r_max - l_eff);
    constexpr double kAlpha = 3.0;
    const double exp_alpha_minus_1 = std::exp(kAlpha) - 1.0;

    std::vector<uint16_t> sizes(l_eff, 1U);
    double prev_c = 0.0;
    for (uint16_t k = 0U; k < l_eff; ++k) {
        const double t = static_cast<double>(k + 1U) / static_cast<double>(l_eff);
        const double curr_c = (std::exp(kAlpha * t) - 1.0) / exp_alpha_minus_1;
        const double d_raw = (curr_c - prev_c) * static_cast<double>(r_rem);
        sizes[k] = static_cast<uint16_t>(
            1U + static_cast<uint16_t>(std::floor(std::max(0.0, d_raw))));
        prev_c = curr_c;
    }

    for (uint16_t k = 1U; k < l_eff; ++k) {
        if (sizes[k] < sizes[k - 1U]) {
            sizes[k] = sizes[k - 1U];
        }
    }

    uint32_t sum = 0U;
    for (uint16_t v : sizes) {
        sum += v;
    }

    while (sum > r_max) {
        bool changed = false;
        for (uint16_t idx = l_eff; idx > 0U; --idx) {
            if (sum <= r_max) {
                break;
            }
            const uint16_t k = static_cast<uint16_t>(idx - 1U);
            if (sizes[k] > 1U && (k == 0U || sizes[k] > sizes[k - 1U])) {
                --sizes[k];
                --sum;
                changed = true;
            }
        }
        if (!changed) {
            break;
        }
    }

    if (sum < r_max) {
        const uint32_t rem_pkts = r_max - sum;
        const uint16_t base_add = static_cast<uint16_t>(rem_pkts / l_eff);
        const uint16_t tail_add = static_cast<uint16_t>(rem_pkts % l_eff);
        if (base_add > 0U) {
            for (uint16_t k = 0U; k < l_eff; ++k) {
                sizes[k] = static_cast<uint16_t>(sizes[k] + base_add);
            }
        }
        for (uint16_t k = static_cast<uint16_t>(l_eff - tail_add); k < l_eff; ++k) {
            ++sizes[k];
        }
    }

    return sizes;
}

std::vector<uint16_t> BuildCumulativeLayerCaps(uint16_t r_max,
                                               uint16_t l_max,
                                               LayerScheduleKind kind) {
    const std::vector<uint16_t> sizes = MakeLayerSizes(r_max, l_max, kind);
    std::vector<uint16_t> c_vec;
    c_vec.reserve(sizes.size() + 1U);
    c_vec.push_back(0U);
    uint16_t acc = 0U;
    for (uint16_t sz : sizes) {
        acc = static_cast<uint16_t>(std::min<uint32_t>(r_max, static_cast<uint32_t>(acc) + sz));
        c_vec.push_back(acc);
    }
    return c_vec;
}

std::vector<uint16_t> BuildCumulativeLayerCaps(const FlowConfig& flow) {
    if (flow.layer_sizes.empty()) {
        return BuildCumulativeLayerCaps(flow.r_max, flow.l_max, flow.schedule_kind);
    }
    std::vector<uint16_t> c_vec;
    c_vec.reserve(flow.layer_sizes.size() + 1U);
    c_vec.push_back(0U);
    uint16_t acc = 0U;
    for (uint16_t sz : flow.layer_sizes) {
        acc = static_cast<uint16_t>(
            std::min<uint32_t>(flow.r_max, static_cast<uint32_t>(acc) + sz));
        c_vec.push_back(acc);
    }
    return c_vec;
}

uint16_t MapRepairPacketIndexToLayer1Based(uint16_t pkt_idx,
                                            uint16_t r_max_pkts,
                                            uint16_t l_max,
                                            LayerScheduleKind kind) {
    if (r_max_pkts == 0U) {
        return 1U;
    }
    const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(r_max_pkts, l_max, kind);
    if (c_vec.size() <= 1U) {
        return 1U;
    }
    const uint16_t l_eff = static_cast<uint16_t>(c_vec.size() - 1U);
    for (uint16_t layer = 1U; layer <= l_eff; ++layer) {
        if (pkt_idx < c_vec[layer]) {
            return layer;
        }
    }
    return l_eff;
}

uint16_t RepairCountToLayer(uint16_t r_req,
                            const std::vector<uint16_t>& c_vec,
                            uint16_t k_min) {
    if (c_vec.empty()) {
        return 0U;
    }
    const uint16_t l_max = static_cast<uint16_t>(c_vec.size() - 1U);
    const uint16_t lo = std::min(k_min, l_max);
    for (uint16_t k = lo; k <= l_max; ++k) {
        if (c_vec[k] >= r_req) {
            return k;
        }
    }
    return l_max;
}

double FecFailKernel(int32_t delta_sym, double kappa_fec, double beta_fec) {
    if (delta_sym < 0) {
        return 1.0;
    }
    if (std::isinf(beta_fec) || beta_fec >= 1e9) {
        return 0.0;
    }
    const double p =
        kappa_fec * std::pow(10.0, -beta_fec * (static_cast<double>(delta_sym) + 1.0));
    return std::clamp(p, 0.0, 1.0);
}

uint32_t ComputeDelta0Threshold(double eps_blk,
                                double kappa_fec,
                                double beta_fec,
                                double theta) {
    if (std::isinf(beta_fec) || beta_fec >= 1e9) {
        return 0U;
    }
    const double raw_d0 =
        std::log10(kappa_fec / std::max(1e-300, theta * eps_blk)) / beta_fec - 1.0;
    return (raw_d0 > 0.0) ? static_cast<uint32_t>(std::ceil(raw_d0)) : 0U;
}

double ComputeFecBlockFailSym(uint16_t r,
                              double l,
                              uint16_t k_pkt,
                              uint16_t g,
                              double kappa_fec,
                              double beta_fec) {
    const uint32_t n_pkt = static_cast<uint32_t>(k_pkt) + static_cast<uint32_t>(r);
    if (l <= 0.0) {
        return FecFailKernel(static_cast<int32_t>(g) * static_cast<int32_t>(r),
                             kappa_fec, beta_fec);
    }
    if (l >= 1.0) {
        return 1.0;
    }

    const std::vector<double> pmf = ComputeBinomPmf(n_pkt, 1.0 - l);
    double p_blk = 0.0;
    for (uint32_t m = 0U; m <= n_pkt; ++m) {
        const int32_t delta_sym =
            static_cast<int32_t>(g) * (static_cast<int32_t>(m) - static_cast<int32_t>(k_pkt));
        p_blk += pmf[m] * FecFailKernel(delta_sym, kappa_fec, beta_fec);
    }
    return std::clamp(p_blk, 0.0, 1.0);
}

double ComputeFecBlockFailAsym(uint16_t r,
                               double l_src,
                               double l_fec,
                               const FlowConfig& flow) {
    return ComputeFecBlockFailAsymWithCodec(r, l_src, l_fec, flow, -1);
}

double ComputeBetaBinomialFail(uint16_t r,
                               uint32_t e_obs,
                               uint32_t n_obs,
                               const FlowConfig& flow) {
    return ComputeBetaBinomialFailWithCodec(r, e_obs, n_obs, flow, -1);
}

uint16_t ComputeMinRepairExact(double l_src, double l_fec, const FlowConfig& flow) {
    return ComputeMinRepairExactWithCodec(l_src, l_fec, flow, -1);
}

uint16_t ComputeChernoffUpperBound(double l, const FlowConfig& flow, double theta) {
    const auto [kappa_eff, beta_eff] = EffectiveCodecParams(flow, flow.r_max, -1);
    uint32_t delta0 = 0U;
    double eps_tilde = flow.eps_blk;
    if (!std::isinf(beta_eff) && beta_eff < 1e9) {
        delta0 = ComputeDelta0Threshold(flow.eps_blk, kappa_eff, beta_eff, theta);
        eps_tilde = (1.0 - theta) * flow.eps_blk;
    }
    const uint32_t g_src = std::max<uint32_t>(1U, flow.g_src);
    const uint32_t m_req =
        static_cast<uint32_t>(flow.k_pkt) + ((delta0 + g_src - 1U) / g_src);

    if (l <= 0.0) {
        const uint32_t diff = (m_req > flow.k_pkt) ? (m_req - flow.k_pkt) : 0U;
        return static_cast<uint16_t>(std::min<uint32_t>(flow.r_max, diff));
    }
    if (l >= 1.0) {
        return flow.r_max;
    }

    const double c_i = 2.0 * std::log(1.0 / std::max(1e-300, eps_tilde));
    const double k_tail = static_cast<double>(m_req > 0U ? (m_req - 1U) : 0U);
    const double root = 0.5 * (std::sqrt(c_i) + std::sqrt(c_i + 4.0 * k_tail));
    const double num_sq = root * root;
    const uint32_t n_ub = static_cast<uint32_t>(std::ceil(num_sq / (1.0 - l)));
    const uint32_t n_sel = std::max(m_req, n_ub);
    const uint32_t diff = (n_sel > flow.k_pkt) ? (n_sel - flow.k_pkt) : 0U;
    return static_cast<uint16_t>(std::min<uint32_t>(flow.r_max, diff));
}

uint16_t ComputeLegacyMeanRate(double l, const FlowConfig& flow, uint16_t delta_sym_extra) {
    if (l >= 1.0) {
        return flow.r_max;
    }
    const double k_sym =
        static_cast<double>(flow.g_src) * static_cast<double>(flow.k_pkt);
    const double n_sym_req = std::ceil(
        (k_sym + static_cast<double>(delta_sym_extra)) /
        std::max(1e-6, 1.0 - std::max(0.0, l)));
    const double extra_sym = std::max(0.0, n_sym_req - k_sym);
    const uint32_t r_pkt = static_cast<uint32_t>(
        std::ceil(extra_sym / static_cast<double>(std::max<uint16_t>(1U, flow.g_fec))));
    return static_cast<uint16_t>(std::min<uint32_t>(flow.r_max, r_pkt));
}

size_t ComputeWilksConformalOrderIndex(size_t n_rep,
                                       double gamma,
                                       double pi_fb,
                                       double delta_sub) {
    if (n_rep == 0U) {
        return 0U;
    }
    const double g = std::clamp(gamma, 1e-12, 1.0 - 1e-12);
    if (pi_fb >= 1.0 - 1e-12) {
        const size_t k_ord =
            static_cast<size_t>(std::ceil(static_cast<double>(n_rep + 1U) * g));
        return std::clamp<size_t>(k_ord, 1U, n_rep);
    }

    const double target_conf = 1.0 - std::clamp(delta_sub, 1e-12, 1.0 - 1e-12);
    const double log_g = std::log(g);
    const double log_1m_g = std::log(1.0 - g);
    const double log_fact_n = std::lgamma(static_cast<double>(n_rep) + 1.0);

    double cov = 0.0;
    for (size_t r = 1U; r <= n_rep; ++r) {
        const size_t i = r - 1U;
        const double log_p = log_fact_n - std::lgamma(static_cast<double>(i) + 1.0) -
                             std::lgamma(static_cast<double>(n_rep - i) + 1.0) +
                             static_cast<double>(i) * log_g +
                             static_cast<double>(n_rep - i) * log_1m_g;
        cov += std::exp(log_p);
        if (cov >= target_conf - 1e-12) {
            return r;
        }
    }
    return n_rep;
}

uint16_t ComputeBurstAwareDemand(const UeRecord& rec, const FlowConfig& flow) {
    return ComputeBurstAwareDemandWithCodec(rec, flow, -1);
}

double ComputeHarrellDavisQuantile(const std::vector<double>& vals, double gamma) {
    const size_t n = vals.size();
    if (n == 0U) {
        return 0.0;
    }
    if (n == 1U) {
        return vals[0];
    }

    std::vector<double> xs = vals;
    std::sort(xs.begin(), xs.end());

    const double g = std::clamp(gamma, 1e-12, 1.0 - 1e-12);
    const double a = g * (static_cast<double>(n) + 1.0);
    const double b = (1.0 - g) * (static_cast<double>(n) + 1.0);
    const double log_beta = std::lgamma(a) + std::lgamma(b) - std::lgamma(a + b);

    static constexpr double kNodes[8] = {
        -0.96028985649753623, -0.79666647741362674, -0.52553240991632899,
        -0.18343464249564980,  0.18343464249564980,  0.52553240991632899,
         0.79666647741362674,  0.96028985649753623};
    static constexpr double kWeights[8] = {
        0.10122853629037626, 0.22238103445337447, 0.31370664587788729,
        0.36268378337836198, 0.36268378337836198, 0.31370664587788729,
        0.22238103445337447, 0.10122853629037626};

    std::vector<double> w(n, 0.0);
    double w_sum = 0.0;
    const double inv_n = 1.0 / static_cast<double>(n);
    const double half_step = 0.5 * inv_n;

    for (size_t i = 0U; i < n; ++i) {
        const double lo = static_cast<double>(i) * inv_n;
        const double hi = static_cast<double>(i + 1U) * inv_n;
        const double mid = 0.5 * (lo + hi);
        double integral = 0.0;
        for (int q = 0; q < 8; ++q) {
            const double t = std::clamp(mid + half_step * kNodes[q], 1e-15, 1.0 - 1e-15);
            const double log_pdf =
                (a - 1.0) * std::log(t) + (b - 1.0) * std::log(1.0 - t) - log_beta;
            integral += kWeights[q] * std::exp(log_pdf);
        }
        w[i] = half_step * integral;
        w_sum += w[i];
    }

    if (w_sum <= 1e-15) {
        const size_t idx = std::min<size_t>(
            n - 1U,
            static_cast<size_t>(std::ceil(g * static_cast<double>(n))) - 1U);
        return xs[idx];
    }

    double q_hd = 0.0;
    for (size_t i = 0U; i < n; ++i) {
        q_hd += (w[i] / w_sum) * xs[i];
    }
    return q_hd;
}

double ComputeHtMcs2FrameDurationSec(uint32_t udp_payload_bytes,
                                     double mc_phy_rate_mbps) {
    constexpr double kTauPreHt = 36e-6;
    constexpr double kTauSym = 4e-6;
    const double rate_bps = std::max(1.0, mc_phy_rate_mbps) * 1e6;
    const double mpdu_bits = static_cast<double>(udp_payload_bytes + 28U + 38U) * 8.0;
    const double n_sym = std::ceil((16.0 + mpdu_bits + 6.0) / (rate_bps * kTauSym));
    return kTauPreHt + kTauSym * n_sym;
}

std::vector<uint16_t> SolveMckpExactDp(const std::vector<std::vector<double>>& utility_curves,
                                       const std::vector<std::vector<uint32_t>>& cost_quanta,
                                       uint32_t budget_max,
                                       const std::vector<uint16_t>& k_min_vec) {
    const size_t P = utility_curves.size();
    if (P == 0U) {
        return {};
    }

    std::vector<uint16_t> effective_k_min =
        (k_min_vec.size() == P) ? k_min_vec : std::vector<uint16_t>(P, 0U);
    std::vector<uint16_t> k_circ(P, 0U);
    uint64_t min_cost_sum = 0ULL;
    uint64_t circ_cost_sum = 0ULL;

    for (size_t p = 0U; p < P; ++p) {
        const auto& vp = utility_curves[p];
        const auto& cp = cost_quanta[p];
        if (vp.empty() || cp.size() != vp.size()) {
            return effective_k_min;
        }
        const uint16_t l_max_p = static_cast<uint16_t>(vp.size() - 1U);
        const uint16_t k_lo = std::min(effective_k_min[p], l_max_p);
        effective_k_min[p] = k_lo;

        double best_v = -std::numeric_limits<double>::infinity();
        for (uint16_t k = k_lo; k <= l_max_p; ++k) {
            best_v = std::max(best_v, vp[k]);
        }
        for (uint16_t k = k_lo; k <= l_max_p; ++k) {
            if (std::abs(vp[k] - best_v) <= 1e-12) {
                k_circ[p] = k;
                break;
            }
        }
        min_cost_sum += cp[k_lo];
        circ_cost_sum += cp[k_circ[p]];
    }

    if (circ_cost_sum <= budget_max) {
        return k_circ;
    }
    if (min_cost_sum > budget_max) {
        return effective_k_min;
    }

    constexpr double kNegInf = -1e18;
    std::vector<double> prev_row(static_cast<size_t>(budget_max) + 1U, kNegInf);
    std::vector<double> next_row(static_cast<size_t>(budget_max) + 1U, kNegInf);
    std::vector<std::vector<uint16_t>> choice(
        P, std::vector<uint16_t>(static_cast<size_t>(budget_max) + 1U, 0U));
    prev_row[0] = 0.0;

    for (size_t p = 0U; p < P; ++p) {
        std::fill(next_row.begin(), next_row.end(), kNegInf);
        const auto& vp = utility_curves[p];
        const auto& cp = cost_quanta[p];

        for (uint16_t k = effective_k_min[p]; k <= k_circ[p]; ++k) {
            const uint32_t c = cp[k];
            const double val = vp[k];
            if (c > budget_max) {
                continue;
            }
            for (uint32_t b = c; b <= budget_max; ++b) {
                if (prev_row[b - c] > -1e17) {
                    const double cand = prev_row[b - c] + val;
                    if (cand > next_row[b]) {
                        next_row[b] = cand;
                        choice[p][b] = k;
                    }
                }
            }
        }
        prev_row.swap(next_row);
    }

    uint32_t best_b = 0U;
    double best_val = kNegInf;
    for (uint32_t b = 0U; b <= budget_max; ++b) {
        if (prev_row[b] > best_val) {
            best_val = prev_row[b];
            best_b = b;
        }
    }

    if (best_val <= -1e17) {
        return effective_k_min;
    }

    std::vector<uint16_t> k_opt(P, 0U);
    uint32_t cur_b = best_b;
    for (int p = static_cast<int>(P) - 1; p >= 0; --p) {
        const size_t ps = static_cast<size_t>(p);
        const uint16_t k_sel = choice[ps][cur_b];
        k_opt[ps] = k_sel;
        const uint32_t c = cost_quanta[ps][k_sel];
        cur_b = (cur_b >= c) ? (cur_b - c) : 0U;
    }
    return k_opt;
}

std::vector<PrefixRuleSpec> CompileAlignedCidrPrefixes(uint32_t aligned_base_ipv4,
                                                       uint16_t kappa,
                                                       uint16_t l_max,
                                                       uint8_t width_bits) {
    std::vector<PrefixRuleSpec> rules;
    if (kappa == 0U || width_bits == 0U || width_bits > 32U) {
        return rules;
    }

    const uint16_t effective_max = std::max<uint16_t>(2U, l_max);
    const uint8_t q_max =
        static_cast<uint8_t>(std::ceil(std::log2(static_cast<double>(effective_max))));
    const uint64_t align_mod = 1ULL << q_max;
    if ((static_cast<uint64_t>(aligned_base_ipv4) % align_mod) != 0ULL) {
        throw std::invalid_argument(
            "aligned_base_ipv4 must be divisible by 2^ceil(log2(max(2, l_max)))");
    }

    uint8_t q_top = q_max;
    while ((1ULL << q_top) <= static_cast<uint64_t>(kappa) && q_top + 1U < width_bits) {
        ++q_top;
    }

    const uint64_t full_mask = (width_bits == 32U)
                                   ? 0xFFFFFFFFULL
                                   : ((width_bits == 16U) ? 0xFFFFULL
                                                          : ((1ULL << width_bits) - 1ULL));

    uint64_t offset = 0ULL;
    for (int q = static_cast<int>(q_top); q >= 0; --q) {
        if (((static_cast<uint64_t>(kappa) >> q) & 1ULL) != 0ULL) {
            const uint64_t low_wildcard = (1ULL << q) - 1ULL;
            const uint64_t mask_q = full_mask ^ low_wildcard;
            const uint64_t val_q = static_cast<uint64_t>(aligned_base_ipv4) + offset;

            if ((val_q & ~mask_q) != 0ULL) {
                throw std::logic_error(
                    "OpenFlow 1.3 OXM prerequisite violated: (val & ~mask) != 0");
            }

            PrefixRuleSpec spec{};
            spec.val = static_cast<uint32_t>(val_q & full_mask);
            spec.mask = static_cast<uint32_t>(mask_q & full_mask);
            spec.prefix_len = static_cast<uint8_t>(width_bits - q);
            rules.push_back(spec);

            offset += (1ULL << q);
        }
    }
    return rules;
}

std::vector<PrefixRuleSpec> CompileUnalignedDyadicCover(uint32_t a_val,
                                                        uint32_t b_val,
                                                        uint8_t width_bits) {
    std::vector<PrefixRuleSpec> blocks;
    if (a_val > b_val || width_bits == 0U || width_bits > 32U) {
        return blocks;
    }

    const uint64_t full_mask = (width_bits == 32U)
                                   ? 0xFFFFFFFFULL
                                   : ((width_bits == 16U) ? 0xFFFFULL
                                                          : ((1ULL << width_bits) - 1ULL));

    uint64_t cur = static_cast<uint64_t>(a_val);
    const uint64_t hi = static_cast<uint64_t>(b_val);

    while (cur <= hi) {
        const uint64_t rem_len = hi - cur + 1ULL;
        int q_max = 0;
        while ((q_max + 1) <= static_cast<int>(width_bits) &&
               (1ULL << (q_max + 1)) <= rem_len) {
            ++q_max;
        }

        int q_sel = 0;
        for (int q = q_max; q >= 0; --q) {
            const uint64_t blk_sz = 1ULL << q;
            if ((cur % blk_sz) == 0ULL) {
                q_sel = q;
                break;
            }
        }

        const uint64_t low_wild = (1ULL << q_sel) - 1ULL;
        const uint64_t mask_q = full_mask ^ low_wild;
        if ((cur & ~mask_q) != 0ULL) {
            throw std::logic_error(
                "OpenFlow 1.3 OXM prerequisite violated in dyadic cover");
        }

        PrefixRuleSpec spec{};
        spec.val = static_cast<uint32_t>(cur & full_mask);
        spec.mask = static_cast<uint32_t>(mask_q & full_mask);
        spec.prefix_len = static_cast<uint8_t>(width_bits - q_sel);
        blocks.push_back(spec);

        cur += (1ULL << q_sel);
    }
    return blocks;
}

std::vector<PrefixRuleSpec> CompileExactPerLayer(uint32_t aligned_base_ipv4,
                                                 uint16_t kappa,
                                                 uint8_t width_bits) {
    std::vector<PrefixRuleSpec> rules;
    if (kappa == 0U || width_bits == 0U || width_bits > 32U) {
        return rules;
    }
    const uint32_t full_mask =
        (width_bits == 32U)
            ? 0xFFFFFFFFU
            : ((width_bits == 16U) ? 0xFFFFU : static_cast<uint32_t>((1ULL << width_bits) - 1ULL));
    rules.reserve(kappa);
    for (uint16_t i = 0U; i < kappa; ++i) {
        PrefixRuleSpec spec{};
        spec.val = static_cast<uint32_t>((static_cast<uint64_t>(aligned_base_ipv4) + i) & full_mask);
        spec.mask = full_mask;
        spec.prefix_len = width_bits;
        rules.push_back(spec);
    }
    return rules;
}

// ============================================================================
// V3ControlCoreEngine
// ============================================================================
V3ControlCoreEngine::V3ControlCoreEngine(const ControllerParams& params,
                                         const std::vector<FlowConfig>& flows) {
    Configure(params, flows);
}

void V3ControlCoreEngine::Configure(const ControllerParams& params,
                                    const std::vector<FlowConfig>& flows) {
    params_ = params;
    flows_.clear();
    for (const FlowConfig& fl : flows) {
        flows_[fl.flow_id] = fl;
    }
}

void V3ControlCoreEngine::SetSubscriptions(const std::vector<ApSubscription>& subs) {
    subscriptions_.clear();
    for (const ApSubscription& s : subs) {
        if (s.subscribed) {
            subscriptions_.insert({s.flow_id, s.ap_id});
            if (s.channel_id > 0U) {
                ap_channels_[s.ap_id] = s.channel_id;
            }
        }
    }
}

void V3ControlCoreEngine::UpsertSubscription(uint16_t flow_id,
                                               uint16_t ap_id,
                                               uint16_t channel_id,
                                               bool subscribed) {
    if (subscribed) {
        subscriptions_.insert({flow_id, ap_id});
        if (channel_id > 0U) {
            ap_channels_[ap_id] = channel_id;
        }
    } else {
        subscriptions_.erase({flow_id, ap_id});
        active_layers_.erase({flow_id, ap_id});
    }
}

void V3ControlCoreEngine::Reset() {
    active_layers_.clear();
    delta_r_.clear();
    v2_states_.clear();
    domain_airtime_.clear();
}

uint16_t V3ControlCoreEngine::GetSelectedLayer(uint16_t flow_id, uint16_t ap_id) const {
    auto it = active_layers_.find({flow_id, ap_id});
    return (it != active_layers_.end()) ? it->second : 0U;
}

double V3ControlCoreEngine::GetConformalOffset(uint16_t flow_id, uint16_t ap_id) const {
    auto it = delta_r_.find({flow_id, ap_id});
    return (it != delta_r_.end()) ? it->second : 0.0;
}

ConformalV2State V3ControlCoreEngine::GetV2State(uint16_t flow_id, uint16_t ap_id) const {
    auto it = v2_states_.find({flow_id, ap_id});
    return (it != v2_states_.end()) ? it->second : ConformalV2State{};
}

uint16_t V3ControlCoreEngine::ComputeColdStartLayer(const FlowConfig& flow) const {
    const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(flow);
    if (c_vec.empty()) {
        return 0U;
    }
    const uint16_t l_max = static_cast<uint16_t>(c_vec.size() - 1U);
    const uint16_t k_min = std::min(params_.k_min_floor, l_max);

    uint16_t r_cold = flow.r_max;
    for (uint16_t r = 0U; r <= flow.r_max; ++r) {
        if (ComputeBetaBinomialFail(r, 0U, 0U, flow) <= flow.eps_blk) {
            r_cold = r;
            break;
        }
    }
    return RepairCountToLayer(r_cold, c_vec, k_min);
}

void V3ControlCoreEngine::EvaluatePairDemandAndSubcohort(
    const FlowConfig& fl,
    std::vector<UeRecord>& recs,
    double delta_r_cur,
    const ConformalV2State* state_ptr,
    uint16_t& k_qc_out,
    uint16_t& r_target_out,
    double& l_q_out,
    double& e_bar_gamma_out,
    double& min_symbol_surplus_out,
    bool& has_symbol_surplus_out,
    std::vector<UeRecord>& prot_cohort_out) const {
    const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
    const uint16_t l_max = c_vec.empty() ? 0U : static_cast<uint16_t>(c_vec.size() - 1U);
    const uint16_t k_min = std::min(params_.k_min_floor, l_max);

    prot_cohort_out.clear();
    l_q_out = 0.0;
    e_bar_gamma_out = 0.0;
    min_symbol_surplus_out = 0.0;
    has_symbol_surplus_out = false;

    if (recs.empty()) {
        k_qc_out = ComputeColdStartLayer(fl);
        r_target_out = c_vec.empty() ? 0U : c_vec[std::min<size_t>(k_qc_out, c_vec.size() - 1U)];
        return;
    }

    int codec_override = -1;
    if (fl.enable_option_b_codec_id &&
        fl.admin_codec_policy == AdminCodecPolicy::AUTO_EWMA_SWITCH) {
        bool any_rq = false;
        for (const UeRecord& r : recs) {
            if (r.active_codec_id == 1U) {
                any_rq = true;
                break;
            }
        }
        codec_override = any_rq ? 1 : 0;
    }

    if (params_.use_burst_aware_ranking) {
        std::sort(recs.begin(), recs.end(), [&](const UeRecord& a, const UeRecord& b) {
            const uint16_t ra = ComputeBurstAwareDemandWithCodec(a, fl, codec_override);
            const uint16_t rb = ComputeBurstAwareDemandWithCodec(b, fl, codec_override);
            if (ra != rb) {
                return ra < rb;
            }
            if (a.pre_fec_loss_hat != b.pre_fec_loss_hat) {
                return a.pre_fec_loss_hat < b.pre_fec_loss_hat;
            }
            return a.post_fec_fail_hat < b.post_fec_fail_hat;
        });
    } else {
        std::sort(recs.begin(), recs.end(), [](const UeRecord& a, const UeRecord& b) {
            if (a.pre_fec_loss_hat != b.pre_fec_loss_hat) {
                return a.pre_fec_loss_hat < b.pre_fec_loss_hat;
            }
            return a.post_fec_fail_hat < b.post_fec_fail_hat;
        });
    }

    size_t n_gamma = 0U;
    if (params_.use_wilks_order_stat) {
        n_gamma = ComputeWilksConformalOrderIndex(
            recs.size(), fl.gamma_quantile, params_.feedback_sample_prob, params_.delta_sub_conf);
    } else {
        n_gamma = std::max<size_t>(
            1U, std::min(recs.size(),
                         static_cast<size_t>(
                             std::ceil(fl.gamma_quantile * static_cast<double>(recs.size())))));
    }

    prot_cohort_out.assign(recs.begin(), recs.begin() + static_cast<std::ptrdiff_t>(n_gamma));
    l_q_out = recs[n_gamma - 1U].pre_fec_loss_hat;

    double e_sum = 0.0;
    double min_surp = std::numeric_limits<double>::infinity();
    bool any_surp = false;
    for (size_t idx = 0U; idx < n_gamma; ++idx) {
        e_sum += recs[idx].post_fec_fail_hat;
        if (recs[idx].obs_blocks > 0U || recs[idx].min_symbol_surplus != 0.0) {
            any_surp = true;
            min_surp = std::min(min_surp, recs[idx].min_symbol_surplus);
        }
    }
    e_bar_gamma_out = e_sum / static_cast<double>(n_gamma);
    has_symbol_surplus_out = any_surp;
    min_symbol_surplus_out = any_surp ? min_surp : 0.0;

    uint16_t r_base = 0U;
    if (params_.use_harrell_davis) {
        std::vector<double> r_per_ue;
        r_per_ue.reserve(recs.size());
        for (const UeRecord& r : recs) {
            const uint16_t ru =
                params_.use_burst_aware_ranking
                    ? ComputeBurstAwareDemandWithCodec(r, fl, codec_override)
                    : (params_.use_legacy_mean_sizing
                           ? ComputeLegacyMeanRate(r.pre_fec_loss_hat, fl)
                           : (params_.use_chernoff_fast
                                  ? ComputeChernoffUpperBound(r.pre_fec_loss_hat, fl)
                                  : ComputeMinRepairExactWithCodec(
                                        r.pre_fec_loss_hat, r.pre_fec_loss_hat, fl, codec_override)));
            r_per_ue.push_back(static_cast<double>(ru));
        }
        const double r_hd = std::ceil(ComputeHarrellDavisQuantile(r_per_ue, fl.gamma_quantile));
        r_base = static_cast<uint16_t>(
            std::clamp<int>(static_cast<int>(r_hd), 0, static_cast<int>(fl.r_max)));
    } else if (params_.use_burst_aware_ranking) {
        r_base = ComputeBurstAwareDemandWithCodec(recs[n_gamma - 1U], fl, codec_override);
    } else {
        r_base =
            params_.use_legacy_mean_sizing
                ? ComputeLegacyMeanRate(l_q_out, fl)
                : (params_.use_chernoff_fast
                       ? ComputeChernoffUpperBound(l_q_out, fl)
                       : ComputeMinRepairExactWithCodec(l_q_out, l_q_out, fl, codec_override));
    }

    const int r_target_int =
        std::clamp(static_cast<int>(r_base) + static_cast<int>(std::ceil(delta_r_cur)),
                   0, static_cast<int>(fl.r_max));
    r_target_out = static_cast<uint16_t>(r_target_int);
    const uint16_t k_raw = RepairCountToLayer(r_target_out, c_vec, k_min);

    if (params_.downward_hyst_pkts > 0U && state_ptr != nullptr && state_ptr->has_k_prev &&
        e_bar_gamma_out <= fl.eps_blk && state_ptr->k_prev >= k_min &&
        state_ptr->k_prev <= l_max && c_vec[state_ptr->k_prev] >= r_target_out &&
        (c_vec[state_ptr->k_prev] - r_target_out) <= params_.downward_hyst_pkts) {
        k_qc_out = state_ptr->k_prev;
    } else {
        k_qc_out = k_raw;
    }
}

void V3ControlCoreEngine::UpdateConformalV2State(const FlowConfig& fl,
                                                 uint16_t k_sel,
                                                 double l_q,
                                                 double e_bar_gamma,
                                                 double min_symbol_surplus,
                                                 bool has_symbol_surplus,
                                                 bool aw_freeze,
                                                 ConformalV2State& state) const {
    const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
    const uint16_t l_max = c_vec.empty() ? 0U : static_cast<uint16_t>(c_vec.size() - 1U);
    const uint16_t k_clamped = std::min(k_sel, l_max);

    const double dt = std::max(1e-6, params_.epoch_sec);
    const uint32_t m_hold_eff =
        std::isinf(params_.hold_sec)
            ? std::numeric_limits<uint32_t>::max()
            : static_cast<uint32_t>(std::max<long>(1L, std::llround(params_.hold_sec / dt)));
    const double beta_dec_eff =
        std::isinf(params_.decay_t90_sec)
            ? 0.0
            : (1.0 - std::pow(0.10, dt / std::max(dt, params_.decay_t90_sec)));

    const double l_peak_cur = std::max(state.l_peak, l_q);
    double kappa_eff = params_.kappa_conf;
    double dl_cp_eff = params_.delta_l_cp_min;
    const double n_pkt_active =
        static_cast<double>(fl.k_pkt) +
        static_cast<double>(c_vec.empty() ? 0U : c_vec[k_clamped]);
    const double b_ep = std::max(1.0, std::floor(dt / std::max(1e-6, fl.block_window_sec)));
    const double dr_surp_eff =
        1.0 + params_.z_surplus *
                  std::sqrt(n_pkt_active * std::max(0.0, l_q * (1.0 - l_q)) / b_ep);

    if (params_.use_self_scaling) {
        kappa_eff = params_.eta_up_scale * fl.eps_blk *
                    std::max(1.0, static_cast<double>(fl.r_max));
        const double n_win =
            static_cast<double>(fl.k_pkt) *
            std::max(1.0, std::floor(params_.lookback_win_sec /
                                     std::max(1e-6, fl.block_window_sec)));
        dl_cp_eff = std::max(
            params_.delta_l_cp_min,
            params_.z_false_alarm *
                std::sqrt(std::max(0.0, l_peak_cur * (1.0 - l_peak_cur)) / n_win));
    }

    // Step 1a: Binomial false-alarm change-point contraction
    double dr_tilde = state.delta_r;
    uint32_t z_base = state.z_clean;
    if (state.delta_r > 0.0 && e_bar_gamma <= fl.eps_blk && !std::isinf(dl_cp_eff) &&
        (l_peak_cur - l_q) >= dl_cp_eff) {
        const uint16_t r_now = ComputeMinRepairExact(l_q, l_q, fl);
        const uint16_t r_pk = ComputeMinRepairExact(l_peak_cur, l_peak_cur, fl);
        const double scale_cp =
            std::min(1.0, static_cast<double>(r_now) / static_cast<double>(r_pk + 1U));
        dr_tilde = state.delta_r * scale_cp;
        state.l_peak = l_q;
        z_base = 0U;
    } else {
        if (state.delta_r <= 0.0) {
            state.l_peak = l_q;
        } else if (state.delta_r > 0.0 && e_bar_gamma > fl.eps_blk) {
            state.l_peak = l_peak_cur;
        }
    }

    // Step 1b: Guarded clean-streak + statistical symbol-surplus geometric decay & anti-windup
    if (aw_freeze) {
        state.delta_r = dr_tilde;
        state.z_clean = 0U;
    } else {
        const uint32_t z_next = (e_bar_gamma <= 0.0) ? (z_base + 1U) : 0U;
        const auto [kappa_c, beta_c] =
            EffectiveCodecParams(fl, c_vec.empty() ? 0U : c_vec[k_clamped], -1);
        const double delta0 =
            static_cast<double>(ComputeDelta0Threshold(fl.eps_blk, kappa_c, beta_c, 0.01));
        const bool has_surp =
            has_symbol_surplus &&
            ((min_symbol_surplus - delta0) >= static_cast<double>(fl.g_fec) * dr_surp_eff);
        const bool chi_dec = (e_bar_gamma <= 0.0) && (z_next >= m_hold_eff || has_surp);

        const double dr_pos = std::max(0.0, dr_tilde);
        const double dr_neg = std::max(0.0, -dr_tilde);
        const double dr_decayed = (1.0 - (chi_dec ? beta_dec_eff : 0.0)) * dr_pos - dr_neg;

        if (kappa_eff > 0.0) {
            const double r_hi =
                static_cast<double>(fl.r_max) + kappa_eff * (1.0 - fl.eps_blk) / fl.eps_blk;
            const double step = (kappa_eff / fl.eps_blk) * (e_bar_gamma - fl.eps_blk);
            state.delta_r = std::clamp(dr_decayed + step, -params_.r_trim, r_hi);
        } else {
            state.delta_r = dr_decayed;
        }
        state.z_clean = z_next;
    }

    state.has_k_prev = true;
    state.k_prev = k_sel;
}

EpochResult V3ControlCoreEngine::StepEpoch(double now_sec,
                                           const std::vector<UeRecord>& records,
                                           const std::vector<DomainAirtime>& domains,
                                           bool nonsdn_n2plus_mode) {
    EpochResult res{};

    std::map<uint16_t, std::pair<double, double>> epoch_domains;
    for (const DomainAirtime& d : domains) {
        epoch_domains[d.channel_id] = {
            std::clamp(d.rho_int, 0.0, 1.0),
            std::clamp(d.rho_fb, 0.0, 1.0)};
    }
    domain_airtime_ = epoch_domains;

    // Group fresh UE telemetry records by (flow_id, ap_id)
    std::map<std::pair<uint16_t, uint16_t>, std::map<uint32_t, UeRecord>> grouped_recs;
    for (const UeRecord& rec : records) {
        if (flows_.count(rec.flow_id) == 0U) {
            continue;
        }
        if (rec.last_report_sec >= 0.0 && now_sec >= rec.last_report_sec &&
            (now_sec - rec.last_report_sec) > params_.stale_timeout_sec) {
            continue;
        }
        if (rec.channel_id > 0U) {
            ap_channels_[rec.ap_id] = rec.channel_id;
        }
        grouped_recs[{rec.flow_id, rec.ap_id}][rec.ue_id] = rec;
    }

    std::set<std::pair<uint16_t, uint16_t>> active_pairs;
    for (const auto& sub : subscriptions_) {
        if (flows_.count(sub.first) > 0U) {
            active_pairs.insert(sub);
        }
    }
    for (const auto& kv : grouped_recs) {
        active_pairs.insert(kv.first);
    }

    for (auto it = active_layers_.begin(); it != active_layers_.end();) {
        if (active_pairs.count(it->first) == 0U) {
            it = active_layers_.erase(it);
        } else {
            ++it;
        }
    }

    // Store raw per-pair policy outcomes before SDN vs N2+ projection
    std::map<std::pair<uint16_t, uint16_t>, PairDecision> pair_map;

    if (params_.policy_mode == ControlPolicyMode::POLICY_CG_QC_CONGESTION_GUARDED) {
        std::map<uint16_t, std::vector<std::pair<uint16_t, uint16_t>>> domain_pairs;
        for (const auto& pk : active_pairs) {
            uint16_t ch = 56U;
            auto ch_it = ap_channels_.find(pk.second);
            if (ch_it != ap_channels_.end()) {
                ch = ch_it->second;
            }
            domain_pairs[ch].push_back(pk);
        }

        for (const auto& d_kv : domain_pairs) {
            const uint16_t ch = d_kv.first;
            const auto& pairs = d_kv.second;
            const size_t P = pairs.size();

            std::set<uint16_t> aps_in_domain;
            for (const auto& pk : pairs) {
                aps_in_domain.insert(pk.second);
            }
            const double rho_admin =
                static_cast<double>(aps_in_domain.size()) * (320e-6 / 0.1024);
            double rho_int = 0.0;
            double rho_fb = 0.0;
            auto obs_it = domain_airtime_.find(ch);
            if (obs_it != domain_airtime_.end()) {
                rho_int = obs_it->second.first;
                rho_fb = obs_it->second.second;
            }
            const double rho_avail = std::max(0.0, 1.0 - rho_int - rho_admin - rho_fb);
            const double rho_bar_mc = std::max(
                0.0,
                std::min(params_.domain_airtime_cap_ratio,
                         (1.0 - params_.mu_guard_margin) * rho_avail -
                             params_.rho_uc_min_floor));
            const uint32_t budget_max = static_cast<uint32_t>(
                std::floor(rho_bar_mc / std::max(1e-9, params_.delta_rho_quantum)));

            std::vector<uint16_t> k_qc(P, 0U);
            std::vector<uint16_t> r_target_vec(P, 0U);
            std::vector<uint16_t> k_min_vec(P, 0U);
            std::vector<double> l_q_vec(P, 0.0);
            std::vector<double> e_bar_vec(P, 0.0);
            std::vector<double> min_surp_vec(P, 0.0);
            std::vector<uint8_t> has_surp_vec(P, 0U);
            std::vector<uint8_t> has_recs_vec(P, 0U);
            std::vector<std::vector<UeRecord>> prot_cells(P);
            std::vector<std::vector<double>> rho_cells(P);
            std::vector<std::vector<uint32_t>> cost_quanta(P);
            double rho_qc_sum = 0.0;

            for (size_t p = 0U; p < P; ++p) {
                const FlowConfig& fl = flows_.at(pairs[p].first);
                const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
                const uint16_t l_max =
                    c_vec.empty() ? 0U : static_cast<uint16_t>(c_vec.size() - 1U);
                k_min_vec[p] = std::min(params_.k_min_floor, l_max);

                std::vector<UeRecord> recs;
                auto g_it = grouped_recs.find(pairs[p]);
                if (g_it != grouped_recs.end()) {
                    recs.reserve(g_it->second.size());
                    for (const auto& u_kv : g_it->second) {
                        recs.push_back(u_kv.second);
                    }
                }
                has_recs_vec[p] = recs.empty() ? 0U : 1U;

                ConformalV2State& st = v2_states_[pairs[p]];
                uint16_t r_target = 0U;
                bool has_surp = false;
                EvaluatePairDemandAndSubcohort(fl,
                                               recs,
                                               st.delta_r,
                                               &st,
                                               k_qc[p],
                                               r_target,
                                               l_q_vec[p],
                                               e_bar_vec[p],
                                               min_surp_vec[p],
                                               has_surp,
                                               prot_cells[p]);
                r_target_vec[p] = r_target;
                has_surp_vec[p] = has_surp ? 1U : 0U;

                const uint32_t src_udp_bytes =
                    (fl.g_src * fl.symbol_size_bits + fl.hdr_src_bits) / 8U;
                const uint32_t fec_udp_bytes =
                    (fl.g_fec * fl.symbol_size_bits + fl.hdr_fec_bits) / 8U;
                const double tau_src =
                    ComputeHtMcs2FrameDurationSec(src_udp_bytes, params_.mc_phy_rate_mbps);
                const double tau_fec =
                    ComputeHtMcs2FrameDurationSec(fec_udp_bytes, params_.mc_phy_rate_mbps);
                const uint32_t n_burst = std::max<uint32_t>(
                    1U, static_cast<uint32_t>(
                            std::floor((3.008e-3 + 16e-6) / (tau_fec + 16e-6))));
                const double tau_mac_mc =
                    16e-6 + (34e-6 - 16e-6) / static_cast<double>(n_burst);

                const double rho_src_p = static_cast<double>(fl.k_pkt) *
                                         (tau_src + tau_mac_mc) /
                                         std::max(1e-6, fl.block_window_sec);
                rho_cells[p].resize(static_cast<size_t>(k_qc[p]) + 1U, 0.0);
                cost_quanta[p].resize(static_cast<size_t>(k_qc[p]) + 1U, 0U);
                for (uint16_t k = 0U; k <= k_qc[p]; ++k) {
                    const uint16_t ck = c_vec.empty() ? 0U : c_vec[k];
                    const double rho_k =
                        rho_src_p +
                        static_cast<double>(ck) * (tau_fec + tau_mac_mc) /
                            std::max(1e-6, fl.block_window_sec);
                    rho_cells[p][k] = rho_k;
                    cost_quanta[p][k] = static_cast<uint32_t>(
                        std::ceil(rho_k / std::max(1e-9, params_.delta_rho_quantum)));
                }
                rho_qc_sum += rho_cells[p][k_qc[p]];
            }

            std::vector<uint16_t> k_cg = k_qc;
            bool congested = false;
            if (rho_qc_sum > rho_bar_mc + 1e-12) {
                congested = true;
                std::vector<std::vector<double>> utility_curves(P);
                for (size_t p = 0U; p < P; ++p) {
                    const FlowConfig& fl = flows_.at(pairs[p].first);
                    const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
                    const auto& prot = prot_cells[p];
                    std::vector<UeRecord> samp;
                    if (prot.size() > 5U) {
                        for (size_t q_idx = 0U; q_idx < 5U; ++q_idx) {
                            const size_t idx = (q_idx * (prot.size() - 1U)) / 4U;
                            samp.push_back(prot[idx]);
                        }
                    } else {
                        samp = prot;
                    }

                    const int32_t ceil_delta =
                        static_cast<int32_t>(std::ceil(v2_states_[pairs[p]].delta_r));
                    const uint16_t k_prev =
                        GetSelectedLayer(pairs[p].first, pairs[p].second);
                    utility_curves[p].resize(static_cast<size_t>(k_qc[p]) + 1U, 0.0);

                    for (uint16_t k = 0U; k <= k_qc[p]; ++k) {
                        const uint16_t ck = c_vec.empty() ? 0U : c_vec[k];
                        const int32_t shifted = static_cast<int32_t>(ck) - ceil_delta;
                        const uint16_t c_eff = static_cast<uint16_t>(
                            std::clamp<int32_t>(shifted, 0, static_cast<int32_t>(fl.r_max)));

                        double psi_bar = 0.0;
                        if (samp.empty()) {
                            psi_bar = 1.0 - ComputeBetaBinomialFail(c_eff, 0U, 0U, fl);
                        } else {
                            for (const UeRecord& r : samp) {
                                const int c_ov = fl.enable_option_b_codec_id
                                                     ? static_cast<int>(r.active_codec_id)
                                                     : -1;
                                const double p_fail =
                                    (r.obs_sys_pkts > 0U)
                                        ? ComputeBetaBinomialFailWithCodec(
                                              c_eff, r.erased_sys_pkts, r.obs_sys_pkts, fl, c_ov)
                                        : ComputeFecBlockFailAsymWithCodec(
                                              c_eff, r.pre_fec_loss_hat, r.pre_fec_loss_hat, fl, c_ov);
                                psi_bar += (1.0 - p_fail);
                            }
                            psi_bar /= static_cast<double>(samp.size());
                        }
                        const double hyst =
                            params_.xi_hysteresis *
                            std::abs(static_cast<double>(k) - static_cast<double>(k_prev));
                        utility_curves[p][k] =
                            fl.priority_weight * psi_bar - hyst - 1e-6 * static_cast<double>(k);
                    }
                }

                k_cg = SolveMckpExactDp(utility_curves, cost_quanta, budget_max, k_min_vec);

                if (params_.downward_hyst_pkts > 0U) {
                    double used_rho = 0.0;
                    for (size_t p = 0U; p < P; ++p) {
                        used_rho += rho_cells[p][k_cg[p]];
                    }
                    for (size_t p = 0U; p < P; ++p) {
                        ConformalV2State& st = v2_states_[pairs[p]];
                        if (st.has_k_prev && k_cg[p] < st.k_prev && st.k_prev <= k_qc[p] &&
                            st.k_prev >= k_min_vec[p]) {
                            const FlowConfig& fl = flows_.at(pairs[p].first);
                            const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
                            const uint16_t r_drop =
                                static_cast<uint16_t>(c_vec[st.k_prev] - c_vec[k_cg[p]]);
                            const double extra_rho =
                                rho_cells[p][st.k_prev] - rho_cells[p][k_cg[p]];
                            if (r_drop <= params_.downward_hyst_pkts &&
                                used_rho + extra_rho <= rho_bar_mc + 1e-12) {
                                used_rho += extra_rho;
                                k_cg[p] = st.k_prev;
                            }
                        }
                    }
                }
            }

            double rho_mc_cg = 0.0;
            for (size_t p = 0U; p < P; ++p) {
                const FlowConfig& fl = flows_.at(pairs[p].first);
                ConformalV2State& st = v2_states_[pairs[p]];
                bool aw_freeze = false;
                if (has_recs_vec[p] != 0U) {
                    aw_freeze = (k_cg[p] < k_qc[p]) && (e_bar_vec[p] > fl.eps_blk);
                    UpdateConformalV2State(fl,
                                           k_cg[p],
                                           l_q_vec[p],
                                           e_bar_vec[p],
                                           min_surp_vec[p],
                                           has_surp_vec[p] != 0U,
                                           aw_freeze,
                                           st);
                    delta_r_[pairs[p]] = st.delta_r;
                } else {
                    st.has_k_prev = true;
                    st.k_prev = k_cg[p];
                }
                rho_mc_cg += rho_cells[p][k_cg[p]];

                PairDecision pd{};
                pd.flow_id = pairs[p].first;
                pd.ap_id = pairs[p].second;
                pd.channel_id = ch;
                pd.k_qc = k_qc[p];
                pd.k_cg = k_cg[p];
                pd.selected_layer = k_cg[p];
                pd.r_target = r_target_vec[p];
                pd.aw_freeze = aw_freeze;
                pd.l_q = l_q_vec[p];
                pd.e_bar_gamma = e_bar_vec[p];
                pd.delta_r = st.delta_r;
                pd.rho_pair = rho_cells[p][k_cg[p]];
                pair_map[pairs[p]] = pd;
            }

            DomainSummary ds{};
            ds.channel_id = ch;
            ds.rho_int = rho_int;
            ds.rho_admin = rho_admin;
            ds.rho_fb = rho_fb;
            ds.rho_avail = rho_avail;
            ds.rho_bar_mc = rho_bar_mc;
            ds.rho_mc_qc = rho_qc_sum;
            ds.rho_mc_cg = rho_mc_cg;
            ds.congested = congested;
            res.domain_summaries.push_back(ds);
        }
    } else if (params_.policy_mode == ControlPolicyMode::POLICY_B_MCKP_UTILITY_DP) {
        std::map<uint16_t, std::vector<std::pair<uint16_t, uint16_t>>> domain_pairs;
        for (const auto& pk : active_pairs) {
            uint16_t ch = 56U;
            auto ch_it = ap_channels_.find(pk.second);
            if (ch_it != ap_channels_.end()) {
                ch = ch_it->second;
            }
            domain_pairs[ch].push_back(pk);
        }
        constexpr double kTauMacMcModeA = 16e-6 + (25e-6 - 16e-6) / 16.0;

        for (const auto& d_kv : domain_pairs) {
            const uint16_t ch = d_kv.first;
            const auto& pairs = d_kv.second;
            const size_t P = pairs.size();
            std::vector<std::vector<double>> utility_curves(P);
            std::vector<std::vector<uint32_t>> cost_quanta(P);
            std::vector<uint16_t> k_min_vec(P, 0U);

            double rho_src_total = 0.0;
            for (const auto& pk : pairs) {
                const FlowConfig& fl = flows_.at(pk.first);
                const uint32_t src_udp_bytes =
                    (fl.g_src * fl.symbol_size_bits + fl.hdr_src_bits) / 8U;
                const double tau_src =
                    ComputeHtMcs2FrameDurationSec(src_udp_bytes, params_.mc_phy_rate_mbps);
                rho_src_total += static_cast<double>(fl.k_pkt) *
                                 (tau_src + kTauMacMcModeA) /
                                 std::max(1e-6, fl.block_window_sec);
            }
            const double rho_fec_budget = std::max(0.0, params_.rho_max_domain - rho_src_total);
            const uint32_t budget_max = static_cast<uint32_t>(
                std::floor(rho_fec_budget / std::max(1e-9, params_.delta_rho_quantum)));

            for (size_t p = 0U; p < P; ++p) {
                const uint16_t flow_id = pairs[p].first;
                const uint16_t ap_id = pairs[p].second;
                const FlowConfig& fl = flows_.at(flow_id);
                const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
                const uint16_t l_max =
                    c_vec.empty() ? 0U : static_cast<uint16_t>(c_vec.size() - 1U);
                k_min_vec[p] = std::min(params_.k_min_floor, l_max);

                const uint32_t fec_udp_bytes =
                    (fl.g_fec * fl.symbol_size_bits + fl.hdr_fec_bits) / 8U;
                const double tau_fec =
                    ComputeHtMcs2FrameDurationSec(fec_udp_bytes, params_.mc_phy_rate_mbps);
                const uint16_t k_prev = GetSelectedLayer(flow_id, ap_id);
                const double delta_r_val = delta_r_[pairs[p]];
                const int32_t ceil_delta = static_cast<int32_t>(std::ceil(delta_r_val));

                std::vector<UeRecord> recs;
                auto g_it = grouped_recs.find(pairs[p]);
                if (g_it != grouped_recs.end()) {
                    for (const auto& u_kv : g_it->second) {
                        recs.push_back(u_kv.second);
                    }
                }

                utility_curves[p].resize(static_cast<size_t>(l_max) + 1U, 0.0);
                cost_quanta[p].resize(static_cast<size_t>(l_max) + 1U, 0U);
                for (uint16_t k = 0U; k <= l_max; ++k) {
                    const int32_t shifted = static_cast<int32_t>(c_vec[k]) - ceil_delta;
                    const uint16_t c_eff = static_cast<uint16_t>(
                        std::clamp<int32_t>(shifted, 0, static_cast<int32_t>(fl.r_max)));
                    double psi_bar = 0.0;
                    if (recs.empty()) {
                        psi_bar = 1.0 - ComputeBetaBinomialFail(c_eff, 0U, 0U, fl);
                    } else {
                        for (const UeRecord& r : recs) {
                            const double p_fail =
                                (r.obs_sys_pkts > 0U)
                                    ? ComputeBetaBinomialFail(
                                          c_eff, r.erased_sys_pkts, r.obs_sys_pkts, fl)
                                    : ComputeFecBlockFailAsym(
                                          c_eff, r.pre_fec_loss_hat, r.pre_fec_loss_hat, fl);
                            psi_bar += (1.0 - p_fail);
                        }
                        psi_bar /= static_cast<double>(recs.size());
                    }
                    const double d_rho = static_cast<double>(c_vec[k]) *
                                         (tau_fec + kTauMacMcModeA) /
                                         std::max(1e-6, fl.block_window_sec);
                    const double hyst =
                        params_.xi_hysteresis *
                        std::abs(static_cast<double>(k) - static_cast<double>(k_prev));
                    utility_curves[p][k] =
                        fl.priority_weight * psi_bar - hyst - params_.lambda_air * d_rho;
                    cost_quanta[p][k] = static_cast<uint32_t>(
                        std::ceil(d_rho / std::max(1e-9, params_.delta_rho_quantum)));
                }
                if (params_.kappa_conf > 0.0 && !recs.empty()) {
                    std::sort(recs.begin(), recs.end(), [](const UeRecord& a, const UeRecord& b) {
                        if (a.pre_fec_loss_hat != b.pre_fec_loss_hat) {
                            return a.pre_fec_loss_hat < b.pre_fec_loss_hat;
                        }
                        return a.post_fec_fail_hat < b.post_fec_fail_hat;
                    });
                    const size_t n_gamma = std::max<size_t>(
                        1U, std::min(recs.size(),
                                     static_cast<size_t>(std::ceil(
                                         fl.gamma_quantile * static_cast<double>(recs.size())))));
                    double e_bar = 0.0;
                    for (size_t idx = 0U; idx < n_gamma; ++idx) {
                        e_bar += recs[idx].post_fec_fail_hat;
                    }
                    e_bar /= static_cast<double>(n_gamma);
                    const double r_hi = static_cast<double>(fl.r_max) +
                                        params_.kappa_conf * (1.0 - fl.eps_blk) / fl.eps_blk;
                    const double step = (params_.kappa_conf / fl.eps_blk) * (e_bar - fl.eps_blk);
                    delta_r_[pairs[p]] = std::clamp(delta_r_val + step, -params_.r_trim, r_hi);
                }
            }

            const std::vector<uint16_t> k_opt =
                SolveMckpExactDp(utility_curves, cost_quanta, budget_max, k_min_vec);
            for (size_t p = 0U; p < P; ++p) {
                PairDecision pd{};
                pd.flow_id = pairs[p].first;
                pd.ap_id = pairs[p].second;
                pd.channel_id = ch;
                pd.k_qc = k_opt[p];
                pd.k_cg = k_opt[p];
                pd.selected_layer = k_opt[p];
                pd.delta_r = delta_r_[pairs[p]];
                pair_map[pairs[p]] = pd;
            }
        }
    } else {
        // Policy A (conformal / open-loop) & SAFEC union fallback
        for (const auto& pair_key : active_pairs) {
            const uint16_t flow_id = pair_key.first;
            const uint16_t ap_id = pair_key.second;
            const FlowConfig& fl = flows_.at(flow_id);
            const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
            const uint16_t l_max =
                c_vec.empty() ? 0U : static_cast<uint16_t>(c_vec.size() - 1U);
            const uint16_t k_min = std::min(params_.k_min_floor, l_max);
            uint16_t ch = 56U;
            auto ch_it = ap_channels_.find(ap_id);
            if (ch_it != ap_channels_.end()) {
                ch = ch_it->second;
            }

            std::vector<UeRecord> recs;
            auto g_it = grouped_recs.find(pair_key);
            if (g_it != grouped_recs.end()) {
                for (const auto& u_kv : g_it->second) {
                    recs.push_back(u_kv.second);
                }
            }

            PairDecision pd{};
            pd.flow_id = flow_id;
            pd.ap_id = ap_id;
            pd.channel_id = ch;

            if (params_.policy_mode == ControlPolicyMode::BASELINE_SDN_SAFEC_UNION) {
                if (recs.empty()) {
                    pd.k_cg = ComputeColdStartLayer(fl);
                } else {
                    double l_worst = 0.0;
                    for (const UeRecord& r : recs) {
                        l_worst = std::max(l_worst, r.pre_fec_loss_hat);
                    }
                    const uint16_t r_req = ComputeMinRepairExact(l_worst, l_worst, fl);
                    pd.k_cg = RepairCountToLayer(r_req, c_vec, k_min);
                    pd.r_target = r_req;
                    pd.l_q = l_worst;
                }
                pd.k_qc = pd.k_cg;
                pd.selected_layer = pd.k_cg;
                pair_map[pair_key] = pd;
                continue;
            }

            if (recs.empty()) {
                pd.k_cg = ComputeColdStartLayer(fl);
                pd.k_qc = pd.k_cg;
                pd.selected_layer = pd.k_cg;
                pd.r_target = c_vec.empty() ? 0U : c_vec[pd.k_cg];
                pair_map[pair_key] = pd;
                continue;
            }

            const bool open_loop =
                (params_.policy_mode == ControlPolicyMode::POLICY_A_OPEN_LOOP_ECDF ||
                 (!params_.use_self_scaling && params_.kappa_conf <= 0.0));
            ConformalV2State& st = v2_states_[pair_key];
            const double delta_r_cur =
                open_loop ? 0.0
                          : (params_.use_v2_guarded_conformal ? st.delta_r : delta_r_[pair_key]);
            uint16_t k_sel = 0U;
            uint16_t r_target = 0U;
            double l_q = 0.0;
            double e_bar = 0.0;
            double min_surp = 0.0;
            bool has_surp = false;
            std::vector<UeRecord> prot;
            EvaluatePairDemandAndSubcohort(fl,
                                           recs,
                                           delta_r_cur,
                                           &st,
                                           k_sel,
                                           r_target,
                                           l_q,
                                           e_bar,
                                           min_surp,
                                           has_surp,
                                           prot);

            if (open_loop) {
                delta_r_[pair_key] = 0.0;
                st.delta_r = 0.0;
                st.has_k_prev = true;
                st.k_prev = k_sel;
            } else if (params_.use_v2_guarded_conformal) {
                UpdateConformalV2State(fl, k_sel, l_q, e_bar, min_surp, has_surp, false, st);
                delta_r_[pair_key] = st.delta_r;
            } else {
                const double r_hi = static_cast<double>(fl.r_max) +
                                    params_.kappa_conf * (1.0 - fl.eps_blk) / fl.eps_blk;
                const double step = (params_.kappa_conf / fl.eps_blk) * (e_bar - fl.eps_blk);
                delta_r_[pair_key] = std::clamp(delta_r_cur + step, -params_.r_trim, r_hi);
                st.delta_r = delta_r_[pair_key];
                st.has_k_prev = true;
                st.k_prev = k_sel;
            }

            pd.k_qc = k_sel;
            pd.k_cg = k_sel;
            pd.selected_layer = k_sel;
            pd.r_target = r_target;
            pd.l_q = l_q;
            pd.e_bar_gamma = e_bar;
            pd.delta_r = st.delta_r;
            pair_map[pair_key] = pd;
        }
    }

    // Apply SDN vs N2+ projection and emit FlowTxCapDecisions
    std::map<uint16_t, uint16_t> flow_max_k;
    std::map<uint16_t, bool> flow_has_active;
    for (const auto& kv : pair_map) {
        const uint16_t fid = kv.first.first;
        flow_has_active[fid] = true;
        flow_max_k[fid] = std::max(flow_max_k[fid], kv.second.k_cg);
    }

    res.pair_decisions.reserve(pair_map.size());
    for (auto& kv : pair_map) {
        const FlowConfig& fl = flows_.at(kv.first.first);
        const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
        if (nonsdn_n2plus_mode) {
            kv.second.selected_layer = flow_max_k[kv.first.first];
        } else {
            kv.second.selected_layer = kv.second.k_cg;
        }
        kv.second.r_prov = c_vec.empty()
                               ? 0U
                               : c_vec[std::min<size_t>(kv.second.selected_layer, c_vec.size() - 1U)];
        active_layers_[kv.first] = kv.second.selected_layer;
        res.pair_decisions.push_back(kv.second);
    }

    res.flow_caps.reserve(flows_.size());
    for (const auto& f_kv : flows_) {
        const uint16_t fid = f_kv.first;
        const FlowConfig& fl = f_kv.second;
        const std::vector<uint16_t> c_vec = BuildCumulativeLayerCaps(fl);
        const uint16_t l_max =
            c_vec.empty() ? 0U : static_cast<uint16_t>(c_vec.size() - 1U);

        FlowTxCapDecision fc{};
        fc.flow_id = fid;
        fc.tx_headroom = nonsdn_n2plus_mode ? 0U : fl.sender_mode1_headroom;
        if (!flow_has_active[fid]) {
            fc.max_ap_layer = 0U;
            fc.tx_cap_layers = 0U;
            fc.r_tx_pkts = 0U;
            fc.source_gated = true;
        } else {
            const uint16_t k_root = flow_max_k[fid];
            fc.max_ap_layer = k_root;
            fc.tx_cap_layers =
                nonsdn_n2plus_mode
                    ? std::min(l_max, k_root)
                    : std::min<uint16_t>(l_max,
                                         static_cast<uint16_t>(k_root + fl.sender_mode1_headroom));
            fc.r_tx_pkts = c_vec.empty() ? 0U : c_vec[std::min<size_t>(fc.tx_cap_layers, c_vec.size() - 1U)];
            fc.source_gated = false;
        }
        res.flow_caps.push_back(fc);
    }

    return res;
}

}  // namespace v3ctrl
}  // namespace sdn_testbed

// ============================================================================
// Pure C ABI Implementations
// ============================================================================
struct v3_ctrl_engine {
    sdn_testbed::v3ctrl::V3ControlCoreEngine impl;
};

extern "C" {

void v3_ctrl_default_params(v3_ctrl_params_t* out_params) {
    if (out_params == nullptr) {
        return;
    }
    const sdn_testbed::v3ctrl::ControllerParams d{};
    std::memset(out_params, 0, sizeof(*out_params));
    out_params->epoch_sec = d.epoch_sec;
    out_params->lookback_win_sec = d.lookback_win_sec;
    out_params->stale_timeout_sec = d.stale_timeout_sec;
    out_params->kappa_conf = d.kappa_conf;
    out_params->r_trim = d.r_trim;
    out_params->rho_max_domain = d.rho_max_domain;
    out_params->delta_rho_quantum = d.delta_rho_quantum;
    out_params->lambda_air = d.lambda_air;
    out_params->xi_hysteresis = d.xi_hysteresis;
    out_params->hold_sec = d.hold_sec;
    out_params->decay_t90_sec = d.decay_t90_sec;
    out_params->eta_up_scale = d.eta_up_scale;
    out_params->delta_l_cp_min = d.delta_l_cp_min;
    out_params->z_false_alarm = d.z_false_alarm;
    out_params->z_surplus = d.z_surplus;
    out_params->rho_uc_min_floor = d.rho_uc_min_floor;
    out_params->mu_guard_margin = d.mu_guard_margin;
    out_params->domain_airtime_cap_ratio = d.domain_airtime_cap_ratio;
    out_params->delta_sub_conf = d.delta_sub_conf;
    out_params->feedback_sample_prob = d.feedback_sample_prob;
    out_params->min_early_epoch_gap_sec = d.min_early_epoch_gap_sec;
    out_params->mc_phy_rate_mbps = d.mc_phy_rate_mbps;
    out_params->k_min_floor = d.k_min_floor;
    out_params->downward_hyst_pkts = d.downward_hyst_pkts;
    out_params->policy_mode = static_cast<uint8_t>(d.policy_mode);
    out_params->compression_mode = static_cast<uint8_t>(d.compression_mode);
    out_params->mask_width_bits = d.mask_width_bits;
    out_params->egress_rewrite = d.egress_rewrite ? 1U : 0U;
    out_params->use_chernoff_fast = d.use_chernoff_fast ? 1U : 0U;
    out_params->use_legacy_mean_sizing = d.use_legacy_mean_sizing ? 1U : 0U;
    out_params->use_v2_guarded_conformal = d.use_v2_guarded_conformal ? 1U : 0U;
    out_params->use_self_scaling = d.use_self_scaling ? 1U : 0U;
    out_params->use_wilks_order_stat = d.use_wilks_order_stat ? 1U : 0U;
    out_params->use_burst_aware_ranking = d.use_burst_aware_ranking ? 1U : 0U;
    out_params->use_harrell_davis = d.use_harrell_davis ? 1U : 0U;
    out_params->enable_silent_lease_pruning = d.enable_silent_lease_pruning ? 1U : 0U;
}

void v3_ctrl_default_flow_config(v3_ctrl_flow_config_t* out_flow) {
    if (out_flow == nullptr) {
        return;
    }
    const sdn_testbed::v3ctrl::FlowConfig d{};
    std::memset(out_flow, 0, sizeof(*out_flow));
    out_flow->block_window_sec = d.block_window_sec;
    out_flow->eps_blk = d.eps_blk;
    out_flow->gamma_quantile = d.gamma_quantile;
    out_flow->kappa_fec = d.kappa_fec;
    out_flow->beta_fec = d.beta_fec;
    out_flow->alpha0_beta = d.alpha0_beta;
    out_flow->beta0_beta = d.beta0_beta;
    out_flow->priority_weight = d.priority_weight;
    out_flow->symbol_size_bits = d.symbol_size_bits;
    out_flow->hdr_src_bits = d.hdr_src_bits;
    out_flow->hdr_fec_bits = d.hdr_fec_bits;
    out_flow->aligned_ipv4_base = d.aligned_ipv4_base;
    out_flow->flow_id = d.flow_id;
    out_flow->k_pkt = d.k_pkt;
    out_flow->g_src = d.g_src;
    out_flow->g_fec = d.g_fec;
    out_flow->r_max = d.r_max;
    out_flow->r_static = d.r_static;
    out_flow->l_max = d.l_max;
    out_flow->aligned_port_base = d.aligned_port_base;
    out_flow->sender_mode1_headroom = d.sender_mode1_headroom;
    out_flow->rs256_max_n = d.rs256_max_n;
    out_flow->vbr3_pack_factor = d.vbr3_pack_factor;
    out_flow->schedule_kind = static_cast<uint8_t>(d.schedule_kind);
    out_flow->sender_mode1_cooperative = d.sender_mode1_cooperative ? 1U : 0U;
    out_flow->enable_option_b_codec_id = d.enable_option_b_codec_id ? 1U : 0U;
    out_flow->admin_codec_policy = static_cast<uint8_t>(d.admin_codec_policy);
}

v3_ctrl_engine_t* v3_ctrl_create(const v3_ctrl_params_t* params,
                                 const v3_ctrl_flow_config_t* flows,
                                 size_t num_flows) {
    auto* eng = new v3_ctrl_engine();
    v3_ctrl_configure(eng, params, flows, num_flows);
    return eng;
}

void v3_ctrl_destroy(v3_ctrl_engine_t* engine) {
    delete engine;
}

int32_t v3_ctrl_configure(v3_ctrl_engine_t* engine,
                          const v3_ctrl_params_t* params,
                          const v3_ctrl_flow_config_t* flows,
                          size_t num_flows) {
    if (engine == nullptr) {
        return -1;
    }
    sdn_testbed::v3ctrl::ControllerParams cpp_params{};
    if (params != nullptr) {
        cpp_params = sdn_testbed::v3ctrl::ParamsFromC(*params);
    }
    std::vector<sdn_testbed::v3ctrl::FlowConfig> cpp_flows;
    if (flows != nullptr && num_flows > 0U) {
        cpp_flows.reserve(num_flows);
        for (size_t i = 0U; i < num_flows; ++i) {
            cpp_flows.push_back(sdn_testbed::v3ctrl::FlowConfigFromC(flows[i]));
        }
    }
    engine->impl.Configure(cpp_params, cpp_flows);
    return 0;
}

int32_t v3_ctrl_set_subscriptions(v3_ctrl_engine_t* engine,
                                  const v3_ctrl_subscription_t* subs,
                                  size_t num_subs) {
    if (engine == nullptr) {
        return -1;
    }
    std::vector<sdn_testbed::v3ctrl::ApSubscription> cpp_subs;
    if (subs != nullptr && num_subs > 0U) {
        cpp_subs.reserve(num_subs);
        for (size_t i = 0U; i < num_subs; ++i) {
            sdn_testbed::v3ctrl::ApSubscription s{};
            s.flow_id = subs[i].flow_id;
            s.ap_id = subs[i].ap_id;
            s.channel_id = subs[i].channel_id;
            s.subscribed = (subs[i].subscribed != 0U);
            cpp_subs.push_back(s);
        }
    }
    engine->impl.SetSubscriptions(cpp_subs);
    return 0;
}

int32_t v3_ctrl_step_epoch(v3_ctrl_engine_t* engine,
                           double now_sec,
                           const v3_ctrl_ue_record_t* records,
                           size_t num_records,
                           const v3_ctrl_domain_airtime_t* domains,
                           size_t num_domains,
                           uint8_t nonsdn_n2plus_mode,
                           v3_ctrl_pair_decision_t* out_pairs,
                           size_t max_pairs,
                           size_t* out_num_pairs,
                           v3_ctrl_flow_cap_t* out_caps,
                           size_t max_caps,
                           size_t* out_num_caps) {
    if (engine == nullptr) {
        return -1;
    }
    std::vector<sdn_testbed::v3ctrl::UeRecord> cpp_recs;
    if (records != nullptr && num_records > 0U) {
        cpp_recs.reserve(num_records);
        for (size_t i = 0U; i < num_records; ++i) {
            cpp_recs.push_back(sdn_testbed::v3ctrl::UeRecordFromC(records[i]));
        }
    }
    std::vector<sdn_testbed::v3ctrl::DomainAirtime> cpp_doms;
    if (domains != nullptr && num_domains > 0U) {
        cpp_doms.reserve(num_domains);
        for (size_t i = 0U; i < num_domains; ++i) {
            sdn_testbed::v3ctrl::DomainAirtime d{};
            d.channel_id = domains[i].channel_id;
            d.rho_int = domains[i].rho_int;
            d.rho_fb = domains[i].rho_fb;
            cpp_doms.push_back(d);
        }
    }

    const auto res = engine->impl.StepEpoch(
        now_sec, cpp_recs, cpp_doms, nonsdn_n2plus_mode != 0U);

    if (out_num_pairs != nullptr) {
        *out_num_pairs = res.pair_decisions.size();
    }
    if (out_pairs != nullptr && max_pairs > 0U) {
        const size_t n = std::min(max_pairs, res.pair_decisions.size());
        for (size_t i = 0U; i < n; ++i) {
            const auto& p = res.pair_decisions[i];
            std::memset(&out_pairs[i], 0, sizeof(out_pairs[i]));
            out_pairs[i].l_q = p.l_q;
            out_pairs[i].e_bar_gamma = p.e_bar_gamma;
            out_pairs[i].delta_r = p.delta_r;
            out_pairs[i].rho_pair = p.rho_pair;
            out_pairs[i].flow_id = p.flow_id;
            out_pairs[i].ap_id = p.ap_id;
            out_pairs[i].channel_id = p.channel_id;
            out_pairs[i].k_qc = p.k_qc;
            out_pairs[i].k_cg = p.k_cg;
            out_pairs[i].selected_layer = p.selected_layer;
            out_pairs[i].r_target = p.r_target;
            out_pairs[i].r_prov = p.r_prov;
            out_pairs[i].aw_freeze = p.aw_freeze ? 1U : 0U;
        }
    }

    if (out_num_caps != nullptr) {
        *out_num_caps = res.flow_caps.size();
    }
    if (out_caps != nullptr && max_caps > 0U) {
        const size_t n = std::min(max_caps, res.flow_caps.size());
        for (size_t i = 0U; i < n; ++i) {
            const auto& fc = res.flow_caps[i];
            std::memset(&out_caps[i], 0, sizeof(out_caps[i]));
            out_caps[i].flow_id = fc.flow_id;
            out_caps[i].max_ap_layer = fc.max_ap_layer;
            out_caps[i].tx_cap_layers = fc.tx_cap_layers;
            out_caps[i].tx_headroom = fc.tx_headroom;
            out_caps[i].r_tx_pkts = fc.r_tx_pkts;
            out_caps[i].source_gated = fc.source_gated ? 1U : 0U;
        }
    }
    return 0;
}

int32_t v3_ctrl_make_layer_sizes(uint16_t r_max,
                                 uint16_t l_max,
                                 uint8_t schedule_kind,
                                 uint16_t* out_sizes,
                                 size_t max_sizes,
                                 size_t* out_num_sizes) {
    const auto sizes = sdn_testbed::v3ctrl::MakeLayerSizes(
        r_max, l_max, static_cast<sdn_testbed::v3ctrl::LayerScheduleKind>(schedule_kind));
    if (out_num_sizes != nullptr) {
        *out_num_sizes = sizes.size();
    }
    if (out_sizes != nullptr && max_sizes > 0U) {
        const size_t n = std::min(max_sizes, sizes.size());
        for (size_t i = 0U; i < n; ++i) {
            out_sizes[i] = sizes[i];
        }
    }
    return (out_sizes == nullptr || max_sizes >= sizes.size()) ? 0 : -2;
}

int32_t v3_ctrl_build_cumulative_caps(uint16_t r_max,
                                      uint16_t l_max,
                                      uint8_t schedule_kind,
                                      uint16_t* out_caps,
                                      size_t max_caps,
                                      size_t* out_num_caps) {
    const auto caps = sdn_testbed::v3ctrl::BuildCumulativeLayerCaps(
        r_max, l_max, static_cast<sdn_testbed::v3ctrl::LayerScheduleKind>(schedule_kind));
    if (out_num_caps != nullptr) {
        *out_num_caps = caps.size();
    }
    if (out_caps != nullptr && max_caps > 0U) {
        const size_t n = std::min(max_caps, caps.size());
        for (size_t i = 0U; i < n; ++i) {
            out_caps[i] = caps[i];
        }
    }
    return (out_caps == nullptr || max_caps >= caps.size()) ? 0 : -2;
}

uint16_t v3_ctrl_map_pkt_to_layer(uint16_t pkt_idx,
                                  uint16_t r_max_pkts,
                                  uint16_t l_max,
                                  uint8_t schedule_kind) {
    return sdn_testbed::v3ctrl::MapRepairPacketIndexToLayer1Based(
        pkt_idx, r_max_pkts, l_max,
        static_cast<sdn_testbed::v3ctrl::LayerScheduleKind>(schedule_kind));
}

int32_t v3_ctrl_compile_cidr(uint32_t aligned_base_ipv4,
                             uint16_t kappa,
                             uint16_t l_max,
                             uint8_t width_bits,
                             v3_ctrl_prefix_spec_t* out_specs,
                             size_t max_specs,
                             size_t* out_num_specs) {
    try {
        const auto specs = sdn_testbed::v3ctrl::CompileAlignedCidrPrefixes(
            aligned_base_ipv4, kappa, l_max, width_bits);
        if (out_num_specs != nullptr) {
            *out_num_specs = specs.size();
        }
        if (out_specs != nullptr && max_specs > 0U) {
            const size_t n = std::min(max_specs, specs.size());
            for (size_t i = 0U; i < n; ++i) {
                std::memset(&out_specs[i], 0, sizeof(out_specs[i]));
                out_specs[i].val = specs[i].val;
                out_specs[i].mask = specs[i].mask;
                out_specs[i].prefix_len = specs[i].prefix_len;
            }
        }
        return (out_specs == nullptr || max_specs >= specs.size()) ? 0 : -2;
    } catch (...) {
        return -1;
    }
}

int32_t v3_ctrl_compile_unaligned_dyadic(uint32_t a_val,
                                         uint32_t b_val,
                                         uint8_t width_bits,
                                         v3_ctrl_prefix_spec_t* out_specs,
                                         size_t max_specs,
                                         size_t* out_num_specs) {
    try {
        const auto specs = sdn_testbed::v3ctrl::CompileUnalignedDyadicCover(
            a_val, b_val, width_bits);
        if (out_num_specs != nullptr) {
            *out_num_specs = specs.size();
        }
        if (out_specs != nullptr && max_specs > 0U) {
            const size_t n = std::min(max_specs, specs.size());
            for (size_t i = 0U; i < n; ++i) {
                std::memset(&out_specs[i], 0, sizeof(out_specs[i]));
                out_specs[i].val = specs[i].val;
                out_specs[i].mask = specs[i].mask;
                out_specs[i].prefix_len = specs[i].prefix_len;
            }
        }
        return (out_specs == nullptr || max_specs >= specs.size()) ? 0 : -2;
    } catch (...) {
        return -1;
    }
}

int32_t v3_ctrl_compile_exact_per_layer(uint32_t aligned_base_ipv4,
                                        uint16_t kappa,
                                        uint8_t width_bits,
                                        v3_ctrl_prefix_spec_t* out_specs,
                                        size_t max_specs,
                                        size_t* out_num_specs) {
    const auto specs = sdn_testbed::v3ctrl::CompileExactPerLayer(
        aligned_base_ipv4, kappa, width_bits);
    if (out_num_specs != nullptr) {
        *out_num_specs = specs.size();
    }
    if (out_specs != nullptr && max_specs > 0U) {
        const size_t n = std::min(max_specs, specs.size());
        for (size_t i = 0U; i < n; ++i) {
            std::memset(&out_specs[i], 0, sizeof(out_specs[i]));
            out_specs[i].val = specs[i].val;
            out_specs[i].mask = specs[i].mask;
            out_specs[i].prefix_len = specs[i].prefix_len;
        }
    }
    return (out_specs == nullptr || max_specs >= specs.size()) ? 0 : -2;
}

double v3_ctrl_fec_block_fail_sym(uint16_t r,
                                  double l,
                                  uint16_t k_pkt,
                                  uint16_t g,
                                  double kappa_fec,
                                  double beta_fec) {
    return sdn_testbed::v3ctrl::ComputeFecBlockFailSym(
        r, l, k_pkt, g, kappa_fec, beta_fec);
}

double v3_ctrl_beta_binomial_fail(uint16_t r,
                                  uint32_t e_obs,
                                  uint32_t n_obs,
                                  const v3_ctrl_flow_config_t* flow) {
    if (flow == nullptr) {
        return 1.0;
    }
    return sdn_testbed::v3ctrl::ComputeBetaBinomialFail(
        r, e_obs, n_obs, sdn_testbed::v3ctrl::FlowConfigFromC(*flow));
}

uint16_t v3_ctrl_min_repair_exact(double l_src,
                                  double l_fec,
                                  const v3_ctrl_flow_config_t* flow) {
    if (flow == nullptr) {
        return 0U;
    }
    return sdn_testbed::v3ctrl::ComputeMinRepairExact(
        l_src, l_fec, sdn_testbed::v3ctrl::FlowConfigFromC(*flow));
}

uint16_t v3_ctrl_chernoff_upper_bound(double l,
                                      const v3_ctrl_flow_config_t* flow,
                                      double theta) {
    if (flow == nullptr) {
        return 0U;
    }
    return sdn_testbed::v3ctrl::ComputeChernoffUpperBound(
        l, sdn_testbed::v3ctrl::FlowConfigFromC(*flow), theta);
}

size_t v3_ctrl_wilks_order_index(size_t n_rep,
                                 double gamma,
                                 double pi_fb,
                                 double delta_sub) {
    return sdn_testbed::v3ctrl::ComputeWilksConformalOrderIndex(
        n_rep, gamma, pi_fb, delta_sub);
}

uint16_t v3_ctrl_burst_aware_demand(const v3_ctrl_ue_record_t* rec,
                                    const v3_ctrl_flow_config_t* flow) {
    if (rec == nullptr || flow == nullptr) {
        return 0U;
    }
    return sdn_testbed::v3ctrl::ComputeBurstAwareDemand(
        sdn_testbed::v3ctrl::UeRecordFromC(*rec),
        sdn_testbed::v3ctrl::FlowConfigFromC(*flow));
}

double v3_ctrl_harrell_davis_quantile(const double* vals,
                                      size_t n_vals,
                                      double gamma) {
    if (vals == nullptr || n_vals == 0U) {
        return 0.0;
    }
    std::vector<double> vec(vals, vals + n_vals);
    return sdn_testbed::v3ctrl::ComputeHarrellDavisQuantile(vec, gamma);
}

double v3_ctrl_ht_mcs_frame_duration_sec(uint32_t udp_payload_bytes,
                                         double mc_phy_rate_mbps) {
    return sdn_testbed::v3ctrl::ComputeHtMcs2FrameDurationSec(
        udp_payload_bytes, mc_phy_rate_mbps);
}

int32_t v3_ctrl_solve_mckp_dp(const double* utility_flat,
                              const uint32_t* cost_flat,
                              const uint16_t* row_lengths,
                              size_t num_rows,
                              uint32_t budget_max,
                              const uint16_t* k_min_vec,
                              uint16_t* out_k_opt) {
    if (utility_flat == nullptr || cost_flat == nullptr || row_lengths == nullptr ||
        out_k_opt == nullptr || num_rows == 0U) {
        return -1;
    }
    std::vector<std::vector<double>> util(num_rows);
    std::vector<std::vector<uint32_t>> cost(num_rows);
    std::vector<uint16_t> k_min(num_rows, 0U);
    size_t offset = 0U;
    for (size_t i = 0U; i < num_rows; ++i) {
        const size_t len = row_lengths[i];
        util[i].assign(utility_flat + offset, utility_flat + offset + len);
        cost[i].assign(cost_flat + offset, cost_flat + offset + len);
        if (k_min_vec != nullptr) {
            k_min[i] = k_min_vec[i];
        }
        offset += len;
    }
    const auto opt = sdn_testbed::v3ctrl::SolveMckpExactDp(util, cost, budget_max, k_min);
    if (opt.size() != num_rows) {
        return -1;
    }
    for (size_t i = 0U; i < num_rows; ++i) {
        out_k_opt[i] = opt[i];
    }
    return 0;
}

}  // extern "C"
