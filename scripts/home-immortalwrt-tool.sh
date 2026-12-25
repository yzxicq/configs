#!/bin/sh
# HOME ImmortalWrt main router tool v1.0.1; BusyBox ash / POSIX sh.
# 主路由：保留 WAN、防火墙、NAT、DHCP、IPv6；绝不套用企业旁路由配置。
umask 077
VERSION=1.0.1
SB_VERSION=1.14.11
DEFAULT_IP=192.168.10.1
TUN_DNS=172.19.0.2
ROOT=/etc/sing-box-home
CONFIG=$ROOT/config.json
BIN=/usr/local/bin/sing-box-home
SERVICE=/etc/init.d/sing-box-home
BACKUP=/root/home-router-backups
WORK=
LAST_BACKUP=
TTY_HIDDEN=0
say(){ printf '%s\n' "$*"; }
warn(){ printf '注意：%s\n' "$*" >&2; }
fail(){ printf '错误：%s\n' "$*" >&2; return 1; }
has(){ command -v "$1" >/dev/null 2>&1; }
ask(){ printf '%s' "$1"; IFS= read -r REPLY || REPLY=; }
confirm(){ ask "$1 [y/N] "; case "$REPLY" in y|Y|yes|YES) return 0;; *) return 1;; esac; }
pause(){ printf '\n按 Enter 返回菜单…'; IFS= read -r _ || :; }
cleanup(){ if [ "$TTY_HIDDEN" = 1 ]; then stty echo 2>/dev/null || :; TTY_HIDDEN=0; fi; [ -z "$WORK" ] || rm -rf "$WORK"; WORK=; }
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
new_work(){ cleanup; WORK=$(mktemp -d /tmp/home-router.XXXXXX) || return 1; }
require_platform(){
    [ "$(id -u)" = 0 ] && [ -r /etc/openwrt_release ] && has uci || { fail "需要 ImmortalWrt root 环境"; return 1; }
    grep -qi immortalwrt /etc/openwrt_release /etc/os-release 2>/dev/null || { fail "未识别为 ImmortalWrt"; return 1; }
}
snapshot(){
    mkdir -p "$BACKUP" && chmod 700 "$BACKUP" || return 1
    LAST_BACKUP=$(mktemp -d "$BACKUP/$(date +%Y%m%d-%H%M%S).XXXXXX") || return 1
    for f in network dhcp firewall; do cp -p "/etc/config/$f" "$LAST_BACKUP/$f" || return 1; done
    [ ! -f "$CONFIG" ] || cp -p "$CONFIG" "$LAST_BACKUP/config.json" || return 1
    [ ! -f "$SERVICE" ] || cp -p "$SERVICE" "$LAST_BACKUP/sing-box-home.init" || return 1
    say "备份：$LAST_BACKUP（可能含 WAN 密码、订阅节点，仅 root 可访问）"
}
clean_uci(){ [ -z "$(uci changes "$1")" ] || { fail "$1 存在未提交修改"; return 1; }; }
reload_dns(){ /etc/init.d/dnsmasq restart || return 1; }
restore_dhcp(){ uci -q revert dhcp || :; cp -p "$1/dhcp" /etc/config/dhcp && reload_dns; }
pm_install(){ if has apk; then apk update && apk add "$@"; elif has opkg; then opkg update && opkg install "$@"; else fail "无 apk/opkg"; fi; }
status(){
    cat /etc/openwrt_release; uname -m; uname -r
    ip -4 addr show; ip -4 route show; ip -6 route show
    # 不输出 PPPoE 用户名/密码或配置文件正文。
    uci show network | grep -E '=interface|\.device=|\.proto=|\.ipaddr=|\.netmask=|\.gateway=' || :
    uci show dhcp | grep -E '=dhcp|\.interface=|\.ignore=|\.start=|\.limit=|\.ra=|\.dhcpv6=|\.server=|\.noresolv=|\.rebind_domain=' || :
    uci show firewall | grep -E '=zone|\.name=|\.network=|\.masq=|\.forward=|=forwarding|\.src=|\.dest=' || :
    if has netstat; then netstat -lnp 2>/dev/null | grep -E ':(53|67|547|7893|9090)[[:space:]]' || :; fi
    [ -c /dev/net/tun ] && say "TUN: OK" || warn "TUN 不存在"
    has fw4 && has nft && say "firewall4/nftables: OK" || warn "缺少 fw4/nft"
    [ ! -x "$BIN" ] || "$BIN" version | sed -n '1,4p'
    [ ! -x "$SERVICE" ] || "$SERVICE" status 2>/dev/null || :
}
network_init(){
    warn "仅适用于家庭主路由；新设备先断开其他 LAN 设备，使用本地控制台或直连管理电脑。"
    warn "不会创建/改变 WAN、WAN6、物理接口、PPPoE 凭据、VLAN、NAT、IPv6 RA 或端口映射。先用 LuCI 配好 WAN 和防火墙。"
    [ "$(uci -q get network.lan)" = interface ] && [ "$(uci -q get dhcp.lan)" = dhcp ] || { fail "需要标准 network.lan 与 dhcp.lan；自定义接口先手工配置"; return 1; }
    [ "$(uci -q get dhcp.lan.interface)" = lan ] || { fail "dhcp.lan 不绑定 lan"; return 1; }
    say "现有 LAN：$(uci -q get network.lan.ipaddr || :) / $(uci -q get network.lan.netmask || :)"
    ask "LAN IP，固定 /24 [$DEFAULT_IP]："; lan=${REPLY:-$DEFAULT_IP}
    printf '%s\n' "$lan" | awk -F. 'NF==4 && $1==192 && $2==168 && $3~/^(0|[1-9][0-9]*)$/ && $3<=255 && $4=="1" {ok=1} END{exit !ok}' || { fail "只接受 192.168.X.1/24；其他拓扑请手动配置"; return 1; }
    say "启用 LAN IPv4 DHCP，默认池 .100-.199；保留现有静态租约和 DHCP 自定义选项。"
    warn "确认地址池与手动静态地址不重叠，且 WAN 网段与 LAN 不重叠。若已在正常使用，推荐跳过本项。"
    ask "确认应用 LAN/DHCP（输入 APPLY）："; [ "$REPLY" = APPLY ] || return 1
    clean_uci network && clean_uci dhcp && snapshot || return 1
    if ! (uci set network.lan.proto=static &&
       uci set "network.lan.ipaddr=$lan" &&
       uci set network.lan.netmask=255.255.255.0 &&
       (uci -q delete network.lan.gateway || :) &&
       uci set dhcp.lan.ignore=0 &&
       uci set dhcp.lan.start=100 &&
       uci set dhcp.lan.limit=100 &&
       uci set dhcp.lan.leasetime=12h &&
       uci commit network && uci commit dhcp); then
       uci -q revert network || :; uci -q revert dhcp || :
       cp -p "$LAST_BACKUP/network" /etc/config/network; cp -p "$LAST_BACKUP/dhcp" /etc/config/dhcp
       fail "配置提交失败，已尝试恢复"; return 1
    fi
    say "即将重载网络；管理会话可能断开，使用 $lan 重新连接。"
    /etc/init.d/network restart || return 1
    reload_dns || return 1
    if [ -x /etc/init.d/odhcpd ]; then /etc/init.d/odhcpd restart || warn "odhcpd 重启失败"; fi
    warn "检查客户端获地址、默认网关及 DHCP DNS；有自定义选项 3/6 时请确认与新 IP 一致。"
}
wan_setup(){
    warn "仅配置已正确绑定物理 WAN 口的标准 network.wan，不改变 VLAN、WAN6、NAT、防火墙。"
    [ "$(uci -q get network.wan)" = interface ] || { fail "先在 LuCI 确定 WAN 物理接口"; return 1; }
    say "当前 WAN 协议：$(uci -q get network.wan.proto || :)"
    say "1 DHCP (光猫/上级设备路由)；2 PPPoE (光猫桥接)；0 取消。静态公网 IP 等自定义模式请通过 LuCI。"
    ask "选择："; selected=$REPLY
    case "$selected" in
      1) proto=dhcp;;
      2) proto=pppoe; has pppd && [ -f /lib/netifd/proto/ppp.sh ] || { fail "缺少 PPPoE 组件，请先安装当前固件匹配的 ppp、ppp-mod-pppoe"; return 1; }
         ask "PPPoE 用户名（留空取消）："; username=$REPLY; [ -n "$username" ] || return 1
         printf 'PPPoE 密码（不回显）：'
         if [ -t 0 ] && stty -echo 2>/dev/null; then TTY_HIDDEN=1; fi
         IFS= read -r password || password=
         if [ "$TTY_HIDDEN" = 1 ]; then stty echo 2>/dev/null || :; TTY_HIDDEN=0; fi
         printf '\n'; [ -n "$password" ] || return 1;;
      *) return 1;;
    esac
    warn "会中断互联网；先确认光猫模式、WAN 物理接口及与 LAN 不重叠。"
    ask "确认应用（输入 APPLY）："; [ "$REPLY" = APPLY ] || { unset password username; return 1; }
    clean_uci network && snapshot || { unset password username; return 1; }
    if ! (uci set "network.wan.proto=$proto" &&
          (uci -q delete network.wan.ipaddr || :) &&
          (uci -q delete network.wan.netmask || :) &&
          (uci -q delete network.wan.gateway || :) &&
          if [ "$proto" = pppoe ]; then
              uci set "network.wan.username=$username" && uci set "network.wan.password=$password"
          else
              uci -q delete network.wan.username || :; uci -q delete network.wan.password || :
          fi && uci commit network); then
        unset password username
        uci -q revert network || :
        cp -p "$LAST_BACKUP/network" /etc/config/network
        fail "WAN 提交失败，已尝试恢复"; return 1
    fi
    unset password username
    if has ifup; then ifup wan || return 1; else /etc/init.d/network restart || return 1; fi
    say "WAN 已配置；请用菜单1核对 IP、默认路由和防火墙转发。"
}
dependencies(){
    has fw4 && has nft || { fail "需要 firewall4/nftables；请使用匹配固件"; return 1; }
    confirm "安装 curl、ca-bundle、jq、kmod-tun、kmod-nft-queue？不会升级系统或强制匹配内核" || return 1
    pm_install curl ca-bundle jq kmod-tun kmod-nft-queue || { fail "软件源/内核 ABI 不匹配或网络不可用"; return 1; }
    [ -c /dev/net/tun ] || warn "TUN 未出现，请检查模块/重启"
}
install_binary() {
    say "固定版本：官方 sing-box $SB_VERSION；不覆盖系统包 /usr/bin/sing-box。"
    case "$(uname -m)" in x86_64) arch=amd64;; aarch64) arch=arm64;; *)
        fail "自动安装仅支持 X86_64 与 ARM64；其他架构请手工部署"; return 1;; esac
    if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then fail "请先停止 HOME 服务再更新内核"; return 1; fi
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
            has curl && has sha256sum && has jq || { fail "需要 curl、sha256sum、jq（先执行菜单3）"; return 1; }
            confirm "从 SagerNet 官方 GitHub 下载 $asset？" || return 1
            curl -fsSL --connect-timeout 12 --max-time 180 --retry 1 \
                "https://github.com/SagerNet/sing-box/releases/download/v$SB_VERSION/$asset" -o "$WORK/$asset" || return 1
            expected=
            if curl -fsSL --connect-timeout 8 --max-time 30 \
                "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v$SB_VERSION" -o "$WORK/release.json"; then
                digest=$(jq -r --arg asset "$asset" '.assets[] | select(.name==$asset) | .digest // empty' "$WORK/release.json" 2>/dev/null || :)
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
write_service(){
    if [ -e "$SERVICE" ] && ! grep -q HOME_ROUTER_MANAGED_V1 "$SERVICE"; then fail "同名服务非本工具创建"; return 1; fi
    cat > "$WORK/init" <<'INIT'
#!/bin/sh /etc/rc.common
# HOME_ROUTER_MANAGED_V1
START=95
STOP=10
USE_PROCD=1
start_service(){
    [ -x /usr/local/bin/sing-box-home ] && [ -s /etc/sing-box-home/config.json ] || return 1
    /usr/local/bin/sing-box-home check -c /etc/sing-box-home/config.json || return 1
    procd_open_instance
    procd_set_param command /usr/local/bin/sing-box-home run -c /etc/sing-box-home/config.json
    procd_set_param respawn 3600 5 5
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_set_param file /etc/sing-box-home/config.json
    procd_close_instance
}
INIT
    cp "$WORK/init" "$SERVICE.new" && chmod 755 "$SERVICE.new" && mv -f "$SERVICE.new" "$SERVICE"
}
import_config(){
    [ -x "$BIN" ] && has jq || { fail "先安装核心和 jq"; return 1; }
    if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then fail "先使用菜单8安全停止服务"; return 1; fi
    new_work || return 1
    say "需要 Sub-Store 生成的完整家庭配置，非 GitHub 空模板。"
    ask "1 本地 JSON（推荐 SCP） / 2 HTTPS 分享链接："
    case "$REPLY" in
       1) ask "本地文件："; [ -f "$REPLY" ] && cp "$REPLY" "$WORK/raw.json" || return 1;;
       2) has curl || return 1
          printf 'HTTPS 地址（不回显；本地文件更安全）：'
          if [ -t 0 ] && stty -echo 2>/dev/null; then TTY_HIDDEN=1; fi
          IFS= read -r URL || URL=
          if [ "$TTY_HIDDEN" = 1 ]; then stty echo 2>/dev/null || :; TTY_HIDDEN=0; fi; printf '\n'
          case "$URL" in https://*) :;; *) fail "仅允许 HTTPS"; return 1;; esac
          curl -fsSL --connect-timeout 12 --max-time 120 --proto '=https' --proto-redir '=https' --url "$URL" -o "$WORK/raw.json" 2>/dev/null || { unset URL; fail "下载失败"; return 1; }
          unset URL;;
       *) return 1;;
    esac
    # 删除已注入组中的占位节点；空地区组保留占位，防止意外直连。
    jq '(.outbounds[] | select((.type=="selector" or .type=="urltest") and ((.outbounds // []) | length > 1)) | .outbounds) |= map(select(. != "未导入节点"))' "$WORK/raw.json" > "$WORK/config.json" || return 1
    jq -e '[.inbounds[] | select(.type=="tun" and .dns_mode=="native" and .auto_route==true and .auto_redirect==true and (.address|index("172.19.0.1/30")))] | length == 1' "$WORK/config.json" >/dev/null || { fail "非家庭 native TUN 配置"; return 1; }
    jq -e '[.outbounds[] | select(.tag!="未导入节点" and (.type|IN("direct","selector","urltest","block","dns")|not))] | length>0' "$WORK/config.json" >/dev/null || { fail "未发现实际节点，检查 Sub-Store Jason 订阅"; return 1; }
    jq -e '[.outbounds[] | select(.tag=="🐸 手动选择") | .outbounds[] | select(.!="未导入节点" and .!="直连")] | length>0' "$WORK/config.json" >/dev/null || { fail "手动/自动选择组为空，请匹配 Sub-Store 标签"; return 1; }
    jq -e '(.experimental.clash_api.external_controller=="127.0.0.1:9090") and ([.inbounds[] | select(.type=="mixed" and .listen!="127.0.0.1")]|length==0)' "$WORK/config.json" >/dev/null || { fail "管理接口非预设回环地址；拒绝自动导入"; return 1; }
    "$BIN" check -c "$WORK/config.json" || { fail "内核校验失败，原配置未覆盖"; return 1; }
    confirm "保存完整配置并创建专用服务？不立即启动。" || return 1
    snapshot && mkdir -p "$ROOT" && chmod 700 "$ROOT" || return 1
    write_service || return 1
    cp "$WORK/config.json" "$CONFIG.new" && chmod 600 "$CONFIG.new" && mv -f "$CONFIG.new" "$CONFIG" || return 1
    say "已保存 $CONFIG"
}
dns_real(){ # BusyBox nslookup: omit server line with :53, skip fake v4/v6.
    result=$(dns_query "$1" "$2" 2>&1) || { printf '%s\n' "$result"; return 1; }
    printf '%s\n' "$result" | sed -n '1,14p'
    printf '%s\n' "$result" | awk '$1=="Address:" && ($2~/^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/) && $2!~/^198\.18\./ {ok=1} END{exit !ok}'
}
fake_test(){
    result=$(dns_query "${2:-www.google.com}" "$1" 2>&1) || { printf '%s\n' "$result"; return 1; }
    printf '%s\n' "$result" | sed -n '1,14p'
    printf '%s\n' "$result" | grep -Eq 'Address:[[:space:]]+198\.18\.'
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
    dns_real www.baidu.com 127.0.0.1 || return 1
    if [ "$1" = integrated ]; then
        fake_test 127.0.0.1 www.google.com && fake_test 127.0.0.1 www.youtube.com || return 1
    fi
}
start_service_menu(){
    [ -x "$SERVICE" ] && [ -s "$CONFIG" ] || { fail "先导入配置"; return 1; }
    if "$SERVICE" running >/dev/null 2>&1; then say "已运行"; return 0; fi
    for svc in sing-box sing-box-dms nikki openclash homeproxy passwall passwall2; do
       if [ -x "/etc/init.d/$svc" ] && { "/etc/init.d/$svc" running >/dev/null 2>&1 || "/etc/init.d/$svc" enabled >/dev/null 2>&1; }; then fail "发现 $svc 已运行或已启用；请手工迁移，不自动关闭"; return 1; fi
    done
    if has pidof && pidof sing-box >/dev/null 2>&1; then fail "另有 sing-box 进程"; return 1; fi
    "$BIN" check -c "$CONFIG" || return 1
    confirm "启动 HOME 服务？首次下载规则可能较慢；保留本地控制台。" || return 1
    "$SERVICE" start || return 1
    n=0
    while [ "$n" -lt 6 ]; do
       sleep 3
       if dns_real www.baidu.com "$TUN_DNS" && fake_test "$TUN_DNS"; then
          say "TUN DNS 通过初检。"
          # Do not enable here; first integrate and actually test access.
          say "执行菜单7、9并测试客户端后，再用菜单12启用开机启动。"
          return 0
       fi
       n=$((n+1))
    done
    warn "TUN DNS 未通过；尚未修改 dnsmasq 或启用开机启动。"; return 1
}
set_upstreams(){
    # Only replace generic upstreams, preserve all domain-specific conditional DNS and hosts.
    old=$(uci -q get 'dhcp.@dnsmasq[0].server' || :)
    uci -q get 'dhcp.@dnsmasq[0]' >/dev/null || return 1
    uci set 'dhcp.@dnsmasq[0].noresolv=1' || return 1
    uci -q delete 'dhcp.@dnsmasq[0].server' || :
    corp_local=0
    for s in $old; do
        case "$s" in
          /*) uci add_list "dhcp.@dnsmasq[0].server=$s" || return 1
              case "$s" in /doppelmayr.local/*) corp_local=1;; esac;;
        esac
    done
    if [ "$corp_local" = 0 ]; then uci add_list 'dhcp.@dnsmasq[0].server=/doppelmayr.local/' || return 1; fi
    if [ "$1" = integrated ]; then
        uci add_list "dhcp.@dnsmasq[0].server=$TUN_DNS" || return 1
    else
        uci add_list 'dhcp.@dnsmasq[0].server=223.5.5.5' && uci add_list 'dhcp.@dnsmasq[0].server=114.114.114.114' || return 1
    fi
    # Keep global DNS rebinding protection enabled; exception only for user's own zone.
    uci set 'dhcp.@dnsmasq[0].rebind_protection=1' || return 1
    uci -q del_list 'dhcp.@dnsmasq[0].rebind_domain=cwac.cc' || :
    uci add_list 'dhcp.@dnsmasq[0].rebind_domain=cwac.cc' || return 1
    # Do not apply a global cache TTL that would extend Fake-IP lifetime.
    uci -q delete 'dhcp.@dnsmasq[0].min_cache_ttl' || :
    uci -q delete 'dhcp.@dnsmasq[0].use_stale_cache' || :
}
integrate_dns(){
    dns_real www.baidu.com "$TUN_DNS" && fake_test "$TUN_DNS" www.google.com && fake_test "$TUN_DNS" www.youtube.com || { fail "TUN DNS 不可用"; return 1; }
    clean_uci dhcp || return 1
    say "保留 DHCP 池、IPv6、静态租约、host/domain/address 本地解析、条件转发。替换无域名限定的上游。"
    confirm "切换本机 dnsmasq 到 HOME TUN DNS？" || return 1
    snapshot || return 1
    if ! (set_upstreams integrated && uci commit dhcp && restart_dnsmasq_wait && verify_dns_retry integrated); then
       warn "DNS 配置或验收失败，自动恢复刚才备份。"
       restore_dns_only "$LAST_BACKUP" || warn "自动回滚失败：$LAST_BACKUP/dhcp"
       return 1
    fi
    say "DNS 已切换。请在 VPN 客户端测试公司 DNS、Outlook、SMB。"
}
bootstrap_dns(){
    dns_real www.baidu.com 223.5.5.5 || { fail "直连 DNS 不可用，不切换"; return 1; }
    clean_uci dhcp && confirm "恢复公共直连 DNS（保留本地规则和 DHCP）？" && snapshot || return 1
    if ! (set_upstreams bootstrap && uci commit dhcp && restart_dnsmasq_wait && verify_dns_retry bootstrap); then
        warn "直连 DNS 恢复验收失败，回滚本次操作。"
        restore_dns_only "$LAST_BACKUP" || warn "回滚失败：$LAST_BACKUP/dhcp"; return 1
    fi
    say "直连 DNS 已通过验收。"
}
stop_service(){
    if uci -q get 'dhcp.@dnsmasq[0].server' | tr ' ' '\n' | grep -Fxq "$TUN_DNS"; then
       bootstrap_dns || { fail "未恢复 DNS，不停止"; return 1; }
    fi
    [ -x "$SERVICE" ] || { say "专用服务不存在"; return 0; }
    confirm "停止专用服务并禁止开机启动？" || return 1
    "$SERVICE" disable && "$SERVICE" stop
}
health(){
    say "=== 真实网络探测（不修改配置） ==="
    ip -4 route show; ip -6 route show
    dns_real www.baidu.com 127.0.0.1 || warn "国内 DNS 未通过"
    fake_test 127.0.0.1 || warn "Google Fake-IP 未通过"
    nslookup drive.cwac.cc 127.0.0.1 || :
    if has curl; then
      for host in www.baidu.com www.google.com; do
        printf '%s HTTPS: ' "$host"
        curl --noproxy '*' -sS -I -o /dev/null -w '%{http_code}\n' --connect-timeout 8 --max-time 15 "https://$host" || warn "$host 连接失败"
      done
      printf '本机 Mixed Google: '
      curl --noproxy '' -x http://127.0.0.1:7893 -sS -I -o /dev/null -w '%{http_code}\n' --connect-timeout 8 --max-time 15 https://www.google.com || warn "代理测试失败"
    fi
    say "必须在 Windows VPN 客户端验证：Resolve-DnsName mail.doppelmayr.cn；Test-NetConnection mail.doppelmayr.cn -Port 443；公司文件服务器 TCP 445。"
    say "本路由器没有公司 VPN 时，不应试图查询企业域控。"
    say "日志：logread | grep -E 'sing-box|dnsmasq' | tail -n 100"
}
restore_menu(){
    [ -d "$BACKUP" ] || return 1
    ls -1d "$BACKUP"/*/ 2>/dev/null || :
    ask "备份目录完整路径："; target=${REPLY%/}
    case "$target" in "$BACKUP"/*) :;; *) return 1;; esac
    [ -f "$target/dhcp" ] || return 1
    ask "1 仅 DHCP/DNS；2 network+dhcp（本地控制台）；3 专用 JSON："; choice=$REPLY
    case "$choice" in
      1|2) clean_uci dhcp && clean_uci network || return 1
           warn "恢复会改变网络/DHCP；确认备份属于当前设备。"
           ask "输入 RESTORE："; [ "$REPLY" = RESTORE ] && snapshot || return 1
           if [ "$choice" = 2 ]; then cp -p "$target/network" /etc/config/network || return 1; fi
           restore_dhcp "$target" || return 1
           if [ "$choice" = 2 ]; then /etc/init.d/network restart || return 1; fi
           if [ -x /etc/init.d/odhcpd ]; then /etc/init.d/odhcpd restart || warn "odhcpd 重启失败"; fi;;
      3) [ -s "$target/config.json" ] && [ -x "$BIN" ] || return 1
         if [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1; then fail "先停止服务"; return 1; fi
         "$BIN" check -c "$target/config.json" && confirm "恢复专用 JSON？" && snapshot || return 1
         mkdir -p "$ROOT" && cp -p "$target/config.json" "$CONFIG.new" && chmod 600 "$CONFIG.new" && mv -f "$CONFIG.new" "$CONFIG" || return 1;;
      *) return 1;;
    esac
    say "恢复操作完成，请重新验收。"
}
enable_service(){
    [ -x "$SERVICE" ] && "$SERVICE" running >/dev/null 2>&1 || { fail "服务未运行"; return 1; }
    dns_real www.baidu.com 127.0.0.1 && fake_test 127.0.0.1 || return 1
    confirm "已经在 LAN 客户端验证网站、公司 VPN、Outlook、SMB、NAS、IPv6（如启用），设为开机启动？" && "$SERVICE" enable
}
menu(){
    while :; do
      printf '\n===== HOME ImmortalWrt 主路由工具 %s =====\n' "$VERSION"
      cat <<'MENU'
 1  状态 / WAN、LAN、DHCP、firewall4 检查
 2  初始化 LAN / IPv4 DHCP（保留 WAN、NAT、IPv6）
 3  安装依赖
 4  安装官方 sing-box 1.14.11
 5  导入 Sub-Store 完整配置 + 创建服务
 6  启动 HOME 服务（暂不启用开机启动）
 7  集成 dnsmasq（等待端口；重试验收；失败回滚）
 8  恢复直连 DNS / 安全停止专用服务
 9  健康检查
10  备份
11  恢复
12  验收后启用开机启动
13  可选：设置现有 WAN 为 DHCP 或 PPPoE
 0  退出
MENU
      ask "请选择："; choice=$REPLY
      case "$choice" in
         1) status;; 2) network_init;; 3) dependencies;; 4) install_binary;; 5) import_config;;
         6) start_service_menu;; 7) integrate_dns;; 8) ask "1 恢复直连 DNS；2 停止服务并禁用开机启动："; case "$REPLY" in 1) bootstrap_dns;; 2) stop_service;; esac;;
         9) health;; 10) snapshot;; 11) restore_menu;; 12) enable_service;; 13) wan_setup;; 0|"") break;; *) warn "无效选项";;
      esac
      cleanup; pause
    done
}
case "${1:-}" in
  --help|-h) say "用法：sh home-immortalwrt-tool.sh [--help|--version|--dry-run]"; exit 0;;
  --version) say "$VERSION"; exit 0;;
  --dry-run) say "只读预览 工具 v$VERSION HOME LAN=$DEFAULT_IP/24 DHCP=.100-.199 WAN/NAT/IPv6=保留 TUN DNS=$TUN_DNS sing-box=$SB_VERSION；不修改文件或网络"; exit 0;;
  "") :;; *) exit 2;;
esac
require_platform || exit 1
menu
