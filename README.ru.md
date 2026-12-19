# Keenetic KN-1913 + KN-3013: проводной Mesh на OpenWrt

[English version](README.md)

Практический гайд и рабочие конфиги для построения стабильной проводной Mesh-сети с бесшовным роумингом (802.11k/v/r + `usteer`), аппаратным ускорением MediaTek (HWNAT), распределением прерываний по ядрам (SMP IRQ Affinity) и базовым харденингом на двух роутерах Keenetic с **OpenWrt 24.10.x**.

## Топология

```text
Интернет (WAN)
     │
┌────▼──────────────────────────┐
│  Master: Keenetic KN-1913     │  192.168.1.1 (DHCP, DNS, firewall, HWNAT)
│  2.4 ГГц: Ch 1  (HT20, 20 dBm)│
│  5 ГГц:   Ch 36 (VHT40, 20dBm)│
└────┬──────────────────────────┘
     │ Кабель 1 Гбит/с (lan2 <-> lan1)
┌────▼──────────────────────────┐
│  Dumb AP: Keenetic KN-3013    │  192.168.1.2 (L2-мост: wan + lan1-lan4)
│  2.4 ГГц: Ch 11 (HT20, 20 dBm)│
│  5 ГГц:   Ch 44 (VHT40, 20dBm)│
└───────────────────────────────┘
```

Второй роутер работает как чистый L2-коммутатор и точка доступа: без локального NAT, DHCP, DNS и фаервола. Все проводные и Wi-Fi клиенты на KN-3013 находятся в одной широковещательной сети и обслуживаются централизованно через KN-1913.

## Железо и статус в upstream OpenWrt

