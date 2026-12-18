# E27 timing summary (e27-2026-11-21)

Seconds unless stated; median [min-max] over n boots. Time zero = QEMU exec.

## nosvsm (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 10 | 7.92 | 7.78 | 7.99 |
| QEMU exec -> kernel entry (est.) | 10 | 7.92 | 7.78 | 7.99 |
| kernel entry -> 'Run /init' (printk) | 10 | 2.43 | 2.32 | 2.48 |
| QEMU exec -> login prompt | 10 | 22.05 | 21.86 | 22.10 |
| guest: initrd start -> switch root (systemd) | 10 | 2.21 | 2.18 | 2.24 |
| printk clock - systemd monotonic clock (s) | 10 | 0.3544 | 0.3399 | 0.3693 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 192.77 | 192.52 | 193.64 |

## svsm (n = 10)

| Metric | n | median | min | max |
| --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 10 | 3.18 | 3.14 | 3.27 |
| first SVSM line -> SVSM 'Launching Firmware' | 10 | 0.06 | 0.06 | 0.06 |
| firmware start -> kernel entry (est.) | 10 | 13.55 | 13.44 | 13.74 |
| QEMU exec -> kernel entry (est.) | 10 | 16.82 | 16.68 | 16.98 |
| kernel entry -> 'Run /init' (printk) | 10 | 2.94 | 2.83 | 2.96 |
| QEMU exec -> login prompt | 10 | 31.62 | 31.48 | 31.79 |
| guest: initrd start -> switch root (systemd) | 10 | 2.22 | 2.20 | 2.25 |
| guest: switch root -> boot finished (systemd) | 10 | 44.40 | 44.20 | 45.16 |
| kernel entry -> keylime-push-agent active | 10 | 7.55 | 7.44 | 7.74 |
| QEMU exec -> agent registered (registrar) | 10 | 25.79 | 25.78 | 26.80 |
| registered -> gate started | 10 | 0.00 | 0.00 | 0.00 |
| gate: nonce served -> evidence received | 10 | 13.65 | 12.89 | 14.33 |
| gate: evidence -> svsm_ek_check.py verdict | 10 | 1.38 | 0.20 | 1.61 |
| gate: verdict -> tenant add done | 10 | 0.55 | 0.54 | 0.56 |
| QEMU exec -> enrolled | 10 | 41.48 | 39.98 | 42.48 |
| KBS requests until release (count) | 10 | 5.00 | 5.00 | 5.00 |
| KBS processing per request, median | 10 | 0.08 | 0.08 | 0.08 |
| KBS released request: SVSM check | 10 | 0.07 | 0.07 | 0.08 |
| KBS released request: registrar + Keylime query | 10 | 0.01 | 0.01 | 0.01 |
| KBS released request: total processing | 10 | 0.08 | 0.08 | 0.08 |
| enrolled -> key released | 10 | 24.71 | 24.40 | 26.05 |
| QEMU exec -> key released | 10 | 66.18 | 65.88 | 66.89 |
| key released -> svsm-sysext done | 10 | 0.09 | 0.07 | 0.11 |
| QEMU exec -> svsm-sysext done (sysext usable) | 10 | 66.26 | 65.99 | 66.99 |
| host s per guest s (printk drift; 1 = none) | 10 | 0.9980 | 0.9902 | 1.0072 |
| printk clock - systemd monotonic clock (s) | 10 | 0.5046 | 0.4874 | 0.6365 |
| debug-port output (KiB) | 10 | 0.00 | 0.00 | 0.00 |
| serial console output (KiB) | 10 | 204.88 | 204.64 | 205.67 |

## svsm - nosvsm (difference of the medians)

| Metric | svsm | nosvsm | difference |
| --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 13.55 | 7.92 | +5.63 |
| QEMU exec -> kernel entry (est.) | 16.82 | 7.92 | +8.90 |
| kernel entry -> 'Run /init' (printk) | 2.94 | 2.43 | +0.52 |
| QEMU exec -> login prompt | 31.62 | 22.05 | +9.57 |
| guest: initrd start -> switch root (systemd) | 2.22 | 2.21 | +0.02 |
| printk clock - systemd monotonic clock (s) | 0.50 | 0.35 | +0.15 |
| debug-port output (KiB) | 0.00 | 0.00 | +0.00 |
| serial console output (KiB) | 204.88 | 192.77 | +12.11 |
