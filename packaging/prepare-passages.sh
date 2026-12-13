#!/bin/bash
set -euo pipefail
[[ "$RUNNER_ENVIRONMENT" == github-hosted && "$RUNNER_OS" == macOS ]]
[[ "$GITHUB_REPOSITORY" == pranjalbhatia710/prose-bar-mac ]]
/usr/bin/python3 -m venv "$RUNNER_TEMP/reader"
source "$RUNNER_TEMP/reader/bin/activate"
python -m pip install --only-binary=:all: -q pyarrow==18.1.0 'numpy<2.1' imageio-ffmpeg==0.6.0
python -B benchmarks/passages.py
