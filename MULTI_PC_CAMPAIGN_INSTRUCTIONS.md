# Stage 4 Multi-PC Distributed NS-3.40 v4 Campaign Instructions

This guide splits the **2,550** Stage 4 (`900 s` post-warmup + `15 s` warmup = `915 s` sim) NS-3.40 flagship runs across **3 Ubuntu 24.04 PCs** (10 disjoint CRN seeds each = 1/3 per machine), while keeping every architecture of a given seed on the same CPU and guaranteeing **zero git merge conflicts**.

---

## Quick Start (User)

### 1. Run Once in a Terminal on PC 3 (Xeon) and PC 2 (i9)
Run this `sudo` command yourself so Antigravity never blocks on a password prompt, and confirm SSH push access to `git@github.com:mr10abb/SDN_WiFi_Multicast_FEC.git`:

```bash
sudo apt-get update && sudo apt-get install -y \
  git build-essential gcc g++ cmake ninja-build ccache pkg-config \
  autoconf automake libtool mawk time \
  python3 python3-pip python3-venv \
  libboost-all-dev libeigen3-dev libgsl-dev libsqlite3-dev libxml2-dev \
  power-profiles-daemon

if [ ! -d "$HOME/SDN_WiFi_Multicast_FEC/.git" ]; then
  git clone git@github.com:mr10abb/SDN_WiFi_Multicast_FEC.git "$HOME/SDN_WiFi_Multicast_FEC"
fi
```

*(PC 1 / `i7` laptop already has all packages and NS-3.40 built.)*

### 2. One-Line `/goal` Prompt for Each Antigravity Instance
- **PC 3 (Xeon Workstation Desktop):**
  ```text
  /goal Read MULTI_PC_CAMPAIGN_INSTRUCTIONS.md and execute the PC 3 (Xeon Workstation Desktop) section end-to-end.
  ```
- **PC 2 (i9 Laptop):**
  ```text
  /goal Read MULTI_PC_CAMPAIGN_INSTRUCTIONS.md and execute the PC 2 (i9 Laptop) section end-to-end.
  ```
- **PC 1 (i7 Laptop — already built):**
  ```text
  /goal Read MULTI_PC_CAMPAIGN_INSTRUCTIONS.md and execute the PC 1 (i7 Laptop) section end-to-end.
  ```

---

## 3-Way Disjoint Partition (`2,550` Total = `52` Banked on `master` + `2,498` Remaining)

| Device | Git Branch | Assigned Seeds (`10` each, disjoint `101..130`) | Banked on `master` | Remaining Jobs | Workers |
|---|---|---|---:|---:|---|
| **PC 1 (`i7-12700H` laptop)** | `v4-results-i7` | `101 104 106 111 114 116 119 122 125 128` | `48` | **`802`** | `19` (`2×6P + 7E`) |
| **PC 2 (`i9` laptop)** | `v4-results-i9` | `102 105 107 109 112 117 120 123 126 129` | `4` | **`846`** | `$(nproc) - 1` |
| **PC 3 (`Xeon` desktop)** | `v4-results-xeon` | `103 108 110 113 115 118 121 124 127 130` | `0` | **`850`** | `$(nproc) - 1` |

*All 3 machines use `--tier full17 --smart-figure-order`, so `n=1 → n=3 → Wave 1 n=5 → Wave 2 n=10 → Wave 3 n=15 → Full n=30` figures fill progressively in lockstep. All 52 CSV pairs already on `origin/master` are auto-skipped cleanly by resume logic.*

---

## Mandatory Agent Operating Rules (All 3 PCs)

1. **Read-only boundaries:** NEVER modify `read_only/`, `mathematical_model/`, `mathematical_model_v2/`, `mathematical_model_v3/`, `mathematical_model_v4/`, `matlab_v2/`, `matlab_v3/`, `matlab_v4/`, `scenarios_v4/`, `physical_testbed/`, `ns-3/experiments/results{,_v2,_v3}/`, or `ns-3/ns-3.40/contrib/sdn-multicast-fec/examples/run-journal1-experiment.cc`.
2. **Conflict-free git commits (CRITICAL):** On every 2-hour checkpoint and at completion, **ONLY** stage raw CSV files:
   ```bash
   git add ns-3/experiments/results_v4/raw/*.csv
   ```
   **NEVER** stage or commit `campaign_progress.json`, `campaign_jobs.jsonl`, `campaign_jobs_pre_fix.jsonl`, `ns3_v4_exp*_waves.csv`, `ns-3/ns-3.40`, or any source file on a shard branch. Raw CSV filenames are globally unique per `(exp_id, seed, arch)`.
