#!/usr/bin/env bash
# BEGIN shared image_mirror.sh (keep in sync with scripts/image_mirror.sh)
#!/bin/sh
# Shared POSIX helpers for node-first image downloads.
# Existing callers pass their CDN and upstream URLs after the node candidate.

: "${DUFS_MIRROR_BASE:=${ONECLICKVIRT_IMAGE_MIRROR_URL:-https://www.spiritlhl.com}}"

image_mirror_system() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '-' '_')
    for _mirror_os in rockylinux almalinux openwrt openeuler opensuse archlinux debian ubuntu alpine centos oracle fedora gentoo kali void freebsd devuan windows macos; do
        case "$_mirror_name" in
            *"$_mirror_os"*) printf '%s\n' "$_mirror_os"; return 0 ;;
        esac
    done
    printf '%s\n' misc
}

image_mirror_arch() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$_mirror_name" in
        *arm64*|*aarch64*) printf '%s\n' arm64 ;;
        *armv7*|*armhf*|*arm_*) printf '%s\n' arm ;;
        *) printf '%s\n' amd64 ;;
    esac
}

image_mirror_path_for_release() {
    _mirror_repo=$1
    _mirror_tag=$2
    _mirror_asset=$3
    case "$_mirror_repo" in
        template) printf 'pve/kvm/macos/amd64/%s\n' "$_mirror_asset"; return 0 ;;
        pve_kvm_images|kvm_images) _mirror_root=pve/kvm ;;
        pve_lxc_images|lxc_amd64_images|lxc_arm_images) _mirror_root=pve/lxc ;;
        incus_images|lxd_images)
            _mirror_kind=lxc
            case "$(printf '%s %s' "$_mirror_tag" "$_mirror_asset" | tr '[:upper:]' '[:lower:]')" in *kvm*) _mirror_kind=kvm ;; esac
            _mirror_root=${_mirror_repo%_images}/$_mirror_kind
            ;;
        docker|containerd|podman) _mirror_root=runtime/$_mirror_repo ;;
        *) return 1 ;;
    esac
    printf '%s/%s/%s/%s\n' "$_mirror_root" "$(image_mirror_system "$_mirror_asset")" "$(image_mirror_arch "$_mirror_asset")" "$_mirror_asset"
}

image_mirror_url() {
    [ "${ONECLICKVIRT_IMAGE_MIRROR_DISABLE:-false}" != true ] || return 0
    printf '%s/%s\n' "${DUFS_MIRROR_BASE%/}" "${1#/}"
}

# Print node URL, then every supplied CDN/upstream URL in the original order.
image_mirror_candidates_for_release() {
    _mirror_path=$(image_mirror_path_for_release "$1" "$2" "$3") || return 1
    image_mirror_url "$_mirror_path"
    shift 3
    for _mirror_url in "$@"; do
        [ -n "$_mirror_url" ] && printf '%s\n' "$_mirror_url"
    done
}

