# GnomeHantek6022

A native GNOME GTK4 / Libadwaita oscilloscope application for Hantek 6022BE / 6022BL USB digital storage oscilloscopes, written in Vala and C (libusb-1.0).

![GnomeHantek6022 Main Window](screenshots/main-window.png)

### Print-Ready PNG Export (`F12`)

![GnomeHantek6022 Print-Ready Export](screenshots/export-sample.png)

## Features

- Dual-Channel Live Capture (CH1 and CH2) with independent V/div scales (20 mV/div to 5 V/div) and vertical offsets.
- Horizontal Timebase (10 us/div to 10 ms/div) and hardware sample rates (100 kS/s to 24 MS/s).
- Rising/falling edge trigger with adjustable voltage threshold and TRIG'D / AUTO status.
- Smoothed real-time Vpp, Max, Min, and frequency readouts.
- Multi-gain Zero Baseline Calibration persisted in ~/.config/gnome-hantek6022/settings.ini.
- Print-ready 1280x720 PNG export on a high-contrast white background (F12 or Ctrl+S).
- Built-in Demo Simulator and automatic FX2LP RAM firmware upload.

## Keyboard Shortcuts

- Space: Run / Stop acquisition
- F12 or Ctrl+S: Instant PNG export
- F11: Toggle built-in User Manual and Hardware Guide

## Building from Source (Debian / Ubuntu)

Install dependencies:
sudo apt install build-essential meson ninja-build valac libgtk-4-dev libadwaita-1-dev libusb-1.0-0-dev

Compile and run:
meson setup builddir
meson compile -C builddir
./builddir/gnome-hantek6022

## Building a .deb Package

sudo apt install debhelper
./build-deb.sh
sudo apt install ./dist/gnome-hantek6022_0.1.0-1_*.deb

## License

Licensed under GPL-3.0-or-later. Bundled FX2LP firmware (dso6022be-firmware.hex) originates from the open-source Hantek6022API / OpenHantek6022 projects (GPL-3.0-or-later).
