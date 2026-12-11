# Resource limits of the LXC config for cgroup v1 and cgroup2 hosts
# (issue #6193): lxc 4.x ignores lxc.cgroup.* keys on a unified cgroup2
# hierarchy, lxc >= 7 refuses to start with them and lxc 3.0 aborts with
# lxc.cgroup2.* keys on cgroup v1. lxc.apparmor.profile only with AppArmor.

use strict;
use warnings;

use FindBin;
use Test::More tests => 16;
use Mojo::Template;

BEGIN { use_ok('QVD::HKD::VMHandler::LXC') };

my $v1 = "lxc.cgroup.memory.limit_in_bytes=1024M\n" .
         "lxc.cgroup.memory.memsw.limit_in_bytes=1024M\n";

is(QVD::HKD::VMHandler::LXC::_memory_limits(1024, 0, 1), $v1,
   'cgroup v1: only the v1 memory keys, as before');
is(QVD::HKD::VMHandler::LXC::_memory_limits(1024, 1, 1),
   "lxc.cgroup2.memory.max=1024M\nlxc.cgroup2.memory.swap.max=0\n",
   'cgroup2: memory.max and no swap (memsw == memory), no v1 keys');
is(QVD::HKD::VMHandler::LXC::_memory_limits(1024, 1, 0),
   "lxc.cgroup2.memory.max=1024M\n",
   'cgroup2 without swap accounting: no memory.swap.max');

my $apparmor_line;

sub render {
    my ($cgroup2, $apparmor) = @_;
    my $out = Mojo::Template->new(vars => 1)->render_file(
        "$FindBin::Bin/../etc/qvd/templates/lxc.mt",
        { lxc_version => '4.0.12', lxc_hook_autodev => '/hook', lxc_utsname => 'vm',
          lxc_network_type => 'veth', lxc_network_type_options => 'lxc.net.0.veth.pair=qvd0',
          lxc_network_link => 'br0', lxc_console => 'none', lxc_rootfs => '/rootfs',
          lxc_mount_entry => '/home', lxc_cgroup_cpuset_cpus => '0,1',
          memory_limits => QVD::HKD::VMHandler::LXC::_memory_limits(1024, $cgroup2, 1),
          cgroup2 => $cgroup2, apparmor => $apparmor, extra => { lines => "\n" } });
    die $out if ref $out;
    my %keys;
    $apparmor_line = ($out =~ /^lxc\.apparmor\.profile\b/m) ? 1 : 0;
    for (split /\n/, $out) {
        push @{$keys{$1}}, $2 if /^(lxc\.cgroup2?\.[\w.]+)\s*=\s*(.*?)\s*$/;
    }
    \%keys;
}

my $k1 = render(0, 1);
ok(!(grep /^lxc\.cgroup2\./, keys %$k1), 'cgroup v1: no lxc.cgroup2.* keys');
is_deeply($k1->{'lxc.cgroup.cpu.shares'}, ['1024'], 'cgroup v1: cpu.shares');
is_deeply($k1->{'lxc.cgroup.cpuset.cpus'}, ['0,1'], 'cgroup v1: cpuset.cpus');
is_deeply($k1->{'lxc.cgroup.memory.limit_in_bytes'}, ['1024M'], 'cgroup v1: memory limit');

ok($apparmor_line, 'AppArmor host: lxc.apparmor.profile');

my $k2 = render(1, 0);
ok(!(grep /^lxc\.cgroup\./, keys %$k2), 'cgroup2: no lxc.cgroup.* (v1) keys (lxc >= 7 rejects them)');
ok(!$apparmor_line, 'no AppArmor (Rocky/RHEL): no lxc.apparmor.profile');
is_deeply($k2->{'lxc.cgroup2.memory.max'}, ['1024M'], 'cgroup2: memory.max');
is_deeply($k2->{'lxc.cgroup2.memory.swap.max'}, ['0'], 'cgroup2: memory.swap.max');
is_deeply($k2->{'lxc.cgroup2.cpu.weight'}, ['100'], 'cgroup2: cpu.weight');
is_deeply($k2->{'lxc.cgroup2.cpuset.cpus'}, ['0,1'], 'cgroup2: cpuset.cpus');
is(scalar @{$k2->{'lxc.cgroup2.devices.allow'} // []},
   scalar @{$k1->{'lxc.cgroup.devices.allow'} // []},
   'cgroup2: same device rules as cgroup v1');
