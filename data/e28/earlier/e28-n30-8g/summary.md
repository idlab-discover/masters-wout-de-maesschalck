# E27 timing summary (e28-n30-8g)

Seconds unless stated. Time zero = QEMU exec. sd = sample standard deviation; 95% CI = confidence interval of the mean (Student t). Boot 01 of every label dropped (warm-up).

## nosvsm (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 30 | 7.92 | 0.09 | 7.88 - 7.95 | 7.91 | 7.85 - 7.99 | 7.78 - 8.08 |
| QEMU exec -> kernel entry (est.) | 30 | 7.92 | 0.09 | 7.88 - 7.95 | 7.91 | 7.85 - 7.99 | 7.78 - 8.08 |
| kernel entry -> 'Run /init' (printk) | 30 | 3.04 | 0.12 | 3.00 - 3.09 | 2.99 | 2.97 - 3.10 | 2.90 - 3.30 |
| QEMU exec -> login prompt | 30 | 23.49 | 0.12 | 23.45 - 23.54 | 23.47 | 23.41 - 23.57 | 23.27 - 23.88 |
| guest: initrd start -> switch root (systemd) | 30 | 2.21 | 0.02 | 2.21 - 2.22 | 2.21 | 2.20 - 2.23 | 2.18 - 2.26 |
| printk clock - systemd monotonic clock (s) | 30 | 0.4411 | 0.0171 | 0.4347 - 0.4475 | 0.4349 | 0.4302 - 0.4535 | 0.4156 - 0.4753 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 193.09 | 0.38 | 192.94 - 193.23 | 192.90 | 192.82 - 193.23 | 192.71 - 194.02 |

## plain (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 30 | 3.26 | 0.07 | 3.23 - 3.29 | 3.27 | 3.22 - 3.33 | 3.13 - 3.37 |
| QEMU exec -> kernel entry (est.) | 30 | 3.26 | 0.07 | 3.23 - 3.29 | 3.27 | 3.22 - 3.33 | 3.13 - 3.37 |
| kernel entry -> 'Run /init' (printk) | 30 | 1.18 | 0.04 | 1.17 - 1.20 | 1.20 | 1.18 - 1.21 | 1.10 - 1.24 |
| QEMU exec -> login prompt | 30 | 15.91 | 0.08 | 15.88 - 15.94 | 15.92 | 15.86 - 15.97 | 15.72 - 16.04 |
| guest: initrd start -> switch root (systemd) | 30 | 2.20 | 0.02 | 2.19 - 2.20 | 2.20 | 2.19 - 2.20 | 2.15 - 2.23 |
| printk clock - systemd monotonic clock (s) | 30 | 0.2749 | 0.0107 | 0.2709 - 0.2789 | 0.2737 | 0.2676 - 0.2834 | 0.2565 - 0.2997 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 192.66 | 0.34 | 192.53 - 192.78 | 192.55 | 192.46 - 192.71 | 192.27 - 193.50 |

