# E27 timing summary (e28-n30-4g)

Seconds unless stated. Time zero = QEMU exec. sd = sample standard deviation; 95% CI = confidence interval of the mean (Student t). Boot 01 of every label dropped (warm-up).

## nosvsm (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 30 | 7.88 | 0.08 | 7.85 - 7.91 | 7.89 | 7.81 - 7.94 | 7.70 - 8.02 |
| QEMU exec -> kernel entry (est.) | 30 | 7.88 | 0.08 | 7.85 - 7.91 | 7.89 | 7.81 - 7.94 | 7.70 - 8.02 |
| kernel entry -> 'Run /init' (printk) | 30 | 2.39 | 0.07 | 2.37 - 2.42 | 2.42 | 2.32 - 2.45 | 2.27 - 2.51 |
| QEMU exec -> login prompt | 30 | 22.02 | 0.11 | 21.98 - 22.06 | 22.04 | 21.94 - 22.08 | 21.75 - 22.20 |
| guest: initrd start -> switch root (systemd) | 30 | 2.22 | 0.02 | 2.21 - 2.23 | 2.22 | 2.20 - 2.24 | 2.19 - 2.27 |
| printk clock - systemd monotonic clock (s) | 30 | 0.3562 | 0.0224 | 0.3478 - 0.3646 | 0.3467 | 0.3412 - 0.3666 | 0.3383 - 0.4374 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 192.94 | 0.35 | 192.81 - 193.07 | 192.89 | 192.63 - 193.12 | 192.52 - 193.64 |

## plain (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 30 | 3.25 | 0.08 | 3.22 - 3.28 | 3.25 | 3.20 - 3.31 | 3.11 - 3.42 |
| QEMU exec -> kernel entry (est.) | 30 | 3.25 | 0.08 | 3.22 - 3.28 | 3.25 | 3.20 - 3.31 | 3.11 - 3.42 |
| kernel entry -> 'Run /init' (printk) | 30 | 1.13 | 0.04 | 1.11 - 1.14 | 1.15 | 1.08 - 1.16 | 1.05 - 1.20 |
| QEMU exec -> login prompt | 30 | 15.84 | 0.09 | 15.81 - 15.88 | 15.83 | 15.79 - 15.90 | 15.66 - 16.04 |
| guest: initrd start -> switch root (systemd) | 30 | 2.19 | 0.02 | 2.19 - 2.20 | 2.19 | 2.19 - 2.20 | 2.16 - 2.23 |
| printk clock - systemd monotonic clock (s) | 30 | 0.2770 | 0.0107 | 0.2730 - 0.2810 | 0.2770 | 0.2686 - 0.2846 | 0.2597 - 0.2995 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 192.82 | 0.34 | 192.69 - 192.95 | 192.76 | 192.58 - 192.89 | 192.42 - 193.65 |

