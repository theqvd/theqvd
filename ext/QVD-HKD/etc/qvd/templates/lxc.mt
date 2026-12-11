lxc.autodev=1
lxc.hook.autodev=<%= $lxc_hook_autodev %>
lxc.init.cmd = /sbin/init systemd.unified_cgroup_hierarchy
lxc.uts.name=<%= $lxc_utsname %>
lxc.net.0.type=<%= $lxc_network_type %>
<%= $lxc_network_type_options %>
lxc.net.0.name=eth0
lxc.net.0.flags=up
lxc.net.0.link=<%= $lxc_network_link %>
lxc.console.path=<%= $lxc_console %>
lxc.tty.max=3
lxc.pty.max=1024
lxc.rootfs.path=<%= $lxc_rootfs %>
lxc.mount.entry=<%= $lxc_mount_entry %>
% if ($cgroup2) {
# On unified cgroup2 hosts lxc 4.x ignores the lxc.cgroup.* (v1) keys
# (issue #6193) and lxc >= 7 (qvd-lxc 7.0) rejects the whole config file
# with "Unsupported config key", so the VM never starts. These are their
# cgroup2 equivalents. cpu.weight 100 is
# cpu.shares 1024 with the systemd mapping (weight = shares * 100 / 1024,
# both the kernel default); every container gets the same value, so only
# their relative weight matters.
lxc.cgroup2.cpu.weight=100
lxc.cgroup2.cpuset.cpus=<%= $lxc_cgroup_cpuset_cpus %>
% } else {
lxc.cgroup.cpu.shares=1024
lxc.cgroup.cpuset.cpus=<%= $lxc_cgroup_cpuset_cpus %>
% }
<%= $memory_limits %>
#lxc.cap.drop=sys_module audit_control audit_write linux_immutable mknod net_admin net_raw sys_admin sys_boot sys_resource sys_time

% if ( defined $extra->{vhci} ){
# NOTE: /sys is bind-mounted read-write because the device nodes for the
# redirected USB/hidraw devices are created by systemd-udevd running inside
# the container, and udevd fails to start with a read-only /sys.
lxc.mount.entry=/sys sys none defaults,bind
lxc.mount.entry=<%= $extra->{vhci}->{directory} %> sys/devices/platform none defaults,bind
lxc.mount.entry=/sys/devices/platform/<%= $extra->{vhci}->{hub} %> sys/devices/platform/<%= $extra->{vhci}->{hub} %> none defaults,bind
% }

% if ($apparmor) {
# Only where the host kernel runs AppArmor (Ubuntu). The lxc of Rocky/RHEL
# is built without AppArmor and rejects the whole config if this is set.
lxc.apparmor.profile = lxc-container-qvd
% }

% unless ($cgroup2) {
# Device policy for cgroup v1 hosts (Rocky 8). Not written on cgroup2
# hosts: lxc >= 7 rejects lxc.cgroup.* keys (see the cgroup2 block below).
# Deny access to all devices, except...
lxc.cgroup.devices.deny = a

# Allow any mknod (but not using the node)
lxc.cgroup.devices.allow = c *:* m
lxc.cgroup.devices.allow = b *:* m
# /dev/null and zero
lxc.cgroup.devices.allow = c 1:3 rwm
lxc.cgroup.devices.allow = c 1:5 rwm
# consoles /dev/tty, /dev/console
lxc.cgroup.devices.allow = c 5:1 rwm
lxc.cgroup.devices.allow = c 5:0 rwm
# /dev/{,u}random
lxc.cgroup.devices.allow = c 1:9 rwm
lxc.cgroup.devices.allow = c 1:8 rwm
lxc.cgroup.devices.allow = c 136:* rwm
lxc.cgroup.devices.allow = c 5:2 rwm
# rtc
lxc.cgroup.devices.allow = c 254:0 rwm
#fuse
lxc.cgroup.devices.allow = c 10:229 rwm
#tun
lxc.cgroup.devices.allow = c 10:200 rwm
#full
lxc.cgroup.devices.allow = c 1:7 rwm
#hpet
lxc.cgroup.devices.allow = c 10:228 rwm
#kvm
lxc.cgroup.devices.allow = c 10:232 rwm

### USB sharing
# /dev/video*
lxc.cgroup.devices.allow = c 81:* rwm
# NOTE: no static wildcard for /dev/bus/usb/* (c 189:*) nor for hidraw
# (c 243:*/244:*) here, on purpose. Those grant rwm over the WHOLE minor
# range, which let any container mknod and read/inject the hidraw
# (FIDO/OTP) device of another user/VM on the same host: char devices are
# not namespaced by mount namespace, so the per-hub bind-mount isolation
# does not cover them. The hidraw major is also not fixed by the kernel
# (alloc_chrdev_region), so hardcoding 243/244 breaks where it differs
# (seen as 240 on some builds). Instead
# QVD::HKD::VMHandler::LXC::DeviceMonitor writes a precise
# "<type> MAJOR:MINOR rwm" rule for the device actually attached to THIS
# VM (major resolved at runtime) and revokes it on detach.
% }

% if ($cgroup2) {
# Same device policy for unified cgroup2 hosts. On such hosts LXC
# implements device filtering with an eBPF program built exclusively from
# lxc.cgroup2.devices.* keys; the legacy lxc.cgroup.devices.* block above
# was silently ignored by lxc 4.x (and makes lxc >= 7 refuse to start),
# which used to leave the container with NO device filtering at all. On
# cgroup v1 hosts (Rocky 8) the block above is the one that applies and
# these keys are left out: the lxc 3.0 of EPEL 8 aborts the start with
# lxc.cgroup2.* keys on a v1 hierarchy.
lxc.cgroup2.devices.deny = a
lxc.cgroup2.devices.allow = c *:* m
lxc.cgroup2.devices.allow = b *:* m
lxc.cgroup2.devices.allow = c 1:3 rwm
lxc.cgroup2.devices.allow = c 1:5 rwm
lxc.cgroup2.devices.allow = c 5:1 rwm
lxc.cgroup2.devices.allow = c 5:0 rwm
lxc.cgroup2.devices.allow = c 1:9 rwm
lxc.cgroup2.devices.allow = c 1:8 rwm
lxc.cgroup2.devices.allow = c 136:* rwm
lxc.cgroup2.devices.allow = c 5:2 rwm
lxc.cgroup2.devices.allow = c 254:0 rwm
lxc.cgroup2.devices.allow = c 10:229 rwm
lxc.cgroup2.devices.allow = c 10:200 rwm
lxc.cgroup2.devices.allow = c 1:7 rwm
lxc.cgroup2.devices.allow = c 10:228 rwm
lxc.cgroup2.devices.allow = c 10:232 rwm
lxc.cgroup2.devices.allow = c 81:* rwm
# No static c 189:* / c 243:* / c 244:* here either (see the USB sharing
# note above): per-device rules are added at runtime by DeviceMonitor.
% }

% if ( defined $extra->{lines} ){
<%= $extra->{lines} %>
% }
