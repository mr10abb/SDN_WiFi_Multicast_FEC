"""ctypes bridge to compiled C++17 libsdn_v3_control_core.so."""

from __future__ import annotations

import ctypes
from dataclasses import dataclass, field
from enum import IntEnum
import ipaddress
import os
from pathlib import Path
from typing import Optional, Sequence


class LayerScheduleKind(IntEnum):
    LOG = 0
    UNIT = 1
    UNIFORM = 2
    POW2 = 3


class ControlPolicyMode(IntEnum):
    POLICY_A_QUANTILE_CONFORMAL = 0
    POLICY_A_OPEN_LOOP_ECDF = 1
    POLICY_B_MCKP_UTILITY_DP = 2
    BASELINE_SDN_SAFEC_UNION = 8
    POLICY_CG_QC_CONGESTION_GUARDED = 11


class RuleCompressionMode(IntEnum):
    ALIGNED_WBIT_CIDR = 0
    UNALIGNED_DYADIC = 1
    EXACT_PER_LAYER_OF10 = 2


class AdminCodecPolicy(IntEnum):
    AUTO_EWMA_SWITCH = 0
    HARD_RS_256 = 1
    HARD_RQ = 2


def parse_layer_schedule_kind(name: str) -> LayerScheduleKind:
    norm = str(name).strip().lower()
    if norm in ("log", "geometric", "compact"):
        return LayerScheduleKind.LOG
    if norm == "unit":
        return LayerScheduleKind.UNIT
    if norm in ("uniform", "equal"):
        return LayerScheduleKind.UNIFORM
    if norm == "pow2":
        return LayerScheduleKind.POW2
    raise ValueError(f"Unknown layer schedule: {name}")


def parse_rule_compression_mode(name: str) -> RuleCompressionMode:
    norm = str(name).strip().lower()
    if norm in ("aligned_cidr", "aligned_wbit_cidr", "cidr"):
        return RuleCompressionMode.ALIGNED_WBIT_CIDR
    if norm in ("unaligned_dyadic", "dyadic"):
        return RuleCompressionMode.UNALIGNED_DYADIC
    if norm in ("exact_of10", "exact_per_layer", "exact_per_layer_of10"):
        return RuleCompressionMode.EXACT_PER_LAYER_OF10
    raise ValueError(f"Unknown compression mode: {name}")


def parse_admin_codec_policy(name: str) -> AdminCodecPolicy:
    norm = str(name).strip().lower()
    if norm == "auto":
        return AdminCodecPolicy.AUTO_EWMA_SWITCH
    if norm in ("rs256", "hard_rs_256"):
        return AdminCodecPolicy.HARD_RS_256
    if norm in ("raptorq", "hard_rq"):
        return AdminCodecPolicy.HARD_RQ
    raise ValueError(f"Unknown codec policy: {name}")


def ipv4_to_int(ip_str: str) -> int:
    return int(ipaddress.IPv4Address(ip_str))


def int_to_ipv4(val: int) -> str:
    return str(ipaddress.IPv4Address(int(val) & 0xFFFFFFFF))


def make_aligned_ipv4_base(flow_id: int) -> int:
    return (10 << 24) | (254 << 16) | ((int(flow_id) & 0xFF) << 8)


# ============================================================================
# C ABI ctypes structures (must match v3_control_core.hpp byte-for-byte)
# ============================================================================
class _CFlowConfig(ctypes.Structure):
    _fields_ = [
        ("block_window_sec", ctypes.c_double),
        ("eps_blk", ctypes.c_double),
        ("gamma_quantile", ctypes.c_double),
        ("kappa_fec", ctypes.c_double),
        ("beta_fec", ctypes.c_double),
        ("alpha0_beta", ctypes.c_double),
        ("beta0_beta", ctypes.c_double),
        ("priority_weight", ctypes.c_double),
        ("symbol_size_bits", ctypes.c_uint32),
        ("hdr_src_bits", ctypes.c_uint32),
        ("hdr_fec_bits", ctypes.c_uint32),
        ("aligned_ipv4_base", ctypes.c_uint32),
        ("flow_id", ctypes.c_uint16),
        ("k_pkt", ctypes.c_uint16),
        ("g_src", ctypes.c_uint16),
        ("g_fec", ctypes.c_uint16),
        ("r_max", ctypes.c_uint16),
        ("r_static", ctypes.c_uint16),
        ("l_max", ctypes.c_uint16),
        ("aligned_port_base", ctypes.c_uint16),
        ("sender_mode1_headroom", ctypes.c_uint16),
        ("rs256_max_n", ctypes.c_uint16),
        ("vbr3_pack_factor", ctypes.c_uint16),
        ("schedule_kind", ctypes.c_uint8),
        ("sender_mode1_cooperative", ctypes.c_uint8),
        ("enable_option_b_codec_id", ctypes.c_uint8),
        ("admin_codec_policy", ctypes.c_uint8),
    ]


