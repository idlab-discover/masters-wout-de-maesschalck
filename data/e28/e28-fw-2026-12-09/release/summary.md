# E27 timing summary (release)

Seconds unless stated. Time zero = QEMU exec. sd = sample standard deviation; 95% CI = confidence interval of the mean (Student t). Boot 01 of every label dropped (warm-up).

## nosvsm (n = 4)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 4 | 3.79 | 0.06 | 3.70 - 3.88 | 3.77 | 3.76 - 3.80 | 3.74 - 3.87 |
| QEMU exec -> kernel entry (est.) | 4 | 3.79 | 0.06 | 3.70 - 3.88 | 3.77 | 3.76 - 3.80 | 3.74 - 3.87 |
| kernel entry -> 'Run /init' (printk) | 4 | 2.38 | 0.10 | 2.22 - 2.54 | 2.37 | 2.31 - 2.44 | 2.28 - 2.50 |
| QEMU exec -> login prompt | 4 | 17.91 | 0.09 | 17.77 - 18.05 | 17.87 | 17.86 - 17.91 | 17.86 - 18.04 |
| guest: initrd start -> switch root (systemd) | 4 | 2.20 | 0.02 | 2.17 - 2.23 | 2.20 | 2.19 - 2.21 | 2.18 - 2.22 |
| printk clock - systemd monotonic clock (s) | 4 | 0.3586 | 0.0201 | 0.3266 - 0.3907 | 0.3607 | 0.3461 - 0.3732 | 0.3345 - 0.3786 |
| debug-port output (KiB) | 4 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 4 | 78.94 | 0.09 | 78.79 - 79.09 | 78.97 | 78.91 - 78.99 | 78.81 - 79.02 |

## plain (n = 4)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 4 | 0.84 | 0.00 | 0.83 - 0.85 | 0.84 | 0.84 - 0.84 | 0.83 - 0.84 |
| QEMU exec -> kernel entry (est.) | 4 | 0.84 | 0.00 | 0.83 - 0.85 | 0.84 | 0.84 - 0.84 | 0.83 - 0.84 |
| kernel entry -> 'Run /init' (printk) | 4 | 1.10 | 0.05 | 1.03 - 1.18 | 1.08 | 1.08 - 1.11 | 1.07 - 1.17 |
| QEMU exec -> login prompt | 4 | 13.46 | 0.02 | 13.43 - 13.48 | 13.46 | 13.45 - 13.47 | 13.44 - 13.48 |
| guest: initrd start -> switch root (systemd) | 4 | 2.20 | 0.00 | 2.19 - 2.20 | 2.20 | 2.19 - 2.20 | 2.19 - 2.20 |
| printk clock - systemd monotonic clock (s) | 4 | 0.2735 | 0.0100 | 0.2576 - 0.2894 | 0.2707 | 0.2689 - 0.2753 | 0.2647 - 0.2879 |
| debug-port output (KiB) | 4 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 4 | 78.35 | 0.42 | 77.68 - 79.01 | 78.21 | 78.14 - 78.41 | 78.01 - 78.96 |

## svsm (n = 4)

