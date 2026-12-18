#ifndef SDN_TESTBED_B210_AWGN_ENGINE_HPP
#define SDN_TESTBED_B210_AWGN_ENGINE_HPP

#include <arpa/inet.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <sys/socket.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cerrno>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iomanip>
#include <iostream>
#include <limits>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#include "awgn_dsp_pool.hpp"
#include "b210_awgn_types.hpp"
#include "b210_radio_sink.hpp"

namespace sdn_testbed::rf {

inline uint64_t NowMonotonicNs() noexcept {
    struct timespec ts {};
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return static_cast<uint64_t>(ts.tv_sec) * 1000000000ULL +
           static_cast<uint64_t>(ts.tv_nsec);
}

namespace json_lite {

struct JsonValue {
    enum class Kind : uint8_t {
        NULL_VAL = 0,
        BOOL_VAL,
        INT_VAL,
        UINT_VAL,
        DOUBLE_VAL,
        STRING_VAL,
        ARRAY_VAL,
        OBJECT_VAL,
    };

    Kind kind = Kind::NULL_VAL;
    bool bool_val = false;
    int64_t int_val = 0;
    uint64_t uint_val = 0;
    double double_val = 0.0;
    std::string str_val;
    std::vector<JsonValue> arr_val;
    std::map<std::string, JsonValue> obj_val;

    bool AsBool(bool& out) const noexcept {
        if (kind != Kind::BOOL_VAL) {
            return false;
        }
        out = bool_val;
        return true;
    }

    bool AsDouble(double& out) const noexcept {
        switch (kind) {
            case Kind::DOUBLE_VAL:
                if (!std::isfinite(double_val)) return false;
                out = double_val;
                return true;
            case Kind::INT_VAL:
                out = static_cast<double>(int_val);
                return true;
            case Kind::UINT_VAL:
                out = static_cast<double>(uint_val);
                return true;
            default:
                return false;
        }
    }

    bool AsUint64(uint64_t& out) const noexcept {
        if (kind == Kind::UINT_VAL) {
            out = uint_val;
            return true;
        }
        if (kind == Kind::INT_VAL && int_val >= 0) {
            out = static_cast<uint64_t>(int_val);
            return true;
        }
        if (kind == Kind::DOUBLE_VAL && std::isfinite(double_val) &&
            double_val >= 0.0 && double_val <= 18446744073709551615.0 &&
            std::trunc(double_val) == double_val) {
            out = static_cast<uint64_t>(double_val);
            return true;
        }
        return false;
    }

    bool AsString(std::string& out) const {
        if (kind != Kind::STRING_VAL) {
            return false;
        }
        out = str_val;
        return true;
    }
};

class Parser {
public:
    explicit Parser(const std::string& src) : src_(src), pos_(0U) {}

    bool ParseRootObject(std::map<std::string, JsonValue>& out, std::string& err) {
        SkipWs();
        JsonValue root;
        if (!ParseObject(root, err, 0)) {
            return false;
        }
        SkipWs();
        if (pos_ != src_.size()) {
            err = "Trailing bytes after JSON object";
            return false;
        }
        out = std::move(root.obj_val);
        return true;
    }

private:
    void SkipWs() noexcept {
        while (pos_ < src_.size() &&
               (src_[pos_] == ' ' || src_[pos_] == '\t' ||
                src_[pos_] == '\r' || src_[pos_] == '\n')) {
            ++pos_;
        }
    }

    bool ParseValue(JsonValue& out, std::string& err, int depth) {
        if (depth > 16) {
            err = "JSON nesting depth exceeded";
            return false;
        }
        SkipWs();
        if (pos_ >= src_.size()) {
            err = "Unexpected end of JSON input";
            return false;
        }
        const char c = src_[pos_];
        if (c == '{') return ParseObject(out, err, depth + 1);
        if (c == '[') return ParseArray(out, err, depth + 1);
        if (c == '"') {
            out = JsonValue{};
            out.kind = JsonValue::Kind::STRING_VAL;
            return ParseString(out.str_val, err);
        }
        if (c == 't') {
            if (src_.compare(pos_, 4U, "true") == 0) {
                pos_ += 4U;
                out = JsonValue{};
                out.kind = JsonValue::Kind::BOOL_VAL;
                out.bool_val = true;
                return true;
            }
            err = "Invalid token starting with 't'";
            return false;
        }
        if (c == 'f') {
            if (src_.compare(pos_, 5U, "false") == 0) {
                pos_ += 5U;
                out = JsonValue{};
                out.kind = JsonValue::Kind::BOOL_VAL;
                out.bool_val = false;
                return true;
            }
            err = "Invalid token starting with 'f'";
            return false;
        }
        if (c == 'n') {
            if (src_.compare(pos_, 4U, "null") == 0) {
                pos_ += 4U;
                out = JsonValue{};
                out.kind = JsonValue::Kind::NULL_VAL;
                return true;
            }
            err = "Invalid token starting with 'n'";
            return false;
        }
        if (c == '-' || (c >= '0' && c <= '9')) {
            return ParseNumber(out, err);
        }
        err = std::string("Unexpected character in JSON: '") + c + "'";
        return false;
    }

    bool ParseObject(JsonValue& out, std::string& err, int depth) {
        if (depth > 16) {
            err = "JSON nesting depth exceeded";
            return false;
        }
        if (pos_ >= src_.size() || src_[pos_] != '{') {
            err = "Expected '{'";
            return false;
        }
        ++pos_;
        out = JsonValue{};
        out.kind = JsonValue::Kind::OBJECT_VAL;
        SkipWs();
        if (pos_ < src_.size() && src_[pos_] == '}') {
            ++pos_;
            return true;
        }
        while (true) {
            SkipWs();
            if (pos_ >= src_.size() || src_[pos_] != '"') {
                err = "Expected object key string";
                return false;
            }
            std::string key;
            if (!ParseString(key, err)) {
                return false;
            }
            SkipWs();
            if (pos_ >= src_.size() || src_[pos_] != ':') {
                err = "Expected ':' after JSON key";
                return false;
            }
            ++pos_;
            JsonValue val;
            if (!ParseValue(val, err, depth + 1)) {
                return false;
            }
            out.obj_val[std::move(key)] = std::move(val);
            SkipWs();
            if (pos_ >= src_.size()) {
                err = "Unterminated JSON object";
                return false;
            }
            if (src_[pos_] == '}') {
                ++pos_;
                return true;
            }
            if (src_[pos_] != ',') {
                err = "Expected ',' or '}' in JSON object";
                return false;
            }
            ++pos_;
        }
    }

    bool ParseArray(JsonValue& out, std::string& err, int depth) {
        if (depth > 16) {
            err = "JSON nesting depth exceeded";
            return false;
        }
        ++pos_;
        out = JsonValue{};
        out.kind = JsonValue::Kind::ARRAY_VAL;
        SkipWs();
        if (pos_ < src_.size() && src_[pos_] == ']') {
            ++pos_;
            return true;
        }
        while (true) {
            JsonValue elem;
            if (!ParseValue(elem, err, depth + 1)) {
                return false;
            }
            out.arr_val.push_back(std::move(elem));
            SkipWs();
            if (pos_ >= src_.size()) {
                err = "Unterminated JSON array";
                return false;
            }
            if (src_[pos_] == ']') {
                ++pos_;
                return true;
            }
            if (src_[pos_] != ',') {
                err = "Expected ',' or ']' in JSON array";
                return false;
            }
            ++pos_;
        }
    }

