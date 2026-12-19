#!/bin/sh
# Provision Keenetic KN-3013 (MT7621) as a Wired OpenWrt Mesh Node (Dumb AP).
# Seamless roaming: 802.11k/v/r + usteer paired with a Master router (e.g. KN-1913).
#
# Usage:
#   WIFI_SSID="MyNetwork" WIFI_KEY="YourStrongPassphrase" MOBILITY_DOMAIN="4f57" \
#   AP_IP="192.168.1.2" GATEWAY_IP="192.168.1.1" COUNTRY="RU" TZ_STR="UTC0" \
#   sh setup-dumb-ap-kn3013.sh

set -e

WIFI_SSID="${WIFI_SSID:-HomeMesh}"
WIFI_KEY="${WIFI_KEY:-CHANGE_ME_STRONG_KEY}"
MOBILITY_DOMAIN="${MOBILITY_DOMAIN:-4f57}"
AP_IP="${AP_IP:-192.168.1.2}"
GATEWAY_IP="${GATEWAY_IP:-192.168.1.1}"
COUNTRY="${COUNTRY:-RU}"
TZ_STR="${TZ_STR:-UTC0}"
AP_HOSTNAME="${AP_HOSTNAME:-Keenetic-AP}"
CH_2G="${CH_2G:-11}"
CH_5G="${CH_5G:-44}"

if [ "$WIFI_KEY" = "CHANGE_ME_STRONG_KEY" ]; then
    echo "ERROR: Set WIFI_KEY to a strong passphrase before running this script." >&2
    exit 1
fi

echo "=== [1/7] Installing full wpad-mbedtls and usteer ==="
opkg update
opkg remove wpad-basic-mbedtls --force-depends 2>/dev/null || true
opkg install wpad-mbedtls usteer

echo "=== [2/7] Configuring static IP ($AP_IP) and 5-port DSA bridge ==="
uci set network.lan.ipaddr="$AP_IP"
uci set network.lan.gateway="$GATEWAY_IP"
uci set network.lan.dns="$GATEWAY_IP"
uci -q delete network.lan.ip6assign || true
uci -q delete network.globals.ula_prefix || true
uci -q delete network.wan || true
uci -q delete network.wan6 || true
uci add_list network.@device[0].ports='wan' 2>/dev/null || true
uci commit network

echo "=== [3/7] Disabling local DHCP, DNS, firewall, and radius ==="
uci -q set dhcp.lan.ignore='1' || true
uci -q set dhcp.odhcpd.maindhcp='0' || true
uci commit dhcp 2>/dev/null || true
for svc in odhcpd dnsmasq firewall radius; do
    /etc/init.d/"$svc" stop 2>/dev/null || true
    /etc/init.d/"$svc" disable 2>/dev/null || true
done

echo "=== [4/7] Setting hostname, timezone, LAN-only management, and sysctl ==="
uci set system.@system[0].hostname="$AP_HOSTNAME"
uci set system.@system[0].zonename="$TZ_STR"
uci set system.@system[0].timezone="$TZ_STR"
uci commit system

uci -q set dropbear.@dropbear[0].Interface='lan' || true
uci commit dropbear 2>/dev/null || true

uci -q delete uhttpd.main.listen_http || true
uci add_list uhttpd.main.listen_http="${AP_IP}:80"
uci -q delete uhttpd.main.listen_https || true
uci add_list uhttpd.main.listen_https="${AP_IP}:443"
uci commit uhttpd 2>/dev/null || true

cat << 'EOF' > /etc/sysctl.conf
# MT7621 network and memory tuning
net.core.netdev_max_backlog = 5000
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 2048
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_moderate_rcvbuf = 1
net.ipv4.tcp_window_scaling = 1
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_rfc1337 = 1
net.ipv4.ip_local_port_range = 10240 65535
vm.vfs_cache_pressure = 50
EOF
sysctl -p 2>/dev/null || true

echo "=== [5/7] Setting KN-3013 SMP IRQ affinity in /etc/rc.local ==="
cat << 'EOF' > /etc/rc.local
# Distribute network interrupts across 4 MIPS CPU threads on KN-3013
# Verify exact IRQ numbers via /proc/interrupts on your build.
[ -f /proc/irq/19/smp_affinity ] && echo 3 > /proc/irq/19/smp_affinity
[ -f /proc/irq/27/smp_affinity ] && echo 4 > /proc/irq/27/smp_affinity
[ -f /proc/irq/28/smp_affinity ] && echo 8 > /proc/irq/28/smp_affinity
exit 0
EOF

echo "=== [6/7] Configuring Wi-Fi (2.4G Ch $CH_2G HT20, 5G Ch $CH_5G VHT40, 802.11k/v/r) ==="
uci set wireless.radio0.disabled='0'
uci set wireless.radio0.country="$COUNTRY"
uci set wireless.radio0.channel="$CH_2G"
uci set wireless.radio0.htmode='HT20'

uci set wireless.radio1.disabled='0'
uci set wireless.radio1.country="$COUNTRY"
uci set wireless.radio1.channel="$CH_5G"
uci set wireless.radio1.htmode='VHT40'

for iface in default_radio0 default_radio1; do
    uci set "wireless.${iface}.ssid=${WIFI_SSID}"
    uci set "wireless.${iface}.encryption=psk2+ccmp"
    uci set "wireless.${iface}.key=${WIFI_KEY}"
    uci set "wireless.${iface}.multicast_to_unicast=1"
    uci set "wireless.${iface}.disassoc_low_ack=1"
    uci set "wireless.${iface}.dtim_period=2"
    uci set "wireless.${iface}.ieee80211w=1"
    uci set "wireless.${iface}.wpa_disable_eapol_key_retries=0"
    uci set "wireless.${iface}.ieee80211k=1"
    uci set "wireless.${iface}.ieee80211v=1"
    uci set "wireless.${iface}.bss_transition=1"
    uci set "wireless.${iface}.wnm_sleep_mode=1"
    uci set "wireless.${iface}.ieee80211r=1"
    uci set "wireless.${iface}.ft_over_ds=0"
    uci set "wireless.${iface}.ft_psk_generate_local=1"
    uci set "wireless.${iface}.mobility_domain=${MOBILITY_DOMAIN}"
done
uci commit wireless

echo "=== [7/7] Configuring usteer tuned for mt76 ==="
uci -q delete usteer.@usteer[0].ssid_list || true
uci set usteer.@usteer[0].network='lan'
uci set usteer.@usteer[0].syslog='1'
uci set usteer.@usteer[0].local_mode='0'
uci set usteer.@usteer[0].ipv6='0'
uci set usteer.@usteer[0].debug_level='2'
uci add_list usteer.@usteer[0].ssid_list="$WIFI_SSID"
uci set usteer.@usteer[0].band_steering_min_snr='-60'
uci set usteer.@usteer[0].band_steering_interval='120000'
uci set usteer.@usteer[0].roam_scan_snr='-70'
uci set usteer.@usteer[0].roam_trigger_snr='-76'
uci set usteer.@usteer[0].min_snr='-84'
uci set usteer.@usteer[0].min_snr_kick_delay='5000'
uci set usteer.@usteer[0].signal_diff_threshold='5'
uci commit usteer

echo "=== Done ==="
echo "Next steps:"
echo "  1. Ensure root password and SSH authorized_keys are set."
echo "  2. Connect any Ethernet port of KN-3013 to a LAN port of the Master router."
echo "  3. Run: reboot"