# Infer a release candidate list from an original URL.  CDN wrappers used by
# existing scripts often contain the GitHub URL after the CDN prefix; those
# wrappers are retained after the node candidate.
image_mirror_candidates_for_url() {
    _mirror_url=$1
    case "$_mirror_url" in
        *https://github.com/oneclickvirt/*/releases/download/*)
            _mirror_origin=${_mirror_url#*https://github.com/oneclickvirt/}
            _mirror_repo=${_mirror_origin%%/*}
            _mirror_release=${_mirror_origin#*/releases/download/}
            _mirror_tag=${_mirror_release%%/*}
            _mirror_asset=${_mirror_release#*/}
            if _mirror_path=$(image_mirror_path_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset"); then
                image_mirror_url "$_mirror_path"
            fi
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://github.com/oneclickvirt/${_mirror_origin}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/git/raw/*/macos/*)
            _mirror_asset=${_mirror_url##*/}
            image_mirror_url "pve/kvm/macos/amd64/$_mirror_asset"
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/git/raw/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/git/raw/}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/lfs/*)
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/lfs/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/lfs/}"
            image_mirror_url "__mirror/resolve?source=$_mirror_canonical"
            printf '%s\n' "$_mirror_url"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *)
            printf '%s\n' "$_mirror_url"
            if [ -n "${cdn_success_url:-}" ]; then
                case "$_mirror_url" in
                    "$cdn_success_url"https://*) printf '%s\n' "${_mirror_url#"$cdn_success_url"}" ;;
                esac
            fi
            ;;
    esac
}

# Download with the node first.  The output is replaced only after a complete
# successful transfer; callers retain their historical fallback URLs.
image_mirror_download_release() (
    _mirror_output=$1
    _mirror_repo=$2
    _mirror_tag=$3
    _mirror_asset=$4
    shift 4
    image_mirror_download_candidates "$_mirror_output" <<EOF_CANDIDATES
$(image_mirror_candidates_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset" "$@")
EOF_CANDIDATES
)

image_mirror_download_url() (
    _mirror_output=$1
    _mirror_url=$2
    shift 2
    image_mirror_download_candidates "$_mirror_output" "$@" <<EOF_CANDIDATES
$(image_mirror_candidates_for_url "$_mirror_url")
EOF_CANDIDATES
)

# A subshell owns its temporary-file trap, leaving the caller's traps intact.
image_mirror_download_candidates() (
    _mirror_output=$1
    _mirror_attempts=${2:-4}
    _mirror_delay=1
    shift "$#"
    _mirror_seen='|'
    while IFS= read -r _mirror_candidate; do
        [ -n "$_mirror_candidate" ] || continue
        case "$_mirror_seen" in *"|$_mirror_candidate|"*) continue ;; esac
        _mirror_seen="$_mirror_seen$_mirror_candidate|"
        set -- "$@" "$_mirror_candidate"
    done

    _mirror_tmp=$(mktemp "${_mirror_output}.dufs.XXXXXX") || return 1
    trap 'rm -f -- "$_mirror_tmp"' 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _mirror_unreachable=false
    while [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; do
        # Each candidate gets one attempt before any transient failures are retried.
        for _mirror_candidate do
            shift
            case "$_mirror_candidate" in
                "${DUFS_MIRROR_BASE%/}/"*)
                    [ "$_mirror_unreachable" = false ] || continue
                    _mirror_primary=true
                    _mirror_connect=${DUFS_MIRROR_CONNECT_TIMEOUT:-3}
                    _mirror_idle=${DUFS_MIRROR_IDLE_TIMEOUT:-10}
                    ;;
                *)
                    _mirror_primary=false
                    _mirror_connect=${DUFS_FALLBACK_CONNECT_TIMEOUT:-8}
                    _mirror_idle=${DUFS_FALLBACK_IDLE_TIMEOUT:-20}
                    ;;
            esac

            printf '[image-mirror] trying %s\n' "$_mirror_candidate" >&2
            if _mirror_http=$(curl -fL --retry 0 --connect-timeout "$_mirror_connect" \
                --speed-time "$_mirror_idle" --speed-limit 1024 \
                --max-time "${DUFS_DOWNLOAD_MAX_TIME:-86400}" -w '%{http_code}' \
                -o "$_mirror_tmp" -- "$_mirror_candidate"); then
                if [ -s "$_mirror_tmp" ] &&
                    ! LC_ALL=C head -c 512 "$_mirror_tmp" | LC_ALL=C grep -aEiq '<!doctype[[:space:]]+html|<html([[:space:]>]|$)'; then
                    mv -f -- "$_mirror_tmp" "$_mirror_output"
                    return $?
                fi
                printf '[image-mirror] empty or HTML response from %s\n' "$_mirror_candidate" >&2
            else
                _mirror_rc=$?
                if [ "$_mirror_primary" = true ]; then
                    case "$_mirror_rc" in
                        5|6|7|28|35|60) _mirror_unreachable=true ;;
                    esac
                else
                    case "$_mirror_rc:$_mirror_http" in
                        5:*|6:*|7:*|18:*|28:*|35:*|52:*|55:*|56:*|22:408|22:429|22:5??)
                            set -- "$@" "$_mirror_candidate"
                            ;;
                    esac
                fi
            fi
            rm -f -- "$_mirror_tmp"
        done
        _mirror_attempts=$((_mirror_attempts - 1))
        if [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; then
            sleep "$_mirror_delay"
            _mirror_delay=$((_mirror_delay * 2))
        fi
    done
    printf '[image-mirror] all candidates failed for %s\n' "$_mirror_output" >&2
    return 1
)
# END shared image_mirror.sh
# from
# https://github.com/oneclickvirt/incus
# cd /root
# ./least.sh NAT服务器前缀 数量
# 2026.08.30

# Load before changing directory or touching shared downloads and logs.
load_instance_ownership() {
    local script_dir helper temporary
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" || return 1
    for helper in "$script_dir/instance_ownership.sh" /usr/local/bin/instance_ownership.sh /root/instance_ownership.sh; do
        if [ -f "$helper" ]; then
            # shellcheck source=/dev/null
            . "$helper" || return 1
            return 0
        fi
    done
    temporary=$(mktemp "${TMPDIR:-/tmp}/incus-ownership.XXXXXX") || return 1
    if ! curl -fsSL "https://raw.githubusercontent.com/oneclickvirt/incus/main/scripts/instance_ownership.sh" -o "$temporary"; then
        rm -f -- "$temporary"
        return 1
    fi
    # shellcheck source=/dev/null
    . "$temporary"
    local status=$?
    rm -f -- "$temporary"
    return "$status"
}
load_instance_ownership || { echo "Missing instance_ownership.sh; download it with this script." >&2; exit 1; }
OCV_SCRIPT_RUNTIME=incus
OCV_INSTANCE_CLI=incus
if [ "${ONECLICKVIRT_TESTING:-}" != "1" ]; then
    ocv_lock_scripts || exit 1
fi


if [ "${ONECLICKVIRT_TESTING:-}" != "1" ]; then
    cd /root >/dev/null 2>&1 || exit 1
    if [ ! -d "/usr/local/bin" ]; then
        mkdir -p "/usr/local/bin"
    fi
fi

incus_storage_pool() {
    local pool_name="${INCUS_STORAGE_POOL:-}"
    if [ -z "$pool_name" ] && [ -r /usr/local/bin/incus_storage_pool ]; then
        IFS= read -r pool_name </usr/local/bin/incus_storage_pool || true
    fi
    [[ "$pool_name" =~ ^[A-Za-z0-9][A-Za-z0-9_.-]*$ ]] || pool_name="default"
    printf '%s\n' "$pool_name"
}

batch_active=false
batch_pending_log=""
batch_created=()
batch_identities=()

incus_instance_exists() {
    incus info "$1" >/dev/null 2>&1
}

track_batch_instance() {
    local candidate="$1"
    [ -n "${ocv_created_identity:-}" ] || return 1
    local tracked
    for tracked in "${batch_created[@]}"; do
        [ "$tracked" = "$candidate" ] && return 0
    done
    batch_created+=("$candidate")
    batch_identities+=("$ocv_created_identity")
}

rollback_batch() {
    local index instance_name
    for ((index = ${#batch_created[@]} - 1; index >= 0; index--)); do
        instance_name="${batch_created[index]}"
        ocv_remove_owned_instance "$instance_name" "${batch_identities[index]}" || echo "Failed to roll back instance: $instance_name" >&2
    done
    [ -z "$batch_pending_log" ] || rm -f -- "$batch_pending_log"
    batch_created=()
    batch_identities=()
    batch_pending_log=""
    batch_active=false
}

cleanup_failed_batch() {
    local status=$?
    if [ "$batch_active" = true ]; then
        rollback_batch
    fi
    return "$status"
}

begin_batch() {
    batch_pending_log=$(mktemp .log.pending.XXXXXX) || return 1
    batch_active=true
    trap cleanup_failed_batch EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
}

commit_batch_log() {
    [ -s "$batch_pending_log" ] || return 1
    mv -f -- "$batch_pending_log" log || return 1
    batch_pending_log=""
    batch_created=()
    batch_identities=()
    batch_active=false
}

check_china() {
    echo "IP area being detected ......"
    if [[ -z "${CN}" ]]; then
        if [[ $(curl -m 6 -s https://ipapi.co/json | grep 'China') != "" ]]; then
            echo "根据ipapi.co提供的信息，当前IP可能在中国，使用中国镜像完成相关组件安装"
            CN=true
        fi
    fi
}

check_cdn() {
    local o_url=$1
    local shuffled_cdn_urls=()
    mapfile -t shuffled_cdn_urls < <(shuf -e "${cdn_urls[@]}")
    for cdn_url in "${shuffled_cdn_urls[@]}"; do
        if curl -4 -sL -k "$cdn_url$o_url" --max-time 6 | grep -q "success" >/dev/null 2>&1; then
            export cdn_success_url="$cdn_url"
            return
        fi
        sleep 0.5
    done
    export cdn_success_url=""
}

check_cdn_file() {
    if [ "${WITHOUTCDN,,}" = "true" ]; then
        export cdn_success_url=""
        echo "WITHOUTCDN=TRUE, skip CDN acceleration"
        return
    fi
    check_cdn "https://raw.githubusercontent.com/spiritLHLS/ecs/main/back/test"
    if [ -n "$cdn_success_url" ]; then
        echo "CDN available, using CDN"
    else
        echo "No CDN available, no use CDN"
    fi
}

detect_arch() {
    sysarch="$(uname -m)"
    case "${sysarch}" in
    "x86_64" | "x86" | "amd64" | "x64") sys_bit="x86_64" ;;
    "i386" | "i686") sys_bit="i686" ;;
    "aarch64" | "armv8" | "armv8l") sys_bit="arm64" ;;
    "armv7l") sys_bit="armv7l" ;;
    "s390x") sys_bit="s390x" ;;
    "ppc64le") sys_bit="ppc64le" ;;
    *) sys_bit="x86_64" ;;
    esac
}

retry_wget() {
    image_mirror_download_url "$2" "$1"
}

generate_password() {
    local generated=""
    if command -v openssl >/dev/null 2>&1; then
        generated="$(openssl rand -base64 24 2>/dev/null | tr -dc 'A-Za-z0-9' | head -c 16)"
    fi
    if [ -z "$generated" ] && [ -r /dev/urandom ]; then
        generated="$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 16)"
    fi
    if [ -z "$generated" ]; then
        generated="$(date +%s%N 2>/dev/null | sha256sum | cut -c 1-16)"
    fi
    echo "$generated"
}

nft_rule_exists() {
    local family="$1"
    local table="$2"
    local chain="$3"
    local pattern="$4"
    nft list chain "$family" "$table" "$chain" 2>/dev/null | grep -F -- "$pattern" >/dev/null 2>&1
}

add_nft_rule_once() {
    local family="$1"
    local table="$2"
    local chain="$3"
    local pattern="$4"
    shift 4
    nft_rule_exists "$family" "$table" "$chain" "$pattern" || nft add rule "$family" "$table" "$chain" "$@" 2>/dev/null || return 1
}

add_iptables_drop_once() {
    local iface="$1"
    local proto="$2"
    local port="$3"
    iptables --ipv4 -C FORWARD -o "$iface" -p "$proto" --dport "$port" -j DROP 2>/dev/null ||
        iptables --ipv4 -I FORWARD -o "$iface" -p "$proto" --dport "$port" -j DROP 2>/dev/null || return 1
}

detect_primary_iface() {
    local iface iface_path
    iface=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
    if [ -n "$iface" ]; then
        echo "$iface"
        return
    fi
    for iface_path in /sys/class/net/*; do
        [ -e "$iface_path" ] || continue
        iface=${iface_path##*/}
        case "$iface" in
        lo | veth* | br* | incus* | docker* | tap*) continue ;;
        esac
        echo "$iface"
        return
    done
    echo "eth0"
}

