# CPU default. For GPU use a compatible NVIDIA CUDA devel image and ENABLE_CUDA=ON.
ARG BASE_IMAGE=ubuntu:24.04
FROM ${BASE_IMAGE} AS build
ARG ENABLE_CUDA=OFF
ARG CUDA_ARCHITECTURES=75;80;86;89;90
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl cmake build-essential libssl-dev && rm -rf /var/lib/apt/lists/*
WORKDIR /src
# Release b11199. Verify the entire source archive before extraction.
RUN --mount=type=secret,id=build_ca,target=/etc/ssl/certs/ca-certificates.crt \
    curl -fsSL --proto '=https' --proto-redir '=https' --max-time 300 \
        https://codeload.github.com/ggml-org/llama.cpp/tar.gz/86a24a182bd3c6c877aaf3734d99f9a1820f8cbd -o source.tar.gz && \
    echo "9bb842413958dc0e2be0aabd7876bfd723e8453c812f4f842ba1a778931e3cec  source.tar.gz" | sha256sum -c - && \
    mkdir llama.cpp && tar -xzf source.tar.gz --strip-components=1 -C llama.cpp && rm source.tar.gz
RUN --network=none cmake -S llama.cpp -B build -DCMAKE_BUILD_TYPE=Release -DGGML_CUDA=${ENABLE_CUDA} \
    "-DCMAKE_CUDA_ARCHITECTURES=${CUDA_ARCHITECTURES}" -DGGML_NATIVE=OFF \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=ON \
    -DLLAMA_OPENSSL=OFF -DLLAMA_SUBPROCESS=OFF -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF -DBUILD_SHARED_LIBS=OFF && \
    cmake --build build --target llama-server -j 2
COPY gguf_guard.cpp gpu_guard.cu ./
RUN g++ -std=c++20 -O2 gguf_guard.cpp -o gguf-guard -lcrypto && \
    mkdir -p /src/gpu-tools && \
    if [ "$ENABLE_CUDA" = ON ]; then nvcc -std=c++17 -O2 gpu_guard.cu -o /src/gpu-tools/gpu-guard; fi
FROM ${BASE_IMAGE}
RUN apt-get update && apt-get install -y --no-install-recommends python3 python3-aiohttp libssl3t64 util-linux libgomp1 libstdc++6 && rm -rf /var/lib/apt/lists/*
COPY --from=build /src/build/bin/ /opt/llama/bin/
COPY --from=build /src/gguf-guard /opt/thinkframe/gguf-guard
COPY --from=build /src/gpu-tools/ /opt/thinkframe/gpu-tools/
COPY --chmod=0444 llama_pool.py /opt/thinkframe/llama_pool.py
COPY --chmod=0444 entrypoint.sh /opt/thinkframe/entrypoint.sh
USER 65532:65532
ENTRYPOINT ["/bin/sh", "/opt/thinkframe/entrypoint.sh"]