    bool ParseString(std::string& out, std::string& err) {
        if (pos_ >= src_.size() || src_[pos_] != '"') {
            err = "Expected '\"'";
            return false;
        }
        ++pos_;
        out.clear();
        while (pos_ < src_.size()) {
            const unsigned char uc = static_cast<unsigned char>(src_[pos_++]);
            if (uc == '"') {
                return true;
            }
            if (uc < 0x20U) {
                err = "Unescaped control character in JSON string";
                return false;
            }
            if (uc != '\\') {
                out.push_back(static_cast<char>(uc));
                continue;
            }
            if (pos_ >= src_.size()) {
                err = "Unterminated escape in JSON string";
                return false;
            }
            const char esc = src_[pos_++];
            switch (esc) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case '/': out.push_back('/'); break;
                case 'b': out.push_back('\b'); break;
                case 'f': out.push_back('\f'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                case 'u': {
                    if (pos_ + 4U > src_.size()) {
                        err = "Incomplete \\uXXXX escape";
                        return false;
                    }
                    uint32_t cp = 0;
                    for (size_t i = 0; i < 4U; ++i) {
                        const char h = src_[pos_++];
                        cp <<= 4U;
                        if (h >= '0' && h <= '9') cp |= static_cast<uint32_t>(h - '0');
                        else if (h >= 'a' && h <= 'f') cp |= static_cast<uint32_t>(h - 'a' + 10);
                        else if (h >= 'A' && h <= 'F') cp |= static_cast<uint32_t>(h - 'A' + 10);
                        else {
                            err = "Invalid hex digit in \\uXXXX escape";
                            return false;
                        }
                    }
                    if (cp <= 0x7FU) {
                        out.push_back(static_cast<char>(cp));
                    } else if (cp <= 0x7FFU) {
                        out.push_back(static_cast<char>(0xC0U | (cp >> 6U)));
                        out.push_back(static_cast<char>(0x80U | (cp & 0x3FU)));
                    } else {
                        out.push_back(static_cast<char>(0xE0U | (cp >> 12U)));
                        out.push_back(static_cast<char>(0x80U | ((cp >> 6U) & 0x3FU)));
                        out.push_back(static_cast<char>(0x80U | (cp & 0x3FU)));
                    }
                    break;
                }
                default:
                    err = "Invalid JSON escape sequence";
                    return false;
            }
        }
        err = "Unterminated JSON string";
        return false;
    }

    bool ParseNumber(JsonValue& out, std::string& err) {
        const size_t start = pos_;
        bool neg = false;
        if (src_[pos_] == '-') {
            neg = true;
            ++pos_;
        }
        if (pos_ >= src_.size()) {
            err = "Malformed JSON number";
            return false;
        }
        if (src_[pos_] == '0') {
            ++pos_;
            if (pos_ < src_.size() && src_[pos_] >= '0' && src_[pos_] <= '9') {
                err = "Leading zeros not allowed in JSON number";
                return false;
            }
        } else if (src_[pos_] >= '1' && src_[pos_] <= '9') {
            while (pos_ < src_.size() && src_[pos_] >= '0' && src_[pos_] <= '9') {
                ++pos_;
            }
        } else {
            err = "Malformed JSON number";
            return false;
        }

        bool is_float = false;
        if (pos_ < src_.size() && src_[pos_] == '.') {
            is_float = true;
            ++pos_;
            if (pos_ >= src_.size() || src_[pos_] < '0' || src_[pos_] > '9') {
                err = "Malformed fractional part in JSON number";
                return false;
            }
            while (pos_ < src_.size() && src_[pos_] >= '0' && src_[pos_] <= '9') {
                ++pos_;
            }
        }
        if (pos_ < src_.size() && (src_[pos_] == 'e' || src_[pos_] == 'E')) {
            is_float = true;
            ++pos_;
            if (pos_ < src_.size() && (src_[pos_] == '+' || src_[pos_] == '-')) {
                ++pos_;
            }
            if (pos_ >= src_.size() || src_[pos_] < '0' || src_[pos_] > '9') {
                err = "Malformed exponent in JSON number";
                return false;
            }
            while (pos_ < src_.size() && src_[pos_] >= '0' && src_[pos_] <= '9') {
                ++pos_;
            }
        }

        const std::string token = src_.substr(start, pos_ - start);
        out = JsonValue{};
        if (!is_float) {
            errno = 0;
            if (!neg) {
                char* endp = nullptr;
                const unsigned long long uv = std::strtoull(token.c_str(), &endp, 10);
                if (errno == 0 && endp == token.c_str() + token.size()) {
                    out.kind = JsonValue::Kind::UINT_VAL;
                    out.uint_val = static_cast<uint64_t>(uv);
                    out.double_val = static_cast<double>(uv);
                    return true;
                }
            } else {
                char* endp = nullptr;
                const long long iv = std::strtoll(token.c_str(), &endp, 10);
                if (errno == 0 && endp == token.c_str() + token.size()) {
                    out.kind = JsonValue::Kind::INT_VAL;
                    out.int_val = static_cast<int64_t>(iv);
                    out.double_val = static_cast<double>(iv);
                    return true;
                }
            }
        }

        errno = 0;
        char* endp = nullptr;
        const double dv = std::strtod(token.c_str(), &endp);
        if (errno != 0 || endp != token.c_str() + token.size() || !std::isfinite(dv)) {
            err = "JSON number out of finite double range";
            return false;
        }
        out.kind = JsonValue::Kind::DOUBLE_VAL;
        out.double_val = dv;
        return true;
    }

    const std::string& src_;
    size_t             pos_;
};

inline std::string EscapeJson(const std::string& s) {
    std::string out;
    out.reserve(s.size() + 8U);
    for (unsigned char c : s) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20U) {
                    char buf[8];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned>(c));
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    return out;
}

}  // namespace json_lite

class B210AwgnEngine {
public:
    B210AwgnEngine(B210AppConfig cfg,
                   LiveNoiseParams initial,
                   std::unique_ptr<IB210RadioSink> sink)
        : cfg_(std::move(cfg)),
          params_(initial),
          sink_(std::move(sink)),
          current_seed_(cfg_.seed) {
        if (params_.freq_hz <= 0.0) {
            params_.freq_hz = WifiChannelToFreqHz(params_.wifi_channel);
        }
    }

    ~B210AwgnEngine() { Stop(); }

    B210AwgnEngine(const B210AwgnEngine&) = delete;
    B210AwgnEngine& operator=(const B210AwgnEngine&) = delete;

    bool Start(std::string& out_err) {
        std::lock_guard<std::mutex> life_lk(lifecycle_mtx_);
        if (started_) {
            out_err = "Engine already started";
            return false;
        }
        if (!sink_) {
            out_err = "Radio sink is null";
            return false;
        }
        if (params_.freq_hz <= 0.0) {
            params_.freq_hz = WifiChannelToFreqHz(params_.wifi_channel);
        }
        if (!ValidateB210Config(cfg_, params_, out_err)) {
            return false;
        }

        // Build DSP pool before opening radio stream so initial burst has zero cold stall
        pool_ = std::make_unique<AwgnDspPool>(cfg_);
        counters_.clipped_pool_samples.store(pool_->ClippedCount(), std::memory_order_relaxed);

        // Bind UDP JSON control socket
        if (!OpenCtrlSocket(out_err)) {
            return false;
        }

        // Open radio sink (executes mandatory 9-step silent-gain-first sequence)
        if (!sink_->Open(cfg_, params_, tune_report_, out_err)) {
            CloseCtrlSocket();
            return false;
        }

        if (!cfg_.stats_csv_path.empty()) {
            std::error_code ec;
            const std::filesystem::path p(cfg_.stats_csv_path);
            if (!p.parent_path().empty()) {
                std::filesystem::create_directories(p.parent_path(), ec);
            }
            csv_ofs_.open(cfg_.stats_csv_path, std::ios::out | std::ios::trunc);
            if (csv_ofs_.is_open()) {
                csv_ofs_ << "elapsed_s,mode,muted,freq_hz,gain_db,effective_gain_db,"
                            "rms_dbfs,bursts_sent,samples_sent,effective_duty_pct,"
                            "underflows,late_commands,seq_errors,watchdog_mutes\n";
                csv_ofs_.flush();
            }
        }

        start_wall_ns_ = NowMonotonicNs();
        stats_reset_wall_ns_ = start_wall_ns_;
        stats_reset_sink_s_ = sink_->GetTimeNowSec();
        has_final_sink_time_ = false;
        final_sink_time_s_ = 0.0;
        last_lease_refresh_ns_.store(start_wall_ns_, std::memory_order_release);

        stop_requested_.store(false, std::memory_order_release);
        retuning_ = false;
        pause_tx_ = false;
        tx_parked_ = false;
        started_ = true;
        running_.store(true, std::memory_order_release);

        monitor_thread_ = std::thread(&B210AwgnEngine::MonitorLoop, this);
        tx_thread_ = std::thread(&B210AwgnEngine::TxSchedulerLoop, this);
        ctrl_thread_ = std::thread(&B210AwgnEngine::CtrlServerLoop, this);
        return true;
    }

