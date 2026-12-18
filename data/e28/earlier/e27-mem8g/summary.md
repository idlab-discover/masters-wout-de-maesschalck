# E27 timing summary (e27-mem8g)

Seconds unless stated; median [min-max] over n boots. Time zero = QEMU exec.

## nosvsm (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 10 | 7.88 | 7.74 | 8.07 |
| QEMU exec -> kernel entry (est.) | 10 | 7.88 | 7.74 | 8.07 |
| kernel entry -> 'Run /init' (printk) | 10 | 2.97 | 2.92 | 3.12 |
| QEMU exec -> login prompt | 10 | 23.42 | 23.28 | 23.58 |
| guest: initrd start -> switch root (systemd) | 10 | 2.22 | 2.20 | 2.23 |
| printk clock - systemd monotonic clock (s) | 10 | 0.4304 | 0.4074 | 0.4374 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 192.87 | 192.68 | 193.62 |

## plain (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 10 | 3.23 | 3.17 | 3.38 |
| QEMU exec -> kernel entry (est.) | 10 | 3.23 | 3.17 | 3.38 |
| kernel entry -> 'Run /init' (printk) | 10 | 1.18 | 1.13 | 1.23 |
| QEMU exec -> login prompt | 10 | 15.91 | 15.80 | 16.10 |
| guest: initrd start -> switch root (systemd) | 10 | 2.21 | 2.17 | 2.24 |
| printk clock - systemd monotonic clock (s) | 10 | 0.2845 | 0.2754 | 0.2990 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 192.56 | 192.17 | 193.19 |

## svsm (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 10 | 3.23 | 3.20 | 3.27 |
| first SVSM line -> SVSM 'Launching Firmware' | 10 | 0.06 | 0.05 | 0.06 |
| firmware start -> kernel entry (est.) | 10 | 13.57 | 13.51 | 13.79 |
| QEMU exec -> kernel entry (est.) | 10 | 16.88 | 16.77 | 17.12 |
| kernel entry -> 'Run /init' (printk) | 10 | 3.60 | 3.52 | 3.99 |
| QEMU exec -> login prompt | 10 | 33.64 | 33.36 | 33.80 |
| guest: initrd start -> switch root (systemd) | 10 | 2.22 | 2.20 | 2.26 |
| guest: switch root -> boot finished (systemd) | 10 | 7.74 | 7.56 | 9.23 |
| kernel entry -> keylime-push-agent active | 10 | 8.25 | 8.13 | 8.65 |
| QEMU exec -> agent registered (registrar) | 10 | 27.72 | 27.07 | 28.80 |
| registered -> gate started | 10 | 0.00 | 0.00 | 0.00 |
| gate: nonce served -> evidence received | 10 | 0.58 | 0.14 | 0.97 |
| gate: evidence -> svsm_ek_check.py verdict | 10 | 0.49 | 0.10 | 0.93 |
| gate: verdict -> tenant add done | 10 | 0.56 | 0.55 | 0.56 |
| QEMU exec -> enrolled | 10 | 29.40 | 28.75 | 30.48 |
| KBS requests until release (count) | 10 | 3.00 | 3.00 | 3.00 |
| KBS processing per request, median | 10 | 0.08 | 0.08 | 0.08 |
| KBS released request: SVSM check | 10 | 0.07 | 0.07 | 0.08 |
| KBS released request: registrar + Keylime query | 10 | 0.01 | 0.01 | 0.03 |
| KBS released request: total processing | 10 | 0.08 | 0.08 | 0.10 |
| enrolled -> key released | 10 | 2.88 | 2.69 | 3.05 |
| QEMU exec -> key released | 10 | 32.14 | 31.63 | 33.53 |
| key released -> LUKS ext4 mounted (console) | 10 | 0.03 | -0.08 | 0.05 |
| key released -> svsm-sysext done | 10 | -1.46 | -1.53 | -1.28 |
| QEMU exec -> svsm-sysext done (sysext usable) | 10 | 30.79 | 30.18 | 32.06 |
| printk clock - systemd monotonic clock (s) | 10 | 0.6250 | 0.6081 | 0.6837 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 204.62 | 204.48 | 205.66 |

## Comparison (medians; differences of the medians)

| Metric | normal VM | cVM (SEV-SNP) | cVM + SVSM | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 3.23 | 7.88 | 13.57 | +4.66 | +5.69 | +10.34 |
| QEMU exec -> kernel entry (est.) | 3.23 | 7.88 | 16.88 | +4.66 | +8.99 | +13.65 |
| kernel entry -> 'Run /init' (printk) | 1.18 | 2.97 | 3.60 | +1.79 | +0.63 | +2.42 |
| QEMU exec -> login prompt | 15.91 | 23.42 | 33.64 | +7.51 | +10.22 | +17.73 |
| guest: initrd start -> switch root (systemd) | 2.21 | 2.22 | 2.22 | +0.00 | +0.01 | +0.01 |
| printk clock - systemd monotonic clock (s) | 0.28 | 0.43 | 0.63 | +0.15 | +0.19 | +0.34 |
| debug-port output (KiB) | 0.00 | 0.00 | 0.00 | +0.00 | +0.00 | +0.00 |
| serial console output (KiB) | 192.56 | 192.87 | 204.62 | +0.31 | +11.75 | +12.07 |
