#!/bin/sh
# One-time root setup for this WSL distro. Run:  sudo sh tools/setup-root.sh
# 1. Load vhci_hcd at boot so usbipd attach works without a manual modprobe.
# 2. The old LSB loader path that ISE 14.7's lmutil expects.
# 3. Dummy eth1 with a FIXED MAC for the node-locked ISE Embedded Edition license.
#    ISE's FLEXnet code only checks eth0/eth1, and WSL's eth0 MAC isn't guaranteed stable.
#    The MAC is passed at creation time (addr_assign_type=set). If it's set afterwards,
#    udev's MACAddressPolicy=persistent replaces it.
set -e
MAC=02:00:00:12:34:56   # EDIT: pick your own locally administered MAC (first byte 02).
                        # The license host ID is this MAC without colons (here 020000123456).

# /etc/modules-load.d is skipped on WSL: systemd-modules-load has
# ConditionVirtualization=!container. Use a dedicated oneshot unit instead.
rm -f /etc/modules-load.d/usbip.conf
cat > /etc/systemd/system/usbip-vhci.service <<EOF
[Unit]
Description=Load vhci_hcd for usbipd-win attach

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/sbin/modprobe vhci_hcd

[Install]
WantedBy=multi-user.target
EOF
[ -e /lib64/ld-lsb-x86-64.so.3 ] || ln -s /lib64/ld-linux-x86-64.so.2 /lib64/ld-lsb-x86-64.so.3

cat > /etc/systemd/system/xilinx-hostid.service <<EOF
[Unit]
Description=Dummy eth1 with fixed MAC for Xilinx ISE license
After=network-pre.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStartPre=-/sbin/ip link del eth1
ExecStart=/sbin/ip link add eth1 address $MAC type dummy
ExecStart=/sbin/ip link set eth1 up
ExecStop=/sbin/ip link del eth1

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable xilinx-hostid.service usbip-vhci.service
systemctl restart xilinx-hostid.service usbip-vhci.service
lsmod | grep -q vhci_hcd && echo "vhci_hcd loaded"
sleep 1
ip -br link show eth1
echo "Expected MAC: $MAC   (license host ID $(echo $MAC | tr -d : | tr a-f A-F))"