| Параметр | Master (KN-1913 / Viva) | Dumb AP (KN-3013 / Speedster) |
|---|---|---|
| SoC | MediaTek MT7621A (880 МГц, 2c/4t) | MediaTek MT7621A (880 МГц, 2c/4t) |
| RAM | 256 МБ DDR3 | 128 МБ DDR3 |
| Flash | 128 МБ NAND (`ESMT PSU1GA30DT`) | 128 МБ NAND (`ESMT PSU1GA30DT`) |
| Wi-Fi 2.4 ГГц | MT7603E (PCIe) | MT7603E (PCIe) |
| Wi-Fi 5 ГГц | MT7613BE (PCIe) | MT7613BE (PCIe) |
| Коммутатор | MT7530 DSA (3× LAN + 1× WAN) | MT7530 DSA (4× LAN + 1× WAN) |
| PR в OpenWrt | [`openwrt/openwrt#25068`](https://github.com/openwrt/openwrt/pull/25068) | [`openwrt/openwrt#20854`](https://github.com/openwrt/openwrt/pull/20854) |

Обе модели пока не влиты в официальные релизы OpenWrt — актуальный статус можно отслеживать в PR по ссылкам выше. Использование разметки `mtd-concat` поверх `firmware_1`/`storage_a`/`firmware_2`/`storage_b` даёт ~93 МиБ рабочего раздела UBI overlay (`914 good PEBs`).

## Частотный план без перекрытий

| Диапазон | Ширина | Master (KN-1913) | Dumb AP (KN-3013) | Примечание |
|---|---|---|---|---|
| 2.4 ГГц | HT20 | Ch 1 (2412 МГц) | Ch 11 (2462 МГц) | Выбирайте 1/6/11 по результатам скана соседей |
| 5 ГГц | VHT40 | Ch 36 (центр 38, 5170–5210 МГц) | Ch 44 (центр 46, 5210–5250 МГц) | Оба в UNII-1: нет DFS-задержек, лучше пробивают стены, 0 пересечений |

Ставить вторую точку на канал 40 при ширине VHT40 нельзя — он пересекается с полосой 36+40. Канал 44 (44+48) — минимальный непересекающийся канал рядом с 36.

## Тюнинг производительности

### 1. Аппаратный оффлоад (HWNAT)

Включите аппаратное ускорение MediaTek в `/etc/config/firewall` на Master:

```uci
config defaults
	option flow_offloading '1'
	option flow_offloading_hw '1'
```

Проверка:

```sh
nft list flowtable inet fw4 ft
# Должно быть: flags offload
```

### 2. Почему не стоит включать CAKE SQM на MT7621

`CAKE` работает полностью программно на CPU и несовместим с аппаратным оффлоадом HWNAT. На процессоре MT7621A (880 МГц, особенно если на роутере крутится шифрованный туннель) включение `CAKE` снимает трафик с кремниевого ускорителя и заметно режет скорость. Штатная очередь `fq_codel` + `mq` сохраняет честное распределение потоков без потери HWNAT.

### 3. Параметры ядра (`sysctl`)

Примените [`configs/sysctl-mt7621.conf`](configs/sysctl-mt7621.conf) в `/etc/sysctl.conf` на обоих узлах и выполните `sysctl -p`.

### 4. Распределение прерываний по ядрам (SMP IRQ Affinity)

У MT7621 четыре аппаратных потока CPU — разнос прерываний Ethernet, 2.4 ГГц и 5 ГГц по разным ядрам снижает задержки под нагрузкой. Номера IRQ у KN-1913 и KN-3013 **отличаются**, поэтому перед правкой всегда сверяйтесь с `/proc/interrupts`.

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

## Бесшовный роуминг (802.11k/v/r + `usteer`)

1. На **обоих** роутерах замените `wpad-basic-mbedtls` на полный `wpad-mbedtls` (нужно для работы `bss_transition` и `wnm_sleep_mode` в `hostapd`).
2. Установите `usteer` на обоих узлах.
3. Задайте одинаковые `ssid`, `encryption`, `key` и `mobility_domain` (4 hex-символа) на всех радиоинтерфейсах.
4. Рекомендуемые параметры беспроводных интерфейсов:
   - `ieee80211r='1'`, `ft_over_ds='0'`, `ft_psk_generate_local='1'`
   - `ieee80211k='1'`, `ieee80211v='1'`, `bss_transition='1'`, `wnm_sleep_mode='1'`
   - `ieee80211w='1'` (PMF optional)
   - `dtim_period='2'` и `wpa_disable_eapol_key_retries='0'` — убирает обрывы `group key handshake failed` у спящих Android-смартфонов.

### Тюнинг `usteer` под драйвер `mt76`

Пример конфига — в [`configs/usteer-mt76.uci`](configs/usteer-mt76.uci). Важные нюансы из практики:

- Драйвер `mt7603e` (2.4 ГГц) часто отдаёт `noise: 0`, поэтому пороги нужно задавать **отрицательными значениями RSSI в dBm** (`-70`, `-76`, `-84`), а не положительным SNR.
- `band_steering_interval='120000'` (2 мин) и `band_steering_min_snr='-60'` убирают спам `BSS-TM-RESP` каждые 30 секунд на спящих клиентах и снижают число повторных передач.
- `min_snr='-84'` (`min_snr_kick_delay='5000'`) не даёт устройствам залипать на дальней точке при сигнале `-95 dBm`.
- Редкие строки `hostapd: nl80211: kernel reports: key addition failed` при быстром переключении 802.11r FT — известная косметическая особенность `mt76` в OpenWrt 24.10.

## Базовый харденинг

- **Управление только из LAN**: привяжите `dropbear` (`option Interface 'lan'`) и `uhttpd` (`listen_http`/`listen_https`) строго к внутреннему IP (`192.168.1.1` / `192.168.1.2`).
- **Стелс WAN**: переведите правило `Allow-Ping` на зоне `wan` в `DROP` и удалите неиспользуемые правила IPv6/IPSec (`Allow-DHCPv6`, `Allow-MLD`, `Allow-ICMPv6-*`, `Allow-IPSec-ESP`, `Allow-ISAKMP`), если IPv6 и IPSec не используются.
- **Единый DNS**: на `wan` выставьте `peerdns '0'` и чистые резолверы, используйте локальный домен RFC 8375 `home.arpa` (`local '/home.arpa/'`, `domain 'home.arpa'`), чтобы локальные имена не улетали в fake-IP/split-tunnel прокси. При необходимости заблокируйте исходящий порт `853` (DoT) в `forward_lan`.
- **Отключите лишние демоны**: `odhcpd` (если IPv6 выключен) и `radius` (если используется WPA2-PSK).

## Быстрый старт: настройка KN-3013 как Dumb AP

Скопируйте [`scripts/setup-dumb-ap-kn3013.sh`](scripts/setup-dumb-ap-kn3013.sh) на чистый OpenWrt KN-3013 и запустите со своими параметрами (`WIFI_SSID`, `WIFI_KEY` и `MOBILITY_DOMAIN` должны совпадать с Master):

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

> После первой загрузки задайте надёжный пароль `root` и добавьте SSH-ключ перед подключением узла в основную сеть.

## Лицензия

MIT
