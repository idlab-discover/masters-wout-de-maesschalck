# E27 timing summary (debug)

Seconds unless stated. Time zero = QEMU exec. sd = sample standard deviation; 95% CI = confidence interval of the mean (Student t). Boot 01 of every label dropped (warm-up).

## nosvsm (n = 4)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 4 | 7.91 | 0.05 | 7.84 - 7.99 | 7.91 | 7.90 - 7.93 | 7.85 - 7.97 |
| QEMU exec -> kernel entry (est.) | 4 | 7.91 | 0.05 | 7.84 - 7.99 | 7.91 | 7.90 - 7.93 | 7.85 - 7.97 |
| kernel entry -> 'Run /init' (printk) | 4 | 2.41 | 0.01 | 2.39 - 2.43 | 2.41 | 2.41 - 2.42 | 2.40 - 2.43 |
| QEMU exec -> login prompt | 4 | 22.02 | 0.11 | 21.85 - 22.20 | 22.04 | 21.96 - 22.11 | 21.89 - 22.13 |
| guest: initrd start -> switch root (systemd) | 4 | 2.22 | 0.02 | 2.19 - 2.25 | 2.21 | 2.21 - 2.22 | 2.20 - 2.25 |
| printk clock - systemd monotonic clock (s) | 4 | 0.3518 | 0.0160 | 0.3264 - 0.3773 | 0.3519 | 0.3403 - 0.3635 | 0.3348 - 0.3687 |
| debug-port output (KiB) | 4 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 4 | 192.67 | 0.12 | 192.48 - 192.86 | 192.63 | 192.62 - 192.69 | 192.58 - 192.85 |

## plain (n = 4)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 4 | 3.30 | 0.06 | 3.20 - 3.40 | 3.30 | 3.25 - 3.35 | 3.23 - 3.36 |
| QEMU exec -> kernel entry (est.) | 4 | 3.30 | 0.06 | 3.20 - 3.40 | 3.30 | 3.25 - 3.35 | 3.23 - 3.36 |
| kernel entry -> 'Run /init' (printk) | 4 | 1.14 | 0.04 | 1.07 - 1.20 | 1.15 | 1.12 - 1.16 | 1.08 - 1.18 |
| QEMU exec -> login prompt | 4 | 15.89 | 0.09 | 15.75 - 16.04 | 15.89 | 15.81 - 15.97 | 15.81 - 15.97 |
| guest: initrd start -> switch root (systemd) | 4 | 2.19 | 0.01 | 2.18 - 2.20 | 2.19 | 2.19 - 2.20 | 2.18 - 2.20 |
| printk clock - systemd monotonic clock (s) | 4 | 0.2759 | 0.0179 | 0.2475 - 0.3044 | 0.2756 | 0.2611 - 0.2905 | 0.2593 - 0.2931 |
| debug-port output (KiB) | 4 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 4 | 192.79 | 0.35 | 192.24 - 193.34 | 192.73 | 192.60 - 192.91 | 192.44 - 193.25 |

## svsm (n = 4)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 4 | 3.19 | 0.03 | 3.14 - 3.24 | 3.19 | 3.17 - 3.20 | 3.15 - 3.22 |
| first SVSM line -> SVSM 'Launching Firmware' | 4 | 0.06 | 0.00 | 0.06 - 0.06 | 0.06 | 0.06 - 0.06 | 0.06 - 0.06 |
| firmware start -> kernel entry (est.) | 4 | 13.94 | 0.13 | 13.73 - 14.15 | 13.92 | 13.86 - 13.99 | 13.79 - 14.11 |
| QEMU exec -> kernel entry (est.) | 4 | 17.18 | 0.15 | 16.94 - 17.42 | 17.14 | 17.09 - 17.24 | 17.05 - 17.39 |
| kernel entry -> 'Run /init' (printk) | 4 | 2.95 | 0.03 | 2.91 - 2.99 | 2.95 | 2.94 - 2.96 | 2.91 - 2.98 |
| QEMU exec -> login prompt | 4 | 31.98 | 0.15 | 31.74 - 32.23 | 31.95 | 31.86 - 32.07 | 31.85 - 32.18 |
| guest: initrd start -> switch root (systemd) | 4 | 2.23 | 0.01 | 2.21 - 2.25 | 2.23 | 2.22 - 2.23 | 2.21 - 2.24 |
| kernel entry -> keylime-push-agent active | 4 | 7.58 | 0.03 | 7.54 - 7.63 | 7.59 | 7.57 - 7.60 | 7.55 - 7.61 |
| printk clock - systemd monotonic clock (s) | 4 | 0.5147 | 0.0094 | 0.4998 - 0.5297 | 0.5160 | 0.5122 - 0.5186 | 0.5021 - 0.5248 |
| debug-port output (KiB) | 4 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 4 | 204.45 | 0.14 | 204.22 - 204.68 | 204.46 | 204.38 - 204.53 | 204.27 - 204.61 |

## Comparison (means with sd; differences of the means with their 95% CI, Welch)

| Metric | normal VM mean (sd) | cVM (SEV-SNP) mean (sd) | cVM + SVSM mean (sd) | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 3.30 (0.06) | 7.91 (0.05) | 13.94 (0.13) | +4.62 [+4.51, +4.72] | +6.02 [+5.80, +6.25] | +10.64 [+10.44, +10.84] |
| QEMU exec -> kernel entry (est.) | 3.30 (0.06) | 7.91 (0.05) | 17.18 (0.15) | +4.62 [+4.51, +4.72] | +9.27 [+9.02, +9.52] | +13.88 [+13.66, +14.11] |
| kernel entry -> 'Run /init' (printk) | 1.14 (0.04) | 2.41 (0.01) | 2.95 (0.03) | +1.28 [+1.21, +1.34] | +0.53 [+0.49, +0.57] | +1.81 [+1.75, +1.87] |
| QEMU exec -> login prompt | 15.89 (0.09) | 22.02 (0.11) | 31.98 (0.15) | +6.13 [+5.95, +6.32] | +9.96 [+9.71, +10.20] | +16.09 [+15.84, +16.34] |
| guest: initrd start -> switch root (systemd) | 2.19 (0.01) | 2.22 (0.02) | 2.23 (0.01) | +0.03 [-0.01, +0.06] | +0.01 [-0.02, +0.04] | +0.03 [+0.01, +0.05] |
| printk clock - systemd monotonic clock (s) | 0.28 (0.02) | 0.35 (0.02) | 0.51 (0.01) | +0.08 [+0.05, +0.11] | +0.16 [+0.14, +0.19] | +0.24 [+0.21, +0.27] |
| debug-port output (KiB) | 0.00 (0.00) | 0.00 (0.00) | 0.00 (0.00) | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] |
| serial console output (KiB) | 192.79 (0.35) | 192.67 (0.12) | 204.45 (0.14) | -0.11 [-0.70, +0.47] | +11.78 [+11.54, +12.02] | +11.66 [+11.14, +12.18] |
