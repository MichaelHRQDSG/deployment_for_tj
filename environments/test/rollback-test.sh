#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

echo "仅停止 mini-test 应用；SQL Server 和数据卷保持运行。"
"${SCRIPT_DIR}/test-compose.sh" stop backend admin eap
"${SCRIPT_DIR}/test-compose.sh" ps
