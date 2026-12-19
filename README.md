# Keenetic KN-1913 + KN-3013 OpenWrt Wired Mesh

[Русская версия](README.ru.md)

Practical guide and helper configs for building a fast, stable wired mesh network with seamless roaming (802.11k/v/r + `usteer`), MediaTek hardware flow offloading (HWNAT), SMP IRQ affinity, and basic hardening on two MT7621-based Keenetic routers running **OpenWrt 24.10.x**.

## Topology

```text
Internet (WAN)
     │
┌────▼──────────────────────────┐
│  Master: Keenetic KN-1913     │  192.168.1.1 (DHCP, DNS, firewall, HWNAT)
│  2.4 GHz: Ch 1  (HT20, 20 dBm)│
│  5 GHz:   Ch 36 (VHT40, 20dBm)│
└────┬──────────────────────────┘
     │ 1 Gbps Ethernet backhaul (lan2 <-> lan1)
┌────▼──────────────────────────┐
│  Dumb AP: Keenetic KN-3013    │  192.168.1.2 (L2 bridge: wan + lan1-lan4)
│  2.4 GHz: Ch 11 (HT20, 20 dBm)│
│  5 GHz:   Ch 44 (VHT40, 20dBm)│
└───────────────────────────────┘
```

The second node runs as a pure L2 switch/AP bridge: no local NAT, DHCP, DNS, or firewall. Every wired and wireless client connected to the KN-3013 stays in the same broadcast domain and is managed centrally by the KN-1913.

## Hardware & Upstream OpenWrt Status

