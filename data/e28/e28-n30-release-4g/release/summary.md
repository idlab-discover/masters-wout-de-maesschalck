# E27 timing summary (release)

Seconds unless stated. Time zero = QEMU exec. sd = sample standard deviation; 95% CI = confidence interval of the mean (Student t). Boot 01 of every label dropped (warm-up).

## nosvsm (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 30 | 3.79 | 0.03 | 3.78 - 3.80 | 3.78 | 3.77 - 3.81 | 3.74 - 3.85 |
| QEMU exec -> kernel entry (est.) | 30 | 3.79 | 0.03 | 3.78 - 3.80 | 3.78 | 3.77 - 3.81 | 3.74 - 3.85 |
| kernel entry -> 'Run /init' (printk) | 30 | 2.40 | 0.06 | 2.37 - 2.42 | 2.41 | 2.36 - 2.43 | 2.26 - 2.52 |
| QEMU exec -> login prompt | 30 | 17.92 | 0.06 | 17.90 - 17.95 | 17.92 | 17.89 - 17.96 | 17.82 - 18.06 |
| guest: initrd start -> switch root (systemd) | 30 | 2.22 | 0.02 | 2.21 - 2.23 | 2.22 | 2.20 - 2.24 | 2.18 - 2.26 |
| printk clock - systemd monotonic clock (s) | 30 | 0.3545 | 0.0279 | 0.3441 - 0.3650 | 0.3421 | 0.3393 - 0.3582 | 0.3344 - 0.4382 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 79.08 | 0.37 | 78.94 - 79.22 | 78.97 | 78.81 - 79.25 | 78.69 - 80.15 |

## plain (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 30 | 0.83 | 0.01 | 0.83 - 0.84 | 0.83 | 0.83 - 0.84 | 0.82 - 0.85 |
| QEMU exec -> kernel entry (est.) | 30 | 0.83 | 0.01 | 0.83 - 0.84 | 0.83 | 0.83 - 0.84 | 0.82 - 0.85 |
| kernel entry -> 'Run /init' (printk) | 30 | 1.12 | 0.04 | 1.10 - 1.13 | 1.10 | 1.08 - 1.16 | 1.06 - 1.18 |
| QEMU exec -> login prompt | 30 | 13.45 | 0.04 | 13.44 - 13.47 | 13.45 | 13.43 - 13.47 | 13.39 - 13.53 |
| guest: initrd start -> switch root (systemd) | 30 | 2.20 | 0.02 | 2.20 - 2.21 | 2.20 | 2.19 - 2.21 | 2.17 - 2.26 |
| printk clock - systemd monotonic clock (s) | 30 | 0.2744 | 0.0126 | 0.2697 - 0.2792 | 0.2688 | 0.2655 - 0.2851 | 0.2619 - 0.3041 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 78.36 | 0.35 | 78.23 - 78.49 | 78.26 | 78.19 - 78.45 | 77.91 - 79.18 |

