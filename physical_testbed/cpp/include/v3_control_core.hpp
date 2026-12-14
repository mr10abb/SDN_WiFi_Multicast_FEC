#ifndef SDN_TESTBED_V3_CONTROL_CORE_HPP
#define SDN_TESTBED_V3_CONTROL_CORE_HPP

#include <cstddef>
#include <cstdint>
#include <map>
#include <set>
#include <utility>
#include <vector>

#if defined(__GNUC__) || defined(__clang__)
#define V3_CTRL_API __attribute__((visibility("default")))
#else
#define V3_CTRL_API
#endif

namespace sdn_testbed {
namespace v3ctrl {

enum class LayerScheduleKind : uint8_t {
    LOG = 0U,     // Default Pareto knee winner (alpha = 3.0; alias: geometric)
    UNIT = 1U,    // 1 packet per layer
    UNIFORM = 2U, // Even integer partitioning
    POW2 = 3U,    // Powers-of-two partitioning
};

enum class ControlPolicyMode : uint8_t {
    POLICY_A_QUANTILE_CONFORMAL = 0U,
    POLICY_A_OPEN_LOOP_ECDF = 1U,
    POLICY_B_MCKP_UTILITY_DP = 2U,
    BASELINE_SDN_SAFEC_UNION = 8U,
    POLICY_CG_QC_CONGESTION_GUARDED = 11U,
};

enum class RuleCompressionMode : uint8_t {
    ALIGNED_WBIT_CIDR = 0U,
    UNALIGNED_DYADIC = 1U,
    EXACT_PER_LAYER_OF10 = 2U,
};

enum class AdminCodecPolicy : uint8_t {
    AUTO_EWMA_SWITCH = 0U,
    HARD_RS_256 = 1U,
    HARD_RQ = 2U,
};

struct FlowConfig {
    uint16_t flow_id = 1U;
    double block_window_sec = 0.200;
    uint16_t k_pkt = 35U;
    uint16_t g_src = 7U;
    uint16_t g_fec = 7U;
    uint32_t symbol_size_bits = 1504U;
    uint32_t hdr_src_bits = 32U;
    uint32_t hdr_fec_bits = 32U;
    uint16_t r_max = 64U;
    uint16_t r_static = 24U;
    double eps_blk = 1e-3;
    double gamma_quantile = 0.95;
    double kappa_fec = 1.0;
    double beta_fec = 2.0;
    double alpha0_beta = 1.0;
    double beta0_beta = 9.0;
    double priority_weight = 25.0;
    uint16_t l_max = 8U;
    LayerScheduleKind schedule_kind = LayerScheduleKind::LOG;
    std::vector<uint16_t> layer_sizes;  // Optional explicit override; empty -> MakeLayerSizes(...)
    uint32_t aligned_ipv4_base = 0U;    // 0 -> auto MakeAlignedIpv4Base(flow_id)
    uint16_t aligned_port_base = 49152U;
    bool sender_mode1_cooperative = false;
    uint16_t sender_mode1_headroom = 0U;
    bool enable_option_b_codec_id = false;
    AdminCodecPolicy admin_codec_policy = AdminCodecPolicy::AUTO_EWMA_SWITCH;
    uint16_t rs256_max_n = 255U;
    uint16_t vbr3_pack_factor = 1U;
};

struct ControllerParams {
    ControlPolicyMode policy_mode = ControlPolicyMode::POLICY_CG_QC_CONGESTION_GUARDED;
    RuleCompressionMode compression_mode = RuleCompressionMode::ALIGNED_WBIT_CIDR;
    uint8_t mask_width_bits = 32U;
    bool egress_rewrite = false;
    double epoch_sec = 1.0;
    double lookback_win_sec = 10.0;
    double stale_timeout_sec = 17.0;
    uint16_t k_min_floor = 0U;
    double kappa_conf = 0.5;
    double r_trim = 8.0;
    double rho_max_domain = 0.45;
    double delta_rho_quantum = 2e-4;
    double lambda_air = 0.20;
    double xi_hysteresis = 0.0;
    bool use_chernoff_fast = false;
    bool use_legacy_mean_sizing = false;
    bool use_v2_guarded_conformal = true;
    double hold_sec = 4.0;
    double decay_t90_sec = 8.0;
    double eta_up_scale = 1.0;
    bool use_self_scaling = true;
    double delta_l_cp_min = 0.015;
    double z_false_alarm = 3.5;
    double z_surplus = 2.0;
    double rho_uc_min_floor = 0.20;
    double mu_guard_margin = 0.08;
    double domain_airtime_cap_ratio = 0.80;
    bool use_wilks_order_stat = true;
    double delta_sub_conf = 0.05;
    double feedback_sample_prob = 1.0;
    bool use_burst_aware_ranking = true;
    bool use_harrell_davis = false;
    uint16_t downward_hyst_pkts = 2U;
    double min_early_epoch_gap_sec = 0.5;
    bool enable_silent_lease_pruning = true;
    double mc_phy_rate_mbps = 19.5;
};

struct UeRecord {
    uint32_t ue_id = 0U;
    uint16_t ap_id = 0U;
    uint16_t flow_id = 0U;
    uint16_t channel_id = 56U;
    double pre_fec_loss_hat = 0.0;
    double post_fec_fail_hat = 0.0;
    uint32_t obs_blocks = 0U;
    uint32_t failed_blocks = 0U;
    uint32_t obs_sys_pkts = 0U;
    uint32_t erased_sys_pkts = 0U;
    double block_erasure_var_hat = 0.0;
    double min_symbol_surplus = 0.0;
    double last_report_sec = -1.0;  // < 0 means always fresh unless explicit timestamp set
    uint8_t active_codec_id = 0U;   // 0 = RS_256, 1 = RaptorQ
};

struct DomainAirtime {
    uint16_t channel_id = 56U;
    double rho_int = 0.0;
    double rho_fb = 0.0;
};

struct ApSubscription {
    uint16_t flow_id = 1U;
    uint16_t ap_id = 1U;
    uint16_t channel_id = 56U;
    bool subscribed = true;
};

struct ConformalV2State {
    double delta_r = 0.0;
    double l_peak = 0.0;
    uint32_t z_clean = 0U;
    bool has_k_prev = false;
    uint16_t k_prev = 0U;
};

struct PrefixRuleSpec {
    uint32_t val = 0U;
    uint32_t mask = 0U;
    uint8_t prefix_len = 0U;
};

struct PairDecision {
    uint16_t flow_id = 0U;
    uint16_t ap_id = 0U;
    uint16_t channel_id = 0U;
    uint16_t k_qc = 0U;
    uint16_t k_cg = 0U;
    uint16_t selected_layer = 0U;
    uint16_t r_target = 0U;
    uint16_t r_prov = 0U;
    bool aw_freeze = false;
    double l_q = 0.0;
    double e_bar_gamma = 0.0;
    double delta_r = 0.0;
    double rho_pair = 0.0;
};

struct FlowTxCapDecision {
    uint16_t flow_id = 0U;
    uint16_t max_ap_layer = 0U;
    uint16_t tx_cap_layers = 0U;
    uint16_t tx_headroom = 0U;
    uint16_t r_tx_pkts = 0U;
    bool source_gated = false;
};

struct DomainSummary {
    uint16_t channel_id = 56U;
    double rho_int = 0.0;
    double rho_admin = 0.0;
    double rho_fb = 0.0;
    double rho_avail = 0.0;
    double rho_bar_mc = 0.0;
    double rho_mc_qc = 0.0;
    double rho_mc_cg = 0.0;
    bool congested = false;
};

struct EpochResult {
    std::vector<PairDecision> pair_decisions;
    std::vector<FlowTxCapDecision> flow_caps;
    std::vector<DomainSummary> domain_summaries;
};

inline uint32_t MakeAlignedIpv4Base(uint16_t flow_id) noexcept {
    return (10U << 24U) | (254U << 16U) | ((static_cast<uint32_t>(flow_id) & 0xFFU) << 8U);
}

// Layer partition schedules (exact 1-to-1 port of NS-3 fec-common-types.h)
std::vector<uint16_t> MakeLayerSizes(uint16_t r_max, uint16_t l_max, LayerScheduleKind kind);
std::vector<uint16_t> BuildCumulativeLayerCaps(uint16_t r_max, uint16_t l_max, LayerScheduleKind kind);
std::vector<uint16_t> BuildCumulativeLayerCaps(const FlowConfig& flow);
uint16_t MapRepairPacketIndexToLayer1Based(uint16_t pkt_idx,
                                            uint16_t r_max_pkts,
                                            uint16_t l_max,
                                            LayerScheduleKind kind);
uint16_t RepairCountToLayer(uint16_t r_req,
                            const std::vector<uint16_t>& c_vec,
                            uint16_t k_min);

// Finite-block AL-FEC sizing & Proposition 1 bounds
double FecFailKernel(int32_t delta_sym, double kappa_fec, double beta_fec);
uint32_t ComputeDelta0Threshold(double eps_blk,
                                double kappa_fec = 1.0,
                                double beta_fec = 2.0,
                                double theta = 0.01);
double ComputeFecBlockFailSym(uint16_t r,
                              double l,
                              uint16_t k_pkt,
                              uint16_t g,
                              double kappa_fec,
                              double beta_fec);
double ComputeFecBlockFailAsym(uint16_t r,
                               double l_src,
                               double l_fec,
                               const FlowConfig& flow);
double ComputeBetaBinomialFail(uint16_t r,
                               uint32_t e_obs,
                               uint32_t n_obs,
                               const FlowConfig& flow);
uint16_t ComputeMinRepairExact(double l_src, double l_fec, const FlowConfig& flow);
uint16_t ComputeChernoffUpperBound(double l, const FlowConfig& flow, double theta = 0.01);
uint16_t ComputeLegacyMeanRate(double l, const FlowConfig& flow, uint16_t delta_sym_extra = 2U);

// Q1 quantile & burst-aware estimators + MCKP DP + 802.11 PPDU duration
size_t ComputeWilksConformalOrderIndex(size_t n_rep,
                                       double gamma,
                                       double pi_fb,
                                       double delta_sub = 0.05);
uint16_t ComputeBurstAwareDemand(const UeRecord& rec, const FlowConfig& flow);
double ComputeHarrellDavisQuantile(const std::vector<double>& vals, double gamma);
double ComputeHtMcs2FrameDurationSec(uint32_t udp_payload_bytes,
                                     double mc_phy_rate_mbps = 19.5);
std::vector<uint16_t> SolveMckpExactDp(const std::vector<std::vector<double>>& utility_curves,
                                       const std::vector<std::vector<uint32_t>>& cost_quanta,
                                       uint32_t budget_max,
                                       const std::vector<uint16_t>& k_min_vec);

// Proposition 4 / Algorithm 1 OpenFlow 1.3 prefix compilers
std::vector<PrefixRuleSpec> CompileAlignedCidrPrefixes(uint32_t aligned_base_ipv4,
                                                       uint16_t kappa,
                                                       uint16_t l_max,
                                                       uint8_t width_bits = 32U);
std::vector<PrefixRuleSpec> CompileUnalignedDyadicCover(uint32_t a_val,
                                                        uint32_t b_val,
                                                        uint8_t width_bits = 32U);
std::vector<PrefixRuleSpec> CompileExactPerLayer(uint32_t aligned_base_ipv4,
                                                 uint16_t kappa,
                                                 uint8_t width_bits = 32U);

class V3ControlCoreEngine {
public:
    V3ControlCoreEngine() = default;
    V3ControlCoreEngine(const ControllerParams& params, const std::vector<FlowConfig>& flows);