class _CParams(ctypes.Structure):
    _fields_ = [
        ("epoch_sec", ctypes.c_double),
        ("lookback_win_sec", ctypes.c_double),
        ("stale_timeout_sec", ctypes.c_double),
        ("kappa_conf", ctypes.c_double),
        ("r_trim", ctypes.c_double),
        ("rho_max_domain", ctypes.c_double),
        ("delta_rho_quantum", ctypes.c_double),
        ("lambda_air", ctypes.c_double),
        ("xi_hysteresis", ctypes.c_double),
        ("hold_sec", ctypes.c_double),
        ("decay_t90_sec", ctypes.c_double),
        ("eta_up_scale", ctypes.c_double),
        ("delta_l_cp_min", ctypes.c_double),
        ("z_false_alarm", ctypes.c_double),
        ("z_surplus", ctypes.c_double),
        ("rho_uc_min_floor", ctypes.c_double),
        ("mu_guard_margin", ctypes.c_double),
        ("domain_airtime_cap_ratio", ctypes.c_double),
        ("delta_sub_conf", ctypes.c_double),
        ("feedback_sample_prob", ctypes.c_double),
        ("min_early_epoch_gap_sec", ctypes.c_double),
        ("mc_phy_rate_mbps", ctypes.c_double),
        ("k_min_floor", ctypes.c_uint16),
        ("downward_hyst_pkts", ctypes.c_uint16),
        ("policy_mode", ctypes.c_uint8),
        ("compression_mode", ctypes.c_uint8),
        ("mask_width_bits", ctypes.c_uint8),
        ("egress_rewrite", ctypes.c_uint8),
        ("use_chernoff_fast", ctypes.c_uint8),
        ("use_legacy_mean_sizing", ctypes.c_uint8),
        ("use_v2_guarded_conformal", ctypes.c_uint8),
        ("use_self_scaling", ctypes.c_uint8),
        ("use_wilks_order_stat", ctypes.c_uint8),
        ("use_burst_aware_ranking", ctypes.c_uint8),
        ("use_harrell_davis", ctypes.c_uint8),
        ("enable_silent_lease_pruning", ctypes.c_uint8),
    ]


class _CUeRecord(ctypes.Structure):
    _fields_ = [
        ("pre_fec_loss_hat", ctypes.c_double),
        ("post_fec_fail_hat", ctypes.c_double),
        ("block_erasure_var_hat", ctypes.c_double),
        ("min_symbol_surplus", ctypes.c_double),
        ("last_report_sec", ctypes.c_double),
        ("ue_id", ctypes.c_uint32),
        ("obs_blocks", ctypes.c_uint32),
        ("failed_blocks", ctypes.c_uint32),
        ("obs_sys_pkts", ctypes.c_uint32),
        ("erased_sys_pkts", ctypes.c_uint32),
        ("ap_id", ctypes.c_uint16),
        ("flow_id", ctypes.c_uint16),
        ("channel_id", ctypes.c_uint16),
        ("active_codec_id", ctypes.c_uint8),
        ("reserved0", ctypes.c_uint8),
    ]


class _CDomainAirtime(ctypes.Structure):
    _fields_ = [
        ("rho_int", ctypes.c_double),
        ("rho_fb", ctypes.c_double),
        ("channel_id", ctypes.c_uint16),
        ("reserved", ctypes.c_uint16 * 3),
    ]


class _CSubscription(ctypes.Structure):
    _fields_ = [
        ("flow_id", ctypes.c_uint16),
        ("ap_id", ctypes.c_uint16),
        ("channel_id", ctypes.c_uint16),
        ("subscribed", ctypes.c_uint8),
        ("reserved0", ctypes.c_uint8),
    ]


class _CPairDecision(ctypes.Structure):
    _fields_ = [
        ("l_q", ctypes.c_double),
        ("e_bar_gamma", ctypes.c_double),
        ("delta_r", ctypes.c_double),
        ("rho_pair", ctypes.c_double),
        ("flow_id", ctypes.c_uint16),
        ("ap_id", ctypes.c_uint16),
        ("channel_id", ctypes.c_uint16),
        ("k_qc", ctypes.c_uint16),
        ("k_cg", ctypes.c_uint16),
        ("selected_layer", ctypes.c_uint16),
        ("r_target", ctypes.c_uint16),
        ("r_prov", ctypes.c_uint16),
        ("aw_freeze", ctypes.c_uint8),
        ("reserved", ctypes.c_uint8 * 7),
    ]


class _CFlowCap(ctypes.Structure):
    _fields_ = [
        ("flow_id", ctypes.c_uint16),
        ("max_ap_layer", ctypes.c_uint16),
        ("tx_cap_layers", ctypes.c_uint16),
        ("tx_headroom", ctypes.c_uint16),
        ("r_tx_pkts", ctypes.c_uint16),
        ("source_gated", ctypes.c_uint8),
        ("reserved0", ctypes.c_uint8),
    ]


class _CPrefixSpec(ctypes.Structure):
    _fields_ = [
        ("val", ctypes.c_uint32),
        ("mask", ctypes.c_uint32),
        ("prefix_len", ctypes.c_uint8),
        ("reserved", ctypes.c_uint8 * 3),
    ]