3. **2-hour check-ins via `schedule` (no polling):** Use Antigravity's `schedule` tool with `DurationSeconds=7200` and `TimerCondition="<conversation-id>/<campaign-task-id>"` — **NEVER** `TimerCondition="any"` (so user chat messages don't cancel check-ins) and **NEVER** shell `sleep` loops.
4. **Safe interruption / cleanup:** If you ever need to pause or stop a campaign run, send `SIGINT` to `run_v4_15min_flagship_campaign.py` via a Python `/proc` PID scan (NEVER unescaped `pkill -f`), verify `0` `ns3.40-run-v4-experiment-optimized` processes remain, and clear `ns-3/experiments/results_v4/raw/.tmp/*`.
5. **No unrequested `configure`/`clean` once built:** Only run `./ns3 configure` during initial setup on PC 2 and PC 3.
6. **SSH-safe sleep inhibit:** Wrap launches with:
   ```bash
   INHIBIT=()
   systemd-inhibit --what=idle:sleep --why="NS-3 v4" true 2>/dev/null && INHIBIT=(systemd-inhibit --what=idle:sleep --why="NS-3 v4 shard")
   ```
   On laptops (PC 1 & PC 2), add `handle-lid-switch` if supported:
   ```bash
   INHIBIT=()
   if systemd-inhibit --what=idle:sleep:handle-lid-switch --why="NS-3 v4" true 2>/dev/null; then
     INHIBIT=(systemd-inhibit --what=idle:sleep:handle-lid-switch --why="NS-3 v4 shard")
   elif systemd-inhibit --what=idle:sleep --why="NS-3 v4" true 2>/dev/null; then
     INHIBIT=(systemd-inhibit --what=idle:sleep --why="NS-3 v4 shard")
   fi
   ```
7. **2-hour checkpoint routine (all 3 PCs):**
   - Inspect background task status and read `ns-3/experiments/results_v4/campaign_progress.json`.
   - Verify `failed == 0`. (If `failed > 0`, investigate `campaign_jobs.jsonl` stderr immediately before continuing.)
   - Commit & push newly banked raw CSVs to your shard branch (`<BRANCH>`).
   - Report concisely: UTC time, elapsed hours, `done/850` (`ok` + `skipped`), `failed`, milestone status & ETAs, empirical throughput (`sim_s/wall_s`), peak RSS, and pushed commit hash.
   - Re-arm `schedule(DurationSeconds=7200, TimerCondition="<conversation-id>/<campaign-task-id>", ...)` and stop calling tools.
8. **Completion criteria:** Only emit `<!-- GOAL_COMPLETE -->` after `850/850` jobs for your shard are valid on disk with `failed == 0`, `0` `NaN`/`Inf`, and the final `git push origin <BRANCH>` succeeds.

---

## PC 3 (Xeon Workstation Desktop)

- **Branch:** `v4-results-xeon`
- **Seeds:** `103 108 110 113 115 118 121 124 127 130` (`850` remaining jobs)

### Step 1 — Create & Verify Branch Upstream
```bash
set -e
REPO="${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
if [ ! -d "$REPO/.git" ]; then
  git clone git@github.com:mr10abb/SDN_WiFi_Multicast_FEC.git "$REPO"
fi
cd "$REPO"
git fetch origin
git checkout -B v4-results-xeon origin/master
git push -u origin v4-results-xeon
```

### Step 2 — Reconstruct, Build & Verify NS-3.40 (`TestV1–TestV10`)
```bash
set -e
cd "${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
rm -rf ns-3/ns-3.40
git clone --branch ns-3.40 --depth 1 https://gitlab.com/nsnam/ns-3-dev.git ns-3/ns-3.40
cd ns-3/ns-3.40
git config user.name "NS3 Builder"
git config user.email "builder@local"
git am ../0001-*.patch ../0002-*.patch ../0003-*.patch ../0004-*.patch

git clone --branch 5.2.3 --depth 1 https://github.com/ljerezchaves/ofswitch13.git contrib/ofswitch13
python3 - <<'PY'
from pathlib import Path
p = Path("contrib/ofswitch13/CMakeLists.txt")
t = p.read_text()
needle = "add_definitions(-DNS3_OFSWITCH13)"
fix = (
    needle
    + "\ninclude(CheckSymbolExists)"
    + "\ncheck_symbol_exists(strlcpy \"string.h\" SYSTEM_HAS_STRLCPY)"
    + "\nif(SYSTEM_HAS_STRLCPY)"
    + "\n  add_definitions(-DHAVE_STRLCPY=1)"
    + "\nendif()"
)
if "SYSTEM_HAS_STRLCPY" not in t:
    assert needle in t, "Expected add_definitions(-DNS3_OFSWITCH13) not found"
    p.write_text(t.replace(needle, fix, 1))
PY

./ns3 configure -d optimized --enable-examples --enable-tests -- \
  -DNS3_NATIVE_OPTIMIZATIONS=ON \
  -DNS3_FILTER_MODULE_EXAMPLES_AND_TESTS="sdn-multicast-fec;ofswitch13;csma"
./ns3 build -j"$(nproc)"
LD_LIBRARY_PATH="$PWD/build/lib" ./build/utils/ns3.40-test-runner-optimized --suite=sdn-multicast-fec
```
Confirm `PASS sdn-multicast-fec` (`TestV1`–`TestV10`, `10/10 PASS`) before proceeding.