    void Stop() {
        std::lock_guard<std::mutex> life_lk(lifecycle_mtx_);
        if (!started_) {
            return;
        }

        stop_requested_.store(true, std::memory_order_release);
        if (sink_) {
            sink_->NotifyStop();
        }
        WakeCtrlLoop();
        ctrl_cv_.notify_all();

        if (tx_thread_.joinable()) {
            tx_thread_.join();
        }
        if (sink_) {
            std::lock_guard<std::mutex> hw_lk(hw_mtx_);
            std::string dummy_err;
            sink_->SetGainDb(0.0, dummy_err);
        }
        if (ctrl_thread_.joinable()) {
            ctrl_thread_.join();
        }
        if (monitor_thread_.joinable()) {
            monitor_thread_.join();
        }

        WriteCsvRow();
        if (csv_ofs_.is_open()) {
            csv_ofs_.flush();
            csv_ofs_.close();
        }

        if (!cfg_.summary_json_path.empty()) {
            WriteSummaryJson();
        }

        if (sink_) {
            std::lock_guard<std::mutex> hw_lk(hw_mtx_);
            const double end_s = sink_->GetTimeNowSec();
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                final_sink_time_s_ = end_s;
                has_final_sink_time_ = true;
            }
            sink_->Close();
        }
        CloseCtrlSocket();

        running_.store(false, std::memory_order_release);
        started_ = false;
    }

    void RequestStop() noexcept {
        stop_requested_.store(true, std::memory_order_release);
        if (sink_) {
            sink_->NotifyStop();
        }
        WakeCtrlLoop();
        ctrl_cv_.notify_all();
    }

    void WaitForStop(const std::atomic<bool>* external_stop = nullptr) {
        while (!stop_requested_.load(std::memory_order_acquire)) {
            if (external_stop != nullptr && external_stop->load(std::memory_order_acquire)) {
                RequestStop();
                break;
            }
            if (cfg_.duration_sec > 0.0) {
                const double elapsed_s =
                    static_cast<double>(NowMonotonicNs() - start_wall_ns_) * 1.0e-9;
                if (elapsed_s >= cfg_.duration_sec) {
                    RequestStop();
                    break;
                }
            }
            std::this_thread::sleep_for(std::chrono::milliseconds(10));
        }
    }

    bool IsRunning() const noexcept {
        return running_.load(std::memory_order_acquire) &&
               !stop_requested_.load(std::memory_order_acquire);
    }

    uint16_t CtrlPort() const noexcept { return bound_ctrl_port_; }

    B210TelemetryCounters Telemetry() const {
        B210TelemetryCounters snap{};
        snap.bursts_sent = counters_.bursts_sent.load(std::memory_order_relaxed);
        snap.samples_sent = counters_.samples_sent.load(std::memory_order_relaxed);
        snap.underflows = counters_.underflows.load(std::memory_order_relaxed);
        snap.late_commands = counters_.late_commands.load(std::memory_order_relaxed);
        snap.seq_errors = counters_.seq_errors.load(std::memory_order_relaxed);
        snap.clipped_pool_samples =
            counters_.clipped_pool_samples.load(std::memory_order_relaxed);
        snap.ctrl_cmds_ok = counters_.ctrl_cmds_ok.load(std::memory_order_relaxed);
        snap.ctrl_cmds_err = counters_.ctrl_cmds_err.load(std::memory_order_relaxed);
        snap.watchdog_mutes = counters_.watchdog_mutes.load(std::memory_order_relaxed);
        snap.effective_duty_pct = ComputeEffectiveDutyPct(snap.samples_sent);
        return snap;
    }

    TuneReport GetTuneReport() const {
        std::lock_guard<std::mutex> lk(state_mtx_);
        return tune_report_;
    }

    LiveNoiseParams ParamsSnapshot() const {
        std::lock_guard<std::mutex> lk(state_mtx_);
        return params_;
    }

    std::string ProcessControlJson(const std::string& raw, bool* out_should_stop = nullptr) {
        if (out_should_stop != nullptr) {
            *out_should_stop = false;
        }
        std::map<std::string, json_lite::JsonValue> obj;
        std::string parse_err;
        if (!json_lite::Parser(raw).ParseRootObject(obj, parse_err)) {
            counters_.ctrl_cmds_err.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(false, "", "Malformed JSON: " + parse_err);
        }

        auto cmd_it = obj.find("cmd");
        std::string cmd;
        if (cmd_it == obj.end() || !cmd_it->second.AsString(cmd) || cmd.empty()) {
            counters_.ctrl_cmds_err.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(false, "", "Missing or non-string 'cmd'");
        }

        if (cmd == "status") {
            counters_.ctrl_cmds_ok.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(true, cmd, "");
        }

        if (cmd == "reset_stats") {
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                counters_.bursts_sent.store(0U, std::memory_order_relaxed);
                counters_.samples_sent.store(0U, std::memory_order_relaxed);
                counters_.underflows.store(0U, std::memory_order_relaxed);
                counters_.late_commands.store(0U, std::memory_order_relaxed);
                counters_.seq_errors.store(0U, std::memory_order_relaxed);
                counters_.watchdog_mutes.store(0U, std::memory_order_relaxed);
                stats_reset_sink_s_ = sink_ ? sink_->GetTimeNowSec() : 0.0;
                stats_reset_wall_ns_ = NowMonotonicNs();
            }
            counters_.ctrl_cmds_ok.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(true, cmd, "");
        }

        if (cmd == "stop") {
            counters_.ctrl_cmds_ok.fetch_add(1U, std::memory_order_relaxed);
            if (out_should_stop != nullptr) {
                *out_should_stop = true;
            }
            return BuildJsonResponse(true, cmd, "");
        }

        if (cmd == "mute") {
            {
                std::unique_lock<std::mutex> lk(state_mtx_);
                pause_tx_ = true;
                params_.muted = true;
                epoch_seq_.fetch_add(1U, std::memory_order_release);
                ctrl_cv_.notify_all();
                tx_idle_cv_.wait_for(lk, std::chrono::milliseconds(100), [this]() {
                    return tx_parked_ || stop_requested_.load(std::memory_order_acquire);
                });
            }
            {
                std::lock_guard<std::mutex> hw_lk(hw_mtx_);
                std::string dummy_err;
                sink_->SetGainDb(0.0, dummy_err);
            }
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                pause_tx_ = false;
                ctrl_cv_.notify_all();
            }
            counters_.ctrl_cmds_ok.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(true, cmd, "");
        }

        if (cmd == "unmute") {
            bool has_lease = false;
            uint64_t lease_val = 0U;
            auto it_lease = obj.find("lease_ms");
            if (it_lease != obj.end() &&
                it_lease->second.kind != json_lite::JsonValue::Kind::NULL_VAL) {
                if (!it_lease->second.AsUint64(lease_val) ||
                    lease_val > std::numeric_limits<uint32_t>::max()) {
                    counters_.ctrl_cmds_err.fetch_add(1U, std::memory_order_relaxed);
                    return BuildJsonResponse(false, cmd, "Invalid 'lease_ms'");
                }
                has_lease = true;
            }

            double target_gain = 0.0;
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                if (has_lease) {
                    params_.lease_ms = static_cast<uint32_t>(lease_val);
                }
                params_.muted = false;
                last_lease_refresh_ns_.store(NowMonotonicNs(), std::memory_order_release);
                target_gain = EffectiveGainDb(cfg_, params_);
            }
            {
                std::lock_guard<std::mutex> hw_lk(hw_mtx_);
                std::string dummy_err;
                sink_->SetGainDb(target_gain, dummy_err);
            }
            epoch_seq_.fetch_add(1U, std::memory_order_release);
            ctrl_cv_.notify_all();
            counters_.ctrl_cmds_ok.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(true, cmd, "");
        }

        if (cmd == "set") {
            return HandleSetCommand(obj);
        }

        counters_.ctrl_cmds_err.fetch_add(1U, std::memory_order_relaxed);
        return BuildJsonResponse(false, cmd, "Unknown cmd: " + cmd);
    }

    const AwgnDspPool* DspPool() const noexcept { return pool_.get(); }

