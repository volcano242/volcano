#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

DEFAULT_XRAY_VERSION="v26.12.22"
GEODATA_MIN_VERSION="26.4.25"
GEODATA_URL="https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest"
XRAY_VERSION="${XRAY_VERSION:-$DEFAULT_XRAY_VERSION}"
XRAY_BIN="/usr/local/bin/xray"
CONFIG="/usr/local/etc/xray/config.json"
NODES="/usr/local/etc/xray/nodes.json"
ASSET_DIR="/usr/local/share/xray"
XRAY_SERVICE="/etc/systemd/system/xray.service"
BACKUP_ROOT="/usr/local/lib/xray-backup"
SS_METHOD="2022-blake3-aes-256-gcm"
BLOCKED_PORTS="21、22、23、25、53、110、135–139、445、465、587、3306、3389"
RED=$'\033[31m'
GREEN=$'\033[92m'
RESET=$'\033[0m'
STAGE_DIR=""
STAGED_XRAY=""
BACKUP_DIR=""

fail() {
    printf '错误：%s\n' "$*" >&2
    exit 1
}

warn() {
    printf '提示：%s\n' "$*" >&2
}

trim() {
    local value="$1"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    printf '%s' "$value"
}

cleanup() {
    if [[ -n "$STAGE_DIR" ]]; then
        rm -rf -- "$STAGE_DIR"
    fi
}

detect_xray_arch() {
    case "$(uname -m)" in
        x86_64|amd64) printf '%s' '64' ;;
        aarch64|arm64) printf '%s' 'arm64-v8a' ;;
        armv7l|armv7*) printf '%s' 'arm32-v7a' ;;
        i386|i486|i586|i686) printf '%s' '32' ;;
        *) fail "不支持的 CPU 架构：$(uname -m)" ;;
    esac
}

stage_xray_release() {
    local arch zip_name base checksum local_sum actual_version

    arch="$(detect_xray_arch)"
    zip_name="Xray-linux-${arch}.zip"
    base="https://github.com/XTLS/Xray-core/releases/download/${XRAY_VERSION}"
    mkdir -p "$STAGE_DIR/unpacked"

    printf '下载 Xray %s，%s\n' "$XRAY_VERSION" "$zip_name"

    curl -fL --connect-timeout 15 --max-time 180 --retry 3 --retry-delay 2 \
        -o "$STAGE_DIR/$zip_name" "$base/$zip_name" || fail "下载 Xray release 失败。"
    curl -fL --connect-timeout 15 --max-time 60 --retry 3 --retry-delay 2 \
        -o "$STAGE_DIR/$zip_name.dgst" "$base/$zip_name.dgst" || fail "下载 Xray .dgst 校验文件失败。"

    checksum="$(awk -F '= ' '/256=/ {gsub(/\r/, "", $2); print tolower($2); exit}' "$STAGE_DIR/$zip_name.dgst")"
    [[ "$checksum" =~ ^[0-9a-f]{64}$ ]] || fail "无法从官方 .dgst 中解析 SHA-256。"
    local_sum="$(sha256sum "$STAGE_DIR/$zip_name" | awk '{print tolower($1)}')"
    [[ "$local_sum" == "$checksum" ]] || fail "Xray SHA-256 校验失败。"
    echo "Xray SHA-256 校验通过。"

    unzip -q "$STAGE_DIR/$zip_name" -d "$STAGE_DIR/unpacked"
    STAGED_XRAY="$STAGE_DIR/unpacked/xray"
    [[ -f "$STAGED_XRAY" ]] || fail "Xray release 中未找到 xray 二进制。"
    chmod 755 "$STAGED_XRAY"

    actual_version="$("$STAGED_XRAY" version 2>/dev/null | awk 'NR==1 {print $2}')"
    [[ "$actual_version" == "${XRAY_VERSION#v}" ]] || fail "下载到的 Xray 版本异常：期望 ${XRAY_VERSION#v}，实际 ${actual_version:-unknown}。"

}

