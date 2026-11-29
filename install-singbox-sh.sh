#!/usr/bin/env bash
set -euo pipefail
umask 077

# -----------------------
# 彩色输出函数
info() { echo -e "\033[1;34m[INFO]\033[0m $*"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*"; }
err()  { echo -e "\033[1;31m[ERR]\033[0m $*" >&2; }

# -----------------------
# 检测系统类型
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        OS_ID="${ID:-}"
        OS_ID_LIKE="${ID_LIKE:-}"
    else
        OS_ID=""
        OS_ID_LIKE=""
    fi

    if echo "$OS_ID $OS_ID_LIKE" | grep -qi "alpine"; then
        OS="alpine"
    elif echo "$OS_ID $OS_ID_LIKE" | grep -Ei "debian|ubuntu" >/dev/null; then
        OS="debian"
    elif echo "$OS_ID $OS_ID_LIKE" | grep -Ei "centos|rhel|fedora" >/dev/null; then
        OS="redhat"
    else
        OS="unknown"
    fi
}

show_banner() {
    echo
    echo "=============================================="
    echo "        Sing-box 多协议一键部署脚本"
    echo "=============================================="
    echo
}

select_install_mode() {
    echo "1) 生成落地机脚本"
    echo "2) 生成线路机脚本"
    echo "0) 退出"
    echo ""
    read -p "请输入选项: " INSTALL_MODE

    case "$INSTALL_MODE" in
        1)
            INSTALL_MODE="server"
            info "已选择：生成落地机脚本"
            ;;
        2)
            INSTALL_MODE="relay"
            info "已选择：生成线路机脚本"
            ;;
        0)
            info "已退出"
            exit 0
            ;;
        *)
            err "无效选项"
            exit 1
            ;;
    esac
}

show_banner
select_install_mode

detect_os
info "检测到系统: $OS (${OS_ID:-unknown})"

# -----------------------
# 检查 root 权限
check_root() {
    if [ "$(id -u)" != "0" ]; then
        err "此脚本需要 root 权限"
        err "请使用: sudo bash -c \"\$(curl -fsSL ...)\" 或切换到 root 用户"
        exit 1
    fi
}

check_root

# -----------------------
# 安装依赖
install_deps() {
    info "安装系统依赖..."
    
    case "$OS" in
        alpine)
            apk update || { err "apk update 失败"; exit 1; }
            apk add --no-cache bash curl ca-certificates openssl openrc jq || {
                err "依赖安装失败"
                exit 1
            }
            ;;
        debian)
            export DEBIAN_FRONTEND=noninteractive
            apt-get update -y || { err "apt update 失败"; exit 1; }
            apt-get install -y curl ca-certificates openssl jq || {
                err "依赖安装失败"
                exit 1
            }
            ;;
        redhat)
            yum install -y curl ca-certificates openssl jq || {
                err "依赖安装失败"
                exit 1
            }
            ;;
        *)
            warn "未识别的系统类型,尝试继续..."
            ;;
    esac
    
    info "依赖安装完成"
}

install_deps

# -----------------------
# 工具函数
# 生成随机端口
rand_port() {
    local port
    port=$(shuf -i 10000-60000 -n 1 2>/dev/null) || port=$((RANDOM % 50001 + 10000))
    echo "$port"
}

# 生成随机密码
rand_pass() {
    local pass
    pass=$(openssl rand -base64 16 2>/dev/null | tr -d '\n\r') || pass=$(head -c 16 /dev/urandom | base64 2>/dev/null | tr -d '\n\r')
    echo "$pass"
}

# 生成UUID
rand_uuid() {
    local uuid
    if [ -f /proc/sys/kernel/random/uuid ]; then
        uuid=$(cat /proc/sys/kernel/random/uuid)
    else
        uuid=$(openssl rand -hex 16 | sed 's/\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)/\1\2\3\4-\5\6-\7\8-\9\10-\11\12\13\14\15\16/')
    fi
    echo "$uuid"
}

# -----------------------
# 配置节点名称后缀
echo "请输入节点名称(留空则默认议名):"
read -r user_name
if [[ -n "$user_name" ]]; then
    suffix="-${user_name}"
    echo "$suffix" > /root/node_names.txt
else
    suffix=""
fi

# -----------------------
# 选择要部署的协议
select_protocols() {
    info "=== 选择要部署的协议 ==="
    echo "1) Shadowsocks (SS)"
    echo "2) Hysteria2 (HY2)"
    echo "3) TUIC"
    echo "4) VLESS Reality"
    echo ""
    echo "请输入要部署的协议编号(多个用空格分隔,如: 1 2 4):"
    read -r protocol_input
    
    # 使用全局变量
    ENABLE_SS=false
    ENABLE_HY2=false
    ENABLE_TUIC=false
    ENABLE_REALITY=false
    
    for num in $protocol_input; do
        case "$num" in
            1) ENABLE_SS=true ;;
            2) ENABLE_HY2=true ;;
            3) ENABLE_TUIC=true ;;
            4) ENABLE_REALITY=true ;;
            *) warn "无效选项: $num" ;;
        esac
    done
    
    if ! $ENABLE_SS && ! $ENABLE_HY2 && ! $ENABLE_TUIC && ! $ENABLE_REALITY; then
        err "未选择任何协议,退出安装"
        exit 1
    fi
    
    # 保存协议选择到文件（确保持久化）
    mkdir -p /etc/sing-box
    cat > /etc/sing-box/.protocols <<EOF
ENABLE_SS=$ENABLE_SS
ENABLE_HY2=$ENABLE_HY2
ENABLE_TUIC=$ENABLE_TUIC
ENABLE_REALITY=$ENABLE_REALITY
EOF
    
    info "已选择协议:"
    $ENABLE_SS && echo "  - Shadowsocks"
    $ENABLE_HY2 && echo "  - Hysteria2"
    $ENABLE_TUIC && echo "  - TUIC"
    $ENABLE_REALITY && echo "  - VLESS Reality"
    
    # 导出为全局变量（确保后续脚本可以访问）
    export ENABLE_SS
    export ENABLE_HY2
    export ENABLE_TUIC
    export ENABLE_REALITY
}

# 创建配置目录
mkdir -p /etc/sing-box
select_protocols

# -----------------------
# 选择SS加密方式（新增）
select_ss_method() {
    if ! $ENABLE_SS; then
        SS_METHOD="2022-blake3-aes-128-gcm"
        return 0
    fi
    
    info "=== 选择 Shadowsocks 加密方式 ==="
    echo "1) 2022-blake3-aes-128-gcm (推荐)"
    echo "2) aes-128-gcm"
    echo ""
    echo "请输入选择(默认为 1):"
    read -r ss_method_choice
    
    case "${ss_method_choice:-1}" in
        1) SS_METHOD="2022-blake3-aes-128-gcm" ;;
        2) SS_METHOD="aes-128-gcm" ;;
        *) 
            warn "无效选择，使用默认方式: 2022-blake3-aes-128-gcm"
            SS_METHOD="2022-blake3-aes-128-gcm"
            ;;
    esac
    
    info "已选择加密方式: $SS_METHOD"
    export SS_METHOD
}

select_ss_method

# -----------------------
# 在获取公网 IP 之前，询问连接ip和sni配置
echo ""
echo "请输入节点连接 IP 或 DDNS域名(留空默认出口IP):"
read -r CUSTOM_IP
CUSTOM_IP="$(echo "$CUSTOM_IP" | tr -d '[:space:]')"
[[ "$CUSTOM_IP" =~ ^[A-Za-z0-9._:-]*$ ]] || { err "IP 或域名格式无效"; exit 1; }