## svsm (n = 30)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 30 | 3.19 | 0.03 | 3.17 - 3.20 | 3.18 | 3.16 - 3.20 | 3.14 - 3.26 |
| first SVSM line -> SVSM 'Launching Firmware' | 30 | 0.06 | 0.00 | 0.06 - 0.06 | 0.06 | 0.06 - 0.06 | 0.05 - 0.06 |
| firmware start -> kernel entry (est.) | 30 | 4.50 | 0.03 | 4.49 - 4.51 | 4.51 | 4.49 - 4.52 | 4.45 - 4.55 |
| QEMU exec -> kernel entry (est.) | 30 | 7.75 | 0.04 | 7.73 - 7.76 | 7.74 | 7.72 - 7.77 | 7.67 - 7.87 |
| kernel entry -> 'Run /init' (printk) | 30 | 2.96 | 0.06 | 2.94 - 2.98 | 2.97 | 2.91 - 3.00 | 2.84 - 3.09 |
| QEMU exec -> login prompt | 30 | 22.49 | 0.39 | 22.34 - 22.64 | 22.58 | 22.55 - 22.66 | 20.88 - 22.81 |
| guest: initrd start -> switch root (systemd) | 30 | 2.24 | 0.02 | 2.23 - 2.24 | 2.23 | 2.22 - 2.26 | 2.20 - 2.28 |
| guest: switch root -> boot finished (systemd) | 30 | 7.75 | 0.66 | 7.50 - 7.99 | 7.86 | 7.70 - 8.05 | 5.46 - 8.65 |
| kernel entry -> keylime-push-agent active | 30 | 7.62 | 0.08 | 7.59 - 7.65 | 7.62 | 7.55 - 7.68 | 7.47 - 7.78 |
| QEMU exec -> agent registered (registrar) | 30 | 16.75 | 0.31 | 16.64 - 16.87 | 16.74 | 16.54 - 16.96 | 16.30 - 17.39 |
| registered -> gate started | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| gate: nonce served -> evidence received | 30 | 0.51 | 0.32 | 0.40 - 0.63 | 0.45 | 0.26 - 0.83 | 0.10 - 1.08 |
| gate: evidence -> svsm_ek_check.py verdict | 30 | 0.58 | 0.30 | 0.47 - 0.69 | 0.63 | 0.25 - 0.82 | 0.09 - 0.98 |
| gate: verdict -> tenant add done | 30 | 0.56 | 0.02 | 0.55 - 0.57 | 0.56 | 0.55 - 0.56 | 0.55 - 0.65 |
| QEMU exec -> enrolled | 30 | 18.45 | 0.31 | 18.33 - 18.56 | 18.42 | 18.21 - 18.63 | 17.97 - 19.07 |
| KBS requests until release (count) | 30 | 2.90 | 0.31 | 2.79 - 3.01 | 3.00 | 3.00 - 3.00 | 2.00 - 3.00 |
| KBS processing per request, median | 30 | 0.08 | 0.00 | 0.08 - 0.08 | 0.08 | 0.08 - 0.08 | 0.08 - 0.09 |
| KBS released request: SVSM check | 30 | 0.07 | 0.00 | 0.07 - 0.08 | 0.07 | 0.07 - 0.08 | 0.07 - 0.08 |
| KBS released request: registrar + Keylime query | 30 | 0.01 | 0.00 | 0.01 - 0.01 | 0.01 | 0.01 - 0.01 | 0.01 - 0.01 |
| KBS released request: total processing | 30 | 0.08 | 0.00 | 0.08 - 0.08 | 0.08 | 0.08 - 0.08 | 0.08 - 0.08 |
| enrolled -> key released | 30 | 2.55 | 0.64 | 2.31 - 2.79 | 2.79 | 2.67 - 2.86 | 0.58 - 2.96 |
| QEMU exec -> key released | 30 | 21.00 | 0.66 | 20.75 - 21.25 | 21.11 | 20.97 - 21.30 | 18.76 - 21.90 |
| key released -> LUKS ext4 mounted (console) | 30 | 0.01 | 0.05 | -0.01 - 0.03 | 0.04 | -0.03 - 0.04 | -0.10 - 0.05 |
| key released -> svsm-sysext done | 30 | -0.27 | 0.13 | -0.32 - -0.22 | -0.28 | -0.36 - -0.27 | -0.41 - 0.09 |
| QEMU exec -> svsm-sysext done (sysext usable) | 30 | 20.73 | 0.56 | 20.52 - 20.94 | 20.76 | 20.67 - 21.00 | 18.85 - 21.64 |
| check: 'done' by guest clock - by console (s) | 3 | -0.43 | 0.06 | -0.58 - -0.29 | -0.47 | -0.47 - -0.41 | -0.47 - -0.36 |
| printk clock - systemd monotonic clock (s) | 30 | 0.5565 | 0.0528 | 0.5368 - 0.5762 | 0.5414 | 0.5179 - 0.5499 | 0.5082 - 0.6794 |
| debug-port output (KiB) | 30 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 30 | 85.93 | 0.26 | 85.84 - 86.03 | 85.85 | 85.79 - 85.97 | 85.55 - 86.67 |

## Comparison (means with sd; differences of the means with their 95% CI, Welch)

| Metric | normal VM mean (sd) | cVM (SEV-SNP) mean (sd) | cVM + SVSM mean (sd) | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 0.83 (0.01) | 3.79 (0.03) | 4.50 (0.03) | +2.95 [+2.94, +2.97] | +0.71 [+0.70, +0.73] | +3.67 [+3.66, +3.68] |
| QEMU exec -> kernel entry (est.) | 0.83 (0.01) | 3.79 (0.03) | 7.75 (0.04) | +2.95 [+2.94, +2.97] | +3.96 [+3.94, +3.98] | +6.91 [+6.90, +6.93] |
| kernel entry -> 'Run /init' (printk) | 1.12 (0.04) | 2.40 (0.06) | 2.96 (0.06) | +1.28 [+1.25, +1.31] | +0.56 [+0.53, +0.59] | +1.84 [+1.81, +1.87] |
| QEMU exec -> login prompt | 13.45 (0.04) | 17.92 (0.06) | 22.49 (0.39) | +4.47 [+4.45, +4.50] | +4.57 [+4.42, +4.71] | +9.04 [+8.89, +9.18] |
| guest: initrd start -> switch root (systemd) | 2.20 (0.02) | 2.22 (0.02) | 2.24 (0.02) | +0.02 [+0.01, +0.03] | +0.02 [+0.00, +0.03] | +0.03 [+0.02, +0.04] |
| printk clock - systemd monotonic clock (s) | 0.27 (0.01) | 0.35 (0.03) | 0.56 (0.05) | +0.08 [+0.07, +0.09] | +0.20 [+0.18, +0.22] | +0.28 [+0.26, +0.30] |
| debug-port output (KiB) | 0.00 (0.00) | 0.00 (0.00) | 0.00 (0.00) | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] |
| serial console output (KiB) | 78.36 (0.35) | 79.08 (0.37) | 85.93 (0.26) | +0.72 [+0.53, +0.90] | +6.85 [+6.69, +7.02] | +7.57 [+7.41, +7.73] |