write_staged_service() {
    cat >"$STAGE_DIR/xray.service" <<'EOF_SERVICE'
[Unit]
Description=Xray Service
Documentation=https://github.com/XTLS/Xray-core
After=network.target nss-lookup.target

[Service]
User=root
Group=root
Environment=TZ=Asia/Singapore
Environment=XRAY_LOCATION_ASSET=/usr/local/share/xray
ExecStart=/usr/local/bin/xray run -config /usr/local/etc/xray/config.json
Restart=on-failure
RestartPreventExitStatus=23
LimitNPROC=10000
LimitNOFILE=1000000
RuntimeDirectory=xray
RuntimeDirectoryMode=0755

[Install]
WantedBy=multi-user.target
EOF_SERVICE
}

install_dependencies() {
    local tool
    for tool in curl jq unzip sha256sum ss openssl; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            command -v apt-get >/dev/null 2>&1 || fail "请先安装 curl、jq、unzip、coreutils、iproute2 和 openssl。"
            apt-get update
            DEBIAN_FRONTEND=noninteractive apt-get install -y curl ca-certificates jq unzip coreutils iproute2 openssl
            return
        fi
    done
}

read_mode() {
    local choice
    printf '\n%s' "$GREEN" >&2
    printf '%s\n' \
        '1. 部署 VLESS Encryption' \
        '2. 部署 SS2022' \
        '3. 部署 VLESS Encryption 和 SS2022' \
        '4. 查看节点信息' \
        '5. 更新 Xray 版本' >&2
    printf '%s' "$RESET" >&2
    while true; do
        printf '选择 [1–5，回车选 1]：' >&2
        if ! read -r choice; then
            [[ -t 0 ]] || return 1
            printf '\n' >&2
            continue
        fi
        choice="$(trim "$choice")"
        case "${choice:-1}" in
            1|2|3|4|5) printf '%s' "${choice:-1}"; return ;;
            *) warn "请输入 1–5。" ;;
        esac
    done
}

port_error() {
    printf '端口 %s%s%s %s，请重新输入。\n' "$RED" "$1" "$RESET" "$2" >&2
}

read_port() {
    local protocol="$1" config="$2" other="$3" input port sockets
    while true; do
        printf '%s 端口（1–9999）：' "$protocol" >&2
        read -r input || fail "未读取到端口。"
        input="$(trim "$input")"
        if [[ ! "$input" =~ ^[0-9]{1,4}$ ]]; then
            warn "请输入 1–9999 的整数。"
            continue
        fi
        port=$((10#$input))
        case "$port" in
            0) port_error "$port" "超出范围"; continue ;;
            21|22|23|25|53|110|135|136|137|138|139|445|465|587|3306|3389)
                port_error "$port" "禁止使用"
                continue
                ;;
        esac
        if [[ "$port" == "$other" ]] ||
            jq -e --argjson port "$port" '
                any(.inbounds[]?; (.port | tostring | split("-")) as $range
                    | ($range[0] | tonumber?) as $first
                    | ($range[-1] | tonumber?) as $last
                    | $port >= $first and $port <= $last)
            ' "$config" >/dev/null; then
            port_error "$port" "已被配置中的入站选用"
            continue
        fi
        sockets="$(ss -H -tan "sport = :$port")" || fail "无法检查 TCP 端口占用。"
        if [[ -z "$sockets" && "$protocol" == SS2022 ]]; then
            sockets="$(ss -H -uan "sport = :$port")" || fail "无法检查 UDP 端口占用。"
        fi
        if [[ -n "$sockets" ]]; then
            port_error "$port" "已被占用"
            continue
        fi
        printf '%s' "$port"
        return
    done
}