# 如果用户选择了 Reality 协议，询问 server_name(SNI)
REALITY_SNI=""
if $ENABLE_REALITY; then
    echo ""
    echo "请输入 Reality 的 SNI(留空默认 addons.mozilla.org):"
    read -r REALITY_SNI
    REALITY_SNI="$(echo "${REALITY_SNI:-addons.mozilla.org}" | tr -d '[:space:]')"
    [[ "$REALITY_SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "SNI 格式无效"; exit 1; }
else
    # 也设默认，方便后续统一处理（若未选 reality，也写入缓存以便 sb 读取）
    REALITY_SNI="addons.mozilla.org"
fi

# 将用户选择写入缓存
mkdir -p /etc/sing-box
# preserve existing cache if any (append/overwrite relevant keys)
# 最简单直接：在后面 create_config 也会写入 .config_cache，先写初始值以便中间步骤可读取
echo "CUSTOM_IP=$CUSTOM_IP" > /etc/sing-box/.config_cache.tmp || true
echo "REALITY_SNI=$REALITY_SNI" >> /etc/sing-box/.config_cache.tmp || true
# 保留其他可能已有的缓存条目（若存在老的 .config_cache），把新临时与旧文件合并（保新值覆盖旧值）
if [ -f /etc/sing-box/.config_cache ]; then
    # 将旧文件中不在新文件内的行追加
    awk 'FNR==NR{a[$1]=1;next} {split($0,k,"="); if(!(k[1] in a)) print $0}' /etc/sing-box/.config_cache.tmp /etc/sing-box/.config_cache >> /etc/sing-box/.config_cache.tmp2 || true
    mv /etc/sing-box/.config_cache.tmp2 /etc/sing-box/.config_cache.tmp || true
fi
mv /etc/sing-box/.config_cache.tmp /etc/sing-box/.config_cache || true

# -----------------------
# 生成随机端口
rand_port() {
    shuf -i 10000-60000 -n 1 2>/dev/null || echo $((RANDOM % 50001 + 10000))
}

# 生成随机密码
rand_pass() {
    openssl rand -base64 16 | tr -d '\n\r' || head -c 16 /dev/urandom | base64 | tr -d '\n\r'
}

# 生成UUID
rand_uuid() {
    cat /proc/sys/kernel/random/uuid
}

# -----------------------
# 配置端口和密码
get_config() {
    info "开始配置端口和密码..."
    
    if $ENABLE_SS; then
        info "=== 配置 Shadowsocks (SS) ==="
        if [ -n "${SINGBOX_PORT_SS:-}" ]; then
            PORT_SS="$SINGBOX_PORT_SS"
        else
            read -p "请输入 SS 端口(留空则随机 10000-60000): " USER_PORT_SS
            PORT_SS="${USER_PORT_SS:-$(rand_port)}"
        fi
        PSK_SS=$(rand_pass)
        info "SS 端口: $PORT_SS"
        info "SS 加密方式: $SS_METHOD"
        info "SS 密码已自动生成"
    fi

    if $ENABLE_HY2; then
        info "=== 配置 Hysteria2 (HY2) ==="
        if [ -n "${SINGBOX_PORT_HY2:-}" ]; then
            PORT_HY2="$SINGBOX_PORT_HY2"
        else
            read -p "请输入 HY2 端口(留空则随机 10000-60000): " USER_PORT_HY2
            PORT_HY2="${USER_PORT_HY2:-$(rand_port)}"
        fi
        PSK_HY2=$(rand_pass)
        info "HY2 端口: $PORT_HY2"
        info "HY2 密码已自动生成"
    fi

    if $ENABLE_TUIC; then
        info "=== 配置 TUIC ==="
        if [ -n "${SINGBOX_PORT_TUIC:-}" ]; then
            PORT_TUIC="$SINGBOX_PORT_TUIC"
        else
            read -p "请输入 TUIC 端口(留空则随机 10000-60000): " USER_PORT_TUIC
            PORT_TUIC="${USER_PORT_TUIC:-$(rand_port)}"
        fi
        PSK_TUIC=$(rand_pass)
        UUID_TUIC=$(rand_uuid)
        info "TUIC 端口: $PORT_TUIC"
        info "TUIC UUID 和密码已自动生成"
    fi

    if $ENABLE_REALITY; then
        info "=== 配置 VLESS Reality ==="
        if [ -n "${SINGBOX_PORT_REALITY:-}" ]; then
            PORT_REALITY="$SINGBOX_PORT_REALITY"
        else
            read -p "请输入 VLESS Reality 端口(留空则随机 10000-60000): " USER_PORT_REALITY
            PORT_REALITY="${USER_PORT_REALITY:-$(rand_port)}"
        fi
        UUID=$(rand_uuid)
        info "Reality 端口: $PORT_REALITY"
        info "Reality UUID 已自动生成"
    fi
    
    info "配置完成，继续安装..."
}

get_config

# -----------------------
# 安装 sing-box
install_singbox() {
    info "开始安装 sing-box..."

    if command -v sing-box >/dev/null 2>&1; then
        CURRENT_VERSION=$(sing-box version 2>/dev/null | head -1 || echo "unknown")
        warn "检测到已安装 sing-box: $CURRENT_VERSION"
        read -p "是否重新安装?(y/N): " REINSTALL
        if [[ ! "$REINSTALL" =~ ^[Yy]$ ]]; then
            info "跳过 sing-box 安装"
            return 0
        fi
    fi

    case "$OS" in
        alpine)
            info "使用 Edge 仓库安装 sing-box"
            apk update || { err "apk update 失败"; exit 1; }
            apk add --repository=https://dl-cdn.alpinelinux.org/alpine/edge/community sing-box || {
                err "sing-box 安装失败"
                exit 1
            }
            ;;
        debian|redhat)
            curl -fsSL https://sing-box.app/install.sh | sh || {
                err "sing-box 安装失败"
                exit 1
            }
            ;;
        *)
            err "未支持的系统,无法安装 sing-box"
            exit 1
            ;;
    esac

    if ! command -v sing-box >/dev/null 2>&1; then
        err "sing-box 安装后未找到可执行文件"
        exit 1
    fi

    INSTALLED_VERSION=$(sing-box version 2>/dev/null | head -1 || echo "unknown")
    info "sing-box 安装成功: $INSTALLED_VERSION"
}

install_singbox

# -----------------------
# 生成 Reality 密钥对（必须在 sing-box 安装之后）
generate_reality_keys() {
    if ! $ENABLE_REALITY; then
        info "跳过 Reality 密钥生成（未选择 Reality 协议）"
        return 0
    fi
    
    info "生成 Reality 密钥对..."
    
    if ! command -v sing-box >/dev/null 2>&1; then
        err "sing-box 未安装，无法生成 Reality 密钥"
        exit 1
    fi
    
    REALITY_KEYS=$(sing-box generate reality-keypair 2>&1) || {
        err "生成 Reality 密钥失败"
        exit 1
    }
    
    REALITY_PK=$(echo "$REALITY_KEYS" | grep "PrivateKey" | awk '{print $NF}' | tr -d '\r')
    REALITY_PUB=$(echo "$REALITY_KEYS" | grep "PublicKey" | awk '{print $NF}' | tr -d '\r')
    REALITY_SID=$(sing-box generate rand 8 --hex 2>&1) || {
        err "生成 Reality ShortID 失败"
        exit 1
    }
    
    if [[ -z "$REALITY_PK" || -z "$REALITY_PUB" || ! "$REALITY_SID" =~ ^[0-9a-fA-F]{16}$ ]]; then
        err "Reality 密钥生成结果为空"
        exit 1
    fi
    
    mkdir -p /etc/sing-box
    echo -n "$REALITY_PUB" > /etc/sing-box/.reality_pub
    echo -n "$REALITY_SID" > /etc/sing-box/.reality_sid
    
    info "Reality 密钥已生成"
}

generate_reality_keys

# -----------------------
# 生成 HY2/TUIC 自签证书(仅在需要时)
generate_cert() {
    if ! $ENABLE_HY2 && ! $ENABLE_TUIC; then
        info "跳过证书生成(未选择 HY2 或 TUIC)"
        return 0
    fi
    
    info "生成 HY2/TUIC 自签证书..."
    mkdir -p /etc/sing-box/certs
    
    if [ ! -f /etc/sing-box/certs/fullchain.pem ] || [ ! -f /etc/sing-box/certs/privkey.pem ]; then
        openssl req -x509 -newkey rsa:2048 -nodes \
          -keyout /etc/sing-box/certs/privkey.pem \
          -out /etc/sing-box/certs/fullchain.pem \
          -days 3650 \
          -subj "/CN=www.bing.com" || {
            err "证书生成失败"
            exit 1
        }
        info "证书已生成"
    else
        info "证书已存在"
    fi
}

generate_cert

# -----------------------
# 生成配置文件
CONFIG_PATH="/etc/sing-box/config.json"

create_config() {
    info "生成配置文件: $CONFIG_PATH"

    mkdir -p "$(dirname "$CONFIG_PATH")"

    # 构建 inbounds 内容（使用临时文件避免字符串处理问题）
    local TEMP_INBOUNDS candidate
    TEMP_INBOUNDS=$(mktemp) || return 1
    candidate=$(mktemp "${CONFIG_PATH}.candidate.XXXXXX") || { rm -f "$TEMP_INBOUNDS"; return 1; }
    
    local need_comma=false
    
    if $ENABLE_SS; then
        cat >> "$TEMP_INBOUNDS" <<'INBOUND_SS'
    {
      "type": "shadowsocks",
      "listen": "::",
      "listen_port": PORT_SS_PLACEHOLDER,
      "method": "METHOD_SS_PLACEHOLDER",
      "password": "PSK_SS_PLACEHOLDER",
      "tag": "ss-in"
    }
INBOUND_SS
        sed -i "s|PORT_SS_PLACEHOLDER|$PORT_SS|g" "$TEMP_INBOUNDS"
        sed -i "s|METHOD_SS_PLACEHOLDER|$SS_METHOD|g" "$TEMP_INBOUNDS"
        sed -i "s|PSK_SS_PLACEHOLDER|$PSK_SS|g" "$TEMP_INBOUNDS"
        need_comma=true
    fi
    
    if $ENABLE_HY2; then
        $need_comma && echo "," >> "$TEMP_INBOUNDS"
        cat >> "$TEMP_INBOUNDS" <<'INBOUND_HY2'
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": PORT_HY2_PLACEHOLDER,
      "users": [
        {
          "password": "PSK_HY2_PLACEHOLDER"
        }
      ],
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "/etc/sing-box/certs/fullchain.pem",
        "key_path": "/etc/sing-box/certs/privkey.pem"
      }
    }
INBOUND_HY2
        sed -i "s|PORT_HY2_PLACEHOLDER|$PORT_HY2|g" "$TEMP_INBOUNDS"
        sed -i "s|PSK_HY2_PLACEHOLDER|$PSK_HY2|g" "$TEMP_INBOUNDS"
        need_comma=true
    fi
    
    if $ENABLE_TUIC; then
        $need_comma && echo "," >> "$TEMP_INBOUNDS"
        cat >> "$TEMP_INBOUNDS" <<'INBOUND_TUIC'
    {
      "type": "tuic",
      "tag": "tuic-in",
      "listen": "::",
      "listen_port": PORT_TUIC_PLACEHOLDER,
      "users": [
        {
          "uuid": "UUID_TUIC_PLACEHOLDER",
          "password": "PSK_TUIC_PLACEHOLDER"
        }
      ],
      "congestion_control": "bbr",
      "tls": {
        "enabled": true,
        "alpn": ["h3"],
        "certificate_path": "/etc/sing-box/certs/fullchain.pem",
        "key_path": "/etc/sing-box/certs/privkey.pem"
      }
    }
INBOUND_TUIC
        sed -i "s|PORT_TUIC_PLACEHOLDER|$PORT_TUIC|g" "$TEMP_INBOUNDS"
        sed -i "s|UUID_TUIC_PLACEHOLDER|$UUID_TUIC|g" "$TEMP_INBOUNDS"
        sed -i "s|PSK_TUIC_PLACEHOLDER|$PSK_TUIC|g" "$TEMP_INBOUNDS"
        need_comma=true
    fi
    
    if $ENABLE_REALITY; then
        $need_comma && echo "," >> "$TEMP_INBOUNDS"
        cat >> "$TEMP_INBOUNDS" <<'INBOUND_REALITY'
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "::",
      "listen_port": PORT_REALITY_PLACEHOLDER,
      "users": [
        {
          "uuid": "UUID_REALITY_PLACEHOLDER",
          "flow": "xtls-rprx-vision"
        }
      ],
      "tls": {
        "enabled": true,
        "server_name": "REALITY_SNI_PLACEHOLDER",
        "reality": {
          "enabled": true,
          "handshake": {
            "server": "REALITY_SNI_PLACEHOLDER",
            "server_port": 443
          },
          "private_key": "REALITY_PK_PLACEHOLDER",
          "short_id": ["REALITY_SID_PLACEHOLDER"]
        }
      }
    }