import_image() {
    local image_name="$1"
    local image_url="$2"
    retry_wget "${cdn_success_url}${image_url}" "$image_name"
    chmod 755 "$image_name"
    unzip "$image_name"
    rm -rf "$image_name"
    incus image import incus.tar.xz rootfs.squashfs --alias "$image_name"
    rm -rf incus.tar.xz rootfs.squashfs
}

create_base_container() {
    local container_name="$1"
    # 根据架构选择对应的镜像URL
    local image_url=""
    if [ "$sys_bit" = "arm64" ]; then
        image_url="https://github.com/oneclickvirt/incus_images/releases/download/debian/debian_11_bullseye_arm64_cloud.zip"
        echo "检测到ARM64架构，使用ARM64镜像"
    elif [ "$sys_bit" = "x86_64" ]; then
        image_url="https://github.com/oneclickvirt/incus_images/releases/download/debian/debian_11_bullseye_x86_64_cloud.zip"
        echo "检测到x86_64架构，使用x86_64镜像"
    fi
    # 尝试下载并导入自定义镜像
    if [ -n "$image_url" ]; then
        echo "正在下载Debian 11镜像..."
        local image_file="debian_11_${sys_bit}_cloud.zip"
        if retry_wget "$image_url" "$image_file"; then
            echo "镜像下载成功，正在导入..."
            chmod 755 "$image_file"
            unzip "$image_file"
            if [ -f "incus.tar.xz" ] && [ -f "rootfs.squashfs" ]; then
                incus image import incus.tar.xz rootfs.squashfs --alias "debian11-${sys_bit}"
                rm -rf incus.tar.xz rootfs.squashfs "$image_file"
                echo "自定义镜像导入成功，创建容器..."
                if ocv_create_owned "$container_name" incus init "debian11-${sys_bit}" "$container_name" -c limits.cpu=1 -c limits.memory=128MiB -s "$storage_pool"; then
                    echo "使用自定义镜像创建容器成功"
                    return 0
                else
                    local init_status=$?
                    [ -z "$ocv_created_identity" ] || return "$init_status"
                    incus_instance_exists "$container_name" && return "$init_status"
                fi
            else
                echo "镜像文件解压失败，使用备用方法"
                rm -rf "$image_file" incus.tar.xz rootfs.squashfs 2>/dev/null
            fi
        else
            echo "镜像下载失败，使用备用方法"
        fi
    fi
    # 备用方法：使用原有的镜像源
    echo "使用原有方法创建容器..."
    # 在创建时直接设置磁盘大小限制
    if ocv_create_owned "$container_name" incus init images:debian/11 "$container_name" -c limits.cpu=1 -c limits.memory=128MiB -d root,size=1GiB -s "$storage_pool"; then
        return 0
    else
        local init_status=$?
        [ -z "$ocv_created_identity" ] || return "$init_status"
        incus_instance_exists "$container_name" && return "$init_status"
    fi
    if ocv_create_owned "$container_name" incus init opsmaru:debian/11 "$container_name" -c limits.cpu=1 -c limits.memory=128MiB -d root,size=1GiB -s "$storage_pool"; then
        return 0
    fi
    echo "容器创建失败：所有镜像源均不可用，已停止后续配置" >&2
    return 1
}