# ============================================================================
# Pythonic Dataclasses
# ============================================================================
@dataclass
class FlowConfig:
    flow_id: int = 1
    block_window_sec: float = 0.200
    k_pkt: int = 35
    g_src: int = 7
    g_fec: int = 7
    symbol_size_bits: int = 1504
    hdr_src_bits: int = 32
    hdr_fec_bits: int = 32
    r_max: int = 64
    r_static: int = 24
    eps_blk: float = 1e-3
    gamma_quantile: float = 0.95
    kappa_fec: float = 1.0
    beta_fec: float = 2.0
    alpha0_beta: float = 1.0
    beta0_beta: float = 9.0
    priority_weight: float = 25.0
    l_max: int = 8
    schedule_kind: LayerScheduleKind = LayerScheduleKind.LOG
    aligned_ipv4_base: int = 0
    aligned_port_base: int = 49152
    sender_mode1_cooperative: bool = False
    sender_mode1_headroom: int = 0
    enable_option_b_codec_id: bool = False
    admin_codec_policy: AdminCodecPolicy = AdminCodecPolicy.AUTO_EWMA_SWITCH
    rs256_max_n: int = 255
    vbr3_pack_factor: int = 1

    def to_c(self) -> _CFlowConfig:
        return _CFlowConfig(
            block_window_sec=float(self.block_window_sec),
            eps_blk=float(self.eps_blk),
            gamma_quantile=float(self.gamma_quantile),
            kappa_fec=float(self.kappa_fec),
            beta_fec=float(self.beta_fec),
            alpha0_beta=float(self.alpha0_beta),
            beta0_beta=float(self.beta0_beta),
            priority_weight=float(self.priority_weight),
            symbol_size_bits=int(self.symbol_size_bits),
            hdr_src_bits=int(self.hdr_src_bits),
            hdr_fec_bits=int(self.hdr_fec_bits),
            aligned_ipv4_base=int(self.aligned_ipv4_base),
            flow_id=int(self.flow_id),
            k_pkt=int(self.k_pkt),
            g_src=int(self.g_src),
            g_fec=int(self.g_fec),
            r_max=int(self.r_max),
            r_static=int(self.r_static),
            l_max=int(self.l_max),
            aligned_port_base=int(self.aligned_port_base),
            sender_mode1_headroom=int(self.sender_mode1_headroom),
            rs256_max_n=int(self.rs256_max_n),
            vbr3_pack_factor=int(self.vbr3_pack_factor),
            schedule_kind=int(self.schedule_kind),
            sender_mode1_cooperative=1 if self.sender_mode1_cooperative else 0,
            enable_option_b_codec_id=1 if self.enable_option_b_codec_id else 0,
            admin_codec_policy=int(self.admin_codec_policy),
        )


@dataclass
class ControllerParams:
    policy_mode: ControlPolicyMode = ControlPolicyMode.POLICY_CG_QC_CONGESTION_GUARDED
    compression_mode: RuleCompressionMode = RuleCompressionMode.ALIGNED_WBIT_CIDR
    mask_width_bits: int = 32
    egress_rewrite: bool = False
    epoch_sec: float = 1.0
    lookback_win_sec: float = 10.0
    stale_timeout_sec: float = 17.0
    k_min_floor: int = 0
    kappa_conf: float = 0.5
    r_trim: float = 8.0
    rho_max_domain: float = 0.45
    delta_rho_quantum: float = 2e-4
    lambda_air: float = 0.20
    xi_hysteresis: float = 0.0
    use_chernoff_fast: bool = False
    use_legacy_mean_sizing: bool = False
    use_v2_guarded_conformal: bool = True
    hold_sec: float = 4.0
    decay_t90_sec: float = 8.0
    eta_up_scale: float = 1.0
    use_self_scaling: bool = True
    delta_l_cp_min: float = 0.015
    z_false_alarm: float = 3.5
    z_surplus: float = 2.0
    rho_uc_min_floor: float = 0.20
    mu_guard_margin: float = 0.08
    domain_airtime_cap_ratio: float = 0.80
    use_wilks_order_stat: bool = True
    delta_sub_conf: float = 0.05
    feedback_sample_prob: float = 1.0
    use_burst_aware_ranking: bool = True
    use_harrell_davis: bool = False
    downward_hyst_pkts: int = 2
    min_early_epoch_gap_sec: float = 0.5
    enable_silent_lease_pruning: bool = True
    mc_phy_rate_mbps: float = 19.5

    def to_c(self) -> _CParams:
        return _CParams(
            epoch_sec=float(self.epoch_sec),
            lookback_win_sec=float(self.lookback_win_sec),
            stale_timeout_sec=float(self.stale_timeout_sec),
            kappa_conf=float(self.kappa_conf),
            r_trim=float(self.r_trim),
            rho_max_domain=float(self.rho_max_domain),
            delta_rho_quantum=float(self.delta_rho_quantum),
            lambda_air=float(self.lambda_air),
            xi_hysteresis=float(self.xi_hysteresis),
            hold_sec=float(self.hold_sec),
            decay_t90_sec=float(self.decay_t90_sec),
            eta_up_scale=float(self.eta_up_scale),
            delta_l_cp_min=float(self.delta_l_cp_min),
            z_false_alarm=float(self.z_false_alarm),
            z_surplus=float(self.z_surplus),
            rho_uc_min_floor=float(self.rho_uc_min_floor),
            mu_guard_margin=float(self.mu_guard_margin),
            domain_airtime_cap_ratio=float(self.domain_airtime_cap_ratio),
            delta_sub_conf=float(self.delta_sub_conf),
            feedback_sample_prob=float(self.feedback_sample_prob),
            min_early_epoch_gap_sec=float(self.min_early_epoch_gap_sec),
            mc_phy_rate_mbps=float(self.mc_phy_rate_mbps),
            k_min_floor=int(self.k_min_floor),
            downward_hyst_pkts=int(self.downward_hyst_pkts),
            policy_mode=int(self.policy_mode),
            compression_mode=int(self.compression_mode),
            mask_width_bits=int(self.mask_width_bits),
            egress_rewrite=1 if self.egress_rewrite else 0,
            use_chernoff_fast=1 if self.use_chernoff_fast else 0,
            use_legacy_mean_sizing=1 if self.use_legacy_mean_sizing else 0,
            use_v2_guarded_conformal=1 if self.use_v2_guarded_conformal else 0,
            use_self_scaling=1 if self.use_self_scaling else 0,
            use_wilks_order_stat=1 if self.use_wilks_order_stat else 0,
            use_burst_aware_ranking=1 if self.use_burst_aware_ranking else 0,
            use_harrell_davis=1 if self.use_harrell_davis else 0,
            enable_silent_lease_pruning=1 if self.enable_silent_lease_pruning else 0,
        )