INBOUND_REALITY
        sed -i "s|PORT_REALITY_PLACEHOLDER|$PORT_REALITY|g" "$TEMP_INBOUNDS"
        sed -i "s|UUID_REALITY_PLACEHOLDER|$UUID|g" "$TEMP_INBOUNDS"
        sed -i "s|REALITY_PK_PLACEHOLDER|$REALITY_PK|g" "$TEMP_INBOUNDS"
        sed -i "s|REALITY_SID_PLACEHOLDER|$REALITY_SID|g" "$TEMP_INBOUNDS"
        sed -i "s|REALITY_SNI_PLACEHOLDER|$REALITY_SNI|g" "$TEMP_INBOUNDS"
    fi

    # 生成最终配置
    cat > "$candidate" <<'CONFIG_HEAD'
{
  "log": {
    "level": "info",
    "timestamp": true
  },
  "dns": {"servers": [{"type": "local", "tag": "local-dns"}], "final": "local-dns"},
  "inbounds": [
    
    cat "$TEMP_INBOUNDS" >> "$candidate"
    
    cat >> "$candidate" <<'CONFIG_TAIL'
  ],
  "outbounds": [
    {
      "type": "direct",
      "tag": "direct-out"
    }
  ],
  "route": {"default_domain_resolver": "local-dns", "final": "direct-out"}
}
CONFIG_TAIL

    rm -f "$TEMP_INBOUNDS"

    if ! sing-box check -c "$candidate"; then
        rm -f "$candidate"
        err "配置校验失败，未覆盖原配置"
        return 1
    fi
    if [ -f "$CONFIG_PATH" ]; then
        cp -p "$CONFIG_PATH" "${CONFIG_PATH}.bak.$(date +%s)" || { rm -f "$candidate"; return 1; }
    fi
    mv "$candidate" "$CONFIG_PATH"
    info "配置文件验证通过"

    # 保存配置缓存（追加/覆盖）
    cat > /etc/sing-box/.config_cache <<CACHEEOF
ENABLE_SS=$ENABLE_SS
ENABLE_HY2=$ENABLE_HY2
ENABLE_TUIC=$ENABLE_TUIC
ENABLE_REALITY=$ENABLE_REALITY
CACHEEOF

    $ENABLE_SS && cat >> /etc/sing-box/.config_cache <<CACHEEOF
SS_PORT=$PORT_SS
SS_PSK=$PSK_SS
SS_METHOD=$SS_METHOD
CACHEEOF

    $ENABLE_HY2 && cat >> /etc/sing-box/.config_cache <<CACHEEOF
HY2_PORT=$PORT_HY2
HY2_PSK=$PSK_HY2
CACHEEOF

    $ENABLE_TUIC && cat >> /etc/sing-box/.config_cache <<CACHEEOF
TUIC_PORT=$PORT_TUIC
TUIC_UUID=$UUID_TUIC
TUIC_PSK=$PSK_TUIC
CACHEEOF

    $ENABLE_REALITY && cat >> /etc/sing-box/.config_cache <<CACHEEOF
REALITY_PORT=$PORT_REALITY
REALITY_UUID=$UUID
REALITY_PK=$REALITY_PK
REALITY_SID=$REALITY_SID
REALITY_PUB=$REALITY_PUB
REALITY_SNI=$REALITY_SNI
CACHEEOF

    # 全局写入 CUSTOM_IP（哪怕为空也写）
    echo "CUSTOM_IP=$CUSTOM_IP" >> /etc/sing-box/.config_cache

    info "配置缓存已保存到 /etc/sing-box/.config_cache"
}

# 调用配置生成
create_config

info "配置生成完成，准备设置服务..."

# -----------------------
# 设置服务
setup_service() {
    info "配置系统服务..."
    
    if [ "$OS" = "alpine" ]; then
        SERVICE_PATH="/etc/init.d/sing-box"
        
        cat > "$SERVICE_PATH" <<'OPENRC'
#!/sbin/openrc-run

name="sing-box"
description="Sing-box Proxy Server"
command="/usr/bin/sing-box"
command_args="run -c /etc/sing-box/config.json"
pidfile="/run/${RC_SVCNAME}.pid"
command_background="yes"
output_log="/var/log/sing-box.log"
error_log="/var/log/sing-box.err"
# 自动拉起（程序崩溃、OOM、被 kill 后自动恢复）
supervisor=supervise-daemon
supervise_daemon_args="--respawn-max 0 --respawn-delay 5"

depend() {
    need net
    after firewall
}

start_pre() {
    checkpath --directory --mode 0755 /var/log
    checkpath --directory --mode 0755 /run
}
OPENRC
        
        chmod +x "$SERVICE_PATH"
        rc-update add sing-box default >/dev/null 2>&1 || warn "添加开机自启失败"
        rc-service sing-box restart || {
            err "服务启动失败"
            tail -20 /var/log/sing-box.err 2>/dev/null || tail -20 /var/log/sing-box.log 2>/dev/null || true
            exit 1
        }
        
        sleep 2
        if rc-service sing-box status >/dev/null 2>&1; then
            info "✅ OpenRC 服务已启动"
        else
            err "服务状态异常"
            exit 1
        fi
        
    else
        SERVICE_PATH="/etc/systemd/system/sing-box.service"
        
        cat > "$SERVICE_PATH" <<'SYSTEMD'
[Unit]
Description=Sing-box Proxy Server
Documentation=https://sing-box.sagernet.org
After=network.target nss-lookup.target
Wants=network.target

[Service]
Type=simple
User=root
WorkingDirectory=/etc/sing-box
ExecStart=/usr/bin/sing-box run -c /etc/sing-box/config.json
ExecReload=/bin/kill -HUP $MAINPID
Restart=on-failure
RestartSec=10s
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
SYSTEMD
        
        systemctl daemon-reload
        systemctl enable sing-box >/dev/null 2>&1
        systemctl restart sing-box || {
            err "服务启动失败"
            journalctl -u sing-box -n 30 --no-pager
            exit 1
        }
        
        sleep 2
        if systemctl is-active sing-box >/dev/null 2>&1; then
            info "✅ Systemd 服务已启动"
        else
            err "服务状态异常"
            exit 1
        fi
    fi
    
    info "服务配置完成: $SERVICE_PATH"
}

setup_service

# -----------------------
# 线路机模式：添加落地机出站并生成路由
url_decode() {
    local data="${1//+/ }"
    printf '%b' "${data//%/\\x}"
}

stage_config() {
    local candidate backup
    candidate=$(mktemp "${CONFIG_PATH}.candidate.XXXXXX") || return 1
    if ! cat > "$candidate" || ! sing-box check -c "$candidate"; then
        rm -f "$candidate"
        err "配置校验失败，未覆盖原配置"
        return 1
    fi
    backup=$(mktemp "${CONFIG_PATH}.bak.XXXXXX") || { rm -f "$candidate"; return 1; }
    if ! cp -p "$CONFIG_PATH" "$backup" || ! chmod 600 "$backup" || ! mv "$candidate" "$CONFIG_PATH"; then
        rm -f "$candidate"
        err "配置备份或替换失败"
        return 1
    fi
    info "配置已备份: $backup" >&2
}

