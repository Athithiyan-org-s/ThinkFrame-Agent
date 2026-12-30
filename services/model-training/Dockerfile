FROM python:3.13-slim
WORKDIR /app
COPY requirements.txt .
ARG TORCH_VARIANT=cpu
RUN --mount=type=secret,id=build_ca,target=/etc/ssl/certs/ca-certificates.crt \
    case "$TORCH_VARIANT" in cpu|cu128) ;; *) exit 2 ;; esac && \
    python -m pip install --no-cache-dir --index-url "https://download.pytorch.org/whl/$TORCH_VARIANT" torch==2.9.1 && \
    python -m pip install --no-cache-dir -r requirements.txt
COPY --chmod=0444 train.py provenance.py admission.py checkpoint.py managed_training.py training_server.py ./
ENV HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1 HOME=/tmp PYTHONDONTWRITEBYTECODE=1
USER 65532:65532
ENTRYPOINT ["python", "/app/train.py"]