setup_storage() {
    local container_name="$1"
    echo "Configuring storage for container: $container_name"
    
    # 磁盘大小已在创建时通过 -d root,size= 设置
    # 此函数保留用于后续可能的其他存储配置
    :
}

configure_resources() {
    local container_name="$1"
    # 设置 IO 限制
    incus config device set "$container_name" root limits.read 5000iops 2>/dev/null || true
    incus config device set "$container_name" root limits.write 5000iops 2>/dev/null || true
    # 设置网络限制
    incus config device override "$container_name" eth0 \
                                limits.egress=300Mbit \
                                limits.ingress=300Mbit \
                                limits.max=300Mbit 2>/dev/null || true
    # 设置 CPU 和内存限制
    incus config set "$container_name" limits.cpu.priority 0 || return 1
    incus config set "$container_name" limits.cpu.allowance 50% || return 1
    incus config set "$container_name" limits.cpu.allowance 25ms/100ms || return 1
    incus config set "$container_name" limits.memory.swap true || return 1
    incus config set "$container_name" limits.memory.swap.priority 1 || return 1
    incus config set "$container_name" security.nesting true
}

block_ports() {
    local blocked_ports=(3389 8888 54321 65432)
    # Detect primary outbound interface
    local iface
    iface=$(detect_primary_iface)
    # Try nftables first
    if command -v nft >/dev/null 2>&1; then
        nft add table inet incus_block 2>/dev/null || return 1
        nft list chain inet incus_block forward >/dev/null 2>&1 || nft 'add chain inet incus_block forward { type filter hook forward priority filter; policy accept; }' 2>/dev/null || return 1
        for port in "${blocked_ports[@]}"; do
            add_nft_rule_once inet incus_block forward "oifname \"$iface\" tcp dport $port drop" oifname "$iface" tcp dport "$port" drop
            add_nft_rule_once inet incus_block forward "oifname \"$iface\" udp dport $port drop" oifname "$iface" udp dport "$port" drop
        done
        # Only save our own tables, not incusd's managed 'incus' table
        { nft list table inet incus_masq 2>/dev/null || true; nft list table inet incus_block 2>/dev/null || true; } > /etc/nftables.conf || return 1
        if command -v systemctl >/dev/null 2>&1; then
            systemctl enable nftables 2>/dev/null || true
        fi
    else
        # Try to install nftables
        if command -v apt-get >/dev/null 2>&1; then
            apt-get install -y nftables >/dev/null 2>&1
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y nftables >/dev/null 2>&1
        elif command -v yum >/dev/null 2>&1; then
            yum install -y nftables >/dev/null 2>&1
        fi
        if command -v nft >/dev/null 2>&1; then
            nft add table inet incus_block 2>/dev/null || return 1
            nft list chain inet incus_block forward >/dev/null 2>&1 || nft 'add chain inet incus_block forward { type filter hook forward priority filter; policy accept; }' 2>/dev/null || return 1
            for port in "${blocked_ports[@]}"; do
                add_nft_rule_once inet incus_block forward "oifname \"$iface\" tcp dport $port drop" oifname "$iface" tcp dport "$port" drop
                add_nft_rule_once inet incus_block forward "oifname \"$iface\" udp dport $port drop" oifname "$iface" udp dport "$port" drop
            done
            # Only save our own tables, not incusd's managed 'incus' table
            { nft list table inet incus_masq 2>/dev/null || true; nft list table inet incus_block 2>/dev/null || true; } > /etc/nftables.conf || return 1
            if command -v systemctl >/dev/null 2>&1; then
                systemctl enable nftables 2>/dev/null || true
            fi
        else
            # Final fallback: iptables with persistence
            command -v iptables >/dev/null 2>&1 || return 1
            for port in "${blocked_ports[@]}"; do
                add_iptables_drop_once "$iface" tcp "$port" || return 1
                add_iptables_drop_once "$iface" udp "$port" || return 1
            done
            if command -v apt-get >/dev/null 2>&1; then
                DEBIAN_FRONTEND=noninteractive apt-get install -y iptables-persistent >/dev/null 2>&1 || true
            fi
            if command -v netfilter-persistent >/dev/null 2>&1; then
                netfilter-persistent save 2>/dev/null || return 1
            fi
            if command -v iptables-save >/dev/null 2>&1; then
                mkdir -p /etc/iptables || return 1
                iptables-save > /etc/iptables/rules.v4 2>/dev/null || return 1
            fi
        fi
    fi
}