configure_relay_outbound() {
    if [ "${INSTALL_MODE:-server}" != "relay" ]; then
        return 0
    fi

    echo ""
    info "=== 线路机模式：添加落地机出站 ==="
    read -p "是否现在添加落地机出站并生成线路机路由？(y/N): " ADD_RELAY_OUT

    if [[ ! "$ADD_RELAY_OUT" =~ ^[Yy]$ ]]; then
        info "已跳过添加落地机出站"
        return 0
    fi

    read -p "请输入落地机链接: " LANDING_LINK

    if [[ ! "$LANDING_LINK" =~ ^ss:// ]]; then
        err "当前版本先支持 SS 落地机链接"
        exit 1
    fi

    local raw link_no_scheme main_part userinfo server_part decoded
    raw="${LANDING_LINK#ss://}"
    raw="${raw%%#*}"
    raw="${raw%%\?*}"

    if [[ "$raw" == *@* ]]; then
        userinfo="${raw%@*}"
        server_part="${raw#*@}"

        if [[ "$userinfo" == *%* ]]; then
            decoded="$(url_decode "$userinfo")"
        elif [[ "$userinfo" == *:* ]]; then
            decoded="$userinfo"
        else
            decoded="$(echo "$userinfo" | base64 -d 2>/dev/null || true)"
        fi
    else
        err "SS 链接格式不完整，缺少 @host:port"
        exit 1
    fi

    LANDING_METHOD="${decoded%%:*}"
    LANDING_PASSWORD="${decoded#*:}"
    LANDING_SERVER="${server_part%:*}"
    LANDING_PORT="${server_part##*:}"

    if [ -z "$LANDING_METHOD" ] || [ -z "$LANDING_PASSWORD" ] || [ -z "$LANDING_SERVER" ] || [ -z "$LANDING_PORT" ]; then
        err "解析落地机链接失败"
        exit 1
    fi

    info "落地机地址: $LANDING_SERVER"
    info "落地机端口: $LANDING_PORT"
    info "加密方式: $LANDING_METHOD"

    cp "$CONFIG_PATH" "${CONFIG_PATH}.bak.$(date +%s)"

    jq \
      --arg server "$LANDING_SERVER" \
      --argjson port "$LANDING_PORT" \
      --arg method "$LANDING_METHOD" \
      --arg password "$LANDING_PASSWORD" '
      .dns = (.dns // {"servers":[{"type":"local","tag":"local-dns"}],"final":"local-dns"})
      | . as $root
      | ($root.inbounds | map(.tag)) as $in_tags
      | .outbounds = (
          [.outbounds[] | select(.tag != "landing-out")]
          + [
              {
                "type": "shadowsocks",
                "tag": "landing-out",
                "server": $server,
                "server_port": $port,
                "method": $method,
                "password": $password
              }
            ]
        )
      | .route = {
          "rules": [
            {
              "inbound": $in_tags,
              "outbound": "landing-out"
            }
          ],
          "final": "landing-out",
          "default_domain_resolver": ($root.route.default_domain_resolver // $root.dns.final // $root.dns.servers[0].tag)
        }
      ' "$CONFIG_PATH" | stage_config || exit 1

    if sing-box check -c "$CONFIG_PATH" >/dev/null 2>&1; then
        info "线路机配置校验通过"

        if [ "$OS" = "alpine" ]; then
            rc-service sing-box restart
        else
            systemctl restart sing-box
        fi

        info "线路机模式配置完成：所有入站流量将转发到落地机出站 landing-out"
    else
        err "配置校验失败，已保留备份文件，请检查 $CONFIG_PATH"
        exit 1
    fi
}

if [ "$INSTALL_MODE" = "relay" ]; then
    configure_relay_outbound
fi

# -----------------------
# 获取公网 IP
get_public_ip() {
    local ip=""
    for url in \
        "https://api.ipify.org" \
        "https://ipinfo.io/ip" \
        "https://ifconfig.me" \
        "https://icanhazip.com" \
        "https://ipecho.net/plain"; do
        ip=$(curl -s --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]' || true)
        if [ -n "$ip" ] && [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
            echo "$ip"
            return 0
        fi
    done
    return 1
}

# 如果用户提供了 CUSTOM_IP，则优先使用；否则自动检测出口 IP
if [ -n "${CUSTOM_IP:-}" ]; then
    PUB_IP="$CUSTOM_IP"
    info "使用用户提供的连接IP或ddns域名 : $PUB_IP"
else
    PUB_IP=$(get_public_ip || echo "YOUR_SERVER_IP")
    if [ "$PUB_IP" = "YOUR_SERVER_IP" ]; then
        warn "无法获取公网 IP,请手动替换"
    else
        info "检测到公网 IP: $PUB_IP"
    fi
fi

# -----------------------
# 生成链接(仅生成已选择的协议)
generate_uris() {
    local host="$PUB_IP"
    
    if $ENABLE_SS; then
        local ss_userinfo="${SS_METHOD}:${PSK_SS}"
        ss_encoded=$(printf "%s" "$ss_userinfo" | sed 's/:/%3A/g; s/+/%2B/g; s/\//%2F/g; s/=/%3D/g')
        ss_b64=$(printf "%s" "$ss_userinfo" | base64 -w0 2>/dev/null || printf "%s" "$ss_userinfo" | base64 | tr -d '\n')

        echo "=== Shadowsocks (SS) ==="
        echo "ss://${ss_encoded}@${host}:${PORT_SS}#ss${suffix}"
        echo "ss://${ss_b64}@${host}:${PORT_SS}#ss${suffix}"
        echo ""
    fi
    
    if $ENABLE_HY2; then
        hy2_encoded=$(printf "%s" "$PSK_HY2" | sed 's/:/%3A/g; s/+/%2B/g; s/\//%2F/g; s/=/%3D/g')
        echo "=== Hysteria2 (HY2) ==="
        echo "hy2://${hy2_encoded}@${host}:${PORT_HY2}/?sni=www.bing.com&alpn=h3&insecure=1#hy2${suffix}"
        echo ""
    fi

    if $ENABLE_TUIC; then
        tuic_encoded=$(printf "%s" "$PSK_TUIC" | sed 's/:/%3A/g; s/+/%2B/g; s/\//%2F/g; s/=/%3D/g')
        echo "=== TUIC ==="
        echo "tuic://${UUID_TUIC}:${tuic_encoded}@${host}:${PORT_TUIC}/?congestion_control=bbr&alpn=h3&sni=www.bing.com&insecure=1#tuic${suffix}"
        echo ""
    fi
    
    if $ENABLE_REALITY; then
        echo "=== VLESS Reality ==="
        echo "vless://${UUID}@${host}:${PORT_REALITY}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=chrome&pbk=${REALITY_PUB}&sid=${REALITY_SID}#reality${suffix}"
        echo ""
    fi
}

# -----------------------
# 最终输出
echo ""
echo "=========================================="
info "🎉 Sing-box 部署完成!"
echo "=========================================="
echo ""
info "📋 配置信息:"
$ENABLE_SS && echo "   SS 端口: $PORT_SS | 密码: $PSK_SS | 加密: $SS_METHOD"
$ENABLE_HY2 && echo "   HY2 端口: $PORT_HY2 | 密码: $PSK_HY2"
$ENABLE_TUIC && echo "   TUIC 端口: $PORT_TUIC | UUID: $UUID_TUIC | 密码: $PSK_TUIC"
$ENABLE_REALITY && echo "   Reality 端口: $PORT_REALITY | UUID: $UUID"
echo "   服务器: $PUB_IP"
echo "   Reality server_name(SNI): ${REALITY_SNI:-addons.mozilla.org}"
echo ""
info "📂 文件位置:"
echo "   配置: $CONFIG_PATH"
($ENABLE_HY2 || $ENABLE_TUIC) && echo "   证书: /etc/sing-box/certs/"
echo "   服务: $SERVICE_PATH"
echo ""
info "📜 客户端链接:"
generate_uris | while IFS= read -r line; do
    echo "   $line"
done
echo ""
info "🔧 管理命令:"
if [ "$OS" = "alpine" ]; then
    echo "   启动: rc-service sing-box start"
    echo "   停止: rc-service sing-box stop"
    echo "   重启: rc-service sing-box restart"
    echo "   状态: rc-service sing-box status"
    echo "   日志: tail -f /var/log/sing-box.log"
else
    echo "   启动: systemctl start sing-box"
    echo "   停止: systemctl stop sing-box"
    echo "   重启: systemctl restart sing-box"
    echo "   状态: systemctl status sing-box"
    echo "   日志: journalctl -u sing-box -f"
fi
echo ""
echo "=========================================="

# -----------------------
# 创建 sb 管理脚本
SB_PATH="/usr/local/bin/sb"
info "正在创建 sb 管理面板: $SB_PATH"

cat > "$SB_PATH" <<'SB_SCRIPT'
#!/usr/bin/env bash
set -euo pipefail
umask 077

info() { echo -e "\033[1;34m[INFO]\033[0m $*"; }
warn() { echo -e "\033[1;33m[WARN]\033[0m $*"; }
err()  { echo -e "\033[1;31m[ERR]\033[0m $*" >&2; }

CONFIG_PATH="/etc/sing-box/config.json"
CACHE_FILE="/etc/sing-box/.config_cache"
SERVICE_NAME="sing-box"

if [ "$(id -u)" != "0" ]; then
    err "管理面板需要 root 权限"
    exit 1
fi

# 检测系统
detect_os() {
    if [ -f /etc/os-release ]; then
        . /etc/os-release
        ID="${ID:-}"
        ID_LIKE="${ID_LIKE:-}"
    else
        ID=""
        ID_LIKE=""
    fi

    if echo "$ID $ID_LIKE" | grep -qi "alpine"; then
        OS="alpine"
    elif echo "$ID $ID_LIKE" | grep -Ei "debian|ubuntu" >/dev/null; then
        OS="debian"
    elif echo "$ID $ID_LIKE" | grep -Ei "centos|rhel|fedora" >/dev/null; then
        OS="redhat"
    else
        OS="unknown"
    fi
}

detect_os

# 服务控制
service_start() {
    if [ "$OS" = "alpine" ]; then
        rc-service "$SERVICE_NAME" start
    else
        systemctl start "$SERVICE_NAME"
    fi
}
service_stop() {
    if [ "$OS" = "alpine" ]; then
        rc-service "$SERVICE_NAME" stop
    else
        systemctl stop "$SERVICE_NAME"
    fi
}
service_restart() {
    if [ "$OS" = "alpine" ]; then
        rc-service "$SERVICE_NAME" restart
    else
        systemctl restart "$SERVICE_NAME"
    fi
}
service_status() {
    if [ "$OS" = "alpine" ]; then
        rc-service "$SERVICE_NAME" status
    else
        systemctl status "$SERVICE_NAME" --no-pager
    fi
}

# 事务式配置修改：校验、备份、替换、重启；启动失败时恢复旧配置。
apply_config() {
    local candidate backup
    candidate=$(mktemp "${CONFIG_PATH}.candidate.XXXXXX") || return 1
    if ! cat > "$candidate" || ! sing-box check -c "$candidate"; then
        rm -f "$candidate"
        err "配置校验失败，未覆盖原配置"
        return 1
    fi
    backup=$(mktemp "${CONFIG_PATH}.bak.XXXXXX") || { rm -f "$candidate"; return 1; }
    if ! cp -p "$CONFIG_PATH" "$backup" || ! chmod 600 "$backup" || ! mv "$candidate" "$CONFIG_PATH"; then
        rm -f "$candidate"
        err "配置备份或替换失败"
        return 1
    fi
    info "配置已备份: $backup" >&2
    if ! service_restart; then
        err "服务重启失败，尝试恢复旧配置"
        cp -p "$backup" "$CONFIG_PATH" || return 1
        service_restart || warn "旧配置已恢复，但服务启动失败"
        return 1
    fi
    sleep 1
    if ! service_status >/dev/null 2>&1; then
        err "服务状态异常，恢复旧配置"
        cp -p "$backup" "$CONFIG_PATH" || return 1
        service_restart || warn "旧配置已恢复，但服务启动失败"
        return 1
    fi
}

# 生成随机值
rand_port() { shuf -i 10000-60000 -n 1 2>/dev/null || echo $((RANDOM % 50001 + 10000)); }
rand_pass() { openssl rand -base64 16 | tr -d '\n\r' || head -c 16 /dev/urandom | base64 | tr -d '\n\r'; }
rand_uuid() { cat /proc/sys/kernel/random/uuid 2>/dev/null || openssl rand -hex 16 | sed 's/\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)\(..\)/\1\2\3\4-\5\6-\7\8-\9\10-\11\12\13\14\15\16/'; }

# URL 编码
url_encode() {
    printf "%s" "$1" | sed -e 's/%/%25/g' -e 's/:/%3A/g' -e 's/+/%2B/g' -e 's/\//%2F/g' -e 's/=/%3D/g'
}

# URL 解码
url_decode() {
    local data="${1//+/ }"
    printf '%b' "${data//%/\\x}"
}

# 读取配置
read_config() {
    if [ ! -f "$CONFIG_PATH" ]; then
        err "未找到配置文件: $CONFIG_PATH"
        return 1
    fi
    
    # 优先加载 .protocols 文件（确认协议标记）
    PROTOCOL_FILE="/etc/sing-box/.protocols"
    if [ -f "$PROTOCOL_FILE" ]; then
        . "$PROTOCOL_FILE"
    fi
    
    # 加载缓存文件（包含端口密码等详细配置）
    if [ -f "$CACHE_FILE" ]; then
        . "$CACHE_FILE"
    fi
    
    # 确保有默认值
    REALITY_SNI="${REALITY_SNI:-addons.mozilla.org}"
    CUSTOM_IP="${CUSTOM_IP:-}"

    # 读取各协议配置
    if [ "${ENABLE_SS:-false}" = "true" ]; then
        SS_PORT=$(jq -r '.inbounds[] | select(.tag=="ss-in") | .listen_port // empty' "$CONFIG_PATH" | head -n1)
        SS_PSK=$(jq -r '.inbounds[] | select(.tag=="ss-in") | .password // empty' "$CONFIG_PATH" | head -n1)
        SS_METHOD=$(jq -r '.inbounds[] | select(.tag=="ss-in") | .method // empty' "$CONFIG_PATH" | head -n1)
    fi
    
    if [ "${ENABLE_HY2:-false}" = "true" ]; then
        HY2_PORT=$(jq -r '.inbounds[] | select(.tag=="hy2-in") | .listen_port // empty' "$CONFIG_PATH" | head -n1)
        HY2_PSK=$(jq -r '.inbounds[] | select(.tag=="hy2-in") | .users[0].password // empty' "$CONFIG_PATH" | head -n1)
    fi
    
    if [ "${ENABLE_TUIC:-false}" = "true" ]; then
        TUIC_PORT=$(jq -r '.inbounds[] | select(.tag=="tuic-in") | .listen_port // empty' "$CONFIG_PATH" | head -n1)
        TUIC_UUID=$(jq -r '.inbounds[] | select(.tag=="tuic-in") | .users[0].uuid // empty' "$CONFIG_PATH" | head -n1)
        TUIC_PSK=$(jq -r '.inbounds[] | select(.tag=="tuic-in") | .users[0].password // empty' "$CONFIG_PATH" | head -n1)
    fi
    
    if [ "${ENABLE_REALITY:-false}" = "true" ]; then
        REALITY_PORT=$(jq -r '.inbounds[] | select(.tag=="vless-in") | .listen_port // empty' "$CONFIG_PATH" | head -n1)
        REALITY_UUID=$(jq -r '.inbounds[] | select(.tag=="vless-in") | .users[0].uuid // empty' "$CONFIG_PATH" | head -n1)
        REALITY_PK=$(jq -r '.inbounds[] | select(.tag=="vless-in") | .tls.reality.private_key // empty' "$CONFIG_PATH" | head -n1)
        REALITY_SID=$(jq -r '.inbounds[] | select(.tag=="vless-in") | .tls.reality.short_id[0] // empty' "$CONFIG_PATH" | head -n1)
        [ -f /etc/sing-box/.reality_pub ] && REALITY_PUB=$(cat /etc/sing-box/.reality_pub)
    fi
}

# 获取公网IP（原始方法）
get_public_ip() {
    local ip=""
    for url in "https://api.ipify.org" "https://ipinfo.io/ip" "https://ifconfig.me"; do
        ip=$(curl -s --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]')
        [ -n "$ip" ] && echo "$ip" && return 0
    done
    echo "YOUR_SERVER_IP"
}

# 生成并保存URI
generate_uris() {
    read_config || return 1

    # 优先使用用户自定义入口 IP
    if [ -n "${CUSTOM_IP:-}" ]; then
        PUBLIC_IP="$CUSTOM_IP"
    else
        PUBLIC_IP=$(get_public_ip)
    fi

    node_suffix=$(cat /root/node_names.txt 2>/dev/null || echo "")
    
    URI_FILE="/etc/sing-box/uris.txt"
    > "$URI_FILE"
    
    if [ "${ENABLE_SS:-false}" = "true" ]; then
        ss_userinfo="${SS_METHOD}:${SS_PSK}"
        ss_encoded=$(url_encode "$ss_userinfo")
        ss_b64=$(printf "%s" "$ss_userinfo" | base64 -w0 2>/dev/null || printf "%s" "$ss_userinfo" | base64 | tr -d '\n')
        
        echo "=== Shadowsocks (SS) ===" >> "$URI_FILE"
        echo "ss://${ss_encoded}@${PUBLIC_IP}:${SS_PORT}#ss${node_suffix}" >> "$URI_FILE"
        echo "ss://${ss_b64}@${PUBLIC_IP}:${SS_PORT}#ss${node_suffix}" >> "$URI_FILE"
        echo "" >> "$URI_FILE"
    fi
    
    if [ "${ENABLE_HY2:-false}" = "true" ]; then
        hy2_encoded=$(url_encode "$HY2_PSK")
        echo "=== Hysteria2 (HY2) ===" >> "$URI_FILE"
        echo "hy2://${hy2_encoded}@${PUBLIC_IP}:${HY2_PORT}/?sni=www.bing.com&alpn=h3&insecure=1#hy2${node_suffix}" >> "$URI_FILE"
        echo "" >> "$URI_FILE"
    fi
    
    if [ "${ENABLE_TUIC:-false}" = "true" ]; then
        tuic_encoded=$(url_encode "$TUIC_PSK")
        echo "=== TUIC ===" >> "$URI_FILE"
        echo "tuic://${TUIC_UUID}:${tuic_encoded}@${PUBLIC_IP}:${TUIC_PORT}/?congestion_control=bbr&alpn=h3&sni=www.bing.com&insecure=1#tuic${node_suffix}" >> "$URI_FILE"
        echo "" >> "$URI_FILE"
    fi
    
    if [ "${ENABLE_REALITY:-false}" = "true" ]; then
        REALITY_SNI="${REALITY_SNI:-addons.mozilla.org}"
        echo "=== VLESS Reality ===" >> "$URI_FILE"
        echo "vless://${REALITY_UUID}@${PUBLIC_IP}:${REALITY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${REALITY_SNI}&fp=chrome&pbk=${REALITY_PUB}&sid=${REALITY_SID}#reality${node_suffix}" >> "$URI_FILE"
        echo "" >> "$URI_FILE"
    fi
    
    info "URI 已保存到: $URI_FILE"
}

# 查看URI
action_view_uri() {
    info "正在生成并显示 URI..."
    generate_uris || { err "生成 URI 失败"; return 1; }
    echo ""
    cat /etc/sing-box/uris.txt

    if [ -f /etc/sing-box/relay_uri.txt ]; then
        echo ""
        echo "=== 线路机 Reality ==="

        local idx=1
        while IFS= read -r uri; do
            [ -z "$uri" ] && continue

            local name
            name="${uri##*#}"

            if [ -z "$name" ] || [ "$name" = "$uri" ]; then
                name="relay-reality-${idx}"
            fi

            echo "【${name}】"
            echo "$uri"
            echo ""
            idx=$((idx + 1))
        done < /etc/sing-box/relay_uri.txt
    fi
}

# 查看配置文件路径
action_view_config() {
    echo "$CONFIG_PATH"
}

# 编辑配置
action_edit_config() {
    local candidate
    [ -f "$CONFIG_PATH" ] || { err "配置文件不存在: $CONFIG_PATH"; return 1; }
    candidate=$(mktemp "${CONFIG_PATH}.edit.XXXXXX") || return 1
    cp -p "$CONFIG_PATH" "$candidate" || { rm -f "$candidate"; return 1; }
    if ! "${EDITOR:-nano}" "$candidate"; then
        rm -f "$candidate"
        warn "编辑已取消"
        return 1
    fi
    if ! apply_config < "$candidate"; then
        rm -f "$candidate"
        return 1
    fi
    rm -f "$candidate"
    info "配置已更新，服务已重启"
    generate_uris || true
}

# 重置SS端口
action_reset_ss() {
    read_config || return 1
    
    if [ "${ENABLE_SS:-false}" != "true" ]; then
        err "SS 协议未启用"
        return 1
    fi
    
    read -p "输入新的 SS 端口(回车保持 $SS_PORT): " new_port
    new_port="${new_port:-$SS_PORT}"
    
    jq --argjson port "$new_port" '
    .inbounds |= map(if .tag=="ss-in" then .listen_port = $port else . end)
    ' "$CONFIG_PATH" | apply_config || return 1
    
    info "已启动服务并更新 SS 端口: $new_port"
    generate_uris || warn "生成 URI 失败"
}

# 重置HY2端口
action_reset_hy2() {
    read_config || return 1
    
    if [ "${ENABLE_HY2:-false}" != "true" ]; then
        err "HY2 协议未启用"
        return 1
    fi
    
    read -p "输入新的 HY2 端口(回车保持 $HY2_PORT): " new_port
    new_port="${new_port:-$HY2_PORT}"
    
    jq --argjson port "$new_port" '
    .inbounds |= map(if .tag=="hy2-in" then .listen_port = $port else . end)
    ' "$CONFIG_PATH" | apply_config || return 1
    
    info "已启动服务并更新 HY2 端口: $new_port"
    generate_uris || warn "生成 URI 失败"
}

# 重置TUIC端口
action_reset_tuic() {
    read_config || return 1
    
    if [ "${ENABLE_TUIC:-false}" != "true" ]; then
        err "TUIC 协议未启用"
        return 1
    fi
    
    read -p "输入新的 TUIC 端口(回车保持 $TUIC_PORT): " new_port
    new_port="${new_port:-$TUIC_PORT}"
    
    jq --argjson port "$new_port" '
    .inbounds |= map(if .tag=="tuic-in" then .listen_port = $port else . end)
    ' "$CONFIG_PATH" | apply_config || return 1
    
    info "已启动服务并更新 TUIC 端口: $new_port"
    generate_uris || warn "生成 URI 失败"
}

# 重置Reality端口
action_reset_reality() {
    read_config || return 1
    
    if [ "${ENABLE_REALITY:-false}" != "true" ]; then
        err "Reality 协议未启用"
        return 1
    fi
    
    read -p "输入新的 Reality 端口(回车保持 $REALITY_PORT): " new_port
    new_port="${new_port:-$REALITY_PORT}"
    
    jq --argjson port "$new_port" '
    .inbounds |= map(if .tag=="vless-in" then .listen_port = $port else . end)
    ' "$CONFIG_PATH" | apply_config || return 1
    
    info "已启动服务并更新 Reality 端口: $new_port"
    generate_uris || warn "生成 URI 失败"
}

# 更新sing-box
action_update() {
    local version backup
    read -r -p "指定稳定版版本号（留空安装最新稳定版，例如 1.14.6）: " version || return 1
    if [[ -n "$version" && ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
        err "请输入不带 v 的稳定版版本号"
        return 1
    fi
    if [ "$OS" = "alpine" ] && [ -n "$version" ]; then
        err "Alpine 使用 APK 仓库，暂不支持指定版本"
        return 1
    fi
    if ! sing-box check -c "$CONFIG_PATH"; then
        err "现有配置不合法，请先修复或迁移配置"
        return 1
    fi
    backup=$(mktemp "${CONFIG_PATH}.before-update.XXXXXX") || return 1
    cp -p "$CONFIG_PATH" "$backup" || return 1
    chmod 600 "$backup"
    info "配置已备份: $backup"
    warn "包管理器可能自动重启服务；跨大版本更新前请确认官方迁移文档"
    if [ "$OS" = "alpine" ]; then
        apk update && apk upgrade --repository=https://dl-cdn.alpinelinux.org/alpine/edge/community sing-box || return 1
    elif [ -n "$version" ]; then
        curl -fsSL https://sing-box.app/install.sh | sh -s -- --version "$version" || return 1
    else
        curl -fsSL https://sing-box.app/install.sh | sh || return 1
    fi
    if ! sing-box check -c "$CONFIG_PATH"; then
        err "新版本配置校验失败；未主动重启，请迁移配置或手动恢复旧内核"
        return 1
    fi
    service_restart || { err "重启失败，请检查日志"; return 1; }
    sing-box version
}

# 卸载
action_uninstall() {
    read -p "确认卸载 sing-box?(y/N): " confirm
    [[ ! "$confirm" =~ ^[Yy]$ ]] && info "已取消" && return 0
    
    info "正在卸载..."
    service_stop || true
    if [ "$OS" = "alpine" ]; then
        rc-update del sing-box default 2>/dev/null || true
        rm -f /etc/init.d/sing-box
        apk del sing-box 2>/dev/null || true
    else
        systemctl stop sing-box 2>/dev/null || true
        systemctl disable sing-box 2>/dev/null || true
        rm -f /etc/systemd/system/sing-box.service
        systemctl daemon-reload 2>/dev/null || true
        apt purge -y sing-box >/dev/null 2>&1 || true
    fi
    rm -rf /etc/sing-box /var/log/sing-box* /usr/local/bin/sb /usr/bin/sing-box /root/node_names.txt 2>/dev/null || true
    info "卸载完成"
}

# 获取下一个出站编号
get_next_outbound_index() {
    local max_index
    max_index=$(jq -r '
      [
        (.outbounds[]?.tag // empty)
        | select(test("^landing-out-[0-9]+$"))
        | capture("landing-out-(?<n>[0-9]+)").n
        | tonumber
      ]
      | if length == 0 then 0 else max end
    ' "$CONFIG_PATH" 2>/dev/null || echo 0)

    echo $((max_index + 1))
}

# 新增线路机入站
create_relay_inbound() {
    echo ""
    echo "请输入节点名称(留空则默认协议名):"
    read -r RELAY_NODE_NAME

    if [[ -n "$RELAY_NODE_NAME" ]]; then
        RELAY_SUFFIX="-${RELAY_NODE_NAME}"
    else
        RELAY_SUFFIX=""
    fi

    echo ""
    info "=== 新增线路机入站 ==="
    echo "1) Shadowsocks (SS)"
    echo "2) Hysteria2 (HY2)"
    echo "3) TUIC"
    echo "4) VLESS Reality"
    echo ""
    read -p "请输入要新增的入站协议编号(默认 4): " RELAY_PROTOCOL
    RELAY_PROTOCOL="${RELAY_PROTOCOL:-4}"

    echo ""
    read -p "请输入节点连接 IP 或 DDNS 域名(留空默认自动获取): " RELAY_CUSTOM_IP
    RELAY_CUSTOM_IP="$(echo "$RELAY_CUSTOM_IP" | tr -d '[:space:]')"

    case "$RELAY_PROTOCOL" in
        4)
            RELAY_TYPE="reality"
            RELAY_INDEX="$(get_next_outbound_index)"
            RELAY_TAG="relay-reality-in-${RELAY_INDEX}"
            LANDING_TAG="landing-out-${RELAY_INDEX}"

            read -p "请输入 VLESS Reality 端口(留空随机 10000-60000): " USER_RELAY_PORT
            RELAY_PORT="${USER_RELAY_PORT:-$(rand_port)}"

            RELAY_UUID=$(rand_uuid)

            echo ""
            read -p "请输入 Reality 的 SNI(留空默认 addons.mozilla.org): " RELAY_SNI
            RELAY_SNI="$(echo "${RELAY_SNI:-addons.mozilla.org}" | tr -d '[:space:]')"
            [[ "$RELAY_SNI" =~ ^[A-Za-z0-9.-]+$ ]] || { err "SNI 格式无效"; return 1; }

            info "生成 Reality 密钥对..."
            RELAY_KEYS=$(sing-box generate reality-keypair 2>&1) || {
                err "生成 Reality 密钥失败"
                return 1
            }

            RELAY_PRIVATE_KEY=$(echo "$RELAY_KEYS" | grep "PrivateKey" | awk '{print $NF}' | tr -d '\r')
            RELAY_PUBLIC_KEY=$(echo "$RELAY_KEYS" | grep "PublicKey" | awk '{print $NF}' | tr -d '\r')
            RELAY_SHORT_ID=$(sing-box generate rand 8 --hex) || return 1
            if [[ -z "$RELAY_PRIVATE_KEY" || -z "$RELAY_PUBLIC_KEY" || ! "$RELAY_SHORT_ID" =~ ^[0-9a-fA-F]{16}$ ]]; then
                err "Reality 密钥或 ShortID 生成失败"
                return 1
            fi

            info "线路机 Reality 入站端口: $RELAY_PORT"
            info "线路机 Reality UUID: $RELAY_UUID"
            info "线路机 Reality SNI: $RELAY_SNI"
            ;;
        *)
            err "当前添加出站模式下，暂时建议先使用 VLESS Reality 入站"
            return 1
            ;;
    esac
}

# 添加/修改出站
action_modify_outbound() {
    read_config || return 1

    echo ""
    info "将新增一个独立的入站、出站和路由"

    echo ""
        read -p "是否保留原来的直连节点？(Y/n): " KEEP_DIRECT
        KEEP_DIRECT="${KEEP_DIRECT:-Y}"

    echo ""
    read -p "请输入落地机 SS 链接: " LANDING_LINK

    if [[ ! "$LANDING_LINK" =~ ^ss:// ]]; then
        err "仅支持 ss:// 链接"
        return 1
    fi

    local raw userinfo server_part decoded
        raw="${LANDING_LINK#ss://}"
        raw="${raw%%#*}"
        raw="${raw%%\?*}"

    if [[ "$raw" == *@* ]]; then
        userinfo="${raw%@*}"
        server_part="${raw#*@}"

    if [[ "$userinfo" == *%* ]]; then
        decoded="$(url_decode "$userinfo")"
    elif [[ "$userinfo" == *:* ]]; then
        decoded="$userinfo"
    else
        decoded="$(echo "$userinfo" | base64 -d 2>/dev/null || true)"
    fi
    else
        err "SS 链接格式不完整，缺少 @host:port"
        return 1
    fi

    LANDING_METHOD="${decoded%%:*}"
    LANDING_PASSWORD="${decoded#*:}"
    LANDING_SERVER="${server_part%:*}"
    LANDING_PORT="${server_part##*:}"

    if [ -z "$LANDING_METHOD" ] || [ -z "$LANDING_PASSWORD" ] || [ -z "$LANDING_SERVER" ] || [ -z "$LANDING_PORT" ]; then
        err "解析落地机链接失败"
        return 1
    fi

    info "落地机地址: $LANDING_SERVER"
    info "落地机端口: $LANDING_PORT"
    info "加密方式: $LANDING_METHOD"

    cp "$CONFIG_PATH" "${CONFIG_PATH}.bak.$(date +%s)"

if [[ "$KEEP_DIRECT" =~ ^[Yy]$ ]]; then
    info "保留原来的直连节点，准备新增一个线路机入站"

    create_relay_inbound || return 1

    jq \
        --arg server "$LANDING_SERVER" \
        --argjson port "$LANDING_PORT" \
        --arg method "$LANDING_METHOD" \
        --arg password "$LANDING_PASSWORD" \
        --arg relay_tag "$RELAY_TAG" \
        --arg landing_tag "$LANDING_TAG" \
        --argjson relay_port "$RELAY_PORT" \
        --arg relay_uuid "$RELAY_UUID" \
        --arg relay_sni "$RELAY_SNI" \
        --arg relay_private_key "$RELAY_PRIVATE_KEY" \
        --arg relay_short_id "$RELAY_SHORT_ID" '
        .dns = (.dns // {"servers":[{"type":"local","tag":"local-dns"}],"final":"local-dns"})
        | .route.default_domain_resolver = (.route.default_domain_resolver // .dns.final // .dns.servers[0].tag)
        | .outbounds = (
          [.outbounds[] | select(.tag != $landing_tag)]
          + [{
              "type": "shadowsocks",
              "tag": $landing_tag,
              "server": $server,
              "server_port": $port,
              "method": $method,
              "password": $password
          }]
        )
        | .inbounds = (
          [.inbounds[] | select(.tag != $relay_tag)]
          + [{
              "type": "vless",
              "tag": $relay_tag,
              "listen": "::",
              "listen_port": $relay_port,
              "users": [{
                  "uuid": $relay_uuid,
                  "flow": "xtls-rprx-vision"
              }],
              "tls": {
                  "enabled": true,
                  "server_name": $relay_sni,
                  "reality": {
                      "enabled": true,
                      "handshake": {
                          "server": $relay_sni,
                          "server_port": 443
                      },
                      "private_key": $relay_private_key,
                      "short_id": [$relay_short_id]
                  }
              }
          }]
        )
        | .route = (.route // {"rules":[]})
        | .route.rules = (
          [.route.rules[]? | select(.inbound != $relay_tag)]
          + [{
              "inbound": $relay_tag,
              "outbound": $landing_tag
          }]
        )
        ' "$CONFIG_PATH" | apply_config || return 1

        info "新增线路机入站: $RELAY_TAG"
        info "新增落地机出站: $LANDING_TAG"
        info "监听端口: $RELAY_PORT"
        info "UUID: $RELAY_UUID"
        info "SNI: $RELAY_SNI"

    else
        info "不保留原来的直连节点，所有现有入站将转发到 landing-out"

    jq \
      --arg server "$LANDING_SERVER" \
      --argjson port "$LANDING_PORT" \
      --arg method "$LANDING_METHOD" \
      --arg password "$LANDING_PASSWORD" '
      .dns = (.dns // {"servers":[{"type":"local","tag":"local-dns"}],"final":"local-dns"})
      | . as $root
      | ($root.inbounds | map(.tag)) as $in_tags
      | .outbounds = (
          [.outbounds[] | select(.tag != "landing-out")]
          + [{
              "type": "shadowsocks",
              "tag": "landing-out",
              "server": $server,
              "server_port": $port,
              "method": $method,
              "password": $password
          }]
      )
      | .route = {
          "rules": [{
              "inbound": $in_tags,
              "outbound": "landing-out"
          }],
          "final": "landing-out",
          "default_domain_resolver": ($root.route.default_domain_resolver // $root.dns.final // $root.dns.servers[0].tag)
      }
      ' "$CONFIG_PATH" | apply_config || return 1
fi

if sing-box check -c "$CONFIG_PATH" >/dev/null 2>&1; then
    info "出站配置校验通过"


    if [[ "$KEEP_DIRECT" =~ ^[Yy]$ ]]; then
        info "已保留原有直连节点"
        info "新增线路机入站将转发到 landing-out"
        echo ""

        if [ -n "${RELAY_CUSTOM_IP:-}" ]; then
            RELAY_HOST="$RELAY_CUSTOM_IP"
        else
            RELAY_HOST=$(get_public_ip)
        fi

            RELAY_URI="vless://${RELAY_UUID}@${RELAY_HOST}:${RELAY_PORT}?encryption=none&flow=xtls-rprx-vision&security=reality&sni=${RELAY_SNI}&fp=chrome&pbk=${RELAY_PUBLIC_KEY}&sid=${RELAY_SHORT_ID}#relay-reality-${RELAY_INDEX}${RELAY_SUFFIX}"

            echo "=============== 新增线路机 Reality 链接 ==============="
            echo "$RELAY_URI"
            echo "======================================================="

            echo "$RELAY_URI" >> /etc/sing-box/relay_uri.txt
            info "线路机链接已保存到: /etc/sing-box/relay_uri.txt"
        else
        info "未保留原有直连节点"
        info "所有现有入站流量将转发到 landing-out"
    fi

else
    err "配置校验失败，请检查 $CONFIG_PATH"
    return 1
fi
}

# 删除出站
action_delete_outbound() {
    read_config || return 1

    local outbound_rows=()
    mapfile -t outbound_rows < <(
        jq -r '
          . as $root
          | .outbounds[]? as $out
          | select(($out.tag // "") != "")
          | select(($out.tag | test("^(block|dns)-out$")) | not)
          | (
              if $out.type == "direct" then "直连出站"
              elif $out.type == "shadowsocks" then "Shadowsocks 出站"
              elif $out.type == "hysteria2" then "Hysteria2 出站"
              elif $out.type == "tuic" then "TUIC 出站"
              elif $out.type == "vless" then "VLESS Reality 出站"
              else (($out.type // "-") + " 出站")
              end
            ) as $outbound_name
          | (
              [
                $root.route.rules[]?
                | select(.outbound? == $out.tag)
                | .inbound?
                | if type == "array" then .[] else . end
              ]
              | unique
              | map(
                  . as $in_tag
                  | ([$root.inbounds[]?
                      | select(.tag == $in_tag)
                      | (
                          if .type == "shadowsocks" then "[ss入站]: "
                          elif .type == "hysteria2" then "[hy2入站]: "
                          elif .type == "tuic" then "[tuic入站]: "
                          elif .type == "vless" then "[vless入站]: "
                          else "[" + (.type // "-") + "入站]: "
                          end
                        ) + ($in_tag | tostring)]
                     | if length > 0 then .[0] else $in_tag end)
                )
              | join(" / ")
            ) as $linked_inbounds
          | [
              ($out.tag // "-"),
              ($out.type // "-"),
              $outbound_name,
              ($out.server // "-"),
              (($out.server_port // "-") | tostring),
              (if $linked_inbounds == "" then "-" else $linked_inbounds end)
            ]
          | @tsv
        ' "$CONFIG_PATH" 2>/dev/null
    )

    if [ "${#outbound_rows[@]}" -eq 0 ]; then
        warn "当前未检测到可删除的出站"
        return 0
    fi

    echo ""
    info "当前可删除的出站:"

    local i tag type outbound_name server port linked_inbounds
    for i in "${!outbound_rows[@]}"; do
        IFS=$'\t' read -r tag type outbound_name server port linked_inbounds <<< "${outbound_rows[$i]}"
        [ "$linked_inbounds" = "-" ] && linked_inbounds="[未绑定入站]: -"
        if [ "$type" = "direct" ]; then
            printf "%d) %s >> [%s]: %s\n" "$((i + 1))" "$linked_inbounds" "$outbound_name" "$tag"
        else
            printf "%d) %s >> [%s]: %s %s:%s\n" "$((i + 1))" "$linked_inbounds" "$outbound_name" "$tag" "$server" "$port"
        fi
    done
    echo "0) 取消"
    echo ""

    local choice
    read -p "请选择要删除的出站编号: " choice

    if [ "$choice" = "0" ]; then
        info "已取消删除"
        return 0
    fi

    if ! [[ "$choice" =~ ^[0-9]+$ ]] || [ "$choice" -lt 1 ] || [ "$choice" -gt "${#outbound_rows[@]}" ]; then
        warn "无效选项: $choice"
        return 1
    fi

    IFS=$'\t' read -r tag type outbound_name server port linked_inbounds <<< "${outbound_rows[$((choice - 1))]}"

    local relay_tag=""
    if [[ "$tag" =~ ^landing-out-([0-9]+)$ ]]; then
        relay_tag="relay-reality-in-${BASH_REMATCH[1]}"
    elif [ "$tag" = "landing-out" ]; then
        relay_tag="relay-reality-in"
    fi

    echo ""
    warn "此操作将删除出站 $tag，并删除引用它的路由"
    if [ -n "$relay_tag" ] && jq -e --arg relay_tag "$relay_tag" '.inbounds[]? | select(.tag == $relay_tag)' "$CONFIG_PATH" >/dev/null 2>&1; then
        warn "同时会删除对应入站 $relay_tag"
    fi
    read -p "确认删除出站？(y/N): " confirm

    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        info "已取消删除"
        return 0
    fi

    cp "$CONFIG_PATH" "${CONFIG_PATH}.bak.$(date +%s)"

    jq --arg delete_out "$tag" --arg delete_in "$relay_tag" '
      def inbound_matches($delete_in):
        if $delete_in == "" then false
        elif (.inbound? | type) == "array" then (.inbound | index($delete_in)) != null
        else .inbound? == $delete_in
        end;

      .outbounds = [.outbounds[]? | select(.tag != $delete_out)]
      | if $delete_in != "" then
          .inbounds = [.inbounds[]? | select(.tag != $delete_in)]
        else
          .
        end
      | if .route and .route.rules then
          .route.rules = [
            .route.rules[]?
            | select(
                (.outbound? != $delete_out)
                and (inbound_matches($delete_in) | not)
              )
          ]
        else
          .
        end
      | if .route and .route.final == $delete_out then
          if ([.outbounds[]? | select(.tag == "direct-out")] | length) > 0 then
            .route.final = "direct-out"
          else
            del(.route.final)
          end
        else
          .
        end
    ' "$CONFIG_PATH" | apply_config || return 1

    if sing-box check -c "$CONFIG_PATH" >/dev/null 2>&1; then
        info "配置校验通过，正在重启服务"
        if [[ "$tag" =~ ^landing-out-([0-9]+)$ ]] && [ -f /etc/sing-box/relay_uri.txt ]; then
            sed -i.bak "/relay-reality-${BASH_REMATCH[1]}/d" /etc/sing-box/relay_uri.txt
        fi
        info "已删除出站: $tag"
    else
        err "配置校验失败，请检查 $CONFIG_PATH"
        return 1
    fi
}

# 路由管理
action_route_manage() {
    while true; do
        echo ""
        echo "=========================="
        echo " 路由管理"
        echo "=========================="
        echo "1) 添加出站"
        echo "2) 删除出站"
        echo "0) 返回上一级"
        echo "=========================="
        read -p "请输入选项: " route_opt

        case "$route_opt" in
            1)
                action_modify_outbound || warn "操作未完成"
                ;;
            2)
                action_delete_outbound || warn "操作未完成"
                ;;
            0)
                return 0
                ;;
            *)
                warn "无效选项: $route_opt"
                ;;
        esac
    done
}

# 生成线路机脚本
action_generate_relay() {
    read_config || return 1
    
    # 检查是否启用了SS
    if [ "${ENABLE_SS:-false}" != "true" ]; then
        warn "未检测到 SS 协议,需要先部署 SS 作为入站"
        read -p "是否现在部署 SS 协议?(y/N): " deploy_ss
        if [[ "$deploy_ss" =~ ^[Yy]$ ]]; then
            info "开始部署 SS 协议..."
            
            # 让用户选择端口
            read -p "请输入 SS 端口(留空则随机 10000-60000): " USER_SS_PORT
            SS_PORT="${USER_SS_PORT:-$(rand_port)}"
            SS_PSK=$(rand_pass)
            SS_METHOD="aes-128-gcm"
            
            info "SS 端口: $SS_PORT | 密码已自动生成"
            
            # 添加 SS inbound
            jq --argjson port "$SS_PORT" --arg psk "$SS_PSK" '
            .inbounds += [{
              "type": "shadowsocks",
              "listen": "::",
              "listen_port": $port,
              "method": "aes-128-gcm",
              "password": $psk,
              "tag": "ss-in"
            }]
            ' "$CONFIG_PATH" | apply_config || return 1
            
            # 更新缓存和协议标记
            sed -i 's/ENABLE_SS=false/ENABLE_SS=true/' "$CACHE_FILE" 2>/dev/null || echo "ENABLE_SS=true" >> "$CACHE_FILE"
            echo "SS_PORT=$SS_PORT" >> "$CACHE_FILE"
            echo "SS_PSK=$SS_PSK" >> "$CACHE_FILE"
            echo "SS_METHOD=$SS_METHOD" >> "$CACHE_FILE"
            
            # 同步更新协议标记文件
            PROTOCOL_FILE="/etc/sing-box/.protocols"
            if [ -f "$PROTOCOL_FILE" ]; then
                sed -i 's/ENABLE_SS=false/ENABLE_SS=true/' "$PROTOCOL_FILE"
            else
                echo "ENABLE_SS=true" >> "$PROTOCOL_FILE"
            fi
            
            # 更新当前会话变量
            ENABLE_SS=true
            
            info "SS 已部署 - 端口: $SS_PORT"
            
            # 重新读取配置
            read_config
        else
            err "取消生成线路机脚本"
            return 1
        fi
    fi
    
    # 线路机模板使用 CUSTOM_IP（若设置）或当前公共 IP
    if [ -n "${CUSTOM_IP:-}" ]; then
        INBOUND_IP="${CUSTOM_IP}"
    else
        INBOUND_IP="$(get_public_ip)"
    fi

    PUBLIC_IP="$INBOUND_IP"
    RELAY_SCRIPT=$(mktemp /tmp/relay-install.XXXXXX.sh) || return 1
    
    info "正在生成线路机脚本: $RELAY_SCRIPT"
    
    cat > "$RELAY_SCRIPT" <<'RELAY_EOF'
#!/usr/bin/env bash
set -euo pipefail
umask 077

info() { echo -e "\033[1;34m[INFO]\033[0m $*"; }
err()  { echo -e "\033[1;31m[ERR]\033[0m $*" >&2; }

[ "$(id -u)" != "0" ] && err "必须以 root 运行" && exit 1

detect_os(){
    . /etc/os-release 2>/dev/null || true
    case "${ID:-}" in
        alpine) OS=alpine ;;
        debian|ubuntu) OS=debian ;;
        centos|rhel|fedora) OS=redhat ;;
        *) OS=unknown ;;
    esac
}
detect_os

info "安装依赖..."
case "$OS" in
    alpine) apk update; apk add --no-cache curl jq bash openssl ca-certificates ;;
    debian) apt-get update -y; apt-get install -y curl jq bash openssl ca-certificates ;;
    redhat) yum install -y curl jq bash openssl ca-certificates ;;
esac

info "安装 sing-box..."
case "$OS" in
    alpine) apk add --repository=https://dl-cdn.alpinelinux.org/alpine/edge/community sing-box ;;
    *) curl -fsSL https://sing-box.app/install.sh | sh ;;
esac

UUID=$(cat /proc/sys/kernel/random/uuid)

info "生成 Reality 密钥对"
REALITY_KEYS=$(sing-box generate reality-keypair)
REALITY_PK=$(echo "$REALITY_KEYS" | grep "PrivateKey" | awk '{print $NF}' | tr -d '\r' || echo "")
REALITY_PUB=$(echo "$REALITY_KEYS" | grep "PublicKey" | awk '{print $NF}' | tr -d '\r' || echo "")
REALITY_SID=$(sing-box generate rand 8 --hex)
if [[ -z "$REALITY_PK" || -z "$REALITY_PUB" || ! "$REALITY_SID" =~ ^[0-9a-fA-F]{16}$ ]]; then
    err "Reality 密钥或 ShortID 生成失败"
    exit 1
fi

read -p "请输入线路机监听端口(留空随机 20000-65000): " USER_PORT
LISTEN_PORT="${USER_PORT:-$(shuf -i 20000-65000 -n 1 2>/dev/null || echo 20443)}"

mkdir -p /etc/sing-box

candidate=$(mktemp /etc/sing-box/config.json.candidate.XXXXXX)
cat > "$candidate" <<EOF
{
  "log": { "level": "info", "timestamp": true },
  "dns": {"servers": [{"type": "local", "tag": "local-dns"}], "final": "local-dns"},
  "inbounds": [
    {
      "type": "vless",
      "listen": "::",
      "listen_port": $LISTEN_PORT,
      "users": [{ "uuid": "$UUID", "flow": "xtls-rprx-vision" }],
      "tls": {
        "enabled": true,
        "server_name": "__REALITY_SNI__",
        "reality": {
          "enabled": true,
          "handshake": { "server": "__REALITY_SNI__", "server_port": 443 },
          "private_key": "$REALITY_PK",
          "short_id": ["$REALITY_SID"]
        }
      },
      "tag": "vless-in"
    }
  ],
  "outbounds": [
    {
      "type": "shadowsocks",
      "server": "__INBOUND_IP__",
      "server_port": __INBOUND_PORT__,
      "method": "__INBOUND_METHOD__",
      "password": "__INBOUND_PASSWORD__",
      "tag": "relay-out"
    },
    { "type": "direct", "tag": "direct-out" }
  ],
  "route": {
    "default_domain_resolver": "local-dns",
    "rules": [
      {"inbound": "vless-in", "action": "sniff"},
      {"inbound": "vless-in", "action": "route", "outbound": "relay-out"}
    ],
    "final": "relay-out"
  }
}
EOF

if ! sing-box check -c "$candidate"; then
    rm -f "$candidate"
    err "配置校验失败，未覆盖原配置"
    exit 1
fi
if [ -f /etc/sing-box/config.json ]; then
    cp -p /etc/sing-box/config.json "/etc/sing-box/config.json.bak.$(date +%s)"
fi
mv "$candidate" /etc/sing-box/config.json

if [ "$OS" = "alpine" ]; then
    cat > /etc/init.d/sing-box <<'SVC'
#!/sbin/openrc-run
name="sing-box"
command="/usr/bin/sing-box"
command_args="run -c /etc/sing-box/config.json"
command_background="yes"
pidfile="/run/sing-box.pid"
supervisor=supervise-daemon
supervise_daemon_args="--respawn-max 0 --respawn-delay 5"

depend() { need net; }
SVC
    chmod +x /etc/init.d/sing-box
    rc-update add sing-box default
    rc-service sing-box restart
else
    cat > /etc/systemd/system/sing-box.service <<'SYSTEMD'
[Unit]
Description=Sing-box Relay
After=network.target
[Service]
ExecStart=/usr/bin/sing-box run -c /etc/sing-box/config.json
Restart=on-failure
RestartSec=10s
[Install]
WantedBy=multi-user.target
SYSTEMD
    systemctl daemon-reload
    systemctl enable sing-box
    systemctl restart sing-box
fi

PUB_IP=$(curl -s https://api.ipify.org 2>/dev/null || echo "YOUR_RELAY_IP")

# 生成并保存链接
RELAY_URI="vless://$UUID@$PUB_IP:$LISTEN_PORT?encryption=none&flow=xtls-rprx-vision&security=reality&sni=__REALITY_SNI__&fp=chrome&pbk=$REALITY_PUB&sid=$REALITY_SID#relay"

mkdir -p /etc/sing-box
echo "$RELAY_URI" > /etc/sing-box/relay_uri.txt

echo ""
info "✅ 安装完成"
echo "=============== 中转节点 Reality 链接 ==============="
echo "$RELAY_URI"
echo "===================================================="
echo ""
info "💡 链接已保存到: /etc/sing-box/relay_uri.txt"
info "💡 查看链接命令: cat /etc/sing-box/relay_uri.txt"
RELAY_EOF

    # 替换占位符（INBOUND_IP/PORT/METHOD/PASSWORD 同时替换 REALITY_SNI）
    sed -i "s|__INBOUND_IP__|$INBOUND_IP|g" "$RELAY_SCRIPT"
    sed -i "s|__INBOUND_PORT__|$SS_PORT|g" "$RELAY_SCRIPT"
    sed -i "s|__INBOUND_METHOD__|$SS_METHOD|g" "$RELAY_SCRIPT"
    sed -i "s|__INBOUND_PASSWORD__|$SS_PSK|g" "$RELAY_SCRIPT"
    sed -i "s|__REALITY_SNI__|${REALITY_SNI:-addons.mozilla.org}|g" "$RELAY_SCRIPT"
    
    chmod +x "$RELAY_SCRIPT"
    
    info "✅ 线路机脚本已生成: $RELAY_SCRIPT"
    echo ""
    info "请复制以下内容到线路机执行:"
    echo "----------------------------------------"
    cat "$RELAY_SCRIPT"
    echo "----------------------------------------"
    echo ""
    info "在线路机执行命令示例："
    echo "   nano /tmp/relay-install.sh 保存后执行"
    echo "   chmod +x /tmp/relay-install.sh && bash /tmp/relay-install.sh"
    echo ""
    info "复制执行完成后，即可在线路机完成 sing-box 中转节点部署。"
}

# 动态生成菜单
show_menu() {
    read_config 2>/dev/null || true
    
    cat <<'MENU'

==========================
 Sing-box 管理面板 (快速指令sb)
==========================
1) 查看协议链接
2) 查看配置文件路径
3) 编辑配置文件
MENU

    # 构建协议重置选项映射
    declare -g -A MENU_MAP
    local option=4
    
    if [ "${ENABLE_SS:-false}" = "true" ]; then
        echo "$option) 重置 SS 端口"
        MENU_MAP[$option]="reset_ss"
        option=$((option + 1))
    fi
    
    if [ "${ENABLE_HY2:-false}" = "true" ]; then
        echo "$option) 重置 HY2 端口"
        MENU_MAP[$option]="reset_hy2"
        option=$((option + 1))
    fi
    
    if [ "${ENABLE_TUIC:-false}" = "true" ]; then
        echo "$option) 重置 TUIC 端口"
        MENU_MAP[$option]="reset_tuic"
        option=$((option + 1))
    fi
    
    if [ "${ENABLE_REALITY:-false}" = "true" ]; then
        echo "$option) 重置 Reality 端口"
        MENU_MAP[$option]="reset_reality"
        option=$((option + 1))
    fi
    
    # 固定功能选项
    MENU_MAP[$option]="start"
    echo "$option) 启动服务"
    option=$((option + 1))
    
    MENU_MAP[$option]="stop"
    echo "$((option))) 停止服务"
    option=$((option + 1))
    
    MENU_MAP[$option]="restart"
    echo "$((option))) 重启服务"
    option=$((option + 1))
    
    MENU_MAP[$option]="status"
    echo "$((option))) 查看状态"
    option=$((option + 1))
    
    MENU_MAP[$option]="update"
    echo "$option) 更新 sing-box"
    option=$((option + 1))

    MENU_MAP[$option]="route_manage"
    echo "$option) 路由管理"
    option=$((option + 1))

    MENU_MAP[$option]="relay"
    echo "$((option))) 生成线路机脚本(出口为本机ss协议)"
    option=$((option + 1))
    
    MENU_MAP[$option]="uninstall"
    echo "$((option))) 卸载 sing-box"
    
    cat <<MENU2
0) 退出
==========================
MENU2
}

# 主循环
while true; do
    show_menu
    read -r -p "请输入选项: " opt || exit 0
    [[ "$opt" =~ ^[0-9]+$ ]] || { warn "无效选项"; continue; }
    
    # 处理退出
    if [ "$opt" = "0" ]; then
        exit 0
    fi
    
    # 处理固定选项
    case "$opt" in
        1) action_view_uri || warn "操作未完成" ;;
        2) action_view_config ;;
        3) action_edit_config || warn "操作未完成" ;;
        *)
            # 处理动态选项
            action="${MENU_MAP[$opt]:-}"
            case "$action" in
                reset_ss) action_reset_ss || warn "操作未完成" ;;
                reset_hy2) action_reset_hy2 || warn "操作未完成" ;;
                reset_tuic) action_reset_tuic || warn "操作未完成" ;;
                reset_reality) action_reset_reality || warn "操作未完成" ;;
                start) service_start && info "已启动" ;;
                stop) service_stop && info "已停止" ;;
                restart) service_restart && info "已重启" ;;
                status) service_status ;;
                update) action_update || warn "操作未完成" ;;
                route_manage) action_route_manage || warn "操作未完成" ;;
                modify_outbound) action_modify_outbound || warn "操作未完成" ;;
                relay) action_generate_relay || warn "操作未完成" ;;
                uninstall) action_uninstall; exit 0 ;;
                *) warn "无效选项: $opt" ;;
            esac
            ;;
    esac
    
    echo ""
done
SB_SCRIPT

chmod +x "$SB_PATH"
info "✅ 管理面板已创建,可输入 sb 打开管理面板"
