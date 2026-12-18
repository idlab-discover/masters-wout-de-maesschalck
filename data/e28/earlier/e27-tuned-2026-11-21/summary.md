# E27 timing summary (e27-tuned-2026-11-21)

Seconds unless stated; median [min-max] over n boots. Time zero = QEMU exec.

## nosvsm (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 10 | 7.88 | 7.76 | 7.96 |
| QEMU exec -> kernel entry (est.) | 10 | 7.88 | 7.76 | 7.96 |
| kernel entry -> 'Run /init' (printk) | 10 | 2.43 | 2.30 | 2.46 |
| QEMU exec -> login prompt | 10 | 21.98 | 21.88 | 22.15 |
| guest: initrd start -> switch root (systemd) | 10 | 2.20 | 2.17 | 2.24 |
| printk clock - systemd monotonic clock (s) | 10 | 0.3432 | 0.3331 | 0.4705 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 192.84 | 192.52 | 193.60 |

## plain (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 10 | 3.25 | 3.16 | 3.32 |
| QEMU exec -> kernel entry (est.) | 10 | 3.25 | 3.16 | 3.32 |
| kernel entry -> 'Run /init' (printk) | 10 | 1.12 | 1.06 | 1.19 |
| QEMU exec -> login prompt | 10 | 15.85 | 15.74 | 15.94 |
| guest: initrd start -> switch root (systemd) | 10 | 2.21 | 2.17 | 2.22 |
| printk clock - systemd monotonic clock (s) | 10 | 0.2750 | 0.2629 | 0.2937 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 192.70 | 192.56 | 193.31 |

## svsm (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 10 | 3.15 | 3.14 | 3.20 |
| first SVSM line -> SVSM 'Launching Firmware' | 10 | 0.06 | 0.06 | 0.06 |
| firmware start -> kernel entry (est.) | 10 | 13.56 | 13.34 | 13.84 |
| QEMU exec -> kernel entry (est.) | 10 | 16.79 | 16.54 | 17.05 |
| kernel entry -> 'Run /init' (printk) | 10 | 2.95 | 2.84 | 2.98 |
| QEMU exec -> login prompt | 10 | 31.62 | 31.39 | 31.81 |
| guest: initrd start -> switch root (systemd) | 10 | 2.23 | 2.19 | 2.29 |
| guest: switch root -> boot finished (systemd) | 10 | 8.07 | 7.51 | 8.53 |
| kernel entry -> keylime-push-agent active | 10 | 7.54 | 7.48 | 7.76 |
| QEMU exec -> agent registered (registrar) | 10 | 25.87 | 25.12 | 26.40 |
| registered -> gate started | 10 | 0.00 | 0.00 | 0.00 |
| gate: nonce served -> evidence received | 10 | 0.92 | 0.13 | 1.09 |
| gate: evidence -> svsm_ek_check.py verdict | 10 | 0.22 | 0.09 | 0.94 |
| gate: verdict -> tenant add done | 10 | 0.56 | 0.55 | 0.57 |
| QEMU exec -> enrolled | 10 | 27.54 | 26.80 | 28.09 |
| KBS requests until release (count) | 10 | 3.00 | 3.00 | 3.00 |
| KBS processing per request, median | 10 | 0.08 | 0.08 | 0.08 |
| KBS released request: SVSM check | 10 | 0.07 | 0.07 | 0.08 |
| KBS released request: registrar + Keylime query | 10 | 0.01 | 0.01 | 0.01 |
| KBS released request: total processing | 10 | 0.08 | 0.08 | 0.08 |
| enrolled -> key released | 10 | 2.73 | 2.45 | 2.84 |
| QEMU exec -> key released | 10 | 30.22 | 29.64 | 30.84 |
| key released -> LUKS ext4 mounted (console) | 10 | 0.04 | -0.00 | 0.05 |
| key released -> svsm-sysext done | 10 | -0.28 | -0.42 | -0.27 |
| QEMU exec -> svsm-sysext done (sysext usable) | 10 | 29.84 | 29.28 | 30.42 |
| printk clock - systemd monotonic clock (s) | 10 | 0.5102 | 0.4962 | 0.6260 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 204.51 | 204.33 | 204.88 |

## Comparison (medians; differences of the medians)

| Metric | normal VM | cVM (SEV-SNP) | cVM + SVSM | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 3.25 | 7.88 | 13.56 | +4.63 | +5.68 | +10.31 |
| QEMU exec -> kernel entry (est.) | 3.25 | 7.88 | 16.79 | +4.63 | +8.91 | +13.54 |
| kernel entry -> 'Run /init' (printk) | 1.12 | 2.43 | 2.95 | +1.30 | +0.53 | +1.83 |
| QEMU exec -> login prompt | 15.85 | 21.98 | 31.62 | +6.13 | +9.63 | +15.77 |
| guest: initrd start -> switch root (systemd) | 2.21 | 2.20 | 2.23 | -0.00 | +0.03 | +0.03 |
| printk clock - systemd monotonic clock (s) | 0.28 | 0.34 | 0.51 | +0.07 | +0.17 | +0.24 |
| debug-port output (KiB) | 0.00 | 0.00 | 0.00 | +0.00 | +0.00 | +0.00 |
| serial console output (KiB) | 192.70 | 192.84 | 204.51 | +0.14 | +11.67 | +11.81 |