| Parameter | Master (KN-1913 / Viva) | Dumb AP (KN-3013 / Speedster) |
|---|---|---|
| SoC | MediaTek MT7621A (880 MHz, 2c/4t) | MediaTek MT7621A (880 MHz, 2c/4t) |
| RAM | 256 MB DDR3 | 128 MB DDR3 |
| Flash | 128 MB NAND (`ESMT PSU1GA30DT`) | 128 MB NAND (`ESMT PSU1GA30DT`) |
| 2.4 GHz Wi-Fi | MT7603E (PCIe) | MT7603E (PCIe) |
| 5 GHz Wi-Fi | MT7613BE (PCIe) | MT7613BE (PCIe) |
| Ethernet Switch | MT7530 DSA (3× LAN + 1× WAN) | MT7530 DSA (4× LAN + 1× WAN) |
| Upstream PR | [`openwrt/openwrt#25068`](https://github.com/openwrt/openwrt/pull/25068) | [`openwrt/openwrt#20854`](https://github.com/openwrt/openwrt/pull/20854) |

Neither model is merged into official OpenWrt releases yet; follow the PR links above for upstream status. Using an `mtd-concat` layout across `firmware_1`/`storage_a`/`firmware_2`/`storage_b` provides ~93 MiB usable UBI overlay (`914 good PEBs`).

## Non-Overlapping Channel Plan

| Band | Width | Master (KN-1913) | Dumb AP (KN-3013) | Notes |
|---|---|---|---|---|
| 2.4 GHz | HT20 | Ch 1 (2412 MHz) | Ch 11 (2462 MHz) | Adjust Ch 1/6/11 after scanning neighbors |
| 5 GHz | VHT40 | Ch 36 (center 38, 5170–5210 MHz) | Ch 44 (center 46, 5210–5250 MHz) | Both stay in UNII-1: no DFS radar waits, good wall penetration, zero overlap |

Avoid setting the second node on channel 40 with VHT40 — it overlaps channel 36+40. Channel 44 (44+48) is the lowest non-overlapping VHT40 channel adjacent to channel 36.

## Performance Tuning

### 1. Hardware Flow Offloading (HWNAT)

Enable MediaTek hardware offloading in `/etc/config/firewall` on the Master:

```uci
config defaults
	option flow_offloading '1'
	option flow_offloading_hw '1'
```

Verify active flowtable:

```sh
nft list flowtable inet fw4 ft
# Expect: flags offload
```

### 2. Why Not CAKE SQM on MT7621?

`CAKE` runs purely in software on the CPU and is incompatible with HWNAT flow offloading. On an 880 MHz MT7621A (especially if the router also runs encrypted tunneling/proxying), enabling `CAKE` removes traffic from the switch ASIC and caps throughput well below hardware line rate. Keeping OpenWrt's default `fq_codel` qdisc + `mq` multi-queue preserves fair queueing while keeping HWNAT active.

### 3. Sysctl Tuning

Apply [`configs/sysctl-mt7621.conf`](configs/sysctl-mt7621.conf) to `/etc/sysctl.conf` on both nodes and reload with `sysctl -p`.

### 4. Model-Specific SMP IRQ Affinity

MT7621 exposes 4 virtual CPU threads, and assigning Ethernet / 2.4 GHz / 5 GHz interrupts to separate cores reduces latency under load. Note that the PCIe radio IRQ numbers differ between KN-1913 and KN-3013 — always check `/proc/interrupts` first.

**KN-1913 (`/etc/rc.local`):**
```sh
[ -f /proc/irq/19/smp_affinity ] && echo 3 > /proc/irq/19/smp_affinity  # Ethernet -> CPU 0/1
[ -f /proc/irq/26/smp_affinity ] && echo 4 > /proc/irq/26/smp_affinity  # mt7603e  -> CPU 2
[ -f /proc/irq/27/smp_affinity ] && echo 8 > /proc/irq/27/smp_affinity  # mt7615e  -> CPU 3
exit 0
```

**KN-3013 (`/etc/rc.local`):**
```sh
[ -f /proc/irq/19/smp_affinity ] && echo 3 > /proc/irq/19/smp_affinity  # Ethernet -> CPU 0/1
[ -f /proc/irq/27/smp_affinity ] && echo 4 > /proc/irq/27/smp_affinity  # mt7603e  -> CPU 2
[ -f /proc/irq/28/smp_affinity ] && echo 8 > /proc/irq/28/smp_affinity  # mt7615e  -> CPU 3
exit 0
```

## Seamless Roaming (802.11k/v/r + `usteer`)

1. Replace `wpad-basic-mbedtls` with full `wpad-mbedtls` on **both** routers (required for `bss_transition` and `wnm_sleep_mode` options in `hostapd`).
2. Install `usteer` on both routers.
3. Use identical `ssid`, `encryption`, `key`, and `mobility_domain` (4 hex chars) across all radios.
4. Recommended key wireless flags per AP interface:
   - `ieee80211r='1'`, `ft_over_ds='0'`, `ft_psk_generate_local='1'`
   - `ieee80211k='1'`, `ieee80211v='1'`, `bss_transition='1'`, `wnm_sleep_mode='1'`
   - `ieee80211w='1'` (PMF optional)
   - `dtim_period='2'` and `wpa_disable_eapol_key_retries='0'` — prevents `group key handshake failed` disconnects on sleeping Android clients.

### Tuning `usteer` for `mt76`

See [`configs/usteer-mt76.uci`](configs/usteer-mt76.uci). Key practical notes:

- On `mt7603e` (2.4 GHz), the driver often reports `noise: 0`. Use **negative RSSI values in dBm** (e.g., `-70`, `-76`, `-84`) rather than positive SNR numbers.
- Increase `band_steering_interval` to `120000` (2 min) and raise `band_steering_min_snr` to `-60`: aggressive 30 s intervals spam idle dual-band phones with `BSS-TM-RESP` requests and increase TX retries.
- Set `min_snr='-84'` (`min_snr_kick_delay='5000'`) to drop sticky clients clinging below usable signal levels instead of leaving them stuck at `-95 dBm`.
- Note: occasional `hostapd: nl80211: kernel reports: key addition failed` during 802.11r FT transitions is a known harmless race in `mt76` on OpenWrt 24.10.

## Basic Hardening Notes

- **Bind management to LAN IP only**: configure `dropbear` with `option Interface 'lan'` and `uhttpd` `listen_http`/`listen_https` strictly on `192.168.1.1` / `192.168.1.2`.
- **Stealth WAN ping**: set the `Allow-Ping` rule target to `DROP` on the `wan` zone, and remove unused default IPv6/IPSec WAN rules (`Allow-DHCPv6`, `Allow-MLD`, `Allow-ICMPv6-*`, `Allow-IPSec-ESP`, `Allow-ISAKMP`) if IPv6 and IPSec are not used.
- **Unified DNS**: set `peerdns '0'` on `wan` with clean upstream resolvers, use `local '/home.arpa/'` and `domain 'home.arpa'` (RFC 8375) so local queries never leak into fake-IP/split-tunnel resolvers, and optionally reject outbound TCP/UDP port `853` (DoT) on `forward_lan` if you enforce a single LAN DNS policy.
- **Disable unused services**: stop and disable `odhcpd` (when IPv6 is off) and `radius` (when using WPA2-PSK).

## Quick Start: Provisioning KN-3013 as Dumb AP

Copy [`scripts/setup-dumb-ap-kn3013.sh`](scripts/setup-dumb-ap-kn3013.sh) to a fresh OpenWrt KN-3013 and run it with your own parameters (keep `WIFI_SSID`, `WIFI_KEY`, and `MOBILITY_DOMAIN` identical to the Master):

```sh
WIFI_SSID="MyNetwork" \
WIFI_KEY="YourStrongPassphrase" \
MOBILITY_DOMAIN="4f57" \
AP_IP="192.168.1.2" \
GATEWAY_IP="192.168.1.1" \
COUNTRY="RU" \
TZ_STR="UTC0" \
sh setup-dumb-ap-kn3013.sh
```

> Change the root password after first boot and configure SSH key authentication before connecting the node to your main LAN.

## License

MIT
