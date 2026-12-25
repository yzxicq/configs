#!/bin/sh
# DMS ImmortalWrt sing-box gateway utility | v1.0.1
# 三河企业旁路由专用。无订阅凭据；在获授权的设备上运行。
# BusyBox ash compatible. No automatic upstream DHCP/firewall takeover.
umask 077
VERSION=1.0.1
SB_VERSION=1.14.11
AD=10.19.0.8
GW=10.19.20.1
DEFAULT_IP=10.19.20.3
MASK=255.255.254.0
TUN_DNS=172.19.0.2
MAIL=mail.doppelmayr.cn
MAIL_IP=10.19.0.6
ROOT=/etc/sing-box-dms
CONFIG=$ROOT/config.json
BIN=/usr/local/bin/sing-box-dms
SERVICE=/etc/init.d/sing-box-dms
BACKUP=/root/dms-router-backups
WORK=
LAST_BACKUP=
TTY_HIDDEN=0

say() { printf '%s\n' "$*"; }
warn() { printf '注意：%s\n' "$*" >&2; }
fail() { printf '错误：%s\n' "$*" >&2; return 1; }
has() { command -v "$1" >/dev/null 2>&1; }
ask() { printf '%s' "$1"; IFS= read -r REPLY || REPLY=; }
confirm() { ask "$1 [y/N] "; case "$REPLY" in y|Y|yes|YES) return 0;; *) say "已取消。"; return 1;; esac; }
pause() { printf '\n按 Enter 返回菜单…'; IFS= read -r _ || :; }
cleanup() {
    if [ "$TTY_HIDDEN" = 1 ]; then stty echo 2>/dev/null || :; TTY_HIDDEN=0; fi
    [ -z "$WORK" ] || rm -rf "$WORK"
    WORK=
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
new_work() { cleanup; WORK=$(mktemp -d /tmp/dms-router.XXXXXX) || return 1; }
require_platform() {
    [ "$(id -u)" = 0 ] || { fail "请使用 root 运行。"; return 1; }
    [ -r /etc/openwrt_release ] && has uci && [ -d /etc/config ] || { fail "仅支持 OpenWrt/ImmortalWrt。"; return 1; }
    if ! grep -qi immortalwrt /etc/openwrt_release /etc/os-release 2>/dev/null; then
        warn "未识别为 ImmortalWrt；脚本针对三河 ImmortalWrt 验证方案设计。"
        confirm "仍要进入菜单吗？" || return 1
    fi
}
snapshot() {
    mkdir -p "$BACKUP" || return 1
    chmod 700 "$BACKUP" || return 1
    LAST_BACKUP=$(mktemp -d "$BACKUP/$(date +%Y%m%d-%H%M%S).XXXXXX") || return 1
    for f in network dhcp firewall; do
        [ ! -f "/etc/config/$f" ] || cp -p "/etc/config/$f" "$LAST_BACKUP/$f" || return 1
    done
    if [ -f "$CONFIG" ]; then cp -p "$CONFIG" "$LAST_BACKUP/config.json" || return 1; fi
    if [ -f "$SERVICE" ]; then cp -p "$SERVICE" "$LAST_BACKUP/sing-box-dms.init" || return 1; fi
    say "备份：$LAST_BACKUP（含敏感内容，仅 root 可访问，不要上传 GitHub）"
}
current_bin() {
    if [ -x "$BIN" ]; then echo "$BIN"; elif has sing-box; then command -v sing-box; else return 1; fi
}
dns_test() { # domain, server, expected literal
    say "DNS $1 -> $2"
    ANSWER=$(dns_query "$1" "$2" 2>&1)
    printf '%s\n' "$ANSWER" | sed -n '1,12p'
    printf '%s\n' "$ANSWER" | awk -v ip="$3" '$1=="Address:" && $2==ip {found=1} END {exit !found}'
}
fake_test() {
    ANSWER=$(dns_query "${2:-www.google.com}" "$1" 2>&1)
    printf '%s\n' "$ANSWER" | sed -n '1,12p'
    printf '%s\n' "$ANSWER" | grep -E 'Address:[[:space:]]+198\.19\.' >/dev/null
}
# v1.0.1: OpenWrt procd restart may return before dnsmasq binds its sockets.
# Check both loopback UDP and TCP 53; functional tests remain decisive.
dnsmasq_port_ready() {
    if has netstat && netstat -ln 2>/dev/null | awk '
        ($4=="127.0.0.1:53" || $4=="0.0.0.0:53") {
            if ($1~/^tcp/ && $NF=="LISTEN") tcp=1
            if ($1~/^udp/) udp=1
        } END {exit !(tcp && udp)}'; then
        return 0
    fi
    [ -r /proc/net/tcp ] && [ -r /proc/net/udp ] || return 1
    awk '$2=="0100007F:0035" || $2=="00000000:0035" {if ($4=="0A") ok=1} END {exit !ok}' /proc/net/tcp &&
        awk '$2=="0100007F:0035" || $2=="00000000:0035" {ok=1} END {exit !ok}' /proc/net/udp
}
dnsmasq_diagnostics() {
    warn "DNS 诊断（回滚前）："
    if has netstat; then netstat -lnp 2>/dev/null | grep -E ':53[[:space:]]' || :; fi
    if has logread; then logread 2>/dev/null | grep -i dnsmasq | tail -n 30 || :; fi
}
restart_dnsmasq_wait() {
    say "重启 dnsmasq，等待本机 TCP/UDP 53 端口就绪（最多约30秒）..."
    /etc/init.d/dnsmasq restart || { dnsmasq_diagnostics; return 1; }
    local attempt=0
    while [ "$attempt" -lt 15 ]; do
        sleep 2
        attempt=$((attempt+1))
        if dnsmasq_port_ready; then
            say "本机 DNS 端口已就绪（第 $attempt 次检测）。"
            return 0
        fi
    done
    warn "等待 DNS 端口超时。"
    dnsmasq_diagnostics
    return 1
}
dns_query() {
    # BusyBox timeout exists on most ImmortalWrt builds. Keep compatibility if absent.
    if has timeout; then timeout 6 nslookup "$@"; else nslookup "$@"; fi
}
verify_dns_retry() {
    local mode="$1" attempt=0 consecutive=0
    # Two successful rounds in succession; don't mistake an old socket/cache for readiness.
    while [ "$attempt" -lt 6 ]; do
        attempt=$((attempt+1))
        say "DNS 功能验收：第 $attempt/6 轮（需要连续2轮通过）。"
        if dnsmasq_port_ready && dns_validation_round "$mode"; then
            consecutive=$((consecutive+1))
            if [ "$consecutive" -ge 2 ]; then say "DNS 连续两轮验收通过。"; return 0; fi
        else
            consecutive=0
            warn "本轮未通过，等待服务就绪后重试。"
        fi
        [ "$attempt" -ge 6 ] || sleep 3
    done
    warn "DNS 多轮验收未通过。"
    dnsmasq_diagnostics
    return 1
}
restore_dns_only() {
    # For menu 7/8: never restart odhcpd or alter network/firewall.
    [ -f "$1/dhcp" ] || { fail "备份缺少 dhcp"; return 1; }
    uci -q revert dhcp || :
    cp -p "$1/dhcp" /etc/config/dhcp || return 1
    restart_dnsmasq_wait || return 1
    say "已恢复原 dhcp 配置，DNS 端口已重新就绪。请按原配置验证解析。"
}
dns_validation_round() {
    dns_test "$MAIL" 127.0.0.1 "$MAIL_IP" || return 1
    if [ "$1" = integrated ]; then
        fake_test 127.0.0.1 www.google.com && fake_test 127.0.0.1 www.youtube.com || return 1
    fi
}
pm_install() {
    if has apk; then apk update && apk add "$@"
    elif has opkg; then opkg update && opkg install "$@"
    else fail "没有可用的包管理器 (apk/opkg)。"; fi
}
status() {
    say "===== 只读状态 ====="
    cat /etc/openwrt_release
    uname -m; uname -r
    ip -4 addr show; ip -4 route show
    say "--- DHCP 配置 ---"
    uci show dhcp | grep -E '=dhcp|\.interface=|\.ignore=|\.ra=|\.dhcpv6=|\.noresolv=|\.server=|\.rebind_domain=' || :
    say "--- DNS 端口 ---"
    if has netstat; then netstat -lnp 2>/dev/null | grep -E ':(53|7890|9090|9095)[[:space:]]' || :; fi
    if has fw4; then say "firewall4: 已安装"; else warn "未发现 firewall4"; fi
    if has nft; then nft list tables 2>/dev/null || :; fi
    [ -c /dev/net/tun ] && say "TUN: /dev/net/tun 存在" || warn "TUN 设备不存在"
    for m in nfnetlink_queue nft_queue tun; do
        [ -d "/sys/module/$m" ] && say "模块 $m: 已加载" || say "模块 $m: 未显示（可能未加载/内建）"
    done
    b=$(current_bin) && "$b" version | sed -n '1,4p' || warn "未检测到 sing-box"
    [ ! -x "$SERVICE" ] || "$SERVICE" status 2>/dev/null || :
}
disable_dhcp() {
    # 只针对专用旁路由：关闭各 UCI DHCP 池的 v4/RA/v6/NDP。
    sections=$(uci show dhcp | sed -n 's/^dhcp\.\([^=]*\)=dhcp$/\1/p')
    for s in $sections; do
        uci set "dhcp.$s.ignore=1" &&
        uci set "dhcp.$s.ra=disabled" &&
        uci set "dhcp.$s.dhcpv6=disabled" &&
        uci set "dhcp.$s.ndp=disabled" || return 1
    done
}
allow_ad_rebind() {
    for dom in doppelmayr.cn doppelmayr.local; do
        uci -q del_list "dhcp.@dnsmasq[0].rebind_domain=$dom" || :
        uci add_list "dhcp.@dnsmasq[0].rebind_domain=$dom" || return 1
    done
}
set_upstreams() { # bootstrap|integrated; owned exact server list
    uci -q get 'dhcp.@dnsmasq[0]' >/dev/null || { fail "未找到 dnsmasq UCI 节"; return 1; }
    uci set 'dhcp.@dnsmasq[0].noresolv=1' || return 1
    uci -q delete 'dhcp.@dnsmasq[0].server' || :
    if [ "$1" = integrated ]; then
        uci add_list "dhcp.@dnsmasq[0].server=$TUN_DNS" || return 1
    else
        uci add_list "dhcp.@dnsmasq[0].server=$AD" || return 1
    fi
    for zone in doppelmayr.local doppelmayr.cn 19.10.in-addr.arpa; do
        uci add_list "dhcp.@dnsmasq[0].server=/$zone/$AD" || return 1
    done
    allow_ad_rebind || return 1
    uci -q delete 'dhcp.@dnsmasq[0].min_cache_ttl' || :
    uci -q delete 'dhcp.@dnsmasq[0].use_stale_cache' || :
    # 不关闭全局 rebind protection，不修改防火墙。
}
reload_dns_services() {
    /etc/init.d/dnsmasq restart || return 1
    if [ -x /etc/init.d/odhcpd ]; then /etc/init.d/odhcpd restart || return 1; fi
}
restore_dhcp() {
    uci -q revert dhcp || :
    cp -p "$1/dhcp" /etc/config/dhcp && reload_dns_services
}
network_init() {
    warn "只能在隔离网络或本地控制台实施。重载网络会断开 SSH。"
    warn "先确保新机器未启用企业 DHCP；原 .3 必须下线或为新机预留不同地址。"
    say "现有接口："; uci show network | grep -E '=interface|\.device=|\.ipaddr=|\.gateway=' || :
    ask "目标逻辑接口 [lan]："; IFACE=${REPLY:-lan}
    case "$IFACE" in *[!a-zA-Z0-9_]*) fail "接口名不合法"; return 1;; esac
    [ "$(uci -q get "network.$IFACE")" = interface ] || { fail "接口不存在，先在 LuCI 设置物理口"; return 1; }
    ask "新旁路由 IP [$DEFAULT_IP]："; IP=${REPLY:-$DEFAULT_IP}
    if ! printf '%s\n' "$IP" | awk -F. 'NF==4 && $1=="10" && $2=="19" && ($3=="20"||$3=="21") && $4~/^(0|[1-9][0-9]*)$/ && $4>=0 && $4<=255 && !($3==20&&($4==0||$4==1)) && !($3==21&&$4==255) {ok=1} END {exit !ok}'; then fail "请输入 10.19.20.0/23 内已预留且不冲突的主机地址"; return 1; fi
    say "目标：$IFACE $IP/$MASK 网关=$GW 初始DNS=$AD，关闭本机所有 DHCP/RA 池。"
    say "保留现有 device/bridge、firewall 和其他接口映射；替换 dnsmasq 上游列表。"
    ask "已确认地址未占用、已有本地控制台且设备与生产隔离？输入 APPLY："
    [ "$REPLY" = APPLY ] || { warn "未执行。"; return 1; }
    [ -z "$(uci changes network)" ] && [ -z "$(uci changes dhcp)" ] || { fail "有未提交 UCI 修改，请先处理"; return 1; }
    snapshot || return 1
    if ! (uci set "network.$IFACE.proto=static" &&
          uci set "network.$IFACE.ipaddr=$IP" &&
          uci set "network.$IFACE.netmask=$MASK" &&
          uci set "network.$IFACE.gateway=$GW" &&
          (uci -q delete "network.$IFACE.dns" || :) &&
          uci add_list "network.$IFACE.dns=$AD" &&
          disable_dhcp && set_upstreams bootstrap &&
          uci commit dhcp && uci commit network); then
        uci -q revert network; uci -q revert dhcp
        cp -p "$LAST_BACKUP/network" /etc/config/network
        cp -p "$LAST_BACKUP/dhcp" /etc/config/dhcp
        fail "提交失败，已尝试恢复配置文件"; return 1
    fi
    reload_dns_services || { warn "DNS/DHCP 服务重启失败；请从备份恢复"; return 1; }
    say "即将重载接口。若 SSH 断开，请通过新 IP 或本地控制台重新进入。"
    /etc/init.d/network restart || { warn "network 重启失败，请从本地控制台恢复备份"; return 1; }
    say "基础配置已提交。下一步执行菜单 3、4，先确认网关及 AD DNS 可用。"
}
dependencies() {
    say "安装缺失的 nftables / TUN / NFQUEUE 及下载工具，使用当前系统自身的软件源。"
    say "包：curl ca-bundle kmod-tun kmod-nft-queue（自动依赖 nfnetlink-queue）"
    has fw4 && has nft || { fail "当前固件不是已安装 firewall4/nftables 的标准环境；请先用匹配固件/软件源补齐"; return 1; }
    confirm "继续安装？不升级全系统，不强制安装不匹配内核的 kmod。" || return 1
    pm_install curl ca-bundle kmod-tun kmod-nft-queue || { fail "安装失败。检查固件和当前软件源的内核 ABI，勿使用 force-depends。"; return 1; }
    [ -c /dev/net/tun ] || warn "TUN 仍未出现，检查模块加载/重启后再试。"
}
install_binary() {
    say "固定版本：官方 sing-box $SB_VERSION；不覆盖系统包 /usr/bin/sing-box。"
    case "$(uname -m)" in x86_64) arch=amd64;; aarch64) arch=arm64;; *)
        fail "自动安装仅支持 X86_64 与 ARM64；其他架构请手工部署"; return 1;; esac
    if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then fail "请先停止 DMS 服务再更新内核"; return 1; fi
    new_work || return 1
    say "请确认 /tmp 与持久存储均有足够空间（发行包、解压文件、新旧内核可能同时存在）。"
    df -h /tmp /usr/local 2>/dev/null || df -h
    say "1. 从官方 GitHub 下载并校验发行包"
    say "2. 从本机已下载的发行包安装（必须输入官方 SHA256）"
    say "3. 复制已安装且版本相符的 sing-box（不修改原程序）"
    ask "选择 [1/2/3]："; choice=$REPLY
    asset="sing-box-$SB_VERSION-linux-$arch.tar.gz"
    case "$choice" in
        1)
            has curl && has sha256sum && has jsonfilter || { fail "需要 curl、sha256sum、jsonfilter（先执行菜单3）"; return 1; }
            confirm "从 SagerNet 官方 GitHub 下载 $asset？" || return 1
            curl -fsSL --connect-timeout 12 --max-time 180 --retry 1 \
                "https://github.com/SagerNet/sing-box/releases/download/v$SB_VERSION/$asset" -o "$WORK/$asset" || return 1
            expected=
            if curl -fsSL --connect-timeout 8 --max-time 30 \
                "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v$SB_VERSION" -o "$WORK/release.json"; then
                digest=$(jsonfilter -i "$WORK/release.json" -e "@.assets[@.name=\"$asset\"].digest" 2>/dev/null || :)
                case "$digest" in sha256:*) expected=${digest#sha256:};; esac
            fi
            if [ -z "$expected" ]; then warn "未取得官方资产 digest，请从官方 release 页面复制 SHA256。"; ask "官方 SHA256："; expected=$REPLY; fi
            archive="$WORK/$asset";;
        2)
            has sha256sum || { fail "需要 sha256sum"; return 1; }
            ask "本地官方 .tar.gz 文件的绝对路径："; archive=$REPLY
            [ -f "$archive" ] || { fail "文件不存在"; return 1; }
            ask "官方 SHA256："; expected=$REPLY;;
        3)
            has sing-box || { fail "PATH 中没有 sing-box"; return 1; }
            src=$(command -v sing-box); cp "$src" "$WORK/sing-box" || return 1;;
        *) warn "已取消"; return 1;;
    esac
    if [ "$choice" != 3 ]; then
        printf '%s\n' "$expected" | grep -Eq '^[0-9a-fA-F]{64}$' || { fail "SHA256 不合法，拒绝安装"; return 1; }
        actual=$(sha256sum "$archive" | awk '{print $1}')
        [ "$actual" = "$(printf '%s' "$expected" | tr A-F a-f)" ] || { fail "SHA256 校验失败，拒绝安装"; return 1; }
        # 只解出可信发行包中的一个二进制成员，避免解包覆盖其他路径。
        member="sing-box-$SB_VERSION-linux-$arch/sing-box"
        tar -xOzf "$archive" "$member" > "$WORK/sing-box" || { fail "发行包布局不匹配"; return 1; }
    fi
    chmod 755 "$WORK/sing-box" || return 1
    "$WORK/sing-box" version | sed -n '1,5p'
    actual_ver=$("$WORK/sing-box" version | awk 'NR==1{print $3}')
    [ "$actual_ver" = "$SB_VERSION" ] || { fail "版本不匹配：$actual_ver"; return 1; }
    mkdir -p /usr/local/bin "$ROOT" || return 1
    if [ -x "$BIN" ]; then cp -p "$BIN" "$BIN.previous" || return 1; fi
    cp "$WORK/sing-box" "$BIN.new" && chmod 755 "$BIN.new" && mv -f "$BIN.new" "$BIN" || return 1
    say "已安装：$BIN；旧系统版本未被覆盖。"
}
write_service() {
    cat > "$WORK/init" <<'INIT'
#!/bin/sh /etc/rc.common
# DMS_GATEWAY_MANAGED_V1
START=95
STOP=10
USE_PROCD=1
start_service() {
    [ -x /usr/local/bin/sing-box-dms ] && [ -s /etc/sing-box-dms/config.json ] || return 1
    /usr/local/bin/sing-box-dms check -c /etc/sing-box-dms/config.json || return 1
    procd_open_instance
    procd_set_param command /usr/local/bin/sing-box-dms run -c /etc/sing-box-dms/config.json
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_set_param file /etc/sing-box-dms/config.json
    procd_close_instance
}
INIT
    if [ -e "$SERVICE" ] && ! grep -q DMS_GATEWAY_MANAGED_V1 "$SERVICE"; then fail "同名服务不是本工具创建，拒绝覆盖"; return 1; fi
    cp "$WORK/init" "$SERVICE.new" && chmod 755 "$SERVICE.new" && mv -f "$SERVICE.new" "$SERVICE"
}
import_config() {
    [ -x "$BIN" ] || { fail "先通过菜单4安装专用内核"; return 1; }
    if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then fail "请先使用菜单8停止 DMS 服务，再导入"; return 1; fi
    new_work || return 1
    say "需要 Sub-Store 输出的完整 sing-box JSON（含实际节点，不能是 GitHub 空模板）。"
    say "1. 本地文件（推荐通过 SCP 上传）  2. HTTPS 分享链接（含凭据时优先使用本地文件）"
    ask "选择 [1/2]："; choice=$REPLY
    case "$choice" in
        1) ask "本地 JSON 路径："; [ -f "$REPLY" ] || { fail "文件不存在"; return 1; }; cp "$REPLY" "$WORK/config.json" || return 1;;
        2) has curl || { fail "需要 curl"; return 1; }
           printf 'HTTPS 分享 URL（输入不回显）：'
           if [ -t 0 ] && stty -echo 2>/dev/null; then TTY_HIDDEN=1; fi
           IFS= read -r URL || URL=
           if [ "$TTY_HIDDEN" = 1 ]; then stty echo 2>/dev/null || :; TTY_HIDDEN=0; fi
           printf '\n'
           case "$URL" in https://*) :;; *) fail "仅允许 HTTPS"; return 1;; esac
           if ! curl -fLsS --connect-timeout 12 --max-time 120 --proto '=https' --proto-redir '=https' --url "$URL" -o "$WORK/config.json" 2>/dev/null; then unset URL; fail "下载失败；检查 Sub-Store 服务、网络和凭据"; return 1; fi
           unset URL;;
        *) return 1;;
    esac
    [ -s "$WORK/config.json" ] || { fail "配置为空"; return 1; }
    "$BIN" check -c "$WORK/config.json" || { fail "官方内核校验失败，未覆盖原文件"; return 1; }
    if has jsonfilter; then
        mode=$(jsonfilter -i "$WORK/config.json" -e '@.inbounds[@.type="tun"].dns_mode' 2>/dev/null || :)
        [ "$mode" = native ] || { fail "本方案要求 TUN dns_mode=native；请确认使用 DMS 模板"; return 1; }
        for key in auto_route auto_redirect; do
            val=$(jsonfilter -i "$WORK/config.json" -e "@.inbounds[@.type=\"tun\"].$key" 2>/dev/null || :)
            [ "$val" = true ] || { fail "DMS TUN 需要 $key=true"; return 1; }
        done
    else warn "无 jsonfilter，无法自动识别 dns_mode；请自行确认 native。"; fi
    warn "模板可能监听 0.0.0.0:7890/9090/9095。请确认管理密码与企业防火墙授权范围；工具不自动开放端口。"
    confirm "配置已通过内核检查，保存到专用路径并生成服务？（尚不启动）" || return 1
    snapshot || return 1
    mkdir -p "$ROOT" /etc/sing-box || return 1
    chmod 700 "$ROOT"
    cp "$WORK/config.json" "$CONFIG.new" && chmod 600 "$CONFIG.new" && mv -f "$CONFIG.new" "$CONFIG" || return 1
    write_service || { fail "服务写入失败，请从备份恢复"; return 1; }
    say "已保存 $CONFIG，未覆盖现有 /etc/sing-box/config.json。"
}
start_service_menu() {
    [ -x "$SERVICE" ] && [ -s "$CONFIG" ] || { fail "先导入配置并生成服务"; return 1; }
    if "$SERVICE" running >/dev/null 2>&1; then say "DMS 服务已经运行。"; return 0; fi
    # Do not coexist with another transparent proxy. A stopped but enabled
    # legacy service must be resolved by the administrator.
    for svc in sing-box nikki openclash homeproxy passwall passwall2; do
        if [ -x "/etc/init.d/$svc" ] && { "/etc/init.d/$svc" running >/dev/null 2>&1 || "/etc/init.d/$svc" enabled >/dev/null 2>&1; }; then
            fail "发现 $svc 正在运行或已设为开机启动；请手动确认并停用冲突服务后重试。"; return 1
        fi
    done
    if has pidof && pidof sing-box >/dev/null 2>&1; then fail "发现独立 sing-box 进程，请先确认"; return 1; fi
    "$BIN" check -c "$CONFIG" || return 1
    confirm "已确认无其他 TUN/代理、管理接口访问受限，并有本地控制台？启动 DMS 服务" || return 1
    "$SERVICE" start || return 1
    say "等待 TUN DNS（最多尝试 6 次；DNS 超时和首次下载规则集可能耗时较长）..."
    n=0
    while [ "$n" -lt 6 ]; do
        sleep 3
        if dns_test "$MAIL" "$TUN_DNS" "$MAIL_IP" && fake_test "$TUN_DNS"; then
            say "TUN DNS 已通过关键验证。"
            if confirm "将已验证的 DMS 服务设为开机启动？"; then "$SERVICE" enable || warn "启用开机启动失败"; fi
            say "接下来可执行菜单7集成 dnsmasq。"
            return 0
        fi
        n=$((n+1))
    done
    warn "DNS 尚未验证成功。没有自动修改 dnsmasq 或启用开机启动。检查 logread。"
    return 1
}
integrate_dns() {
    say "本步骤不变更 IP、DHCP 池、sing-box JSON 或防火墙；仅替换 dnsmasq 上游。"
    dns_test "$MAIL" "$AD" "$MAIL_IP" || { fail "AD DNS 尚不可用"; return 1; }
    dns_test "$MAIL" "$TUN_DNS" "$MAIL_IP" && fake_test "$TUN_DNS" www.google.com && fake_test "$TUN_DNS" www.youtube.com || { fail "TUN DNS 尚不可用，不切换默认 DNS"; return 1; }
    [ -z "$(uci changes dhcp)" ] || { fail "存在未提交 dhcp 修改，请先处理"; return 1; }
    confirm "将普通域名交给 $TUN_DNS，企业 DNS 保持 $AD 并允许返回企业私网地址？" || return 1
    snapshot || return 1
    if ! (set_upstreams integrated && uci commit dhcp && restart_dnsmasq_wait && verify_dns_retry integrated); then
        warn "DNS 配置或验收失败，自动恢复刚才备份。"
        restore_dns_only "$LAST_BACKUP" || warn "自动恢复失败，请手工恢复 $LAST_BACKUP/dhcp"
        return 1
    fi
    say "dnsmasq 集成通过关键测试。普通互联网 DNS 依赖 sing-box；停止前可用菜单8恢复 AD 上游。"
}
bootstrap_dns() {
    say "只将 dnsmasq 默认上游恢复为企业 AD DNS；企业域名和 rebind 例外保留。"
    dns_test "$MAIL" "$AD" "$MAIL_IP" || { fail "AD DNS 未验证，不修改配置"; return 1; }
    [ -z "$(uci changes dhcp)" ] || { fail "存在未提交 dhcp 修改"; return 1; }
    confirm "恢复 bootstrap DNS？普通域名由 AD DNS 转发，是否可解析由企业 DNS 决定。" || return 1
    snapshot || return 1
    if ! (set_upstreams bootstrap && uci commit dhcp && restart_dnsmasq_wait && verify_dns_retry bootstrap); then
        warn "初始 DNS 恢复验收失败，回滚本次操作。"
        restore_dns_only "$LAST_BACKUP" || warn "回滚失败：$LAST_BACKUP/dhcp"
        return 1
    fi
    say "初始 AD DNS 已通过企业域名验收。"
}
stop_service_menu() {
    if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then
        # Avoid leaving dnsmasq pointed at a stopped TUN.
        if uci -q get 'dhcp.@dnsmasq[0].server' | tr " " "\n" | grep -Fxq "$TUN_DNS"; then
            bootstrap_dns || { fail "未恢复 DNS，不停止服务"; return 1; }
        fi
        confirm "停止专用 DMS 服务？（不影响其他服务；可能暂时失去互联网代理）" || return 1
        "$SERVICE" stop || return 1
        confirm "同时禁用其开机启动？" && "$SERVICE" disable || :
    else say "专用 DMS 服务未运行。现有其他 sing-box 服务不会被停止。"; fi
}
health() {
    say "===== 只读健康检查（实际发送 DNS/HTTPS 测试请求） ====="
    ping -c 2 -W 2 "$GW" >/dev/null 2>&1 && say "网关 ICMP: OK" || warn "网关 ICMP 未响应（不必然是网络断开）"
    dns_test "$MAIL" "$AD" "$MAIL_IP" && say "AD DNS: PASS" || warn "AD DNS 未通过"
    dns_test "$MAIL" "$TUN_DNS" "$MAIL_IP" && say "TUN 企业 DNS: PASS" || warn "TUN 企业 DNS 未通过"
    dns_test "$MAIL" 127.0.0.1 "$MAIL_IP" && say "本机企业 DNS: PASS" || warn "本机企业 DNS 未通过"
    fake_test 127.0.0.1 && say "本机 Fake-IP: PASS" || warn "本机 Fake-IP 未通过"
    nslookup www.baidu.com 127.0.0.1 | sed -n '1,12p'
    if has curl; then
        say "--- HTTPS HTTP 状态（200/3xx/401 等仅表示建立了 HTTP 会话） ---"
        for host in "$MAIL" www.baidu.com www.google.com; do
            printf '透明访问 %s: ' "$host"
            curl --noproxy '*' -sS -I -o /dev/null -w '%{http_code}\n' --connect-timeout 8 --max-time 15 "https://$host" || warn "请求失败：$host"
        done
        printf 'Mixed 代理 Google: '
        curl --noproxy '' -x http://127.0.0.1:7890 -sS -I -o /dev/null -w '%{http_code}\n' --connect-timeout 8 --max-time 15 https://www.google.com || warn "Mixed 测试失败"
    fi
    say "--- TUN / 策略路由 ---"
    ip route show; ip rule show
    ip route show table 2022 2>/dev/null || :
    say "--- 必须另在授权客户端测试企业资源、国内外网站；本机测试不能替代端到端验收。 ---"
    say "日志：logread | grep -E 'sing-box|dnsmasq' | tail -n 100"
}
restore_menu() {
    say "现有备份："
    if [ ! -d "$BACKUP" ]; then warn "没有备份"; return 1; fi
    ls -1d "$BACKUP"/*/ 2>/dev/null || :
    ask "输入要恢复的备份目录（绝对路径）："; selected=${REPLY%/}
    case "$selected" in "$BACKUP"/*) :;; *) fail "必须是工具的备份目录"; return 1;; esac
    [ -d "$selected" ] && [ -f "$selected/dhcp" ] || { fail "备份不存在"; return 1; }
    say "1 仅恢复 dnsmasq/DHCP 配置  2 恢复 network + dhcp（需要本地控制台）  3 恢复专用 sing-box JSON"
    ask "选择："; mode=$REPLY
    case "$mode" in
        1|2)
            [ -z "$(uci changes dhcp)" ] && [ -z "$(uci changes network)" ] || { fail "有未提交 UCI 修改"; return 1; }
            warn "恢复旧 DHCP 配置可能重新启用 DHCP/RA。请先确认备份安全且生产网络已隔离。"
            ask "确认恢复，输入 RESTORE："; [ "$REPLY" = RESTORE ] || return 1
            snapshot || return 1
            if [ "$mode" = 2 ]; then
                [ -f "$selected/network" ] || { fail "备份缺少 network"; return 1; }
                cp -p "$selected/network" /etc/config/network || return 1
            fi
            restore_dhcp "$selected" || return 1
            if [ "$mode" = 2 ]; then /etc/init.d/network restart || return 1; fi;;
        3)
            [ -x "$BIN" ] && [ -s "$selected/config.json" ] || { fail "备份无专用配置或专用内核缺失"; return 1; }
            if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then fail "请先停止专用服务"; return 1; fi
            "$BIN" check -c "$selected/config.json" || return 1
            confirm "恢复专用 JSON（不恢复服务状态）？" || return 1
            snapshot || return 1
            mkdir -p "$ROOT" && cp -p "$selected/config.json" "$CONFIG.new" && chmod 600 "$CONFIG.new" && mv -f "$CONFIG.new" "$CONFIG" || return 1;;
        *) return 1;;
    esac
    say "恢复完成；请重新执行健康检查。"
}
menu() {
    while :; do
        printf '\n===== 三河 DMS ImmortalWrt 旁路由工具 v%s =====\n' "$VERSION"
        cat <<'MENU'
 1  只读状态 / 环境检查
 2  基础网络初始化（静态IP、禁用DHCP/RA、AD初始DNS）
 3  安装依赖（当前固件软件源）
 4  安装 / 更新官方 sing-box 1.14.11（专用二进制）
 5  导入 Sub-Store 完整配置 + 生成专用服务（不启动）
 6  启动专用服务、验证 TUN DNS、选择开机启动
 7  集成 dnsmasq（等待端口；重试验收；失败回滚）
 8  恢复初始AD DNS / 安全停止专用服务
 9  健康检查（本机 DNS、Mixed、透明代理）
10  仅备份配置
11  选择备份恢复
 0  退出
MENU
        printf '请选择：'
        IFS= read -r choice || break
        case "$choice" in
            0) break;;
            1) status;;
            2) network_init;;
            3) dependencies;;
            4) install_binary;;
            5) import_config;;
            6) start_service_menu;;
            7) integrate_dns;;
            8) ask "1 恢复AD初始DNS（不停止服务）；2 安全停止专用DMS服务："; case "$REPLY" in 1) bootstrap_dns;; 2) stop_service_menu;; *) warn "取消";; esac;;
            9) health;;
            10) snapshot;;
            11) restore_menu;;
            *) warn "无效选项";;
        esac
        cleanup
        pause
    done
}
case "${1:-}" in
    --help|-h) say "用法：sh dms-immortalwrt-tool.sh [--help|--version|--dry-run]"; say "无参数进入菜单。仅针对三河 DMS，不包含订阅凭据。"; exit 0;;
    --version) say "$VERSION"; exit 0;;
    --dry-run) say "只读演示：工具 v$VERSION DMS $DEFAULT_IP/$MASK gateway=$GW AD=$AD TUN_DNS=$TUN_DNS v$SB_VERSION"; say "不会更改文件、网络、服务或下载任何内容。"; exit 0;;
    "") :;;
    *) fail "不支持的参数"; exit 2;;
esac
require_platform || exit 1
menu
