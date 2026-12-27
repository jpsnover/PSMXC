#!/bin/bash
# Prepares a dedicated WSL distro for tests. Run as root by Test-Linux.ps1 (idempotent).
set -e
[ -f /var/lib/psmcx-ready-1 ] && exit 0
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq bubblewrap slirp4netns iptables iproute2 util-linux curl unzip libicu-dev file >/dev/null
id tester >/dev/null 2>&1 || useradd -m -s /bin/bash tester
v=7.7.1; a=$([ "$(uname -m)" = aarch64 ] && echo arm64 || echo x64); d=/home/tester/tools/pwsh-$v
if [ ! -x $d/pwsh ]; then
  f=powershell-$v-linux-$a.tar.gz; t=$(mktemp -d)
  want=$(curl -fsSL https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v$v | tr ',' '\n' | grep -A40 "\"name\": *\"$f\"" | grep -m1 -o 'sha256:[0-9a-f]*' | cut -d: -f2)
  curl -fsSL -o $t/$f https://github.com/PowerShell/PowerShell/releases/download/v$v/$f
  [ -n "$want" ] && echo "$want  $t/$f" | sha256sum -c - >/dev/null
  mkdir -p $d && tar xzf $t/$f -C $d && chmod +x $d/pwsh && rm -r $t
fi
chown -R tester:tester /home/tester/tools
touch /var/lib/psmcx-ready-1