download_scripts() {
    if [ ! -f /usr/local/bin/ssh_bash.sh ]; then
        curl -fsSLk https://raw.githubusercontent.com/oneclickvirt/incus/main/scripts/ssh_bash.sh -o /usr/local/bin/ssh_bash.sh || return 1
        chmod 755 /usr/local/bin/ssh_bash.sh || return 1
        dos2unix /usr/local/bin/ssh_bash.sh || return 1
    fi
    cp /usr/local/bin/ssh_bash.sh /root || return 1
    if [ ! -f /usr/local/bin/config.sh ]; then
        curl -fsSLk https://raw.githubusercontent.com/oneclickvirt/incus/main/scripts/config.sh -o /usr/local/bin/config.sh || return 1
        chmod 755 /usr/local/bin/config.sh || return 1
        dos2unix /usr/local/bin/config.sh || return 1
    fi
    cp /usr/local/bin/config.sh /root
}

setup_container() {
    local name="$1"
    local passwd="$2"
    local sshn="$3"
    local container_ip=""
    if ! incus start "$name"; then
        echo "容器启动失败：$name" >&2
        return 1
    fi
    sleep 1
    if [[ "${CN}" == true ]]; then
        incus exec "$name" -- sh -c 'if command -v yum >/dev/null 2>&1; then yum install -y curl; elif command -v apt-get >/dev/null 2>&1; then apt-get install curl -y --fix-missing; fi' || return 1
        incus exec "$name" -- curl -fLk https://gitee.com/SuperManito/LinuxMirrors/raw/main/ChangeMirrors.sh -o ChangeMirrors.sh || return 1
        incus exec "$name" -- chmod 755 ChangeMirrors.sh || return 1
        incus exec "$name" -- ./ChangeMirrors.sh --source mirrors.tuna.tsinghua.edu.cn --web-protocol http --intranet false --backup true --updata-software false --clean-cache false --ignore-backup-tips > /dev/null || return 1
        incus exec "$name" -- rm -rf ChangeMirrors.sh || return 1
    fi
    incus exec "$name" -- sudo apt-get update -y || return 1
    incus exec "$name" -- sudo apt-get install curl -y --fix-missing || return 1
    incus exec "$name" -- sudo apt-get install -y --fix-missing dos2unix || return 1
    incus file push /root/ssh_bash.sh "$name/root/" || return 1
    incus exec "$name" -- chmod 755 ssh_bash.sh || return 1
    incus exec "$name" -- dos2unix ssh_bash.sh || return 1
    incus exec "$name" -- ./ssh_bash.sh "$passwd" || return 1
    incus file push /root/config.sh "$name/root/" || return 1
    incus exec "$name" -- chmod +x config.sh || return 1
    incus exec "$name" -- dos2unix config.sh || return 1
    incus exec "$name" -- bash config.sh || return 1
    incus restart "$name" || return 1
    echo "Waiting for the container to start. Attempting to retrieve the container's IP address..."
    max_retries=3
    delay=5
    for ((i=1; i<=max_retries; i++)); do
        echo "Attempt $i: Waiting $delay seconds before retrieving container info..."
        sleep $delay
        container_ip=$(incus list "$name" --format json | jq -r '.[0].state.network.eth0.addresses[]? | select(.family=="inet") | .address')
        if [[ -n "$container_ip" ]]; then
            echo "Container IPv4 address: $container_ip"
            break
        fi
        delay=$((delay * 2))
    done
    if [[ -z "$container_ip" ]]; then
        echo "Error: Container failed to start or no IP address was assigned."
        return 1
    fi
    ipv4_address=$(ip addr show | awk '/inet .*global/ && !/inet6/ {print $2}' | sed -n '1p' | cut -d/ -f1)
    echo "Host IPv4 address: $ipv4_address"
    incus stop "$name" || return 1
    sleep 0.5
    if ! incus config device set "$name" eth0 ipv4.address "$container_ip" 2>/dev/null; then
        if ! incus config device override "$name" eth0 ipv4.address="$container_ip" 2>/dev/null; then
            echo "Error: Failed to apply ipv4.address to device 'eth0' in container '$name'." >&2
            return 1
        fi
    fi
    if ! incus config device add "$name" ssh-port proxy "listen=tcp:${ipv4_address}:${sshn}" connect=tcp:0.0.0.0:22 nat=true; then
        echo "端口映射配置失败：$name" >&2
        return 1
    fi
    if ! incus start "$name"; then
        echo "容器最终启动失败：$name" >&2
        return 1
    fi
    if command -v firewall-cmd >/dev/null 2>&1; then
        firewall-cmd --permanent --add-port=$sshn/tcp
        firewall-cmd --reload
    elif command -v ufw >/dev/null 2>&1; then
        ufw allow ${sshn}/tcp
        ufw reload
    fi
    printf '%s\n' "$name $sshn $passwd" >>"$batch_pending_log" || return 1
}