| Metric | n | mean | sd | 95% CI of mean | median | q1-q3 | min-max |
| --- | --- | --- | --- | --- | --- | --- | --- |
| QEMU exec -> first SVSM line | 4 | 3.22 | 0.02 | 3.18 - 3.26 | 3.22 | 3.21 - 3.23 | 3.19 - 3.25 |
| first SVSM line -> SVSM 'Launching Firmware' | 4 | 0.06 | 0.00 | 0.05 - 0.06 | 0.06 | 0.06 - 0.06 | 0.05 - 0.06 |
| firmware start -> kernel entry (est.) | 4 | 4.50 | 0.03 | 4.45 - 4.54 | 4.51 | 4.49 - 4.52 | 4.46 - 4.52 |
| QEMU exec -> kernel entry (est.) | 4 | 7.78 | 0.03 | 7.73 - 7.82 | 7.77 | 7.76 - 7.79 | 7.75 - 7.80 |
| kernel entry -> 'Run /init' (printk) | 4 | 2.98 | 0.03 | 2.93 - 3.03 | 2.99 | 2.97 - 3.00 | 2.94 - 3.01 |
| QEMU exec -> login prompt | 4 | 22.63 | 0.07 | 22.52 - 22.73 | 22.61 | 22.60 - 22.64 | 22.57 - 22.72 |
| guest: initrd start -> switch root (systemd) | 4 | 2.22 | 0.03 | 2.17 - 2.26 | 2.22 | 2.20 - 2.23 | 2.19 - 2.25 |
| kernel entry -> keylime-push-agent active | 4 | 7.62 | 0.02 | 7.58 - 7.66 | 7.61 | 7.60 - 7.63 | 7.59 - 7.65 |
| printk clock - systemd monotonic clock (s) | 4 | 0.5618 | 0.0558 | 0.4730 - 0.6506 | 0.5460 | 0.5344 - 0.5735 | 0.5131 - 0.6420 |
| debug-port output (KiB) | 4 | 0.00 | 0.00 | 0.00 - 0.00 | 0.00 | 0.00 - 0.00 | 0.00 - 0.00 |
| serial console output (KiB) | 4 | 85.75 | 0.09 | 85.61 - 85.89 | 85.76 | 85.69 - 85.83 | 85.65 - 85.83 |

## Comparison (means with sd; differences of the means with their 95% CI, Welch)

| Metric | normal VM mean (sd) | cVM (SEV-SNP) mean (sd) | cVM + SVSM mean (sd) | cVM (SEV-SNP) - normal VM | cVM + SVSM - cVM (SEV-SNP) | cVM + SVSM - normal VM |
| --- | --- | --- | --- | --- | --- | --- |
| firmware start -> kernel entry (est.) | 0.84 (0.00) | 3.79 (0.06) | 4.50 (0.03) | +2.95 [+2.86, +3.04] | +0.71 [+0.62, +0.80] | +3.66 [+3.62, +3.71] |
| QEMU exec -> kernel entry (est.) | 0.84 (0.00) | 3.79 (0.06) | 7.78 (0.03) | +2.95 [+2.86, +3.04] | +3.99 [+3.90, +4.07] | +6.94 [+6.90, +6.98] |
| kernel entry -> 'Run /init' (printk) | 1.10 (0.05) | 2.38 (0.10) | 2.98 (0.03) | +1.28 [+1.13, +1.43] | +0.60 [+0.43, +0.77] | +1.88 [+1.81, +1.95] |
| QEMU exec -> login prompt | 13.46 (0.02) | 17.91 (0.09) | 22.63 (0.07) | +4.45 [+4.31, +4.59] | +4.72 [+4.58, +4.86] | +9.17 [+9.06, +9.28] |
| guest: initrd start -> switch root (systemd) | 2.20 (0.00) | 2.20 (0.02) | 2.22 (0.03) | +0.00 [-0.03, +0.03] | +0.02 [-0.03, +0.06] | +0.02 [-0.02, +0.06] |
| printk clock - systemd monotonic clock (s) | 0.27 (0.01) | 0.36 (0.02) | 0.56 (0.06) | +0.09 [+0.05, +0.12] | +0.20 [+0.11, +0.30] | +0.29 [+0.20, +0.38] |
| debug-port output (KiB) | 0.00 (0.00) | 0.00 (0.00) | 0.00 (0.00) | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] | +0.00 [+0.00, +0.00] |
| serial console output (KiB) | 78.35 (0.42) | 78.94 (0.09) | 85.75 (0.09) | +0.59 [-0.09, +1.28] | +6.81 [+6.65, +6.98] | +7.41 [+6.72, +8.09] |