@dataclass
class UeRecord:
    ue_id: int
    ap_id: int
    flow_id: int = 1
    channel_id: int = 56
    pre_fec_loss_hat: float = 0.0
    post_fec_fail_hat: float = 0.0
    obs_blocks: int = 0
    failed_blocks: int = 0
    obs_sys_pkts: int = 0
    erased_sys_pkts: int = 0
    block_erasure_var_hat: float = 0.0
    min_symbol_surplus: float = 0.0
    last_report_sec: float = -1.0
    active_codec_id: int = 0

    def to_c(self) -> _CUeRecord:
        return _CUeRecord(
            pre_fec_loss_hat=float(self.pre_fec_loss_hat),
            post_fec_fail_hat=float(self.post_fec_fail_hat),
            block_erasure_var_hat=float(self.block_erasure_var_hat),
            min_symbol_surplus=float(self.min_symbol_surplus),
            last_report_sec=float(self.last_report_sec),
            ue_id=int(self.ue_id),
            obs_blocks=int(self.obs_blocks),
            failed_blocks=int(self.failed_blocks),
            obs_sys_pkts=int(self.obs_sys_pkts),
            erased_sys_pkts=int(self.erased_sys_pkts),
            ap_id=int(self.ap_id),
            flow_id=int(self.flow_id),
            channel_id=int(self.channel_id),
            active_codec_id=int(self.active_codec_id),
            reserved0=0,
        )


@dataclass
class DomainAirtime:
    channel_id: int = 56
    rho_int: float = 0.0
    rho_fb: float = 0.0

    def to_c(self) -> _CDomainAirtime:
        return _CDomainAirtime(
            rho_int=float(self.rho_int),
            rho_fb=float(self.rho_fb),
            channel_id=int(self.channel_id),
        )


@dataclass
class ApSubscription:
    flow_id: int
    ap_id: int
    channel_id: int = 56
    subscribed: bool = True

    def to_c(self) -> _CSubscription:
        return _CSubscription(
            flow_id=int(self.flow_id),
            ap_id=int(self.ap_id),
            channel_id=int(self.channel_id),
            subscribed=1 if self.subscribed else 0,
            reserved0=0,
        )


@dataclass(frozen=True)
class PairDecision:
    flow_id: int
    ap_id: int
    channel_id: int
    k_qc: int
    k_cg: int
    selected_layer: int
    r_target: int
    r_prov: int
    aw_freeze: bool
    l_q: float
    e_bar_gamma: float
    delta_r: float
    rho_pair: float


@dataclass(frozen=True)
class FlowTxCapDecision:
    flow_id: int
    max_ap_layer: int
    tx_cap_layers: int
    tx_headroom: int
    r_tx_pkts: int
    source_gated: bool


@dataclass(frozen=True)
class PrefixRuleSpec:
    val: int
    mask: int
    prefix_len: int

    @property
    def val_ipv4(self) -> str:
        return int_to_ipv4(self.val)

    @property
    def mask_ipv4(self) -> str:
        return int_to_ipv4(self.mask)


# ============================================================================
# Shared library loader & bindings
# ============================================================================
_LIB_CACHE: dict[str, ctypes.CDLL] = {}


def find_v3_control_core_lib(lib_path: Optional[str | Path] = None) -> Path:
    candidates: list[Path] = []
    if lib_path is not None:
        candidates.append(Path(lib_path))
    env_path = os.environ.get("SDN_V3_CONTROL_CORE_LIB", "").strip()
    if env_path:
        candidates.append(Path(env_path))
    root = Path(__file__).resolve().parent.parent
    candidates.extend(
        [
            root / "build-x86_64" / "libsdn_v3_control_core.so",
            root / "build" / "libsdn_v3_control_core.so",
        ]
    )
    for cand in candidates:
        if cand.is_file():
            return cand
    raise FileNotFoundError(
        "Could not locate libsdn_v3_control_core.so; searched: "
        + ", ".join(str(c) for c in candidates)
    )


