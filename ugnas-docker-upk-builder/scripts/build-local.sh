#!/usr/bin/env bash
///
/// build-local.sh
/// 描述：本地构建 Docker 镜像并打包为 UGOS Pro UPK 安装包
/// 作者：AI Generated
/// 创建日期：2026-05-28
/// 最后修改：2026-05-28
///
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

UGCLI_VERSION="${UGCLI_VERSION:-v1.1.0.12}"
UGCLI_URL="https://osswaf.ugnas.com/pro/ugcli/download/ugcli-${UGCLI_VERSION}-linux-amd64"

APP_ID="${APP_ID:-}"
APP_VERSION="${APP_VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
DOCKER_IMAGE="${DOCKER_IMAGE:-}"
DOCKERFILE_PATH="${DOCKERFILE_PATH:-Dockerfile}"
BUILD_CONTEXT="${BUILD_CONTEXT:-.}"
PROJECT_YAML="${PROJECT_YAML:-project.yaml}"
COMPOSE_YAML="${COMPOSE_YAML:-docker-compose.yaml}"
ICON_PATH="${ICON_PATH:-icon.png}"
TARGET_ARCH="${TARGET_ARCH:-all}"
SKIP_BUILD="${SKIP_BUILD:-false}"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

check_dependencies() {
    local missing=()

    if ! command -v docker &>/dev/null; then
        missing+=("docker")
    fi

    if ! command -v yq &>/dev/null; then
        missing+=("yq")
    fi

    if [ ${#missing[@]} -ne 0 ]; then
        log_error "Missing required dependencies: ${missing[*]}"
        log_error "Please install them before running this script."
        exit 1
    fi

    log_info "All dependencies satisfied"
}

install_ugcli() {
    if command -v ugcli &>/dev/null; then
        log_info "ugcli already installed: $(ugcli --version 2>&1 || true)"
        return 0
    fi

    log_info "Downloading ugcli from ${UGCLI_URL}..."
    curl -fSL -o /tmp/ugcli "${UGCLI_URL}"
    chmod +x /tmp/ugcli
    sudo mv /tmp/ugcli /usr/local/bin/ugcli
    log_info "ugcli installed: $(ugcli --version 2>&1 || true)"
}

load_config() {
    if [ -z "${APP_ID}" ]; then
        APP_ID=$(yq '.app_id' "${PROJECT_YAML}" 2>/dev/null || echo "")
    fi

    if [ -z "${DOCKER_IMAGE}" ]; then
        DOCKER_IMAGE=$(yq '.services.app.image' "${COMPOSE_YAML}" 2>/dev/null | cut -d: -f1 || echo "")
    fi

    if [ -z "${APP_ID}" ] || [ -z "${DOCKER_IMAGE}" ]; then
        log_error "Cannot determine APP_ID or DOCKER_IMAGE"
        log_error "APP_ID: ${APP_ID:-<empty>}, DOCKER_IMAGE: ${DOCKER_IMAGE:-<empty>}"
        log_error "Please set them via environment variables or ensure project.yaml/docker-compose.yaml are correct"
        exit 1
    fi

    log_info "Configuration loaded:"
    log_info "  APP_ID       = ${APP_ID}"
    log_info "  APP_VERSION  = ${APP_VERSION}"
    log_info "  BUILD_NUMBER = ${BUILD_NUMBER}"
    log_info "  DOCKER_IMAGE = ${DOCKER_IMAGE}"
    log_info "  TARGET_ARCH  = ${TARGET_ARCH}"
}

build_docker_image() {
    if [ "${SKIP_BUILD}" = "true" ]; then
        log_info "Skipping Docker build (SKIP_BUILD=true)"
        return 0
    fi

    local arches=()
    if [ "${TARGET_ARCH}" = "all" ]; then
        arches=("amd64" "arm64")
    else
        arches=("${TARGET_ARCH}")
    fi

    for arch in "${arches[@]}"; do
        local platform="linux/${arch}"
        local tag="${DOCKER_IMAGE}:${APP_VERSION}"

        log_info "Building Docker image for ${arch}..."
        docker buildx build \
            --platform "${platform}" \
            -t "${tag}" \
            -f "${DOCKERFILE_PATH}" \
            --load \
            "${BUILD_CONTEXT}"

        log_info "Built ${tag} for ${arch}"
    done
}

export_images() {
    local arches=()
    if [ "${TARGET_ARCH}" = "all" ]; then
        arches=("amd64" "arm64")
    else
        arches=("${TARGET_ARCH}")
    fi

    for arch in "${arches[@]}"; do
        local tag="${DOCKER_IMAGE}:${APP_VERSION}"
        local tar_name="image-${arch}.tar"

        log_info "Exporting Docker image for ${arch}..."

        if [ "${arch}" = "arm64" ]; then
            if ! docker image inspect "${tag}" --format='{{.Architecture}}' 2>/dev/null | grep -q "arm64"; then
                log_warn "Image ${tag} is not arm64 architecture. Building for arm64..."
                docker buildx build \
                    --platform "linux/arm64" \
                    -t "${tag}-arm64temp" \
                    -f "${DOCKERFILE_PATH}" \
                    --load \
                    "${BUILD_CONTEXT}"
                tag="${tag}-arm64temp"
            fi
        fi

        docker save -o "${tar_name}" "${tag}"
        log_info "Exported ${tag} -> ${tar_name} ($(du -h "${tar_name}" | cut -f1))"
    done
}

prepare_project() {
    local arch="$1"
    local project_dir="build_project_${arch}"

    log_info "Preparing UPK project for ${arch}..."

    rm -rf "${project_dir}"
    mkdir -p "${project_dir}/rootfs_${arch}/images"
    mkdir -p "${project_dir}/rootfs_common"

    cp "${PROJECT_YAML}" "${project_dir}/project.yaml"

    yq -i ".version = \"${APP_VERSION}\"" "${project_dir}/project.yaml"

    cp "${COMPOSE_YAML}" "${project_dir}/rootfs_common/docker-compose.yaml"

    if [ -f "${ICON_PATH}" ]; then
        cp "${ICON_PATH}" "${project_dir}/rootfs_common/icon.png"
    else
        log_warn "Icon file ${ICON_PATH} not found, skipping icon"
    fi

    cp "image-${arch}.tar" "${project_dir}/rootfs_${arch}/images/"

    log_info "Project structure prepared for ${arch}"
}

pack_upk() {
    local arch="$1"
    local project_dir="build_project_${arch}"

    log_info "Checking project configuration for ${arch}..."
    (cd "${project_dir}" && ugcli check)

    log_info "Packing UPK for ${arch}..."
    (cd "${project_dir}" && ugcli pack --arch "${arch}" --build "${BUILD_NUMBER}")

    local upk_files
    upk_files=$(find "${project_dir}/build_dir" -name "*.upk" -type f 2>/dev/null || true)

    if [ -z "${upk_files}" ]; then
        log_error "No UPK file generated for ${arch}"
        exit 1
    fi

    log_info "UPK files generated for ${arch}:"
    echo "${upk_files}" | while read -r f; do
        log_info "  $(ls -lh "$f" | awk '{print $5, $9}')"
    done
}

main() {
    log_info "=== UGOS Pro Docker UPK Builder ==="

    check_dependencies
    install_ugcli
    load_config
    build_docker_image
    export_images

    local arches=()
    if [ "${TARGET_ARCH}" = "all" ]; then
        arches=("amd64" "arm64")
    else
        arches=("${TARGET_ARCH}")
    fi

    for arch in "${arches[@]}"; do
        prepare_project "${arch}"
        pack_upk "${arch}"
    done

    log_info "=== Build Complete ==="
    log_info "UPK files:"
    find . -name "*.upk" -type f -exec ls -lh {} \;
}

main "$@"