    void Configure(const ControllerParams& params, const std::vector<FlowConfig>& flows);
    void SetSubscriptions(const std::vector<ApSubscription>& subs);
    void UpsertSubscription(uint16_t flow_id, uint16_t ap_id, uint16_t channel_id, bool subscribed);
    void Reset();

    EpochResult StepEpoch(double now_sec,
                          const std::vector<UeRecord>& records,
                          const std::vector<DomainAirtime>& domains,
                          bool nonsdn_n2plus_mode);

    uint16_t GetSelectedLayer(uint16_t flow_id, uint16_t ap_id) const;
    double GetConformalOffset(uint16_t flow_id, uint16_t ap_id) const;
    ConformalV2State GetV2State(uint16_t flow_id, uint16_t ap_id) const;

    const ControllerParams& params() const noexcept { return params_; }
    const std::map<uint16_t, FlowConfig>& flows() const noexcept { return flows_; }

private:
    uint16_t ComputeColdStartLayer(const FlowConfig& flow) const;
    void EvaluatePairDemandAndSubcohort(const FlowConfig& fl,
                                        std::vector<UeRecord>& recs,
                                        double delta_r_cur,
                                        const ConformalV2State* state_ptr,
                                        uint16_t& k_qc_out,
                                        uint16_t& r_target_out,
                                        double& l_q_out,
                                        double& e_bar_gamma_out,
                                        double& min_symbol_surplus_out,
                                        bool& has_symbol_surplus_out,
                                        std::vector<UeRecord>& prot_cohort_out) const;
    void UpdateConformalV2State(const FlowConfig& fl,
                                uint16_t k_sel,
                                double l_q,
                                double e_bar_gamma,
                                double min_symbol_surplus,
                                bool has_symbol_surplus,
                                bool aw_freeze,
                                ConformalV2State& state) const;