## svsm (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 30 | 3.23 | 0.05 | 3.21 - 3.24 | 3.22 | 3.19 - 3.25 | 3.16 - 3.38 |
| first SVSM line -> SVSM 'Launching Firmware' | 30 | 0.06 | 0.00 | 0.06 - 0.06 | 0.06 | 0.06 - 0.06 | 0.05 - 0.06 |
| firmware start -> kernel entry (est.) | 30 | 13.61 | 0.13 | 13.56 - 13.65 | 13.61 | 13.56 - 13.68 | 13.22 - 13.87 |
| QEMU exec -> kernel entry (est.) | 30 | 16.89 | 0.14 | 16.84 - 16.95 | 16.88 | 16.83 - 16.96 | 16.44 - 17.21 |
| kernel entry -> 'Run /init' (printk) | 30 | 3.82 | 0.13 | 3.77 - 3.87 | 3.85 | 3.82 - 3.89 | 3.47 - 4.06 |
| QEMU exec -> login prompt | 30 | 33.69 | 0.32 | 33.57 - 33.81 | 33.78 | 33.56 - 33.87 | 32.59 - 34.27 |
| guest: initrd start -> switch root (systemd) | 30 | 2.24 | 0.03 | 2.23 - 2.25 | 2.24 | 2.22 - 2.25 | 2.20 - 2.30 |
| guest: switch root -> boot finished (systemd) | 30 | 7.94 | 0.61 | 7.72 - 8.17 | 7.97 | 7.76 - 8.25 | 6.08 - 9.66 |
| kernel entry -> keylime-push-agent active | 30 | 8.53 | 0.13 | 8.48 - 8.58 | 8.57 | 8.49 - 8.60 | 8.11 - 8.72 |
| QEMU exec -> agent registered (registrar) | 30 | 28.02 | 0.49 | 27.84 - 28.21 | 28.13 | 27.73 - 28.17 | 27.25 - 29.66 |
| registered -> gate started | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| gate: nonce served -> evidence received | 30 | 0.67 | 0.28 | 0.56 - 0.77 | 0.67 | 0.48 - 0.91 | 0.11 - 1.07 |
| gate: evidence -> svsm_ek_check.py verdict | 30 | 0.42 | 0.27 | 0.32 - 0.52 | 0.40 | 0.18 - 0.59 | 0.09 - 0.97 |
| gate: verdict -> tenant add done | 30 | 0.56 | 0.01 | 0.55 - 0.56 | 0.56 | 0.55 - 0.56 | 0.54 - 0.62 |
| QEMU exec -> enrolled | 30 | 29.71 | 0.50 | 29.53 - 29.90 | 29.81 | 29.41 - 29.97 | 28.92 - 31.34 |
| KBS requests until release (count) | 30 | 2.93 | 0.25 | 2.84 - 3.03 | 3.00 | 3.00 - 3.00 | 2.00 - 3.00 |
| KBS processing per request, median | 30 | 0.08 | 0.00 | 0.08 - 0.08 | 0.08 | 0.08 - 0.08 | 0.08 - 0.08 |
| KBS released request: SVSM check | 30 | 0.08 | 0.00 | 0.07 - 0.08 | 0.07 | 0.07 - 0.08 | 0.07 - 0.08 |
| KBS released request: registrar + Keylime query | 30 | 0.01 | 0.00 | 0.01 - 0.01 | 0.01 | 0.01 - 0.01 | 0.01 - 0.01 |
| KBS released request: total processing | 30 | 0.08 | 0.00 | 0.08 - 0.08 | 0.08 | 0.08 - 0.08 | 0.08 - 0.09 |
| enrolled -> key released | 30 | 2.61 | 0.48 | 2.43 - 2.79 | 2.75 | 2.65 - 2.79 | 0.67 - 3.01 |
| QEMU exec -> key released | 30 | 32.32 | 0.65 | 32.08 - 32.56 | 32.43 | 32.03 - 32.66 | 30.47 - 34.12 |
| key released -> LUKS ext4 mounted (console) | 30 | 0.03 | 0.06 | 0.00 - 0.05 | 0.04 | 0.04 - 0.05 | -0.09 - 0.19 |
| key released -> svsm-sysext done | 30 | -1.33 | 0.39 | -1.48 - -1.18 | -1.44 | -1.47 - -1.38 | -1.55 - 0.09 |
| QEMU exec -> svsm-sysext done (sysext usable) | 30 | 30.99 | 0.46 | 30.82 - 31.17 | 31.05 | 30.74 - 31.24 | 30.17 - 32.61 |
| check: 'done' by guest clock - by console (s) | 2 | -1.43 | 0.08 | -2.18 - -0.69 | -1.43 | -1.46 - -1.40 | -1.49 - -1.38 |
| printk clock - systemd monotonic clock (s) | 30 | 0.6263 | 0.0200 | 0.6189 - 0.6338 | 0.6235 | 0.6127 - 0.6356 | 0.5908 - 0.6703 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 204.95 | 0.30 | 204.84 - 205.07 | 204.88 | 204.76 - 205.14 | 204.48 - 205.55 |

## Comparison (means with sd; differences of the means with their 95% CI, Welch)

| Metric | normal VM mean (sd) | cVM (SEV-SNP) mean (sd) | cVM + SVSM mean (sd) | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 3.26 (0.07) | 7.92 (0.09) | 13.61 (0.13) | +4.66 [+4.61, +4.70] | +5.69 [+5.63, +5.75] | +10.35 [+10.29, +10.40] |
| QEMU exec -> kernel entry (est.) | 3.26 (0.07) | 7.92 (0.09) | 16.89 (0.14) | +4.66 [+4.61, +4.70] | +8.97 [+8.91, +9.04] | +13.63 [+13.57, +13.69] |
| kernel entry -> 'Run /init' (printk) | 1.18 (0.04) | 3.04 (0.12) | 3.82 (0.13) | +1.86 [+1.81, +1.91] | +0.78 [+0.71, +0.84] | +2.64 [+2.59, +2.69] |
| QEMU exec -> login prompt | 15.91 (0.08) | 23.49 (0.12) | 33.69 (0.32) | +7.58 [+7.53, +7.64] | +10.20 [+10.07, +10.33] | +17.78 [+17.66, +17.90] |
| guest: initrd start -> switch root (systemd) | 2.20 (0.02) | 2.21 (0.02) | 2.24 (0.03) | +0.02 [+0.01, +0.03] | +0.02 [+0.01, +0.04] | +0.04 [+0.03, +0.06] |
| printk clock - systemd monotonic clock (s) | 0.27 (0.01) | 0.44 (0.02) | 0.63 (0.02) | +0.17 [+0.16, +0.17] | +0.19 [+0.18, +0.19] | +0.35 [+0.34, +0.36] |
| debug-port output (KiB) | 0.00 (0.00) | 0.00 (0.00) | 0.00 (0.00) | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] |
| serial console output (KiB) | 192.66 (0.34) | 193.09 (0.38) | 204.95 (0.30) | +0.43 [+0.24, +0.61] | +11.87 [+11.69, +12.04] | +12.29 [+12.13, +12.46] |