### Step 3 — Launch Xeon Shard in Background
```bash
cd "${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
powerprofilesctl set performance 2>/dev/null || true
WORKERS=$(( $(nproc) > 2 ? $(nproc) - 1 : $(nproc) ))
INHIBIT=()
systemd-inhibit --what=idle:sleep --why="NS-3 v4" true 2>/dev/null && INHIBIT=(systemd-inhibit --what=idle:sleep --why="NS-3 v4 Xeon shard")
"${INHIBIT[@]}" python3 -u ns-3/experiments/run_v4_15min_flagship_campaign.py \
  --seeds 103 108 110 113 115 118 121 124 127 130 \
  --tier full17 --smart-figure-order --workers "$WORKERS" \
  2>&1 | tee -a ns-3/experiments/results_v4/campaign_console.log
```

### Step 4 — Every 2 Hours (`schedule`) & Final Push
```bash
cd "${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
git add ns-3/experiments/results_v4/raw/*.csv
if ! git diff --cached --quiet; then
  CNT=$(ls -1 ns-3/experiments/results_v4/raw/*_summary.csv | wc -l)
  git commit -m "Xeon shard checkpoint: ${CNT} valid 900s pairs banked"
  git push origin v4-results-xeon
fi
```

---

## PC 2 (i9 Laptop)

- **Branch:** `v4-results-i9`
- **Seeds:** `102 105 107 109 112 117 120 123 126 129` (`4` already banked on `master` + `846` remaining = `850`)

### Step 1 — Create & Verify Branch Upstream
```bash
set -e
REPO="${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
if [ ! -d "$REPO/.git" ]; then
  git clone git@github.com:mr10abb/SDN_WiFi_Multicast_FEC.git "$REPO"
fi
cd "$REPO"
git fetch origin
git checkout -B v4-results-i9 origin/master
git push -u origin v4-results-i9
```

### Step 2 — Reconstruct, Build & Verify NS-3.40 (`TestV1–TestV10`)
```bash
set -e
cd "${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
rm -rf ns-3/ns-3.40
git clone --branch ns-3.40 --depth 1 https://gitlab.com/nsnam/ns-3-dev.git ns-3/ns-3.40
cd ns-3/ns-3.40
git config user.name "NS3 Builder"
git config user.email "builder@local"
git am ../0001-*.patch ../0002-*.patch ../0003-*.patch ../0004-*.patch

git clone --branch 5.2.3 --depth 1 https://github.com/ljerezchaves/ofswitch13.git contrib/ofswitch13
python3 - <<'PY'
from pathlib import Path
p = Path("contrib/ofswitch13/CMakeLists.txt")
t = p.read_text()
needle = "add_definitions(-DNS3_OFSWITCH13)"
fix = (
    needle
    + "\ninclude(CheckSymbolExists)"
    + "\ncheck_symbol_exists(strlcpy \"string.h\" SYSTEM_HAS_STRLCPY)"
    + "\nif(SYSTEM_HAS_STRLCPY)"
    + "\n  add_definitions(-DHAVE_STRLCPY=1)"
    + "\nendif()"
)
if "SYSTEM_HAS_STRLCPY" not in t:
    assert needle in t, "Expected add_definitions(-DNS3_OFSWITCH13) not found"
    p.write_text(t.replace(needle, fix, 1))
PY

./ns3 configure -d optimized --enable-examples --enable-tests -- \
  -DNS3_NATIVE_OPTIMIZATIONS=ON \
  -DNS3_FILTER_MODULE_EXAMPLES_AND_TESTS="sdn-multicast-fec;ofswitch13;csma"
./ns3 build -j"$(nproc)"
LD_LIBRARY_PATH="$PWD/build/lib" ./build/utils/ns3.40-test-runner-optimized --suite=sdn-multicast-fec
```
Confirm `PASS sdn-multicast-fec` (`TestV1`–`TestV10`, `10/10 PASS`) before proceeding.

