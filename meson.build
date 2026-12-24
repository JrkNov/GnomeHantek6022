project('gnome-hantek6022', ['c', 'vala'],
  version: '0.1.0',
  license: 'GPL-3.0-or-later',
  default_options: [
    'warning_level=2',
    'c_std=c11',
  ]
)

gtk_dep = dependency('gtk4', version: '>= 4.10')
adw_dep = dependency('libadwaita-1', version: '>= 1.4')
usb_dep = dependency('libusb-1.0', version: '>= 1.0.22')
threads_dep = dependency('threads')
m_dep = meson.get_compiler('c').find_library('m', required: false)

install_data('firmware/dso6022be-firmware.hex',
  install_dir: get_option('datadir') / 'gnome-hantek6022'
)

install_data('data/org.gnome.Hantek6022.svg',
  install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'scalable' / 'apps'
)

install_data('data/org.gnome.Hantek6022.desktop',
  install_dir: get_option('datadir') / 'applications'
)

install_data('data/60-gnome-hantek6022.rules',
  install_dir: '/lib/udev/rules.d'
)

fw_sys_path = get_option('prefix') / get_option('datadir') / 'gnome-hantek6022' / 'dso6022be-firmware.hex'
fw_dev_path = meson.current_source_dir() / 'firmware' / 'dso6022be-firmware.hex'

engine_inc = include_directories('src/engine')

engine_lib = static_library('hantek_engine',
  'src/engine/hantek_engine.c',
  c_args: [
    '-DHANTEK_FW_SYS_PATH="' + fw_sys_path + '"',
    '-DHANTEK_FW_DEV_PATH="' + fw_dev_path + '"'
  ],
  dependencies: [usb_dep, threads_dep, m_dep],
  include_directories: engine_inc
)

vapi_file = files('src/engine/hantek_engine.vapi')

executable('gnome-hantek6022',
  [
    'src/main.vala',
    'src/window.vala',
    'src/scope_canvas.vala',
    'src/help_dialog.vala',
    vapi_file
  ],
  link_with: engine_lib,
  include_directories: engine_inc,
  dependencies: [gtk_dep, adw_dep, usb_dep, threads_dep, m_dep],
  install: true
)
