#!/usr/bin/env bash
# Debian / Ubuntu, systemd >= 247. sudo bash sing-box-install.sh
set -Eeuo pipefail
umask 077
export LC_ALL=C
ROOT=/usr/local/lib/sing-box-443
SERVICE=sing-box-443.service
UNIT=/etc/systemd/system/$SERVICE
SNI=www.bing.com
readonly SB_VERSION=1.14.12

fail() { printf '\033[31m%s\033[0m\n' "$*" >&2; exit 1; }
warn() { printf '%s\n' "$*" >&2; }

dependencies() {
    local tool
    for tool in curl jq openssl sha256sum ss python3 tar gzip; do
        if ! command -v "$tool" >/dev/null; then
            command -v apt-get >/dev/null || fail "请安装 curl jq openssl coreutils iproute2 python3 tar gzip。"
            apt-get update
            DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates jq openssl coreutils iproute2 python3 tar gzip
            return
        fi
    done
}

fetch() {
    curl -qfsSL --proto '=https' --proto-redir '=https' --retry 2 --connect-timeout 10 --max-time 180 "$@"
}

download() {
    local arch tag="v$SB_VERSION" file digest
    case "$(uname -m)" in
        x86_64) arch=amd64; digest=sha256:46c37c49897680f296d2af2b142ddc02fce6f9db139ffbf51b61389f6c22be2a ;;
        aarch64|arm64) arch=arm64; digest=sha256:7dcf7445d816d8a0069255625a70836bb1ff5750c7422d8a13ce74c0a3a19ff6 ;;
        *) fail "仅支持 x86_64 和 arm64。" ;;
    esac
    file="sing-box-${tag#v}-linux-$arch.tar.gz"
    warn "正在下载 sing-box $tag …"
    fetch "https://github.com/SagerNet/sing-box/releases/download/$tag/$file" -o "$tmp/release.tar.gz"
    printf '%s  %s\n' "${digest#sha256:}" "$tmp/release.tar.gz" | sha256sum -c - >&2
    tar -xOzf "$tmp/release.tar.gz" "${file%.tar.gz}/sing-box" > ./sing-box
    chmod 755 ./sing-box
    ./sing-box version >&2
}