create_containers() {
    local base_name="$1"
    local count="$2"
    for ((a = 1; a <= count; a++)); do
        local container_name="${base_name}${a}"
        local ssh_port=$((20000 + a))
        local password
        password="$(generate_password)"
        if incus_instance_exists "$container_name"; then
            echo "容器已存在，未修改既有实例：$container_name" >&2
            return 1
        fi
        if ocv_create_owned "$container_name" incus copy "$base_name" "$container_name"; then
            track_batch_instance "$container_name" || return 1
        else
            local copy_status=$?
            track_batch_instance "$container_name" || true
            echo "容器复制失败：${container_name}，已停止后续创建" >&2
            return "$copy_status"
        fi
        if ! setup_container "$container_name" "$password" "$ssh_port"; then
            echo "容器配置失败：${container_name}，正在清理本次创建的容器" >&2
            return 1
        fi
    done
}

main() {
    local base_name="$1"
    local count="$2"
    if [ -z "$base_name" ] || ! [[ "$count" =~ ^[1-9][0-9]*$ ]]; then
        echo "Usage: $0 <container_prefix> <container_count>" >&2
        return 1
    fi
    storage_pool="$(incus_storage_pool)"
    if ! incus storage show "$storage_pool" >/dev/null 2>&1; then
        echo "存储池不可用：$storage_pool" >&2
        return 1
    fi
    check_china
    cdn_urls=("https://cdn0.spiritlhl.top/" "http://cdn1.spiritlhl.net/" "http://cdn2.spiritlhl.net/" "http://cdn3.spiritlhl.net/" "http://cdn4.spiritlhl.net/")
    check_cdn_file
    detect_arch
    if incus_instance_exists "$base_name"; then
        echo "基础容器已存在，未修改既有实例：$base_name" >&2
        return 1
    fi
    if ! begin_batch; then
        echo "无法创建批量日志暂存文件" >&2
        return 1
    fi
    if create_base_container "$base_name"; then
        track_batch_instance "$base_name" || return 1
    else
        local create_status=$?
        track_batch_instance "$base_name" || true
        echo "基础容器创建失败，已停止后续配置" >&2
        return "$create_status"
    fi
    setup_storage "$base_name" || return 1
    configure_resources "$base_name" || return 1
    block_ports || return 1
    download_scripts || return 1
    if ! create_containers "$base_name" "$count"; then
        echo "批量容器创建失败，未写入成功日志" >&2
        rm -f -- ssh_bash.sh config.sh ssh_sh.sh
        return 1
    fi
    if ! commit_batch_log; then
        echo "成功日志提交失败，正在回滚本批次容器" >&2
        rm -f -- ssh_bash.sh config.sh ssh_sh.sh
        return 1
    fi
    rm -rf ssh_bash.sh config.sh ssh_sh.sh
}
if [ "${ONECLICKVIRT_TESTING:-}" != "1" ]; then
    main "${1:-}" "${2:-}"
fi
