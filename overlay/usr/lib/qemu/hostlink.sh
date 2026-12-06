#!/bin/sh
# QEMU: keep the host link usable. The kernel gives eth0 192.168.0.7 (run.sh's
# ip= argument), but the car's network setup later removes it, and the guest
# firewall drops everything it doesn't know. QEMU's port forwards (run.sh)
# need both, so this puts them back whenever they go missing.
#   tcp 22    ssh (if a server runs)
#   tcp 8000  the HMI's JDWP agent (hmi-prework.sh)
# With qemu.jdwp=0 the agent listens on loopback only, as carapp-sdk's
# native-boot.sh puts it on a car, where ssh -L reaches it; here the port is
# forwarded to loopback instead.
ADDR=192.168.0.7/24
PORTS="22 8000"
if grep -q 'qemu.jdwp=0' /proc/cmdline; then
  sysctl -q -w net.ipv4.conf.eth0.route_localnet=1
  iptables -t nat -C PREROUTING -i eth0 -p tcp --dport 8000 -j DNAT --to-destination 127.0.0.1:8000 2>/dev/null ||
    iptables -t nat -I PREROUTING -i eth0 -p tcp --dport 8000 -j DNAT --to-destination 127.0.0.1:8000
fi
while :; do
  ip -4 addr show eth0 | grep -q "inet ${ADDR%/*}/" || ip addr add "$ADDR" dev eth0 2>/dev/null
  for P in $PORTS; do
    iptables -C INPUT -i eth0 -p tcp --dport "$P" -j ACCEPT 2>/dev/null ||
      iptables -I INPUT -i eth0 -p tcp --dport "$P" -j ACCEPT
    iptables -C OUTPUT -o eth0 -p tcp --sport "$P" -j ACCEPT 2>/dev/null ||
      iptables -I OUTPUT -o eth0 -p tcp --sport "$P" -j ACCEPT
  done
  sleep 5
done