server_ip() {
    local ip
    ip=$(curl -q4fsS --max-time 8 https://api.ipify.org) || fail "获取 VPS 公网 IP 失败。"
    python3 -c 'import ipaddress,sys
try:
    ip=ipaddress.ip_address(sys.argv[1].strip())
    if "%" in str(ip) or ip.is_unspecified or ip.is_multicast or ip.is_loopback:
        raise ValueError
    print(ip)
except ValueError:
    sys.exit("未获取到有效的 VPS 公网 IP。")' "$ip"
}

certificate() {
    local days end expected
    days=$(python3 -c 'from datetime import datetime,timezone
d=datetime.now(timezone.utc).date()
try: e=d.replace(year=d.year+100)
except ValueError: e=d.replace(year=d.year+100,day=28)
print((e-d).days)')
    openssl req -new -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
        -nodes -sha256 -days "$days" -subj "/CN=$SNI" -addext "subjectAltName=DNS:$SNI" \
        -addext 'basicConstraints=critical,CA:FALSE' -addext 'extendedKeyUsage=serverAuth' \
        -keyout site.key -out site.crt 2>/dev/null
    end=$(openssl x509 -in site.crt -noout -enddate)
    expected=$(openssl x509 -in site.crt -noout -startdate)
    (( $(date -u -d "${end#*=}" +%s) - $(date -u -d "${expected#*=}" +%s) == days * 86400 )) ||
        fail "证书有效期错误。"
    openssl x509 -in site.crt -noout -dates >&2
}

generate() {
    openssl rand -hex 24 > "$tmp/a"
    openssl rand -hex 24 > "$tmp/h"
    jq -n --rawfile a "$tmp/a" --rawfile h "$tmp/h" --arg s "$SNI" '
        def inbound($type;$password):
          {type:$type,tag:$type,listen:"::",listen_port:443,
           users:[{name:"user",password:($password|rtrimstr("\n"))}],
           tls:{enabled:true,server_name:$s,certificate_path:"site.crt",key_path:"site.key"}};
        {log:{disabled:true},inbounds:[inbound("anytls";$a),inbound("hysteria2";$h)],
         outbounds:[{type:"direct",tag:"direct"}],
      dns:{
        servers:[
          {type:"udp",tag:"cloudflare",server:"1.1.1.1",server_port:53},
          {type:"udp",tag:"google",server:"8.8.8.8",server_port:53}
        ],
        rules:[
          {action:"evaluate",server:"cloudflare",timeout:"1s",speculative:false},
          {match_response:true,response_rcode:"NOERROR",action:"respond"},
          {action:"route",server:"google",timeout:"2s",speculative:false}
        ],
        final:"google",strategy:"prefer_ipv4"
      },
      route:{
        default_domain_resolver:{server:"cloudflare",strategy:"prefer_ipv4"},
        rules:[{action:"resolve",strategy:"prefer_ipv4"}],
        final:"direct"
      }}' > config.json
}

nodes() {
    local fp
    fp=$(openssl x509 -in site.crt -outform DER | sha256sum)
    fp=${fp%% *}
    [[ $fp =~ ^[0-9a-f]{64}$ ]] || fail "证书指纹无效。"
    jq -ce --arg ip "$(<server)" --arg pin "$fp" --arg s "$SNI" '
      .inbounds[] | {name:("Datawave-SG-"+(if .type=="anytls" then "Anytls" else "Hy2" end)),
        type:.type,server:$ip,port:.listen_port,password:.users[0].password,
        sni:$s,fingerprint:$pin,"skip-cert-verify":false,udp:true}' config.json
}

write_service() {
    cat > "$tmp/unit" <<EOF
[Unit]
Description=sing-box AnyTLS and Hysteria 2
After=network.target

[Service]
DynamicUser=yes
LoadCredential=config.json:$ROOT/config.json
LoadCredential=site.key:$ROOT/site.key
LoadCredential=site.crt:$ROOT/site.crt
ExecStart=$ROOT/sing-box run -D \${CREDENTIALS_DIRECTORY} -c \${CREDENTIALS_DIRECTORY}/config.json
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=yes
Restart=on-failure
RestartSec=5
StandardOutput=null
StandardError=null

[Install]
WantedBy=multi-user.target
EOF
}

check_ports() {
    local sockets
    sockets=$(ss -Hlntup 'sport = :443')
    [[ -z $sockets ]] || fail "TCP 或 UDP 443 已被占用，请先检查：$sockets"
}

verify() {
    local pid
    systemctl is-enabled --quiet "$SERVICE" || return 1
    systemctl is-active --quiet "$SERVICE" || return 1
    pid=$(systemctl show -p MainPID --value "$SERVICE") || return 1
    [[ $pid =~ ^[1-9][0-9]*$ ]] || return 1
    ss -Hlntp 'sport = :443' | grep -F "pid=$pid," >/dev/null || return 1
    ss -Hlnup 'sport = :443' | grep -F "pid=$pid," >/dev/null || return 1
}

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    set +e
    if (( created_unit )); then
        systemctl disable --now "$SERVICE" >&2 || warn "服务清理失败，请检查 $SERVICE。"
        rm -f -- "$UNIT"
        systemctl daemon-reload
    fi
    if (( created_root )); then rm -rf -- "$ROOT"; fi
    rm -rf -- "$tmp"
    exit "$status"
}

open_ports() {
    local p
    for p in 443/tcp 443/udp; do
        if command -v ufw >/dev/null && ufw status | grep '^Status: active' >/dev/null; then
            ufw allow "$p" || warn "请手动放行 $p。"
        fi
        if command -v firewall-cmd >/dev/null && systemctl is-active --quiet firewalld; then
            firewall-cmd --add-port="$p" || warn "请手动放行 $p。"
            firewall-cmd --permanent --add-port="$p" || warn "请永久放行 $p。"
        fi
    done
}

run_action() {
    local action=$1 i
    exec 9>/run/lock/sing-box-443.lock
    flock -n 9 || fail "已有安装器正在运行。"
    if [[ -f $ROOT/.managed && -f $UNIT && ! -L $ROOT && ! -L $UNIT ]]; then
        if [[ $action == 2 ]]; then
            cd "$ROOT"
            nodes
        else
            warn "节点已部署。请选择菜单 2 查看节点信息。"
        fi
        return
    fi
    if [[ -e $ROOT || -L $ROOT || -e $UNIT || -L $UNIT ]] || systemctl cat "$SERVICE" &>/dev/null; then
        fail "检测到同名目录、服务或未完成的安装，未修改已有文件。"
    fi
    [[ $action == 1 ]] || fail "请先部署节点。"
    (( $(systemctl --version | awk 'NR==1 {print $2}') >= 247 )) || fail "需要 systemd 247 或更高版本。"
    dependencies >&2
    check_ports
    (umask 022; mkdir -p /usr/local/lib)
    created_root=0 created_unit=0
    tmp=$(mktemp -d /usr/local/lib/.sing-box-443.XXXXXXXX)
    trap cleanup EXIT
    trap 'exit 130' INT TERM
    mkdir "$tmp/new"
    cd "$tmp/new"
    server_ip > server
    download
    certificate
    generate
    openssl verify -check_ss_sig -CAfile site.crt -verify_hostname "$SNI" site.crt >&2
    ./sing-box check -c config.json >&2 || fail "sing-box 配置检查失败。"
    nodes > "$tmp/nodes"
    write_service
    cd /
    mkdir -m711 "$ROOT"
    created_root=1
    mv "$tmp/new/"* "$ROOT/"
    # Create the unit exclusively so an existing file cannot be overwritten.
    set -C
    exec 8>"$UNIT"
    set +C
    created_unit=1
    cat "$tmp/unit" >&8
    exec 8>&-
    chmod 644 "$UNIT"
    systemctl daemon-reload
    systemctl enable --now "$SERVICE" >&2 || fail "无法启用或启动 $SERVICE。"
    for ((i=0; i<20; i++)); do
        if verify; then break; fi
        sleep 0.5
    done
    if ! verify; then
        systemctl show "$SERVICE" -p ActiveState -p Result -p ExecMainStatus >&2 || true
        ss -Hlntup 'sport = :443' >&2 || true
        fail "未确认开机自启及 TCP/UDP 443 监听，正在清理本次安装。"
    fi
    touch "$ROOT/.managed"
    created_root=0 created_unit=0
    open_ports >&2
    warn "已启用开机自启。请确认云防火墙放行 TCP 和 UDP 443。"
    cat "$tmp/nodes"
}

main() {
    local mode status
    (( EUID == 0 )) || fail "请使用 root 运行。"
    [[ -d /run/systemd/system ]] || fail "需要运行中的 systemd。"
    command -v flock >/dev/null || fail "请先安装 util-linux。"
    (( $# == 0 )) || fail "请不带参数运行脚本，在菜单中选择操作。"
    while true; do
        if [[ -t 2 ]]; then printf '\033[H\033[2J' >&2; fi
        printf '\033[92m\n1. 部署 AnyTLS 和 Hysteria 2\n2. 查看节点信息\n0. 退出\033[0m\n' >&2
        read -rp '选择 [回车选 1]：' mode || return 0
        mode=${mode:-1}
        case $mode in
            1|2) ;;
            0) return 0 ;;
            *) continue ;;
        esac
        set +e
        (set -e; run_action "$mode")
        status=$?
        set -e
        if (( status == 130 )); then exit 130; fi
        read -rp '按回车键返回主菜单' || return "$status"
    done
}

main "$@"