private:
    struct AtomicCounters {
        std::atomic<uint64_t> bursts_sent{0};
        std::atomic<uint64_t> samples_sent{0};
        std::atomic<uint64_t> underflows{0};
        std::atomic<uint64_t> late_commands{0};
        std::atomic<uint64_t> seq_errors{0};
        std::atomic<uint64_t> clipped_pool_samples{0};
        std::atomic<uint64_t> ctrl_cmds_ok{0};
        std::atomic<uint64_t> ctrl_cmds_err{0};
        std::atomic<uint64_t> watchdog_mutes{0};
    };

    std::string HandleSetCommand(const std::map<std::string, json_lite::JsonValue>& obj) {
        LiveNoiseParams next{};
        double old_freq_hz = 0.0;
        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            next = params_;
            old_freq_hz = params_.freq_hz;
        }

        bool has_channel = false;
        uint16_t req_channel = next.wifi_channel;
        bool has_freq = false;
        double req_freq = 0.0;
        bool has_duty = false;
        bool has_mean_off = false;
        bool has_seed = false;
        uint64_t new_seed = 0ULL;

        auto fail = [&](const std::string& reason) -> std::string {
            counters_.ctrl_cmds_err.fetch_add(1U, std::memory_order_relaxed);
            return BuildJsonResponse(false, "set", reason);
        };

        auto is_null = [](const json_lite::JsonValue& v) {
            return v.kind == json_lite::JsonValue::Kind::NULL_VAL;
        };

        if (auto it = obj.find("mode"); it != obj.end() && !is_null(it->second)) {
            std::string m_str;
            if (!it->second.AsString(m_str) || !ParseWaveformMode(m_str, next.mode)) {
                return fail("Invalid 'mode' (expected off|ctmc|periodic|continuous)");
            }
        }

        const auto* ch_val = [&]() -> const json_lite::JsonValue* {
            if (auto it = obj.find("channel"); it != obj.end() && !is_null(it->second)) {
                return &it->second;
            }
            if (auto it = obj.find("wifi_channel"); it != obj.end() && !is_null(it->second)) {
                return &it->second;
            }
            return nullptr;
        }();
        if (ch_val != nullptr) {
            uint64_t ch_u64 = 0U;
            if (!ch_val->AsUint64(ch_u64) || ch_u64 > 65535ULL ||
                WifiChannelToFreqHz(static_cast<uint16_t>(ch_u64)) <= 0.0) {
                return fail("Invalid Wi-Fi 'channel'");
            }
            has_channel = true;
            req_channel = static_cast<uint16_t>(ch_u64);
        }

        if (auto it = obj.find("freq_hz"); it != obj.end() && !is_null(it->second)) {
            if (!it->second.AsDouble(req_freq) || req_freq < 70.0e6 || req_freq > 6000.0e6) {
                return fail("Invalid 'freq_hz' (expected [70e6, 6000e6] Hz)");
            }
            has_freq = true;
        }

        if (has_freq) {
            next.freq_hz = req_freq;
            next.wifi_channel = has_channel ? req_channel : FreqHzToWifiChannel(req_freq);
        } else if (has_channel) {
            next.wifi_channel = req_channel;
            next.freq_hz = WifiChannelToFreqHz(req_channel);
        }

        const auto* gain_val = [&]() -> const json_lite::JsonValue* {
            if (auto it = obj.find("gain_db"); it != obj.end() && !is_null(it->second)) {
                return &it->second;
            }
            if (auto it = obj.find("tx_gain_db"); it != obj.end() && !is_null(it->second)) {
                return &it->second;
            }
            return nullptr;
        }();
        if (gain_val != nullptr) {
            double g = 0.0;
            if (!gain_val->AsDouble(g) || g < 0.0 || g > cfg_.max_gain_db) {
                return fail("Invalid 'gain_db' (expected [0.0, max_gain_db])");
            }
            next.gain_db = g;
        }

        if (auto it = obj.find("rms_dbfs"); it != obj.end() && !is_null(it->second)) {
            double r = 0.0;
            if (!it->second.AsDouble(r) || r < -40.0 || r > -6.0) {
                return fail("Invalid 'rms_dbfs' (expected [-40.0, -6.0])");
            }
            next.rms_dbfs = r;
        }

        if (auto it = obj.find("duty_pct"); it != obj.end() && !is_null(it->second)) {
            double d = 0.0;
            if (!it->second.AsDouble(d) || d < 0.0 || d > 100.0) {
                return fail("Invalid 'duty_pct' (expected [0.0, 100.0])");
            }
            next.duty_pct = d;
            has_duty = true;
        }

        if (auto it = obj.find("mean_on_ms"); it != obj.end() && !is_null(it->second)) {
            double on_ms = 0.0;
            if (!it->second.AsDouble(on_ms) || on_ms <= 0.0) {
                return fail("Invalid 'mean_on_ms' (expected > 0)");
            }
            next.mean_on_ms = on_ms;
        }

        if (auto it = obj.find("mean_off_ms"); it != obj.end() && !is_null(it->second)) {
            double off_ms = 0.0;
            if (!it->second.AsDouble(off_ms) || off_ms < 0.0) {
                return fail("Invalid 'mean_off_ms' (expected >= 0)");
            }
            next.mean_off_ms = off_ms;
            has_mean_off = true;
        }

        if (auto it = obj.find("period_ms"); it != obj.end() && !is_null(it->second)) {
            double p_ms = 0.0;
            if (!it->second.AsDouble(p_ms) || p_ms < 0.1) {
                return fail("Invalid 'period_ms' (expected >= 0.1)");
            }
            next.period_ms = p_ms;
        }

        if (auto it = obj.find("muted"); it != obj.end() && !is_null(it->second)) {
            bool m = false;
            if (!it->second.AsBool(m)) {
                return fail("Invalid 'muted' (expected boolean)");
            }
            next.muted = m;
        }

        if (auto it = obj.find("lease_ms"); it != obj.end() && !is_null(it->second)) {
            uint64_t l = 0U;
            if (!it->second.AsUint64(l) || l > std::numeric_limits<uint32_t>::max()) {
                return fail("Invalid 'lease_ms'");
            }
            next.lease_ms = static_cast<uint32_t>(l);
        }

        if (auto it = obj.find("seed"); it != obj.end() && !is_null(it->second)) {
            if (!it->second.AsUint64(new_seed)) {
                return fail("Invalid 'seed' (expected unsigned uint64)");
            }
            has_seed = true;
        }

        ResolveCtmcTiming(next, has_duty, has_mean_off);

        const bool freq_changed = std::abs(next.freq_hz - old_freq_hz) > 1.0;
        if (freq_changed) {
            {
                std::unique_lock<std::mutex> lk(state_mtx_);
                retuning_ = true;
                epoch_seq_.fetch_add(1U, std::memory_order_release);
                ctrl_cv_.notify_all();
                tx_idle_cv_.wait_for(lk, std::chrono::milliseconds(100), [this]() {
                    return tx_parked_ || stop_requested_.load(std::memory_order_acquire);
                });
            }

            TuneReport new_report{};
            std::string tune_err;
            bool tune_ok = false;
            {
                std::lock_guard<std::mutex> hw_lk(hw_mtx_);
                std::string dummy_err;
                sink_->SetGainDb(0.0, dummy_err);
                const double analog_bw = ComputeRequiredAnalogBwHz(
                    cfg_.sample_rate_hz, cfg_.noise_bw_hz, cfg_.lo_offset_hz, cfg_.analog_bw_hz);
                tune_ok = sink_->Tune(next.freq_hz, cfg_.lo_offset_hz, analog_bw, new_report, tune_err);
            }

            if (!tune_ok) {
                std::lock_guard<std::mutex> lk(state_mtx_);
                params_.muted = true;
                retuning_ = false;
                epoch_seq_.fetch_add(1U, std::memory_order_release);
                ctrl_cv_.notify_all();
                return fail("RF retune failed: " + tune_err);
            }

            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                tune_report_ = new_report;
            }
        }

        double eff_gain = 0.0;
        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            params_ = next;
            if (has_seed) {
                current_seed_ = new_seed;
                seed_seq_.fetch_add(1U, std::memory_order_release);
            }
            last_lease_refresh_ns_.store(NowMonotonicNs(), std::memory_order_release);
            eff_gain = EffectiveGainDb(cfg_, params_);
            retuning_ = false;
        }
        {
            std::lock_guard<std::mutex> hw_lk(hw_mtx_);
            std::string dummy_err;
            sink_->SetGainDb(eff_gain, dummy_err);
        }

        epoch_seq_.fetch_add(1U, std::memory_order_release);
        ctrl_cv_.notify_all();
        counters_.ctrl_cmds_ok.fetch_add(1U, std::memory_order_relaxed);
        return BuildJsonResponse(true, "set", "");
    }

    double ComputeEffectiveDutyPct(uint64_t samples_sent) const noexcept {
        if (cfg_.sample_rate_hz <= 0.0) {
            return 0.0;
        }
        double reset_s = 0.0;
        bool use_final = false;
        double final_s = 0.0;
        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            reset_s = stats_reset_sink_s_;
            use_final = has_final_sink_time_;
            final_s = final_sink_time_s_;
        }
        const double now_s = use_final ? final_s : (sink_ ? sink_->GetTimeNowSec() : 0.0);
        const double elapsed_s = std::max(0.0, now_s - reset_s);
        if (elapsed_s <= 1.0e-6) {
            return 0.0;
        }
        const double tx_s = static_cast<double>(samples_sent) / cfg_.sample_rate_hz;
        return std::clamp(100.0 * tx_s / elapsed_s, 0.0, 100.0);
    }

    std::string BuildJsonResponse(bool ok, const std::string& cmd, const std::string& err) const {
        LiveNoiseParams p{};
        TuneReport tr{};
        uint32_t eff_lease_ms = 0U;
        double eff_gain = 0.0;
        double eff_duty = 0.0;
        uint64_t bursts = 0U;
        uint64_t samples = 0U;
        uint64_t ufs = 0U;
        uint64_t lates = 0U;
        uint64_t seqs = 0U;
        uint64_t wds = 0U;
        uint64_t epoch = epoch_seq_.load(std::memory_order_acquire);

        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            p = params_;
            tr = tune_report_;
            eff_lease_ms = (p.lease_ms > 0U) ? p.lease_ms : cfg_.watchdog_ms;
        }

        eff_gain = sink_ ? sink_->GetActualGainDb() : 0.0;
        bursts = counters_.bursts_sent.load(std::memory_order_relaxed);
        samples = counters_.samples_sent.load(std::memory_order_relaxed);
        ufs = counters_.underflows.load(std::memory_order_relaxed);
        lates = counters_.late_commands.load(std::memory_order_relaxed);
        seqs = counters_.seq_errors.load(std::memory_order_relaxed);
        wds = counters_.watchdog_mutes.load(std::memory_order_relaxed);
        eff_duty = ComputeEffectiveDutyPct(samples);

        const double analog_bw =
            (tr.actual_analog_bw_hz > 0.0)
                ? tr.actual_analog_bw_hz
                : ComputeRequiredAnalogBwHz(
                      cfg_.sample_rate_hz, cfg_.noise_bw_hz, cfg_.lo_offset_hz, cfg_.analog_bw_hz);
        const double rate_hz =
            (tr.actual_rate_hz > 0.0) ? tr.actual_rate_hz : cfg_.sample_rate_hz;

        std::ostringstream oss;
        oss << std::fixed << std::setprecision(4)
            << "{"
            << "\"ok\":" << (ok ? "true" : "false")
            << ",\"cmd\":\"" << json_lite::EscapeJson(cmd) << "\""
            << ",\"error\":\"" << json_lite::EscapeJson(err) << "\""
            << ",\"epoch_seq\":" << epoch
            << ",\"mode\":\"" << WaveformModeToString(p.mode) << "\""
            << ",\"muted\":" << (p.muted ? "true" : "false")
            << ",\"channel\":" << p.wifi_channel
            << ",\"freq_hz\":" << std::setprecision(1) << p.freq_hz
            << ",\"lo_offset_hz\":" << cfg_.lo_offset_hz
            << ",\"analog_bw_hz\":" << analog_bw
            << ",\"noise_bw_hz\":" << cfg_.noise_bw_hz
            << ",\"sample_rate_hz\":" << rate_hz
            << ",\"gain_db\":" << std::setprecision(4) << p.gain_db
            << ",\"effective_gain_db\":" << eff_gain
            << ",\"rms_dbfs\":" << p.rms_dbfs
            << ",\"duty_pct\":" << p.duty_pct
            << ",\"mean_on_ms\":" << p.mean_on_ms
            << ",\"mean_off_ms\":" << p.mean_off_ms
            << ",\"period_ms\":" << p.period_ms
            << ",\"lease_ms\":" << eff_lease_ms
            << ",\"bursts_sent\":" << bursts
            << ",\"samples_sent\":" << samples
            << ",\"effective_duty_pct\":" << eff_duty
            << ",\"underflows\":" << ufs
            << ",\"late_commands\":" << lates
            << ",\"seq_errors\":" << seqs
            << ",\"watchdog_mutes\":" << wds
            << ",\"lo_locked\":" << (tr.lo_locked ? "true" : "false")
            << "}";
        return oss.str();
    }

    bool OpenCtrlSocket(std::string& out_err) {
        if (::pipe(ctrl_wake_pipe_) != 0) {
            out_err = std::string("pipe() failed: ") + std::strerror(errno);
            return false;
        }
        for (int fd : ctrl_wake_pipe_) {
            const int flags = ::fcntl(fd, F_GETFL, 0);
            if (flags >= 0) {
                ::fcntl(fd, F_SETFL, flags | O_NONBLOCK);
            }
        }

        ctrl_fd_ = ::socket(AF_INET, SOCK_DGRAM, 0);
        if (ctrl_fd_ < 0) {
            out_err = std::string("socket(AF_INET, SOCK_DGRAM) failed: ") + std::strerror(errno);
            CloseCtrlSocket();
            return false;
        }
        int reuse = 1;
        ::setsockopt(ctrl_fd_, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));

        const int cflags = ::fcntl(ctrl_fd_, F_GETFL, 0);
        if (cflags >= 0) {
            ::fcntl(ctrl_fd_, F_SETFL, cflags | O_NONBLOCK);
        }

        struct sockaddr_in addr {};
        addr.sin_family = AF_INET;
        addr.sin_port = htons(cfg_.ctrl_port);
        if (::inet_pton(AF_INET, cfg_.ctrl_bind_ip.c_str(), &addr.sin_addr) != 1) {
            out_err = "Invalid ctrl_bind_ip: " + cfg_.ctrl_bind_ip;
            CloseCtrlSocket();
            return false;
        }
        if (::bind(ctrl_fd_, reinterpret_cast<const struct sockaddr*>(&addr), sizeof(addr)) != 0) {
            out_err = "bind(" + cfg_.ctrl_bind_ip + ":" + std::to_string(cfg_.ctrl_port) +
                      ") failed: " + std::strerror(errno);
            CloseCtrlSocket();
            return false;
        }

        struct sockaddr_in bound {};
        socklen_t len = sizeof(bound);
        if (::getsockname(ctrl_fd_, reinterpret_cast<struct sockaddr*>(&bound), &len) == 0) {
            bound_ctrl_port_ = ntohs(bound.sin_port);
        } else {
            bound_ctrl_port_ = cfg_.ctrl_port;
        }
        return true;
    }

    void WakeCtrlLoop() noexcept {
        if (ctrl_wake_pipe_[1] >= 0) {
            const uint8_t byte = 1U;
            const ssize_t r = ::write(ctrl_wake_pipe_[1], &byte, 1);
            (void)r;
        }
    }

    void CloseCtrlSocket() noexcept {
        if (ctrl_fd_ >= 0) {
            ::close(ctrl_fd_);
            ctrl_fd_ = -1;
        }
        for (int& fd : ctrl_wake_pipe_) {
            if (fd >= 0) {
                ::close(fd);
                fd = -1;
            }
        }
    }

    void CtrlServerLoop() {
        std::vector<char> buf(4096U, 0);
        struct pollfd pfds[2]{};
        pfds[0].fd = ctrl_fd_;
        pfds[0].events = POLLIN;
        pfds[1].fd = ctrl_wake_pipe_[0];
        pfds[1].events = POLLIN;

        while (!stop_requested_.load(std::memory_order_acquire)) {
            const int pr = ::poll(pfds, 2, 100);
            if (pr < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if ((pfds[1].revents & POLLIN) != 0) {
                char drain[64];
                while (::read(ctrl_wake_pipe_[0], drain, sizeof(drain)) > 0) {
                }
                if (stop_requested_.load(std::memory_order_acquire)) {
                    break;
                }
            }
            if ((pfds[0].revents & POLLIN) == 0) {
                continue;
            }
            while (!stop_requested_.load(std::memory_order_acquire)) {
                struct sockaddr_in peer {};
                socklen_t peer_len = sizeof(peer);
                const ssize_t n = ::recvfrom(ctrl_fd_, buf.data(), buf.size() - 1U, 0,
                                             reinterpret_cast<struct sockaddr*>(&peer), &peer_len);
                if (n < 0) {
                    if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) {
                        break;
                    }
                    return;
                }
                if (n == 0) {
                    continue;
                }
                const std::string req(buf.data(), static_cast<size_t>(n));
                bool should_stop = false;
                const std::string resp = ProcessControlJson(req, &should_stop);
                ::sendto(ctrl_fd_, resp.data(), resp.size(), 0,
                         reinterpret_cast<const struct sockaddr*>(&peer), peer_len);
                if (should_stop) {
                    RequestStop();
                    return;
                }
            }
        }
    }

    void MonitorLoop() {
        uint64_t next_csv_ns = start_wall_ns_ + 1000000000ULL;
        while (!stop_requested_.load(std::memory_order_acquire)) {
            const RadioAsyncEvent ev = sink_->RecvAsyncEvent(50);
            switch (ev.kind) {
                case AsyncEventKind::UNDERFLOW:
                    counters_.underflows.fetch_add(1U, std::memory_order_relaxed);
                    break;
                case AsyncEventKind::TIME_ERROR:
                    counters_.late_commands.fetch_add(1U, std::memory_order_relaxed);
                    break;
                case AsyncEventKind::SEQ_ERROR:
                    counters_.seq_errors.fetch_add(1U, std::memory_order_relaxed);
                    break;
                default:
                    break;
            }

            const uint64_t now_ns = NowMonotonicNs();

            // Check duration expiry
            if (cfg_.duration_sec > 0.0) {
                const double elapsed_s =
                    static_cast<double>(now_ns - start_wall_ns_) * 1.0e-9;
                if (elapsed_s >= cfg_.duration_sec) {
                    RequestStop();
                    break;
                }
            }

            // Dead-man lease watchdog check
            bool trigger_wd = false;
            {
                std::lock_guard<std::mutex> lk(state_mtx_);
                const uint32_t eff_lease_ms =
                    (params_.lease_ms > 0U) ? params_.lease_ms : cfg_.watchdog_ms;
                if (eff_lease_ms > 0U && IsWaveformActive(params_)) {
                    const uint64_t last_ns =
                        last_lease_refresh_ns_.load(std::memory_order_acquire);
                    if (now_ns > last_ns &&
                        (now_ns - last_ns) >= static_cast<uint64_t>(eff_lease_ms) * 1000000ULL) {
                        params_.muted = true;
                        epoch_seq_.fetch_add(1U, std::memory_order_release);
                        counters_.watchdog_mutes.fetch_add(1U, std::memory_order_relaxed);
                        trigger_wd = true;
                    }
                }
            }
            if (trigger_wd) {
                {
                    std::lock_guard<std::mutex> hw_lk(hw_mtx_);
                    std::string dummy_err;
                    sink_->SetGainDb(0.0, dummy_err);
                }
                ctrl_cv_.notify_all();
            }

            // 1 Hz CSV telemetry row
            if (csv_ofs_.is_open() && now_ns >= next_csv_ns) {
                WriteCsvRow();
                next_csv_ns = now_ns + 1000000000ULL;
            }
        }
    }

    void TxSchedulerLoop() {
        if (cfg_.rt_prio > 0) {
            struct sched_param sp {};
            sp.sched_priority = cfg_.rt_prio;
            if (::pthread_setschedparam(::pthread_self(), SCHED_FIFO, &sp) != 0 && !cfg_.quiet) {
                std::cerr << "[b210_awgn] Non-fatal notice: SCHED_FIFO prio=" << cfg_.rt_prio
                          << " unavailable (" << std::strerror(errno) << ")\n";
            }
        }

        constexpr size_t kChunkSamples = 65536U;
        std::vector<ComplexSc16> chunk_buf(kChunkSamples);
        Xoshiro256ss rng(cfg_.seed ^ 0x43544D43ULL);

        uint64_t seen_epoch = std::numeric_limits<uint64_t>::max();
        uint64_t seen_seed_seq = 0ULL;
        bool in_continuous_stream = false;
        size_t cont_pool_idx = 0U;
        uint8_t cont_quad = 0U;
        size_t cont_sample_offset = 0U;
        double cont_rms_dbfs = -10.5;
        double next_tx_time_s = 0.0;
        double last_reanchor_hw_s = 0.0;
        bool need_reanchor = true;
        bool need_ctmc_startup_coin = true;

        const double fs = cfg_.sample_rate_hz;
        const double lookahead_s = cfg_.lookahead_ms * 1.0e-3;
        const size_t ramp_samples = static_cast<size_t>(
            std::max<int64_t>(0, std::llround(cfg_.ramp_us * 1.0e-6 * fs)));

        auto close_continuous_if_open = [&]() {
            if (!in_continuous_stream) {
                return;
            }
            const size_t close_len = std::max<size_t>(1U, ramp_samples);
            const size_t len = std::min(close_len, kChunkSamples);
            pool_->ExtractBurstChunk(
                cont_pool_idx, cont_quad, cont_sample_offset, len,
                cont_sample_offset + len, cont_rms_dbfs, ramp_samples,
                false, true, chunk_buf.data());
            TxBurstMetadata md{};
            md.has_time_spec = false;
            md.start_of_burst = false;
            md.end_of_burst = true;
            const size_t sent = sink_->SendBurst(chunk_buf.data(), len, md, 0.5);
            counters_.samples_sent.fetch_add(sent, std::memory_order_relaxed);
            in_continuous_stream = false;
            need_reanchor = true;
        };

        auto wait_until_tx_window = [&](double target_hw_s, uint64_t expected_epoch) -> bool {
            while (!stop_requested_.load(std::memory_order_acquire)) {
                {
                    std::unique_lock<std::mutex> lk(state_mtx_);
                    if (stop_requested_.load(std::memory_order_acquire) ||
                        retuning_ || pause_tx_ ||
                        epoch_seq_.load(std::memory_order_acquire) != expected_epoch) {
                        return false;
                    }
                    const double hw_now = sink_->GetTimeNowSec();
                    if (target_hw_s <= hw_now + lookahead_s) {
                        return true;
                    }
                    if (sink_->IsVirtualClock()) {
                        sink_->AdvanceVirtualTimeTo(target_hw_s - lookahead_s);
                        return true;
                    }
                    const double wait_s = std::min(target_hw_s - lookahead_s - hw_now, 0.05);
                    const auto dur = std::chrono::duration_cast<std::chrono::steady_clock::duration>(
                        std::chrono::duration<double>(std::max(0.0, wait_s)));
                    ctrl_cv_.wait_for(lk, dur, [&]() {
                        return stop_requested_.load(std::memory_order_acquire) ||
                               retuning_ || pause_tx_ ||
                               epoch_seq_.load(std::memory_order_acquire) != expected_epoch;
                    });
                }
            }
            return false;
        };

        while (!stop_requested_.load(std::memory_order_acquire)) {
            LiveNoiseParams p{};
            uint64_t cur_epoch = 0ULL;
            {
                std::unique_lock<std::mutex> lk(state_mtx_);
                const uint64_t seed_seq = seed_seq_.load(std::memory_order_acquire);
                if (seed_seq != seen_seed_seq) {
                    rng.Seed(current_seed_ ^ 0x43544D43ULL);
                    seen_seed_seq = seed_seq;
                }

                if (retuning_ || pause_tx_) {
                    lk.unlock();
                    close_continuous_if_open();
                    lk.lock();
                    tx_parked_ = true;
                    tx_idle_cv_.notify_all();
                    ctrl_cv_.wait(lk, [&]() {
                        return stop_requested_.load(std::memory_order_acquire) ||
                               (!retuning_ && !pause_tx_);
                    });
                    tx_parked_ = false;
                    need_reanchor = true;
                    continue;
                }

                cur_epoch = epoch_seq_.load(std::memory_order_acquire);
                p = params_;

                if (cur_epoch != seen_epoch) {
                    const bool keep_cont =
                        in_continuous_stream &&
                        IsWaveformActive(p) &&
                        (p.mode == WaveformMode::CONTINUOUS ||
                         (p.mode == WaveformMode::PERIODIC && p.duty_pct >= 100.0));
                    if (!keep_cont && in_continuous_stream) {
                        lk.unlock();
                        close_continuous_if_open();
                        lk.lock();
                    }
                    seen_epoch = cur_epoch;
                    need_ctmc_startup_coin = true;
                    if (!in_continuous_stream) {
                        need_reanchor = true;
                    }
                }

                if (!IsWaveformActive(p)) {
                    if (in_continuous_stream) {
                        lk.unlock();
                        close_continuous_if_open();
                        lk.lock();
                    }
                    tx_parked_ = true;
                    tx_idle_cv_.notify_all();
                    need_reanchor = true;
                    ctrl_cv_.wait(lk, [&]() {
                        return stop_requested_.load(std::memory_order_acquire) ||
                               retuning_ || pause_tx_ ||
                               epoch_seq_.load(std::memory_order_acquire) != seen_epoch;
                    });
                    tx_parked_ = false;
                    continue;
                }

                tx_parked_ = false;
            }

            const bool use_continuous =
                (p.mode == WaveformMode::CONTINUOUS) ||
                (p.mode == WaveformMode::PERIODIC && p.duty_pct >= 100.0);

            if (use_continuous) {
                if (!in_continuous_stream) {
                    cont_pool_idx = static_cast<size_t>(rng.NextU64() & pool_->Mask());
                    cont_quad = static_cast<uint8_t>(rng.NextU64() & 3ULL);
                    cont_sample_offset = 0U;
                    cont_rms_dbfs = p.rms_dbfs;

                    const double hw_now = sink_->GetTimeNowSec();
                    const double start_s = hw_now + lookahead_s;
                    const size_t total_hint = kChunkSamples * 1024U;
                    pool_->ExtractBurstChunk(
                        cont_pool_idx, cont_quad, 0U, kChunkSamples, total_hint,
                        p.rms_dbfs, ramp_samples, true, false, chunk_buf.data());

                    TxBurstMetadata md{};
                    md.has_time_spec = true;
                    md.time_spec_sec = start_s;
                    md.start_of_burst = true;
                    md.end_of_burst = false;
                    const size_t sent = sink_->SendBurst(chunk_buf.data(), kChunkSamples, md, 0.5);
                    counters_.samples_sent.fetch_add(sent, std::memory_order_relaxed);
                    counters_.bursts_sent.fetch_add(1U, std::memory_order_relaxed);
                    cont_sample_offset += sent;
                    next_tx_time_s = start_s + static_cast<double>(sent) / fs;
                    in_continuous_stream = true;
                } else {
                    if (!wait_until_tx_window(next_tx_time_s, cur_epoch)) {
                        continue;
                    }
                    cont_rms_dbfs = p.rms_dbfs;
                    pool_->ExtractBurstChunk(
                        cont_pool_idx, cont_quad, cont_sample_offset, kChunkSamples,
                        cont_sample_offset + kChunkSamples * 2U, p.rms_dbfs,
                        ramp_samples, false, false, chunk_buf.data());

                    TxBurstMetadata md{};
                    md.has_time_spec = false;
                    md.start_of_burst = false;
                    md.end_of_burst = false;
                    const size_t sent = sink_->SendBurst(chunk_buf.data(), kChunkSamples, md, 0.5);
                    counters_.samples_sent.fetch_add(sent, std::memory_order_relaxed);
                    cont_sample_offset += sent;
                    next_tx_time_s += static_cast<double>(sent) / fs;
                    const double hw_now = sink_->GetTimeNowSec();
                    if (next_tx_time_s < hw_now + 0.002) {
                        next_tx_time_s = hw_now + lookahead_s;
                    }
                }
                continue;
            }

            // Timed burst modes: PERIODIC or CTMC
            {
                const double hw_now = sink_->GetTimeNowSec();
                if (need_reanchor || next_tx_time_s < hw_now + 0.002) {
                    next_tx_time_s = hw_now + lookahead_s;
                    last_reanchor_hw_s = hw_now;
                    need_reanchor = false;
                } else if (hw_now - last_reanchor_hw_s >= cfg_.reanchor_sec) {
                    last_reanchor_hw_s = hw_now;
                }
            }

            const int64_t n_min_on = std::max<int64_t>(
                {1, std::llround(20.0e-6 * fs), static_cast<int64_t>(2U * ramp_samples)});
            const int64_t n_min_off = std::max<int64_t>(1, std::llround(10.0e-6 * fs));

            if (p.mode == WaveformMode::CTMC && need_ctmc_startup_coin) {
                need_ctmc_startup_coin = false;
                const double d = std::clamp(p.duty_pct / 100.0, 0.0, 1.0);
                if (d > 0.0 && d < 1.0 && p.mean_off_ms > 0.0) {
                    const double u0 = rng.NextUniform01();
                    if (u0 >= d) {
                        const double init_off_ms = rng.NextExponentialMs(p.mean_off_ms);
                        const int64_t n_init_off = std::max<int64_t>(
                            n_min_off, std::llround(init_off_ms * 1.0e-3 * fs));
                        next_tx_time_s += static_cast<double>(n_init_off) / fs;
                    }
                }
            }

            int64_t n_on = 0;
            int64_t n_off = 0;
            if (p.mode == WaveformMode::PERIODIC) {
                const int64_t n_period =
                    std::max<int64_t>(2, std::llround(p.period_ms * 1.0e-3 * fs));
                const double d = std::clamp(p.duty_pct / 100.0, 0.0, 1.0);
                n_on = std::llround(static_cast<double>(n_period) * d);
                if (n_period >= n_min_on + n_min_off) {
                    n_on = std::clamp(n_on, n_min_on, n_period - n_min_off);
                } else {
                    n_on = std::clamp<int64_t>(n_on, 1, n_period - 1);
                }
                n_off = n_period - n_on;
            } else {
                // CTMC
                const double d = std::clamp(p.duty_pct / 100.0, 0.0, 1.0);
                const double on_ms = rng.NextExponentialMs(p.mean_on_ms);
                n_on = std::max<int64_t>(n_min_on, std::llround(on_ms * 1.0e-3 * fs));
                if (d >= 1.0 || p.mean_off_ms <= 0.0) {
                    n_off = 0;
                } else {
                    const double off_ms = rng.NextExponentialMs(p.mean_off_ms);
                    n_off = std::max<int64_t>(n_min_off, std::llround(off_ms * 1.0e-3 * fs));
                }
            }

            if (!wait_until_tx_window(next_tx_time_s, cur_epoch)) {
                continue;
            }

            double burst_start_s = next_tx_time_s;
            if (!sink_->IsVirtualClock()) {
                const double hw_now = sink_->GetTimeNowSec();
                if (burst_start_s < hw_now + 0.0005) {
                    burst_start_s = hw_now + lookahead_s;
                }
            }

            const size_t burst_pool_idx = static_cast<size_t>(rng.NextU64() & pool_->Mask());
            const uint8_t burst_quad = static_cast<uint8_t>(rng.NextU64() & 3ULL);
            const size_t total_burst_samples = static_cast<size_t>(n_on);

            size_t offset = 0U;
            bool burst_emitted = false;
            while (offset < total_burst_samples) {
                if (offset > 0U &&
                    (stop_requested_.load(std::memory_order_acquire) ||
                     retuning_ || pause_tx_ ||
                     epoch_seq_.load(std::memory_order_acquire) != cur_epoch)) {
                    // Clean mid-burst abort with falling Hann taper + EOB
                    const size_t tail_len =
                        std::min<size_t>(std::max<size_t>(1U, ramp_samples),
                                         total_burst_samples - offset);
                    pool_->ExtractBurstChunk(
                        burst_pool_idx, burst_quad, offset, tail_len,
                        offset + tail_len, p.rms_dbfs, ramp_samples,
                        false, true, chunk_buf.data());
                    TxBurstMetadata md{};
                    md.has_time_spec = false;
                    md.start_of_burst = false;
                    md.end_of_burst = true;
                    const size_t sent = sink_->SendBurst(chunk_buf.data(), tail_len, md, 0.5);
                    counters_.samples_sent.fetch_add(sent, std::memory_order_relaxed);
                    break;
                }

                const size_t chunk_len = std::min(kChunkSamples, total_burst_samples - offset);
                const bool is_first = (offset == 0U);
                const bool is_last = (offset + chunk_len == total_burst_samples);

                pool_->ExtractBurstChunk(
                    burst_pool_idx, burst_quad, offset, chunk_len, total_burst_samples,
                    p.rms_dbfs, ramp_samples, is_first, is_last, chunk_buf.data());

                TxBurstMetadata md{};
                md.has_time_spec = is_first;
                md.time_spec_sec = is_first ? burst_start_s : 0.0;
                md.start_of_burst = is_first;
                md.end_of_burst = is_last;

                const size_t sent = sink_->SendBurst(chunk_buf.data(), chunk_len, md, 0.5);
                counters_.samples_sent.fetch_add(sent, std::memory_order_relaxed);
                if (sent > 0U) {
                    burst_emitted = true;
                }
                offset += chunk_len;
            }

            if (burst_emitted) {
                counters_.bursts_sent.fetch_add(1U, std::memory_order_relaxed);
            }
            next_tx_time_s = burst_start_s + static_cast<double>(n_on + n_off) / fs;
        }

        close_continuous_if_open();
        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            tx_parked_ = true;
            tx_idle_cv_.notify_all();
        }
    }

    void WriteCsvRow() {
        if (!csv_ofs_.is_open()) {
            return;
        }
        LiveNoiseParams p{};
        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            p = params_;
        }
        const double elapsed_s =
            static_cast<double>(NowMonotonicNs() - start_wall_ns_) * 1.0e-9;
        const double eff_gain = sink_ ? sink_->GetActualGainDb() : 0.0;
        const uint64_t bursts = counters_.bursts_sent.load(std::memory_order_relaxed);
        const uint64_t samples = counters_.samples_sent.load(std::memory_order_relaxed);
        const double eff_duty = ComputeEffectiveDutyPct(samples);

        csv_ofs_ << std::fixed << std::setprecision(3) << elapsed_s << ","
                 << WaveformModeToString(p.mode) << ","
                 << (p.muted ? 1 : 0) << ","
                 << std::setprecision(1) << p.freq_hz << ","
                 << std::setprecision(4) << p.gain_db << ","
                 << eff_gain << ","
                 << p.rms_dbfs << ","
                 << bursts << ","
                 << samples << ","
                 << eff_duty << ","
                 << counters_.underflows.load(std::memory_order_relaxed) << ","
                 << counters_.late_commands.load(std::memory_order_relaxed) << ","
                 << counters_.seq_errors.load(std::memory_order_relaxed) << ","
                 << counters_.watchdog_mutes.load(std::memory_order_relaxed) << "\n";
        csv_ofs_.flush();
    }

    void WriteSummaryJson() const {
        std::error_code ec;
        const std::filesystem::path p_out(cfg_.summary_json_path);
        if (!p_out.parent_path().empty()) {
            std::filesystem::create_directories(p_out.parent_path(), ec);
        }
        std::ofstream ofs(cfg_.summary_json_path, std::ios::out | std::ios::trunc);
        if (!ofs.is_open()) {
            return;
        }
        LiveNoiseParams p{};
        TuneReport tr{};
        {
            std::lock_guard<std::mutex> lk(state_mtx_);
            p = params_;
            tr = tune_report_;
        }
        const double elapsed_s =
            static_cast<double>(NowMonotonicNs() - start_wall_ns_) * 1.0e-9;
        const uint64_t samples = counters_.samples_sent.load(std::memory_order_relaxed);
        const double eff_duty = ComputeEffectiveDutyPct(samples);
        const double eff_gain = sink_ ? sink_->GetActualGainDb() : 0.0;

        ofs << std::fixed << std::setprecision(4)
            << "{\n"
            << "  \"elapsed_s\": " << elapsed_s << ",\n"
            << "  \"sink_kind\": \"" << json_lite::EscapeJson(cfg_.sink_kind) << "\",\n"
            << "  \"mode\": \"" << WaveformModeToString(p.mode) << "\",\n"
            << "  \"muted\": " << (p.muted ? "true" : "false") << ",\n"
            << "  \"channel\": " << p.wifi_channel << ",\n"
            << "  \"freq_hz\": " << std::setprecision(1) << p.freq_hz << ",\n"
            << "  \"lo_offset_hz\": " << cfg_.lo_offset_hz << ",\n"
            << "  \"actual_rf_freq_hz\": " << tr.actual_rf_freq_hz << ",\n"
            << "  \"actual_dsp_freq_hz\": " << tr.actual_dsp_freq_hz << ",\n"
            << "  \"actual_rate_hz\": " << tr.actual_rate_hz << ",\n"
            << "  \"actual_analog_bw_hz\": " << tr.actual_analog_bw_hz << ",\n"
            << "  \"noise_bw_hz\": " << cfg_.noise_bw_hz << ",\n"
            << "  \"gain_db\": " << std::setprecision(4) << p.gain_db << ",\n"
            << "  \"effective_gain_db\": " << eff_gain << ",\n"
            << "  \"rms_dbfs\": " << p.rms_dbfs << ",\n"
            << "  \"duty_pct\": " << p.duty_pct << ",\n"
            << "  \"mean_on_ms\": " << p.mean_on_ms << ",\n"
            << "  \"mean_off_ms\": " << p.mean_off_ms << ",\n"
            << "  \"period_ms\": " << p.period_ms << ",\n"
            << "  \"bursts_sent\": " << counters_.bursts_sent.load(std::memory_order_relaxed) << ",\n"
            << "  \"samples_sent\": " << samples << ",\n"
            << "  \"effective_duty_pct\": " << eff_duty << ",\n"
            << "  \"underflows\": " << counters_.underflows.load(std::memory_order_relaxed) << ",\n"
            << "  \"late_commands\": " << counters_.late_commands.load(std::memory_order_relaxed) << ",\n"
            << "  \"seq_errors\": " << counters_.seq_errors.load(std::memory_order_relaxed) << ",\n"
            << "  \"clipped_pool_samples\": "
            << counters_.clipped_pool_samples.load(std::memory_order_relaxed) << ",\n"
            << "  \"ctrl_cmds_ok\": " << counters_.ctrl_cmds_ok.load(std::memory_order_relaxed) << ",\n"
            << "  \"ctrl_cmds_err\": " << counters_.ctrl_cmds_err.load(std::memory_order_relaxed) << ",\n"
            << "  \"watchdog_mutes\": " << counters_.watchdog_mutes.load(std::memory_order_relaxed) << ",\n"
            << "  \"lo_locked\": " << (tr.lo_locked ? "true" : "false") << "\n"
            << "}\n";
        ofs.flush();
    }

    B210AppConfig                   cfg_;
    LiveNoiseParams                 params_;
    std::unique_ptr<IB210RadioSink> sink_;
    std::unique_ptr<AwgnDspPool>    pool_;
    TuneReport                      tune_report_{};

    mutable std::mutex              lifecycle_mtx_;
    mutable std::mutex              state_mtx_;
    mutable std::mutex              hw_mtx_;
    std::condition_variable         ctrl_cv_;
    std::condition_variable         tx_idle_cv_;

    int                             ctrl_fd_ = -1;
    int                             ctrl_wake_pipe_[2] = {-1, -1};
    uint16_t                        bound_ctrl_port_ = 0U;
    bool                            started_ = false;
    std::atomic<bool>               running_{false};
    std::atomic<bool>               stop_requested_{false};
    bool                            retuning_ = false;
    bool                            pause_tx_ = false;
    bool                            tx_parked_ = false;

    std::atomic<uint64_t>           epoch_seq_{1};
    std::atomic<uint64_t>           seed_seq_{0};
    uint64_t                        current_seed_ = 0x53444E42323130ULL;

    uint64_t                        start_wall_ns_ = 0ULL;
    uint64_t                        stats_reset_wall_ns_ = 0ULL;
    double                          stats_reset_sink_s_ = 0.0;
    bool                            has_final_sink_time_ = false;
    double                          final_sink_time_s_ = 0.0;
    std::atomic<uint64_t>           last_lease_refresh_ns_{0};

    AtomicCounters                  counters_{};
    std::ofstream                   csv_ofs_;

    std::thread                     tx_thread_;
    std::thread                     ctrl_thread_;
    std::thread                     monitor_thread_;
};

}  // namespace sdn_testbed::rf

#endif  // SDN_TESTBED_B210_AWGN_ENGINE_HPP