## svsm (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 30 | 3.19 | 0.04 | 3.17 - 3.21 | 3.18 | 3.15 - 3.22 | 3.14 - 3.28 |
| first SVSM line -> SVSM 'Launching Firmware' | 30 | 0.06 | 0.00 | 0.06 - 0.06 | 0.06 | 0.06 - 0.06 | 0.05 - 0.06 |
| firmware start -> kernel entry (est.) | 30 | 13.65 | 0.17 | 13.59 - 13.72 | 13.69 | 13.54 - 13.72 | 13.18 - 14.11 |
| QEMU exec -> kernel entry (est.) | 30 | 16.90 | 0.18 | 16.83 - 16.97 | 16.91 | 16.80 - 17.00 | 16.40 - 17.45 |
| kernel entry -> 'Run /init' (printk) | 30 | 2.97 | 0.06 | 2.95 - 2.99 | 2.98 | 2.95 - 3.00 | 2.83 - 3.08 |
| QEMU exec -> login prompt | 30 | 31.50 | 0.57 | 31.29 - 31.72 | 31.71 | 31.48 - 31.86 | 30.12 - 32.39 |
| guest: initrd start -> switch root (systemd) | 30 | 2.25 | 0.04 | 2.23 - 2.26 | 2.24 | 2.22 - 2.25 | 2.19 - 2.33 |
| guest: switch root -> boot finished (systemd) | 30 | 8.51 | 4.91 | 6.68 - 10.35 | 7.89 | 7.71 - 8.22 | 5.67 - 34.08 |
| kernel entry -> keylime-push-agent active | 30 | 7.65 | 0.08 | 7.62 - 7.68 | 7.64 | 7.60 - 7.71 | 7.49 - 7.84 |
| QEMU exec -> agent registered (registrar) | 30 | 26.01 | 0.44 | 25.85 - 26.17 | 25.98 | 25.76 - 26.18 | 25.12 - 27.51 |
| registered -> gate started | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| gate: nonce served -> evidence received | 30 | 0.57 | 0.33 | 0.45 - 0.70 | 0.48 | 0.29 - 0.89 | 0.12 - 1.09 |
| gate: evidence -> svsm_ek_check.py verdict | 30 | 0.53 | 0.29 | 0.42 - 0.64 | 0.60 | 0.22 - 0.78 | 0.14 - 0.95 |
| gate: verdict -> tenant add done | 30 | 0.55 | 0.01 | 0.55 - 0.56 | 0.56 | 0.55 - 0.56 | 0.54 - 0.57 |
| QEMU exec -> enrolled | 30 | 27.71 | 0.44 | 27.55 - 27.88 | 27.66 | 27.44 - 27.99 | 26.80 - 29.18 |
| KBS requests until release (count) | 30 | 2.77 | 0.43 | 2.61 - 2.93 | 3.00 | 3.00 - 3.00 | 2.00 - 3.00 |
| KBS processing per request, median | 30 | 0.08 | 0.00 | 0.08 - 0.08 | 0.08 | 0.08 - 0.08 | 0.08 - 0.08 |
| KBS released request: SVSM check | 30 | 0.07 | 0.00 | 0.07 - 0.08 | 0.07 | 0.07 - 0.08 | 0.07 - 0.08 |
| KBS released request: registrar + Keylime query | 30 | 0.01 | 0.00 | 0.01 - 0.01 | 0.01 | 0.01 - 0.01 | 0.00 - 0.01 |
| KBS released request: total processing | 30 | 0.08 | 0.00 | 0.08 - 0.08 | 0.08 | 0.08 - 0.08 | 0.08 - 0.09 |
| enrolled -> key released | 30 | 2.27 | 0.87 | 1.94 - 2.60 | 2.66 | 2.54 - 2.79 | 0.39 - 3.05 |
| QEMU exec -> key released | 30 | 29.98 | 0.99 | 29.61 - 30.35 | 30.32 | 29.73 - 30.63 | 28.00 - 31.99 |
| key released -> LUKS ext4 mounted (console) | 30 | 0.03 | 0.03 | 0.02 - 0.04 | 0.04 | 0.04 - 0.05 | -0.09 - 0.05 |
| key released -> svsm-sysext done | 30 | -0.21 | 0.17 | -0.27 - -0.14 | -0.27 | -0.28 - -0.26 | -0.46 - 0.09 |
| QEMU exec -> svsm-sysext done (sysext usable) | 30 | 29.77 | 0.85 | 29.46 - 30.09 | 30.00 | 29.46 - 30.36 | 28.09 - 31.71 |
| check: 'done' by guest clock - by console (s) | 7 | -0.38 | 0.04 | -0.42 - -0.34 | -0.36 | -0.38 - -0.35 | -0.47 - -0.35 |
| printk clock - systemd monotonic clock (s) | 30 | 0.5190 | 0.0323 | 0.5069 - 0.5311 | 0.5060 | 0.5000 - 0.5295 | 0.4940 - 0.6358 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 204.83 | 0.30 | 204.72 - 204.94 | 204.75 | 204.63 - 204.92 | 204.33 - 205.58 |

## Comparison (means with sd; differences of the means with their 95% CI, Welch)

| Metric | normal VM mean (sd) | cVM (SEV-SNP) mean (sd) | cVM + SVSM mean (sd) | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 3.25 (0.08) | 7.88 (0.08) | 13.65 (0.17) | +4.63 [+4.59, +4.67] | +5.77 [+5.70, +5.84] | +10.40 [+10.33, +10.47] |
| QEMU exec -> kernel entry (est.) | 3.25 (0.08) | 7.88 (0.08) | 16.90 (0.18) | +4.63 [+4.59, +4.67] | +9.02 [+8.95, +9.10] | +13.65 [+13.58, +13.73] |
| kernel entry -> 'Run /init' (printk) | 1.13 (0.04) | 2.39 (0.07) | 2.97 (0.06) | +1.26 [+1.23, +1.29] | +0.58 [+0.54, +0.61] | +1.84 [+1.81, +1.87] |
| QEMU exec -> login prompt | 15.84 (0.09) | 22.02 (0.11) | 31.50 (0.57) | +6.18 [+6.13, +6.23] | +9.48 [+9.27, +9.70] | +15.66 [+15.45, +15.87] |
| guest: initrd start -> switch root (systemd) | 2.19 (0.02) | 2.22 (0.02) | 2.25 (0.04) | +0.03 [+0.02, +0.04] | +0.02 [+0.01, +0.04] | +0.06 [+0.04, +0.07] |
| printk clock - systemd monotonic clock (s) | 0.28 (0.01) | 0.36 (0.02) | 0.52 (0.03) | +0.08 [+0.07, +0.09] | +0.16 [+0.15, +0.18] | +0.24 [+0.23, +0.25] |
| debug-port output (KiB) | 0.00 (0.00) | 0.00 (0.00) | 0.00 (0.00) | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] |
| serial console output (KiB) | 192.82 (0.34) | 192.94 (0.35) | 204.83 (0.30) | +0.12 [-0.06, +0.30] | +11.89 [+11.72, +12.06] | +12.01 [+11.84, +12.17] |