    ControllerParams params_{};
    std::map<uint16_t, FlowConfig> flows_;
    std::set<std::pair<uint16_t, uint16_t>> subscriptions_;
    std::map<uint16_t, uint16_t> ap_channels_;
    std::map<uint16_t, std::pair<double, double>> domain_airtime_;
    std::map<std::pair<uint16_t, uint16_t>, uint16_t> active_layers_;
    std::map<std::pair<uint16_t, uint16_t>, double> delta_r_;
    std::map<std::pair<uint16_t, uint16_t>, ConformalV2State> v2_states_;
};

}  // namespace v3ctrl
}  // namespace sdn_testbed

// ============================================================================
// Pure C ABI for ctypes / shared-library bridge (libsdn_v3_control_core.so)
// ============================================================================
extern "C" {

typedef struct v3_ctrl_engine v3_ctrl_engine_t;

typedef struct {
    double block_window_sec;
    double eps_blk;
    double gamma_quantile;
    double kappa_fec;
    double beta_fec;
    double alpha0_beta;
    double beta0_beta;
    double priority_weight;
    uint32_t symbol_size_bits;
    uint32_t hdr_src_bits;
    uint32_t hdr_fec_bits;
    uint32_t aligned_ipv4_base;
    uint16_t flow_id;
    uint16_t k_pkt;
    uint16_t g_src;
    uint16_t g_fec;
    uint16_t r_max;
    uint16_t r_static;
    uint16_t l_max;
    uint16_t aligned_port_base;
    uint16_t sender_mode1_headroom;
    uint16_t rs256_max_n;
    uint16_t vbr3_pack_factor;
    uint8_t schedule_kind;
    uint8_t sender_mode1_cooperative;
    uint8_t enable_option_b_codec_id;
    uint8_t admin_codec_policy;
} v3_ctrl_flow_config_t;

typedef struct {
    double epoch_sec;
    double lookback_win_sec;
    double stale_timeout_sec;
    double kappa_conf;
    double r_trim;
    double rho_max_domain;
    double delta_rho_quantum;
    double lambda_air;
    double xi_hysteresis;
    double hold_sec;
    double decay_t90_sec;
    double eta_up_scale;
    double delta_l_cp_min;
    double z_false_alarm;
    double z_surplus;
    double rho_uc_min_floor;
    double mu_guard_margin;
    double domain_airtime_cap_ratio;
    double delta_sub_conf;
    double feedback_sample_prob;
    double min_early_epoch_gap_sec;
    double mc_phy_rate_mbps;
    uint16_t k_min_floor;
    uint16_t downward_hyst_pkts;
    uint8_t policy_mode;
    uint8_t compression_mode;
    uint8_t mask_width_bits;
    uint8_t egress_rewrite;
    uint8_t use_chernoff_fast;
    uint8_t use_legacy_mean_sizing;
    uint8_t use_v2_guarded_conformal;
    uint8_t use_self_scaling;
    uint8_t use_wilks_order_stat;
    uint8_t use_burst_aware_ranking;
    uint8_t use_harrell_davis;
    uint8_t enable_silent_lease_pruning;
} v3_ctrl_params_t;

typedef struct {
    double pre_fec_loss_hat;
    double post_fec_fail_hat;
    double block_erasure_var_hat;
    double min_symbol_surplus;
    double last_report_sec;
    uint32_t ue_id;
    uint32_t obs_blocks;
    uint32_t failed_blocks;
    uint32_t obs_sys_pkts;
    uint32_t erased_sys_pkts;
    uint16_t ap_id;
    uint16_t flow_id;
    uint16_t channel_id;
    uint8_t active_codec_id;
    uint8_t reserved0;
} v3_ctrl_ue_record_t;

typedef struct {
    double rho_int;
    double rho_fb;
    uint16_t channel_id;
    uint16_t reserved[3];
} v3_ctrl_domain_airtime_t;

typedef struct {
    uint16_t flow_id;
    uint16_t ap_id;
    uint16_t channel_id;
    uint8_t subscribed;
    uint8_t reserved0;
} v3_ctrl_subscription_t;

typedef struct {
    double l_q;
    double e_bar_gamma;
    double delta_r;
    double rho_pair;
    uint16_t flow_id;
    uint16_t ap_id;
    uint16_t channel_id;
    uint16_t k_qc;
    uint16_t k_cg;
    uint16_t selected_layer;
    uint16_t r_target;
    uint16_t r_prov;
    uint8_t aw_freeze;
    uint8_t reserved[7];
} v3_ctrl_pair_decision_t;

typedef struct {
    uint16_t flow_id;
    uint16_t max_ap_layer;
    uint16_t tx_cap_layers;
    uint16_t tx_headroom;
    uint16_t r_tx_pkts;
    uint8_t source_gated;
    uint8_t reserved0;
} v3_ctrl_flow_cap_t;

typedef struct {
    uint32_t val;
    uint32_t mask;
    uint8_t prefix_len;
    uint8_t reserved[3];
} v3_ctrl_prefix_spec_t;

V3_CTRL_API void v3_ctrl_default_params(v3_ctrl_params_t* out_params);
V3_CTRL_API void v3_ctrl_default_flow_config(v3_ctrl_flow_config_t* out_flow);

V3_CTRL_API v3_ctrl_engine_t* v3_ctrl_create(const v3_ctrl_params_t* params,
                                             const v3_ctrl_flow_config_t* flows,
                                             size_t num_flows);
V3_CTRL_API void v3_ctrl_destroy(v3_ctrl_engine_t* engine);
V3_CTRL_API int32_t v3_ctrl_configure(v3_ctrl_engine_t* engine,
                                      const v3_ctrl_params_t* params,
                                      const v3_ctrl_flow_config_t* flows,
                                      size_t num_flows);
V3_CTRL_API int32_t v3_ctrl_set_subscriptions(v3_ctrl_engine_t* engine,
                                              const v3_ctrl_subscription_t* subs,
                                              size_t num_subs);
V3_CTRL_API int32_t v3_ctrl_step_epoch(v3_ctrl_engine_t* engine,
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
                                       size_t* out_num_caps);

V3_CTRL_API int32_t v3_ctrl_make_layer_sizes(uint16_t r_max,
                                             uint16_t l_max,
                                             uint8_t schedule_kind,
                                             uint16_t* out_sizes,
                                             size_t max_sizes,
                                             size_t* out_num_sizes);
V3_CTRL_API int32_t v3_ctrl_build_cumulative_caps(uint16_t r_max,
                                                  uint16_t l_max,
                                                  uint8_t schedule_kind,
                                                  uint16_t* out_caps,
                                                  size_t max_caps,
                                                  size_t* out_num_caps);
V3_CTRL_API uint16_t v3_ctrl_map_pkt_to_layer(uint16_t pkt_idx,
                                              uint16_t r_max_pkts,
                                              uint16_t l_max,
                                              uint8_t schedule_kind);

V3_CTRL_API int32_t v3_ctrl_compile_cidr(uint32_t aligned_base_ipv4,
                                         uint16_t kappa,
                                         uint16_t l_max,
                                         uint8_t width_bits,
                                         v3_ctrl_prefix_spec_t* out_specs,
                                         size_t max_specs,
                                         size_t* out_num_specs);
V3_CTRL_API int32_t v3_ctrl_compile_unaligned_dyadic(uint32_t a_val,
                                                     uint32_t b_val,
                                                     uint8_t width_bits,
                                                     v3_ctrl_prefix_spec_t* out_specs,
                                                     size_t max_specs,
                                                     size_t* out_num_specs);
V3_CTRL_API int32_t v3_ctrl_compile_exact_per_layer(uint32_t aligned_base_ipv4,
                                                    uint16_t kappa,
                                                    uint8_t width_bits,
                                                    v3_ctrl_prefix_spec_t* out_specs,
                                                    size_t max_specs,
                                                    size_t* out_num_specs);

V3_CTRL_API double v3_ctrl_fec_block_fail_sym(uint16_t r,
                                              double l,
                                              uint16_t k_pkt,
                                              uint16_t g,
                                              double kappa_fec,
                                              double beta_fec);
V3_CTRL_API double v3_ctrl_beta_binomial_fail(uint16_t r,
                                              uint32_t e_obs,
                                              uint32_t n_obs,
                                              const v3_ctrl_flow_config_t* flow);
V3_CTRL_API uint16_t v3_ctrl_min_repair_exact(double l_src,
                                              double l_fec,
                                              const v3_ctrl_flow_config_t* flow);
V3_CTRL_API uint16_t v3_ctrl_chernoff_upper_bound(double l,
                                                  const v3_ctrl_flow_config_t* flow,
                                                  double theta);
V3_CTRL_API size_t v3_ctrl_wilks_order_index(size_t n_rep,
                                             double gamma,
                                             double pi_fb,
                                             double delta_sub);
V3_CTRL_API uint16_t v3_ctrl_burst_aware_demand(const v3_ctrl_ue_record_t* rec,
                                                const v3_ctrl_flow_config_t* flow);
V3_CTRL_API double v3_ctrl_harrell_davis_quantile(const double* vals,
                                                  size_t n_vals,
                                                  double gamma);
V3_CTRL_API double v3_ctrl_ht_mcs_frame_duration_sec(uint32_t udp_payload_bytes,
                                                     double mc_phy_rate_mbps);
V3_CTRL_API int32_t v3_ctrl_solve_mckp_dp(const double* utility_flat,
                                          const uint32_t* cost_flat,
                                          const uint16_t* row_lengths,
                                          size_t num_rows,
                                          uint32_t budget_max,
                                          const uint16_t* k_min_vec,
                                          uint16_t* out_k_opt);

}  // extern "C"

#endif  // SDN_TESTBED_V3_CONTROL_CORE_HPP