def _configure_lib(lib: ctypes.CDLL) -> ctypes.CDLL:
    lib.v3_ctrl_default_params.argtypes = [ctypes.POINTER(_CParams)]
    lib.v3_ctrl_default_params.restype = None

    lib.v3_ctrl_default_flow_config.argtypes = [ctypes.POINTER(_CFlowConfig)]
    lib.v3_ctrl_default_flow_config.restype = None

    lib.v3_ctrl_create.argtypes = [
        ctypes.POINTER(_CParams),
        ctypes.POINTER(_CFlowConfig),
        ctypes.c_size_t,
    ]
    lib.v3_ctrl_create.restype = ctypes.c_void_p

    lib.v3_ctrl_destroy.argtypes = [ctypes.c_void_p]
    lib.v3_ctrl_destroy.restype = None

    lib.v3_ctrl_configure.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(_CParams),
        ctypes.POINTER(_CFlowConfig),
        ctypes.c_size_t,
    ]
    lib.v3_ctrl_configure.restype = ctypes.c_int32

    lib.v3_ctrl_set_subscriptions.argtypes = [
        ctypes.c_void_p,
        ctypes.POINTER(_CSubscription),
        ctypes.c_size_t,
    ]
    lib.v3_ctrl_set_subscriptions.restype = ctypes.c_int32

    lib.v3_ctrl_step_epoch.argtypes = [
        ctypes.c_void_p,
        ctypes.c_double,
        ctypes.POINTER(_CUeRecord),
        ctypes.c_size_t,
        ctypes.POINTER(_CDomainAirtime),
        ctypes.c_size_t,
        ctypes.c_uint8,
        ctypes.POINTER(_CPairDecision),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
        ctypes.POINTER(_CFlowCap),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    lib.v3_ctrl_step_epoch.restype = ctypes.c_int32

    lib.v3_ctrl_make_layer_sizes.argtypes = [
        ctypes.c_uint16,
        ctypes.c_uint16,
        ctypes.c_uint8,
        ctypes.POINTER(ctypes.c_uint16),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    lib.v3_ctrl_make_layer_sizes.restype = ctypes.c_int32

    lib.v3_ctrl_build_cumulative_caps.argtypes = [
        ctypes.c_uint16,
        ctypes.c_uint16,
        ctypes.c_uint8,
        ctypes.POINTER(ctypes.c_uint16),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    lib.v3_ctrl_build_cumulative_caps.restype = ctypes.c_int32

    lib.v3_ctrl_map_pkt_to_layer.argtypes = [
        ctypes.c_uint16,
        ctypes.c_uint16,
        ctypes.c_uint16,
        ctypes.c_uint8,
    ]
    lib.v3_ctrl_map_pkt_to_layer.restype = ctypes.c_uint16

    lib.v3_ctrl_compile_cidr.argtypes = [
        ctypes.c_uint32,
        ctypes.c_uint16,
        ctypes.c_uint16,
        ctypes.c_uint8,
        ctypes.POINTER(_CPrefixSpec),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    lib.v3_ctrl_compile_cidr.restype = ctypes.c_int32

    lib.v3_ctrl_compile_unaligned_dyadic.argtypes = [
        ctypes.c_uint32,
        ctypes.c_uint32,
        ctypes.c_uint8,
        ctypes.POINTER(_CPrefixSpec),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    lib.v3_ctrl_compile_unaligned_dyadic.restype = ctypes.c_int32

    lib.v3_ctrl_compile_exact_per_layer.argtypes = [
        ctypes.c_uint32,
        ctypes.c_uint16,
        ctypes.c_uint8,
        ctypes.POINTER(_CPrefixSpec),
        ctypes.c_size_t,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    lib.v3_ctrl_compile_exact_per_layer.restype = ctypes.c_int32

    lib.v3_ctrl_fec_block_fail_sym.argtypes = [
        ctypes.c_uint16,
        ctypes.c_double,
        ctypes.c_uint16,
        ctypes.c_uint16,
        ctypes.c_double,
        ctypes.c_double,
    ]
    lib.v3_ctrl_fec_block_fail_sym.restype = ctypes.c_double

    lib.v3_ctrl_beta_binomial_fail.argtypes = [
        ctypes.c_uint16,
        ctypes.c_uint32,
        ctypes.c_uint32,
        ctypes.POINTER(_CFlowConfig),
    ]
    lib.v3_ctrl_beta_binomial_fail.restype = ctypes.c_double

    lib.v3_ctrl_min_repair_exact.argtypes = [
        ctypes.c_double,
        ctypes.c_double,
        ctypes.POINTER(_CFlowConfig),
    ]
    lib.v3_ctrl_min_repair_exact.restype = ctypes.c_uint16

    lib.v3_ctrl_chernoff_upper_bound.argtypes = [
        ctypes.c_double,
        ctypes.POINTER(_CFlowConfig),
        ctypes.c_double,
    ]
    lib.v3_ctrl_chernoff_upper_bound.restype = ctypes.c_uint16

    lib.v3_ctrl_wilks_order_index.argtypes = [
        ctypes.c_size_t,
        ctypes.c_double,
        ctypes.c_double,
        ctypes.c_double,
    ]
    lib.v3_ctrl_wilks_order_index.restype = ctypes.c_size_t

    lib.v3_ctrl_burst_aware_demand.argtypes = [
        ctypes.POINTER(_CUeRecord),
        ctypes.POINTER(_CFlowConfig),
    ]
    lib.v3_ctrl_burst_aware_demand.restype = ctypes.c_uint16

    lib.v3_ctrl_harrell_davis_quantile.argtypes = [
        ctypes.POINTER(ctypes.c_double),
        ctypes.c_size_t,
        ctypes.c_double,
    ]
    lib.v3_ctrl_harrell_davis_quantile.restype = ctypes.c_double

    lib.v3_ctrl_ht_mcs_frame_duration_sec.argtypes = [
        ctypes.c_uint32,
        ctypes.c_double,
    ]
    lib.v3_ctrl_ht_mcs_frame_duration_sec.restype = ctypes.c_double

    lib.v3_ctrl_solve_mckp_dp.argtypes = [
        ctypes.POINTER(ctypes.c_double),
        ctypes.POINTER(ctypes.c_uint32),
        ctypes.POINTER(ctypes.c_uint16),
        ctypes.c_size_t,
        ctypes.c_uint32,
        ctypes.POINTER(ctypes.c_uint16),
        ctypes.POINTER(ctypes.c_uint16),
    ]
    lib.v3_ctrl_solve_mckp_dp.restype = ctypes.c_int32
    return lib


def get_v3_control_lib(lib_path: Optional[str | Path] = None) -> ctypes.CDLL:
    resolved = str(find_v3_control_core_lib(lib_path))
    lib = _LIB_CACHE.get(resolved)
    if lib is None:
        lib = _configure_lib(ctypes.CDLL(resolved))
        _LIB_CACHE[resolved] = lib
    return lib


# ============================================================================
# Standalone Function Wrappers
# ============================================================================
def make_layer_sizes(
    r_max: int,
    l_max: int = 8,
    kind: LayerScheduleKind = LayerScheduleKind.LOG,
    lib_path: Optional[str | Path] = None,
) -> list[int]:
    lib = get_v3_control_lib(lib_path)
    out_n = ctypes.c_size_t(0)
    cap = max(16, int(r_max) + 2, int(l_max) + 2)
    arr = (ctypes.c_uint16 * cap)()
    rc = lib.v3_ctrl_make_layer_sizes(
        int(r_max), int(l_max), int(kind), arr, cap, ctypes.byref(out_n)
    )
    if rc == -2:
        cap = int(out_n.value) + 2
        arr = (ctypes.c_uint16 * cap)()
        rc = lib.v3_ctrl_make_layer_sizes(
            int(r_max), int(l_max), int(kind), arr, cap, ctypes.byref(out_n)
        )
    if rc != 0:
        raise RuntimeError(f"v3_ctrl_make_layer_sizes failed: rc={rc}")
    return [int(arr[i]) for i in range(int(out_n.value))]


def build_cumulative_caps(
    r_max: int,
    l_max: int = 8,
    kind: LayerScheduleKind = LayerScheduleKind.LOG,
    lib_path: Optional[str | Path] = None,
) -> list[int]:
    lib = get_v3_control_lib(lib_path)
    out_n = ctypes.c_size_t(0)
    cap = max(16, int(r_max) + 4, int(l_max) + 4)
    arr = (ctypes.c_uint16 * cap)()
    rc = lib.v3_ctrl_build_cumulative_caps(
        int(r_max), int(l_max), int(kind), arr, cap, ctypes.byref(out_n)
    )
    if rc == -2:
        cap = int(out_n.value) + 2
        arr = (ctypes.c_uint16 * cap)()
        rc = lib.v3_ctrl_build_cumulative_caps(
            int(r_max), int(l_max), int(kind), arr, cap, ctypes.byref(out_n)
        )
    if rc != 0:
        raise RuntimeError(f"v3_ctrl_build_cumulative_caps failed: rc={rc}")
    return [int(arr[i]) for i in range(int(out_n.value))]


def map_pkt_to_layer(
    pkt_idx: int,
    r_max_pkts: int,
    l_max: int = 8,
    kind: LayerScheduleKind = LayerScheduleKind.LOG,
    lib_path: Optional[str | Path] = None,
) -> int:
    lib = get_v3_control_lib(lib_path)
    return int(
        lib.v3_ctrl_map_pkt_to_layer(
            int(pkt_idx), int(r_max_pkts), int(l_max), int(kind)
        )
    )


def compile_aligned_cidr_prefixes(
    aligned_base_ipv4: int,
    kappa: int,
    l_max: int,
    width_bits: int = 32,
    lib_path: Optional[str | Path] = None,
) -> list[PrefixRuleSpec]:
    if kappa <= 0:
        return []
    lib = get_v3_control_lib(lib_path)
    out_n = ctypes.c_size_t(0)
    cap = max(32, int(width_bits) + 2)
    arr = (_CPrefixSpec * cap)()
    rc = lib.v3_ctrl_compile_cidr(
        int(aligned_base_ipv4),
        int(kappa),
        int(l_max),
        int(width_bits),
        arr,
        cap,
        ctypes.byref(out_n),
    )
    if rc == -2:
        cap = int(out_n.value) + 2
        arr = (_CPrefixSpec * cap)()
        rc = lib.v3_ctrl_compile_cidr(
            int(aligned_base_ipv4),
            int(kappa),
            int(l_max),
            int(width_bits),
            arr,
            cap,
            ctypes.byref(out_n),
        )
    if rc != 0:
        raise ValueError(f"v3_ctrl_compile_cidr failed (rc={rc})")
    return [
        PrefixRuleSpec(
            val=int(arr[i].val), mask=int(arr[i].mask), prefix_len=int(arr[i].prefix_len)
        )
        for i in range(int(out_n.value))
    ]


def compile_unaligned_dyadic_cover(
    a_val: int,
    b_val: int,
    width_bits: int = 32,
    lib_path: Optional[str | Path] = None,
) -> list[PrefixRuleSpec]:
    if a_val > b_val:
        return []
    lib = get_v3_control_lib(lib_path)
    out_n = ctypes.c_size_t(0)
    cap = 64
    arr = (_CPrefixSpec * cap)()
    rc = lib.v3_ctrl_compile_unaligned_dyadic(
        int(a_val), int(b_val), int(width_bits), arr, cap, ctypes.byref(out_n)
    )
    if rc == -2:
        cap = int(out_n.value) + 2
        arr = (_CPrefixSpec * cap)()
        rc = lib.v3_ctrl_compile_unaligned_dyadic(
            int(a_val), int(b_val), int(width_bits), arr, cap, ctypes.byref(out_n)
        )
    if rc != 0:
        raise ValueError(f"v3_ctrl_compile_unaligned_dyadic failed (rc={rc})")
    return [
        PrefixRuleSpec(
            val=int(arr[i].val), mask=int(arr[i].mask), prefix_len=int(arr[i].prefix_len)
        )
        for i in range(int(out_n.value))
    ]


def compile_exact_per_layer(
    aligned_base_ipv4: int,
    kappa: int,
    width_bits: int = 32,
    lib_path: Optional[str | Path] = None,
) -> list[PrefixRuleSpec]:
    if kappa <= 0:
        return []
    lib = get_v3_control_lib(lib_path)
    out_n = ctypes.c_size_t(0)
    cap = max(16, int(kappa) + 2)
    arr = (_CPrefixSpec * cap)()
    rc = lib.v3_ctrl_compile_exact_per_layer(
        int(aligned_base_ipv4), int(kappa), int(width_bits), arr, cap, ctypes.byref(out_n)
    )
    if rc != 0:
        raise ValueError(f"v3_ctrl_compile_exact_per_layer failed (rc={rc})")
    return [
        PrefixRuleSpec(
            val=int(arr[i].val), mask=int(arr[i].mask), prefix_len=int(arr[i].prefix_len)
        )
        for i in range(int(out_n.value))
    ]


def fec_block_fail_sym(
    r: int,
    l: float,
    k_pkt: int,
    g: int,
    kappa_fec: float = 1.0,
    beta_fec: float = 2.0,
    lib_path: Optional[str | Path] = None,
) -> float:
    lib = get_v3_control_lib(lib_path)
    return float(
        lib.v3_ctrl_fec_block_fail_sym(
            int(r), float(l), int(k_pkt), int(g), float(kappa_fec), float(beta_fec)
        )
    )


def beta_binomial_fail(
    r: int,
    e_obs: int,
    n_obs: int,
    flow: Optional[FlowConfig] = None,
    lib_path: Optional[str | Path] = None,
) -> float:
    lib = get_v3_control_lib(lib_path)
    c_fl = (flow or FlowConfig()).to_c()
    return float(
        lib.v3_ctrl_beta_binomial_fail(int(r), int(e_obs), int(n_obs), ctypes.byref(c_fl))
    )


def min_repair_exact(
    l_src: float,
    l_fec: float,
    flow: Optional[FlowConfig] = None,
    lib_path: Optional[str | Path] = None,
) -> int:
    lib = get_v3_control_lib(lib_path)
    c_fl = (flow or FlowConfig()).to_c()
    return int(lib.v3_ctrl_min_repair_exact(float(l_src), float(l_fec), ctypes.byref(c_fl)))


def chernoff_upper_bound(
    l: float,
    flow: Optional[FlowConfig] = None,
    theta: float = 0.01,
    lib_path: Optional[str | Path] = None,
) -> int:
    lib = get_v3_control_lib(lib_path)
    c_fl = (flow or FlowConfig()).to_c()
    return int(lib.v3_ctrl_chernoff_upper_bound(float(l), ctypes.byref(c_fl), float(theta)))


def wilks_order_index(
    n_rep: int,
    gamma: float,
    pi_fb: float = 1.0,
    delta_sub: float = 0.05,
    lib_path: Optional[str | Path] = None,
) -> int:
    lib = get_v3_control_lib(lib_path)
    return int(
        lib.v3_ctrl_wilks_order_index(int(n_rep), float(gamma), float(pi_fb), float(delta_sub))
    )


def burst_aware_demand(
    rec: UeRecord,
    flow: Optional[FlowConfig] = None,
    lib_path: Optional[str | Path] = None,
) -> int:
    lib = get_v3_control_lib(lib_path)
    c_rec = rec.to_c()
    c_fl = (flow or FlowConfig()).to_c()
    return int(lib.v3_ctrl_burst_aware_demand(ctypes.byref(c_rec), ctypes.byref(c_fl)))


def harrell_davis_quantile(
    vals: Sequence[float],
    gamma: float,
    lib_path: Optional[str | Path] = None,
) -> float:
    if not vals:
        return 0.0
    lib = get_v3_control_lib(lib_path)
    arr = (ctypes.c_double * len(vals))(*[float(v) for v in vals])
    return float(lib.v3_ctrl_harrell_davis_quantile(arr, len(vals), float(gamma)))


def ht_mcs_frame_duration_sec(
    udp_payload_bytes: int,
    mc_phy_rate_mbps: float = 19.5,
    lib_path: Optional[str | Path] = None,
) -> float:
    lib = get_v3_control_lib(lib_path)
    return float(
        lib.v3_ctrl_ht_mcs_frame_duration_sec(
            int(udp_payload_bytes), float(mc_phy_rate_mbps)
        )
    )


def solve_mckp_dp(
    utility_curves: Sequence[Sequence[float]],
    cost_quanta: Sequence[Sequence[int]],
    budget_max: int,
    k_min_vec: Optional[Sequence[int]] = None,
    lib_path: Optional[str | Path] = None,
) -> list[int]:
    num_rows = len(utility_curves)
    if num_rows == 0:
        return []
    lib = get_v3_control_lib(lib_path)
    flat_u: list[float] = []
    flat_c: list[int] = []
    row_lens: list[int] = []
    for u_row, c_row in zip(utility_curves, cost_quanta):
        if len(u_row) != len(c_row):
            raise ValueError("utility_curves and cost_quanta row lengths must match")
        row_lens.append(len(u_row))
        flat_u.extend(float(x) for x in u_row)
        flat_c.extend(int(x) for x in c_row)

    u_arr = (ctypes.c_double * len(flat_u))(*flat_u)
    c_arr = (ctypes.c_uint32 * len(flat_c))(*flat_c)
    len_arr = (ctypes.c_uint16 * num_rows)(*row_lens)
    k_min_arr = (
        (ctypes.c_uint16 * num_rows)(*[int(x) for x in k_min_vec])
        if k_min_vec is not None
        else (ctypes.c_uint16 * num_rows)()
    )
    out_arr = (ctypes.c_uint16 * num_rows)()
    rc = lib.v3_ctrl_solve_mckp_dp(
        u_arr, c_arr, len_arr, num_rows, int(budget_max), k_min_arr, out_arr
    )
    if rc != 0:
        raise RuntimeError(f"v3_ctrl_solve_mckp_dp failed: rc={rc}")
    return [int(out_arr[i]) for i in range(num_rows)]


# ============================================================================
# Stateful Engine Wrapper
# ============================================================================
class V3ControlCore:
    """Stateful wrapper around C++17 V3ControlCoreEngine via ctypes."""

    def __init__(
        self,
        params: Optional[ControllerParams] = None,
        flows: Optional[Sequence[FlowConfig]] = None,
        nonsdn_n2plus_mode: bool = False,
        lib_path: Optional[str | Path] = None,
    ) -> None:
        self._lib = get_v3_control_lib(lib_path)
        self.params = params or ControllerParams()
        self.flows = list(flows) if flows is not None else [FlowConfig()]
        self.nonsdn_n2plus_mode = bool(nonsdn_n2plus_mode)

        c_params = self.params.to_c()
        c_flows = (_CFlowConfig * max(1, len(self.flows)))(
            *[f.to_c() for f in self.flows]
        )
        self._handle = self._lib.v3_ctrl_create(
            ctypes.byref(c_params), c_flows, len(self.flows)
        )
        if not self._handle:
            raise MemoryError("Failed to allocate v3_ctrl_engine_t")

    def close(self) -> None:
        if getattr(self, "_handle", None):
            self._lib.v3_ctrl_destroy(self._handle)
            self._handle = None

    def __del__(self) -> None:
        try:
            self.close()
        except Exception:
            pass

    def configure(
        self, params: ControllerParams, flows: Sequence[FlowConfig]
    ) -> None:
        if not self._handle:
            raise RuntimeError("V3ControlCore engine is closed")
        self.params = params
        self.flows = list(flows)
        c_params = params.to_c()
        if self.flows:
            c_flows = (_CFlowConfig * len(self.flows))(*[f.to_c() for f in self.flows])
            rc = self._lib.v3_ctrl_configure(
                self._handle, ctypes.byref(c_params), c_flows, len(self.flows)
            )
        else:
            rc = self._lib.v3_ctrl_configure(
                self._handle, ctypes.byref(c_params), None, 0
            )
        if rc != 0:
            raise RuntimeError(f"v3_ctrl_configure failed: rc={rc}")

    def set_subscriptions(self, subs: Sequence[ApSubscription]) -> None:
        if not self._handle:
            raise RuntimeError("V3ControlCore engine is closed")
        if subs:
            c_subs = (_CSubscription * len(subs))(*[s.to_c() for s in subs])
            rc = self._lib.v3_ctrl_set_subscriptions(self._handle, c_subs, len(subs))
        else:
            rc = self._lib.v3_ctrl_set_subscriptions(self._handle, None, 0)
        if rc != 0:
            raise RuntimeError(f"v3_ctrl_set_subscriptions failed: rc={rc}")

    def step_epoch(
        self,
        now_sec: float,
        records: Sequence[UeRecord],
        domains: Optional[Sequence[DomainAirtime]] = None,
        nonsdn_n2plus_mode: Optional[bool] = None,
    ) -> tuple[list[PairDecision], list[FlowTxCapDecision]]:
        if not self._handle:
            raise RuntimeError("V3ControlCore engine is closed")

        n2p = self.nonsdn_n2plus_mode if nonsdn_n2plus_mode is None else bool(nonsdn_n2plus_mode)
        c_recs = (_CUeRecord * len(records))(*[r.to_c() for r in records]) if records else None
        dom_list = list(domains) if domains else []
        c_doms = (_CDomainAirtime * len(dom_list))(*[d.to_c() for d in dom_list]) if dom_list else None

        max_pairs = max(32, len(records) + 16, len(self.flows) * 16)
        max_caps = max(16, len(self.flows) + 4)
        out_pairs = (_CPairDecision * max_pairs)()
        out_caps = (_CFlowCap * max_caps)()
        out_n_pairs = ctypes.c_size_t(0)
        out_n_caps = ctypes.c_size_t(0)

        rc = self._lib.v3_ctrl_step_epoch(
            self._handle,
            float(now_sec),
            c_recs,
            len(records),
            c_doms,
            len(dom_list),
            1 if n2p else 0,
            out_pairs,
            max_pairs,
            ctypes.byref(out_n_pairs),
            out_caps,
            max_caps,
            ctypes.byref(out_n_caps),
        )
        if rc != 0:
            raise RuntimeError(f"v3_ctrl_step_epoch failed: rc={rc}")

        if int(out_n_pairs.value) > max_pairs or int(out_n_caps.value) > max_caps:
            # Re-run once with exact sizes if output buffers were smaller than results.
            max_pairs = max(max_pairs, int(out_n_pairs.value) + 4)
            max_caps = max(max_caps, int(out_n_caps.value) + 4)
            out_pairs = (_CPairDecision * max_pairs)()
            out_caps = (_CFlowCap * max_caps)()
            rc = self._lib.v3_ctrl_step_epoch(
                self._handle,
                float(now_sec),
                c_recs,
                len(records),
                c_doms,
                len(dom_list),
                1 if n2p else 0,
                out_pairs,
                max_pairs,
                ctypes.byref(out_n_pairs),
                out_caps,
                max_caps,
                ctypes.byref(out_n_caps),
            )
            if rc != 0:
                raise RuntimeError(f"v3_ctrl_step_epoch failed: rc={rc}")

        pairs = [
            PairDecision(
                flow_id=int(out_pairs[i].flow_id),
                ap_id=int(out_pairs[i].ap_id),
                channel_id=int(out_pairs[i].channel_id),
                k_qc=int(out_pairs[i].k_qc),
                k_cg=int(out_pairs[i].k_cg),
                selected_layer=int(out_pairs[i].selected_layer),
                r_target=int(out_pairs[i].r_target),
                r_prov=int(out_pairs[i].r_prov),
                aw_freeze=bool(out_pairs[i].aw_freeze),
                l_q=float(out_pairs[i].l_q),
                e_bar_gamma=float(out_pairs[i].e_bar_gamma),
                delta_r=float(out_pairs[i].delta_r),
                rho_pair=float(out_pairs[i].rho_pair),
            )
            for i in range(int(out_n_pairs.value))
        ]
        caps = [
            FlowTxCapDecision(
                flow_id=int(out_caps[i].flow_id),
                max_ap_layer=int(out_caps[i].max_ap_layer),
                tx_cap_layers=int(out_caps[i].tx_cap_layers),
                tx_headroom=int(out_caps[i].tx_headroom),
                r_tx_pkts=int(out_caps[i].r_tx_pkts),
                source_gated=bool(out_caps[i].source_gated),
            )
            for i in range(int(out_n_caps.value))
        ]
        return pairs, caps
