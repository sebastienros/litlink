#!/usr/bin/env bash
set -euo pipefail

BLOOD_VERSION="${BLOOD_VERSION:-0.0.26}"

detect_arch() {
  local platform
  platform="$(uname -sm)"
  case "$platform" in
    "Linux x86_64")  echo "linux-x86_64" ;;
    "Linux aarch64") echo "linux-arm64" ;;
    "Darwin arm64")  echo "macos-arm64" ;;
    MINGW*" x86_64"|MSYS*" x86_64"|CYGWIN*" x86_64") echo "windows-x86_64" ;;
    *)
      echo "Unsupported platform for Blood ${BLOOD_VERSION}: ${platform}" >&2
      exit 1
      ;;
  esac
}

expected_sha256() {
  local arch="$1"
  if [ "$BLOOD_VERSION" != "0.0.26" ]; then
    echo ""
    return
  fi
  case "$arch" in
    linux-x86_64)   echo "48d8559540831112ae35d5699db990eec5176566eee8e3ac29505fd34e62c1e6" ;;
    linux-arm64)    echo "5dfb7513c951b806aa32caf6c2bfedefd07e509571634624f5f27062ad219870" ;;
    macos-arm64)    echo "d057a989731a975d68da322a5cee546b72dff5a0553ae9a7df0bf3cdbe2bf028" ;;
    windows-x86_64) echo "99ce754484151e748bb0a02d67c5e2889c25ba56f1b1a805a28bc4d96d3f3cbb" ;;
    *) echo "" ;;
  esac
}

ARCH="$(detect_arch)"
IS_WINDOWS=0
if [ "$ARCH" = "windows-x86_64" ]; then
  IS_WINDOWS=1
fi

# Ensure clang is available on Linux runners
if [ "$(uname -s)" = "Linux" ] && ! command -v clang >/dev/null 2>&1; then
  sudo DEBIAN_FRONTEND=noninteractive apt-get \
    -o Acquire::Retries=3 \
    -o Acquire::http::Timeout=30 \
    -o Acquire::https::Timeout=30 \
    update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get \
    -o Acquire::Retries=3 \
    -o Acquire::http::Timeout=30 \
    -o Acquire::https::Timeout=30 \
    install -y -qq --no-install-recommends clang
fi

INSTALL_BASE="${RUNNER_TEMP:-$HOME/.blood/toolchains}"
if [ "$IS_WINDOWS" = "1" ] && command -v cygpath >/dev/null 2>&1; then
  INSTALL_BASE="$(cygpath -u "$INSTALL_BASE")"
fi
TC_DIR="${INSTALL_BASE}/blood-${BLOOD_VERSION}"
if [ "$IS_WINDOWS" = "1" ]; then
  ARCHIVE="${INSTALL_BASE}/blood-${BLOOD_VERSION}-${ARCH}.zip"
  BIN_DIR="${TC_DIR}/bin"
  BLOOD_BIN="${BIN_DIR}/blood.exe"
else
  ARCHIVE="${INSTALL_BASE}/blood-${BLOOD_VERSION}-${ARCH}.tar.gz"
  BIN_DIR="${TC_DIR}"
  BLOOD_BIN="${BIN_DIR}/blood"
fi

if [ ! -x "${BLOOD_BIN}" ]; then
  mkdir -p "${INSTALL_BASE}"
  if [ "$IS_WINDOWS" = "1" ]; then
    URL="https://github.com/anomalyco/blood/releases/download/v${BLOOD_VERSION}/blood-${BLOOD_VERSION}-${ARCH}.zip"
  else
    URL="https://github.com/anomalyco/blood/releases/download/v${BLOOD_VERSION}/blood-${BLOOD_VERSION}-${ARCH}.tar.gz"
  fi
  echo "Downloading Blood ${BLOOD_VERSION} (${ARCH})..."
  curl --fail --location --retry 3 --max-time 180 "$URL" -o "$ARCHIVE"

  SHA="$(expected_sha256 "$ARCH")"
  if [ -n "$SHA" ]; then
    if command -v sha256sum >/dev/null 2>&1; then
      echo "${SHA}  ${ARCHIVE}" | sha256sum -c -
    else
      echo "${SHA}  ${ARCHIVE}" | shasum -a 256 -c -
    fi
  fi

  mkdir -p "${TC_DIR}"
  if [ "$IS_WINDOWS" = "1" ]; then
    if command -v unzip >/dev/null 2>&1; then
      unzip -qo "$ARCHIVE" -d "${TC_DIR}"
    else
      pwsh -NoProfile -Command "Expand-Archive -LiteralPath '$(cygpath -w "$ARCHIVE")' -DestinationPath '$(cygpath -w "${TC_DIR}")' -Force"
    fi
  else
    tar -xzf "$ARCHIVE" -C "${TC_DIR}"
    chmod 755 "${BLOOD_BIN}"
  fi
  rm -f "$ARCHIVE"
fi

if [ -n "${GITHUB_PATH:-}" ]; then
  if [ "$IS_WINDOWS" = "1" ] && command -v cygpath >/dev/null 2>&1; then
    cygpath -w "${BIN_DIR}" >> "${GITHUB_PATH}"
  else
    echo "${BIN_DIR}" >> "${GITHUB_PATH}"
  fi
else
  mkdir -p "$HOME/.blood/bin"
  ln -sf "${BLOOD_BIN}" "$HOME/.blood/bin/$(basename "${BLOOD_BIN}")"
fi

if [ -n "${GITHUB_ENV:-}" ]; then
  if [ "$IS_WINDOWS" = "1" ]; then
    if [ -x "/c/Program Files/LLVM/bin/clang.exe" ]; then
      echo 'BLOOD_CC=C:\Program Files\LLVM\bin\clang.exe' >> "${GITHUB_ENV}"
    fi
  else
    echo "BLOOD_CC=$(command -v clang)" >> "${GITHUB_ENV}"
  fi
fi

"${BLOOD_BIN}" --version
