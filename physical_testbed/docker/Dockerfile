FROM ubuntu:24.04

ARG TESTBED_X86_ARCH=x86-64-v3
ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        g++ \
        g++-aarch64-linux-gnu \
        cmake \
        ninja-build \
        libeigen3-dev \
        file \
        python3 \
        python3-venv \
        python3-pip \
        python3-numpy \
        mininet \
        openvswitch-switch \
        python3-openvswitch \
        iproute2 \
        net-tools \
        cgroup-tools \
        socat \
        sudo \
        iputils-ping \
        ethtool \
        iptables \
        iperf3 \
        tcpdump \
        tshark \
        chrony \
        openssh-client \
        procps \
        psmisc \
        ca-certificates \
    && rm -rf /var/lib/apt/lists/*

RUN python3 -m venv --system-site-packages /opt/sdn_fec_venv \
    && /opt/sdn_fec_venv/bin/pip install --no-cache-dir os-ken==5.0.0 pytest

RUN apt-get update && apt-get install -y --no-install-recommends \
        ffmpeg \
    && rm -rf /var/lib/apt/lists/*

ENV PYTHONDONTWRITEBYTECODE=1

ENV PATH="/opt/sdn_fec_venv/bin:${PATH}"
ENV TESTBED_X86_ARCH=${TESTBED_X86_ARCH}

COPY mathematical_model_v3/verify_model_v3.py /workspace/mathematical_model_v3/verify_model_v3.py
COPY physical_testbed/ /workspace/physical_testbed/

RUN bash /workspace/physical_testbed/wireshark/install_wireshark_plugin.sh

RUN cmake -S /workspace/physical_testbed -B /workspace/physical_testbed/build-x86_64 -G Ninja -DTESTBED_X86_ARCH=${TESTBED_X86_ARCH} \
    && cmake --build /workspace/physical_testbed/build-x86_64 \
    && cmake -S /workspace/physical_testbed -B /workspace/physical_testbed/build-aarch64 -G Ninja -DCMAKE_TOOLCHAIN_FILE=/workspace/physical_testbed/toolchain-aarch64.cmake \
    && cmake --build /workspace/physical_testbed/build-aarch64 \
    && ctest --test-dir /workspace/physical_testbed/build-x86_64 --output-on-failure \
    && mkdir -p /opt/sdn_fec_prebuilt \
    && cp -a /workspace/physical_testbed/build-x86_64 /workspace/physical_testbed/build-aarch64 /opt/sdn_fec_prebuilt/

WORKDIR /workspace
ENTRYPOINT ["/workspace/physical_testbed/docker/entrypoint.sh"]
CMD ["self-test"]
