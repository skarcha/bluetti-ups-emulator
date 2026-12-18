#!/bin/sh
# Install bluetti-ups-emulator on OpenWrt (apk on 25.x and later, opkg on older releases).
#
#   sh openwrt/install.sh                              install / update
#   sh openwrt/install.sh --dnat <zone> <device-ip>    ... and redirect that device's MQTT to the router
#   sh openwrt/install.sh --uninstall                  remove service, code and firewall rules (keeps config)
#
# Run it on the router from a copy of this repository.
set -e

REPO="$(cd "$(dirname "$0")/.." && pwd)"
LIB=/usr/lib/bluetti-ups
ETC=/etc/bluetti-ups
INIT=/etc/init.d/bluetti-ups

die() { echo "error: $*" >&2; exit 1; }

pkg_install() {
	if command -v apk >/dev/null 2>&1; then
		apk update && apk add "$@"
	elif command -v opkg >/dev/null 2>&1; then
		opkg update && opkg install "$@"
	else
		die "neither apk nor opkg found"
	fi
}

keep() { grep -qxF "$1" /etc/sysupgrade.conf 2>/dev/null || echo "$1" >> /etc/sysupgrade.conf; }

dnat_rule() {  # $1 = zone, $2 = device ip
	sec="bluetti_$(echo "$2" | tr . _)"
	uci -q delete "firewall.$sec" || true
	uci set "firewall.$sec=redirect"
	uci set "firewall.$sec.name=BLUETTI $2 MQTT -> bluetti-ups"
	uci set "firewall.$sec.src=$1"
	uci set "firewall.$sec.src_ip=$2"
	uci set "firewall.$sec.src_dport=18760"
	uci set "firewall.$sec.dest_port=18760"
	uci set "firewall.$sec.proto=tcp"
	uci set "firewall.$sec.target=DNAT"
	uci commit firewall
	/etc/init.d/firewall reload
	echo "DNAT: $2 (zone $1) tcp/18760 -> this router"
}

if [ "$1" = "--uninstall" ]; then
	[ -x "$INIT" ] && { "$INIT" stop || true; "$INIT" disable || true; }
	rm -f "$INIT"
	rm -rf "$LIB"
	for sec in $(uci -q show firewall | sed -n 's/^firewall\.\(bluetti_[^.=]*\)=redirect$/\1/p'); do
		uci delete "firewall.$sec"
	done
	uci commit firewall && /etc/init.d/firewall reload
	echo "Removed. Config left in $ETC"
	exit 0
fi

[ -d "$REPO/bluetti_ups" ] || die "run this from a copy of the repository ($REPO/bluetti_ups not found)"
if [ "$1" = "--dnat" ]; then
	if [ -z "$2" ] || [ -z "$3" ]; then die "usage: $0 --dnat <firewall-zone> <device-ip>"; fi
	found=
	for z in $(uci -q show firewall | sed -n 's/^firewall\.\([^.=]*\)=zone$/\1/p'); do
		[ "$(uci -q get "firewall.$z.name")" = "$2" ] && found=1
	done
	[ -n "$found" ] || die "firewall zone '$2' not found"
fi

pkg_install python3 python3-yaml

mkdir -p "$LIB" "$ETC"
rm -rf "$LIB/bluetti_ups"
cp -r "$REPO/bluetti_ups" "$LIB/"
rm -rf "$LIB/bluetti_ups/__pycache__"

if [ ! -f "$ETC/config.yaml" ]; then
	# state goes to RAM (written every 15 s), no capture file on flash
	sed -e 's|^state_file:.*|state_file: /tmp/bluetti-ups/state.json|' \
	    -e '/^capture_file:/d' \
	    "$REPO/config-example.yaml" > "$ETC/config.yaml"
	echo "Created $ETC/config.yaml - edit the devices section"
fi
chmod 600 "$ETC/config.yaml"

cp "$REPO/openwrt/bluetti-ups.init" "$INIT"
chmod 755 "$INIT"
keep "$ETC/"
keep "$LIB/"
keep "$INIT"

[ "$1" = "--dnat" ] && dnat_rule "$2" "$3"

"$INIT" enable
"$INIT" stop 2>/dev/null || true
"$INIT" start
echo "Done. Logs: logread -f -e bluetti   Status page: http://<router>:8080/"
