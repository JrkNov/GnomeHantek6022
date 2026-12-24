#!/bin/sh
set -e
mkdir -p dist
dpkg-buildpackage -us -uc -b
mv -f ../gnome-hantek6022*_*.* dist/ 2>/dev/null || true
echo "Package built successfully in ./dist/:"
ls -lh dist/*.deb