### Step 3 — Launch i9 Shard in Background
```bash
cd "${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
powerprofilesctl set performance 2>/dev/null || true
WORKERS=$(( $(nproc) > 2 ? $(nproc) - 1 : $(nproc) ))
INHIBIT=()
if systemd-inhibit --what=idle:sleep:handle-lid-switch --why="NS-3 v4" true 2>/dev/null; then
  INHIBIT=(systemd-inhibit --what=idle:sleep:handle-lid-switch --why="NS-3 v4 i9 shard")
elif systemd-inhibit --what=idle:sleep --why="NS-3 v4" true 2>/dev/null; then
  INHIBIT=(systemd-inhibit --what=idle:sleep --why="NS-3 v4 i9 shard")
fi
"${INHIBIT[@]}" python3 -u ns-3/experiments/run_v4_15min_flagship_campaign.py \
  --seeds 102 105 107 109 112 117 120 123 126 129 \
  --tier full17 --smart-figure-order --workers "$WORKERS" \
  2>&1 | tee -a ns-3/experiments/results_v4/campaign_console.log
```

### Step 4 — Every 2 Hours (`schedule`) & Final Push
```bash
cd "${REPO_DIR:-$HOME/SDN_WiFi_Multicast_FEC}"
git add ns-3/experiments/results_v4/raw/*.csv
if ! git diff --cached --quiet; then
  CNT=$(ls -1 ns-3/experiments/results_v4/raw/*_summary.csv | wc -l)
  git commit -m "i9 shard checkpoint: ${CNT} valid 900s pairs banked"
  git push origin v4-results-i9
fi
```

---

## PC 1 (i7 Laptop — Already Built)

- **Branch:** `v4-results-i7`
- **Seeds:** `101 104 106 111 114 116 119 122 125 128` (`48` already banked on `master` + `802` remaining = `850`)
- **Workers:** `19` (`2×6` P-core hyperthreads + `7` E-cores, keeping `1` E-core free for OS responsiveness)

### Step 1 — Create & Verify Branch Upstream + Binary Check
```bash
set -e
cd /home/mr14aco/SDN_WiFi_Multicast_FEC
git fetch origin
git checkout -B v4-results-i7 origin/master
git push -u origin v4-results-i7
test -x ns-3/ns-3.40/build/contrib/sdn-multicast-fec/examples/ns3.40-run-v4-experiment-optimized
```

### Step 2 — Launch i7 Shard in Background
```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC
powerprofilesctl set performance 2>/dev/null || true
INHIBIT=()
if systemd-inhibit --what=idle:sleep:handle-lid-switch --why="NS-3 v4" true 2>/dev/null; then
  INHIBIT=(systemd-inhibit --what=idle:sleep:handle-lid-switch --why="NS-3 v4 i7 shard")
elif systemd-inhibit --what=idle:sleep --why="NS-3 v4" true 2>/dev/null; then
  INHIBIT=(systemd-inhibit --what=idle:sleep --why="NS-3 v4 i7 shard")
fi
"${INHIBIT[@]}" python3 -u ns-3/experiments/run_v4_15min_flagship_campaign.py \
  --seeds 101 104 106 111 114 116 119 122 125 128 \
  --tier full17 --smart-figure-order --workers 19 \
  2>&1 | tee -a ns-3/experiments/results_v4/campaign_console.log
```

### Step 3 — Every 2 Hours (`schedule`) & Final Push
```bash
cd /home/mr14aco/SDN_WiFi_Multicast_FEC
git add ns-3/experiments/results_v4/raw/*.csv
if ! git diff --cached --quiet; then
  CNT=$(ls -1 ns-3/experiments/results_v4/raw/*_summary.csv | wc -l)
  git commit -m "i7 shard checkpoint: ${CNT} valid 900s pairs banked"
  git push origin v4-results-i7
fi
```

---

## Merging All 3 Branches & Aggregating Wave CSVs (Anytime / Final)

Because each shard branch only commits disjoint `ns-3/experiments/results_v4/raw/*.csv` files, merging is conflict-free at any point (mid-campaign or upon completion):

```bash
cd "$HOME/SDN_WiFi_Multicast_FEC"
git fetch origin
git checkout master
git pull origin master
git merge --no-edit origin/v4-results-i7 origin/v4-results-i9 origin/v4-results-xeon
python3 ns-3/experiments/run_v4_15min_flagship_campaign.py \
  --wave full30 --tier full17 --aggregate-only
```

All 10 Student-$t$ 95% CI wave CSVs (`ns3_v4_exp{1..5}_{summary,timeseries}_waves.csv`) will regenerate cleanly under `ns-3/experiments/results_v4/`.
