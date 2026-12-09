#!/bin/sh
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get install -y --no-install-recommends git qt6-base-dev qt6-declarative-dev qml6-module-qtquick qml6-module-qtquick-controls qml6-module-qtquick-window qml6-module-qtquick-layouts \
  libgstreamer1.0-dev libgstreamer-plugins-base1.0-dev libgstreamer-plugins-bad1.0-dev gstreamer1.0-libav \
  libssl-dev libavahi-client-dev libavahi-compat-libdnssd-dev libupnp-dev libplist-dev \
  libprotobuf-dev protobuf-compiler libgtest-dev libgmock-dev ninja-build cmake pkg-config g++
mkdir -p /opt/src && cd /opt/src
[ -d AirShow ] || git clone --recursive https://github.com/zitlem/AirShow.git
cd AirShow && git submodule update --init --recursive
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release
nice cmake --build build -j3
ls -la build/airshow && echo BUILD-OK