node_inbounds() {
    jq '[
        .inbounds[]? | select(
            (.protocol == "vless" and ((.settings.decryption // "") | startswith("mlkem768x25519plus.")))
            or (.protocol == "shadowsocks" and .settings.method == "2022-blake3-aes-256-gcm")
        )
    ]' "$1"
}

generate_inbounds() {
    local vless_port="$1" ss_port="$2" core="$3" uuid keypair seed password
    if [[ -n "$vless_port" ]]; then
        uuid="$("$core" uuid)"
        [[ "$uuid" =~ ^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$ ]] || fail "Xray 未生成有效 UUID。"
        keypair="$("$core" mlkem768)"
        seed="$(awk '/^Seed: / {print $2}' <<<"$keypair")"
        [[ "$seed" =~ ^[A-Za-z0-9_-]{86}$ ]] || fail "Xray 未生成有效 ML-KEM-768 密钥。"
        jq -n --argjson port "$vless_port" --arg uuid "$uuid" \
            --arg decryption "mlkem768x25519plus.xorpub.600s.$seed" '
            {tag:"vless-enc-in",listen:"::",port:$port,protocol:"vless",
             settings:{users:[{id:$uuid,flow:"xtls-rprx-vision"}],decryption:$decryption},
             streamSettings:{network:"raw",security:"none"}}
        '
    fi
    if [[ -n "$ss_port" ]]; then
        password="$(openssl rand -base64 32)"
        [[ "$password" =~ ^[A-Za-z0-9+/]{43}=$ ]] || fail "无法生成 SS2022 的 32 字节随机密钥。"
        jq -n --argjson port "$ss_port" --arg method "$SS_METHOD" --arg password "$password" '
            {tag:"ss-in",listen:"::",port:$port,protocol:"shadowsocks",
             settings:{method:$method,password:$password,network:"tcp,udp"}}
        '
    fi
}

client_encryption() {
    local core="$1" server_value="$2" scheme appearance lifetime mode part output public
    local -a fields
    IFS=. read -r -a fields <<<"$server_value"
    scheme="${fields[0]}"
    appearance="${fields[1]}"
    lifetime="${fields[2]%s}"
    mode="0rtt"
    case "$lifetime" in
        0|0-0) mode="1rtt" ;;
    esac
    printf '%s.%s.%s' "$scheme" "$appearance" "$mode"
    for part in "${fields[@]:3}"; do
        if [[ "$part" =~ ^[A-Za-z0-9_-]{86}$ ]]; then
            output="$("$core" mlkem768 -i "$part")" || return 1
            public="$(awk '/^Client: / {print $2}' <<<"$output")"
            [[ ${#public} -eq 1579 && "$public" =~ ^[A-Za-z0-9_-]+$ ]] || return 1
        elif [[ "$part" =~ ^[A-Za-z0-9_-]{43}$ ]]; then
            output="$("$core" x25519 -i "$part")" || return 1
            public="$(awk '/^(Password|PublicKey): / {print $2}' <<<"$output")"
            [[ "$public" =~ ^[A-Za-z0-9_-]{43}$ ]] || return 1
        elif [[ "$part" =~ ^[0-9]+-[0-9]+-[0-9]+$ ]]; then
            public="$part"
        else
            return 1
        fi
        printf '.%s' "$public"
    done
}

node_host() {
    local server
    server="${XRAY_PUBLIC_HOST:-}"
    if [[ -z "$server" && -s "$NODES" ]]; then
        server="$(jq -nr 'first(inputs | (.proxies[0].server // .server // empty))' "$NODES" 2>/dev/null || true)"
    fi
    if [[ -z "$server" ]]; then
        server="$(curl -4fsS --connect-timeout 5 --max-time 10 https://api.ipify.org 2>/dev/null || true)"
    fi
    if [[ -z "$server" ]]; then
        server="$(curl -6fsS --connect-timeout 5 --max-time 10 https://api64.ipify.org 2>/dev/null || true)"
    fi
    if [[ -z "$server" ]]; then
        printf '无法自动检测公网地址，请输入节点 IP 或域名：' >&2
        read -r server || fail "未读取到节点地址。"
    fi
    server="$(trim "$server")"
    [[ "$server" =~ ^[A-Za-z0-9:.%-]+$ ]] || fail "节点地址格式无效。"
    printf '%s' "$server"
}

node_name_prefix() {
    local server="$1" geo
    geo="$(curl -fsS -A 'xray-install' --connect-timeout 5 --max-time 10 \
        "https://api.ip.sb/geoip/$server" 2>/dev/null || true)"
    if [[ -n "$geo" ]]; then
        jq -r '
            ((.country_code // "") | ascii_upcase) as $country
            | ($country | if test("^[A-Z]{2}$") then explode | map(. + 127397) | implode else "" end) as $flag
            | [$flag, (.asn_organization // (if .asn then "AS\(.asn)" else "VPS" end))]
            | map(select(length > 0)) | join(" ")
        ' <<<"$geo" 2>/dev/null || true
    fi
}

write_nodes() {
    local config="$1" core="$2" file="$3" inbounds server name inbound encryption descriptor
    inbounds="$(node_inbounds "$config")"
    if [[ "$inbounds" == '[]' ]]; then
        : >"$file"
        return
    fi
    server="$(node_host)"
    name="$(node_name_prefix "$server")"
    jq -c '.[]' <<<"$inbounds" >"$STAGE_DIR/node-inbounds.jsonl"
    while IFS= read -r inbound; do
        descriptor="$(jq -r '.settings.decryption // empty' <<<"$inbound")"
        encryption=""
        if [[ -n "$descriptor" ]]; then
            encryption="$(client_encryption "$core" "$descriptor")" || fail "无法从已有 VLESS 入站恢复客户端参数。"
        fi
        jq -c --arg server "$server" --arg prefix "${name:-VPS}" --arg encryption "$encryption" '
            . as $inbound
            | if .protocol == "shadowsocks" then
                {type:"ss",udp:true,server:$server,port:(.port | tonumber),
                 cipher:.settings.method,password:.settings.password,name:"\($prefix) SS2022"}
              else
                .settings.users[] as $user
                | {type:"vless",udp:true,server:$server,port:($inbound.port | tonumber),
                   uuid:$user.id,flow:($user.flow // $inbound.settings.flow // ""),network:"tcp",
                   encryption:$encryption,"packet-encoding":"xudp",tls:false,
                   name:"\($prefix) VLESS-ENC"}
              end
        ' <<<"$inbound"
    done <"$STAGE_DIR/node-inbounds.jsonl" >"$STAGE_DIR/nodes.jsonl"
    jq -cs '
        reduce .[] as $node ({counts:{},nodes:[]};
            .counts[$node.name] += 1
            | .counts[$node.name] as $count
            | .nodes += [$node | if $count > 1 then .name += " \($count)" else . end]
        )
        | .nodes[]
    ' "$STAGE_DIR/nodes.jsonl" >"$file"
}

atomic_install() {
    local source="$1" target="$2" permissions="$3"
    install -m "$permissions" -- "$source" "$target.new"
    mv -fT -- "$target.new" "$target"
}

transaction_files=()
transaction_sources=()
transaction_modes=()
service_attempted=false
enable_attempted=false
daemon_changed=false
was_active=false
new_unit=false

add_to_transaction() {
    transaction_files+=("$2")
    transaction_sources+=("$1")
    transaction_modes+=("$3")
}

rollback() {
    local index target backup rollback_ok=true exit_status="${1:-1}"
    trap - ERR
    trap '' INT TERM
    set +e
    warn "执行失败，正在恢复修改前的文件和服务状态。"
    if "$service_attempted"; then
        systemctl stop xray.service || rollback_ok=false
    fi
    if "$enable_attempted"; then
        systemctl disable xray.service || rollback_ok=false
    fi
    for index in "${!transaction_files[@]}"; do
        target="${transaction_files[index]}"
        backup="$BACKUP_DIR/$(basename "$target")"
        rm -f -- "$target.new" || rollback_ok=false
        if [[ -e "$backup" || -L "$backup" ]]; then
            cp -a -- "$backup" "$target.new" && mv -fT -- "$target.new" "$target" || rollback_ok=false
        else
            rm -f -- "$target" || rollback_ok=false
        fi
    done
    if "$daemon_changed"; then
        systemctl daemon-reload || rollback_ok=false
    fi
    if "$service_attempted" && "$was_active"; then
        systemctl start xray.service || rollback_ok=false
    fi
    if "$rollback_ok"; then
        warn "已回滚。备份目录：$BACKUP_DIR"
    else
        printf '错误：自动回滚未完全成功，请检查备份目录：%s\n' "$BACKUP_DIR" >&2
    fi
    exit "$exit_status"
}

apply_transaction() {
    local index target
    if systemctl is-active --quiet xray.service; then
        was_active=true
    fi
    mkdir -p -- "$BACKUP_ROOT"
    BACKUP_DIR="$(mktemp -d "$BACKUP_ROOT/$(date +%Y%m%d-%H%M%S)-XXXXXX")"
    for target in "${transaction_files[@]}"; do
        mkdir -p -- "$(dirname "$target")"
        if [[ -e "$target" || -L "$target" ]]; then
            cp -a -- "$target" "$BACKUP_DIR/"
        fi
    done

    trap rollback ERR TERM
    trap 'rollback 130' INT
    for index in "${!transaction_files[@]}"; do
        atomic_install "${transaction_sources[index]}" "${transaction_files[index]}" "${transaction_modes[index]}"
    done
    if "$new_unit"; then
        daemon_changed=true
        systemctl daemon-reload
        enable_attempted=true
        systemctl enable xray.service
    fi
    service_attempted=true
    systemctl restart xray.service
    sleep 1
    systemctl is-active --quiet xray.service
    trap - ERR TERM
    trap 'exit 130' INT
    printf '备份目录：%s\n' "$BACKUP_DIR" >&2
}

check_config() {
    local core="$1" config="$2" assets="$3"
    XRAY_LOCATION_ASSET="$assets" "$core" run -test -config "$config" >&2 || fail "Xray 配置预检失败。"
}

open_port() {
    local port="$1" transport="$2"
    if command -v ufw >/dev/null 2>&1 && LC_ALL=C ufw status 2>/dev/null | grep '^Status: active' >/dev/null; then
        ufw allow "$port/$transport" >&2 || warn "UFW 放行 $port/$transport 失败。"
    fi
    if command -v firewall-cmd >/dev/null 2>&1 && systemctl is-active --quiet firewalld; then
        if ! firewall-cmd --permanent --add-port="$port/$transport" >&2 || ! firewall-cmd --reload >&2; then
            warn "firewalld 放行 $port/$transport 失败。"
        fi
    fi
}

supports_geodata_updates() {
    [[ "$(printf '%s\n' "$GEODATA_MIN_VERSION" "$1" | LC_ALL=C sort -V | sed -n '1p')" == "$GEODATA_MIN_VERSION" ]]
}

stage_geodata_assets() {
    local assets="$1" file existing expected actual
    mkdir -p -- "$assets"
    for existing in "$ASSET_DIR"/*; do
        [[ -e "$existing" || -L "$existing" ]] || continue
        case "${existing##*/}" in
            geoip.dat|geosite.dat|geoip.dat.sha256sum|geosite.dat.sha256sum) continue ;;
        esac
        cp -a -- "$existing" "$assets/"
    done
    for file in geoip.dat geosite.dat; do
        curl -fsSL --connect-timeout 15 --max-time 120 --retry 3 \
            -o "$assets/$file" "$GEODATA_URL/$file" || fail "下载 $file 失败。"
        curl -fsSL --connect-timeout 15 --max-time 30 --retry 3 \
            -o "$assets/$file.sha256sum" "$GEODATA_URL/$file.sha256sum" || fail "下载 $file 校验文件失败。"
        expected="$(awk 'NR == 1 {print tolower($1)}' "$assets/$file.sha256sum")"
        actual="$(sha256sum "$assets/$file" | awk '{print tolower($1)}')"
        [[ "$expected" =~ ^[0-9a-f]{64}$ && "$actual" == "$expected" ]] || fail "$file SHA-256 校验失败。"
        add_to_transaction "$assets/$file" "$ASSET_DIR/$file" 0644
    done
}

prepare_fresh_config() {
    jq -n '{
        log:{loglevel:"none"},
        dns:{servers:[{address:"1.1.1.1"},{address:"8.8.8.8"}],enableParallelQuery:false},
        inbounds:[],
        outbounds:[{
            tag:"direct",
            protocol:"freedom",
            settings:{},
            streamSettings:{sockopt:{
                domainStrategy:"UseIP",
                happyEyeballs:{
                    tryDelayMs:250,
                    prioritizeIPv6:false,
                    interleave:1,
                    maxConcurrentTry:4
                }
            }}
        }],
        routing:{domainStrategy:"AsIs",rules:[{network:"tcp,udp",outboundTag:"direct"}]}
    }' >"$1"
}

deploy() {
    local mode="$1" source="$CONFIG" core="$XRAY_BIN" assets="$ASSET_DIR" inbounds version geo_assets
    local add_vless=false add_ss=false vless_port="" ss_port=""
    if [[ ! -e "$source" ]]; then
        source="$STAGE_DIR/base.json"
        prepare_fresh_config "$source"
    fi
    jq -e 'type == "object" and ((.inbounds // []) | type == "array")' "$source" >/dev/null ||
        fail "现有 config.json 不是可编辑的 JSON 配置。"
    inbounds="$(node_inbounds "$source")"
    if [[ "$mode" == 1 || "$mode" == 3 ]] && ! jq -e 'any(.[]; .protocol == "vless")' <<<"$inbounds" >/dev/null; then
        add_vless=true
    fi
    if [[ "$mode" == 2 || "$mode" == 3 ]] && ! jq -e 'any(.[]; .protocol == "shadowsocks")' <<<"$inbounds" >/dev/null; then
        add_ss=true
    fi
    if "$add_vless" || "$add_ss"; then
        printf '以下端口不能使用：%s%s%s\n' "$RED" "$BLOCKED_PORTS" "$RESET" >&2
    fi
    if "$add_vless"; then
        vless_port="$(read_port 'VLESS Encryption' "$source" "")"
    fi
    if "$add_ss"; then
        ss_port="$(read_port SS2022 "$source" "$vless_port")"
    fi

    if [[ ! -x "$core" ]]; then
        stage_xray_release >&2
        core="$STAGED_XRAY"
        add_to_transaction "$core" "$XRAY_BIN" 0755
    fi
    version="$("$core" version | awk 'NR == 1 {print $2}')"
    supports_geodata_updates "$version" ||
        fail "Xray v$version 不支持内置 GeoData 更新，请先用菜单 5 升级到 v$GEODATA_MIN_VERSION 或更新版本。"

    geo_assets="$(jq -cn --arg url "$GEODATA_URL" '
        ["geoip.dat","geosite.dat"] | map({file:.,url:($url + "/" + .)})
    ')"
    if [[ ! -s "$ASSET_DIR/geoip.dat" || ! -s "$ASSET_DIR/geosite.dat" ]] ||
        ! jq -e --argjson managed "$geo_assets" '
            (.geodata.assets // []) as $installed
            | all($managed[]; . as $asset | any($installed[]; . == $asset))
        ' "$source" >/dev/null; then
        assets="$STAGE_DIR/geodata"
        stage_geodata_assets "$assets"
    fi
    if [[ "$(systemctl show -p LoadState --value xray.service)" == not-found ]]; then
        write_staged_service
        add_to_transaction "$STAGE_DIR/xray.service" "$XRAY_SERVICE" 0644
        new_unit=true
    fi
    generate_inbounds "$vless_port" "$ss_port" "$core" >"$STAGE_DIR/new-inbounds.json"
    jq --slurpfile additions "$STAGE_DIR/new-inbounds.json" --argjson managed "$geo_assets" '
        .inbounds = ((.inbounds // []) + $additions)
        | .geodata |= (
            (. // {})
            | .cron = "0 4 * * *"
            | .assets = ((.assets // []) | map(select(.file != "geoip.dat" and .file != "geosite.dat"))) + $managed
        )
    ' "$source" >"$STAGE_DIR/config.json"
    if (( ${#transaction_files[@]} == 0 )) &&
        jq -e --slurpfile staged "$STAGE_DIR/config.json" '. == $staged[0]' "$source" >/dev/null; then
        warn "所选协议已部署。"
        show_nodes
        return
    fi
    check_config "$core" "$STAGE_DIR/config.json" "$assets"
    write_nodes "$STAGE_DIR/config.json" "$core" "$STAGE_DIR/nodes.json"
    add_to_transaction "$STAGE_DIR/config.json" "$CONFIG" 0600
    add_to_transaction "$STAGE_DIR/nodes.json" "$NODES" 0600
    apply_transaction
    if [[ -n "$vless_port" ]]; then
        open_port "$vless_port" tcp
        warn "请确认云服务商安全组放行 $vless_port/TCP。"
    fi
    if [[ -n "$ss_port" ]]; then
        open_port "$ss_port" tcp
        open_port "$ss_port" udp
        warn "请确认云服务商安全组放行 $ss_port/TCP 和 UDP。"
    fi
    cat -- "$NODES"
}

show_nodes() {
    if [[ ! -f "$CONFIG" ]]; then
        return
    fi
    command -v jq >/dev/null 2>&1 || fail "读取节点信息需要 jq。"
    write_nodes "$CONFIG" "$XRAY_BIN" "$STAGE_DIR/nodes.json"
    atomic_install "$STAGE_DIR/nodes.json" "$NODES" 0600
    cat -- "$NODES"
}

recent_stable_versions() {
    local page=1 response tags
    local -a versions=()
    while true; do
        response="$(curl -fsSL --connect-timeout 10 --max-time 30 \
            "https://api.github.com/repos/XTLS/Xray-core/releases?per_page=100&page=$page")" ||
            fail "无法获取 GitHub 版本列表。"
        tags="$(jq -r '
            if type != "array" then error("invalid releases response") else
                .[] | select(.draft == false and .prerelease == false)
                | .tag_name | select(test("^v[0-9]+\\.[0-9]+\\.[0-9]+$"))
            end
        ' <<<"$response")" || fail "无法读取 GitHub 版本列表。"
        if [[ -n "$tags" ]]; then
            mapfile -t versions < <(printf '%s\n' "${versions[@]}" "$tags" | sed '/^$/d' | LC_ALL=C sort -Vru)
        fi
        if (( ${#versions[@]} >= 10 )) || [[ "$(jq 'length' <<<"$response")" -lt 100 ]]; then
            break
        fi
        page=$((page + 1))
    done
    (( ${#versions[@]} > 0 )) || fail "GitHub 没有返回稳定版本。"
    printf '%s\n' "${versions[@]:0:10}"
}

upgrade() {
    local current list choice index
    local -a versions
    [[ -x "$XRAY_BIN" && -f "$CONFIG" ]] || fail "请先部署 Xray。"
    [[ "$(systemctl show -p LoadState --value xray.service)" == loaded ]] || fail "未找到已安装的 xray.service。"
    current="$("$XRAY_BIN" version | awk 'NR == 1 {print $2}')"
    printf '当前版本：v%s\n' "$current" >&2

    list="$(recent_stable_versions)"
    mapfile -t versions <<<"$list"
    for index in "${!versions[@]}"; do
        printf '%s%2d. %s%s\n' "$GREEN" "$((index + 1))" "${versions[index]}" "$RESET" >&2
    done
    while true; do
        printf '请选择版本 [1–%s，回车选 1]：' "${#versions[@]}" >&2
        read -r choice || fail "未读取到版本选项。"
        choice="$(trim "$choice")"
        choice="${choice:-1}"
        if [[ "$choice" =~ ^([1-9]|10)$ ]] && (( choice <= ${#versions[@]} )); then
            XRAY_VERSION="${versions[choice - 1]}"
            break
        fi
        warn "请输入 1–${#versions[@]}。"
    done

    if [[ "$XRAY_VERSION" == "v$current" ]]; then
        warn "已安装 Xray $XRAY_VERSION。"
        return
    fi
    if ! supports_geodata_updates "${XRAY_VERSION#v}" &&
        jq -e '(.geodata.cron // "") != ""' "$CONFIG" >/dev/null; then
        warn "$XRAY_VERSION 不支持内置 GeoData 更新，定时更新在该版本下不会运行。"
    fi
    stage_xray_release >&2
    check_config "$STAGED_XRAY" "$CONFIG" "$ASSET_DIR"
    add_to_transaction "$STAGED_XRAY" "$XRAY_BIN" 0755
    apply_transaction
    printf '已安装 Xray %s。\n' "$XRAY_VERSION" >&2
}

run_action() {
    local mode="$1"
    trap 'exit 130' INT
    exec 9>/run/lock/xray-maintenance.lock
    flock -n 9 || fail "另一个 Xray 安装器正在运行，请稍后重试。"
    STAGE_DIR="$(mktemp -d)"
    trap cleanup EXIT

    if [[ "$mode" == 4 ]]; then
        show_nodes
        return
    fi
    install_dependencies >&2
    case "$mode" in
        1|2|3) deploy "$mode" ;;
        5) upgrade ;;
    esac
}

clear_terminal() {
    if [[ -t 2 ]]; then
        printf '\033[H\033[2J\033[3J' >&2
    fi
}

main() {
    local mode status
    trap 'exit 130' INT
    clear_terminal
    [[ "$(id -u)" == 0 ]] || fail "请使用 root 用户运行此脚本。"
    command -v systemctl >/dev/null 2>&1 || fail "此安装器需要 systemd。"
    command -v flock >/dev/null 2>&1 || fail "此安装器需要 util-linux 的 flock。"

    while mode="$(read_mode)"; do
        # Each action keeps errexit and cleans up its own files and lock.
        set +e
        (
            set -e
            run_action "$mode"
        )
        status=$?
        set -e
        if (( status == 130 )); then
            exit 130
        fi
        if [[ -t 0 && -t 2 ]]; then
            while true; do
                printf '\n按回车键返回主菜单' >&2
                if IFS= read -r; then
                    break
                fi
            done
            clear_terminal
        fi
    done
}

main "$@"
