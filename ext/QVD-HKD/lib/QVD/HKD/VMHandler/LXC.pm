package QVD::HKD::VMHandler::LXC;

BEGIN { *debug = \$QVD::HKD::VMHandler::debug }
our $debug;

use strict;
use warnings;
use 5.010;

use POSIX;
use AnyEvent;
use AnyEvent::Util;
use QVD::Log;
use File::Temp qw(tempfile);
use Linux::Proc::Mountinfo;
use File::Spec;
use Fcntl ();
use Fcntl::Packer ();
use IO::Interface::Simple;
use Method::WeakCallback qw(weak_method_callback);
use QVD::HKD::Helpers qw(mkpath);
use QVD::HKD::VMHandler::LXC::FS;
use QVD::HKD::VMHandler::LXC::DeviceMonitor;

use Mojo::Template;

use parent qw(QVD::HKD::VMHandler);

use Class::StateMachine::Declarative
    __any__   => { ignore => [qw(_on_cmd_start on_expired _on_lxc_done)],
                   delay => [qw(on_hkd_kill
                                _on_cmd_stop)],
                   on => { on_hkd_stop => 'on_hkd_kill' },
                   transitions => { _on_dirty => 'dirty' } },

    new       => { transitions => { _on_cmd_start        => 'starting',
                                    _on_cmd_stop         => 'stopping/db',
                                    _on_cmd_catch_zombie => 'zombie' } },

    starting  => { advance => '_on_done',
                   on => { on_hkd_kill => '_on_error' },
                   substates => [ db              => { transitions => { _on_error   => 'stopping/db' },
                                                       substates => [ loading_row        => { enter => '_load_row' },
                                                                      searching_di       => { enter => '_search_di' },
                                                                      checking_hypervisor=> { enter => '_check_hypervisor' },
                                                                      calculating_attrs  => { enter => '_calculate_attrs' },
                                                                      saving_runtime_row => { enter => '_save_runtime_row' },
                                                                      updating_stats     => { enter => '_incr_run_attempts' } ] },

                                  clean_old       => { transitions => { _on_error => 'zombie/reap',
                                                                        on_hkd_kill => 'stopping/db' },
                                                       substates => [ killing_lxc            => { enter => '_kill_lxc' },
                                                                      unlinking_iface        => { enter => '_unlink_iface' },
                                                                      removing_fw_rules      => { enter => '_remove_fw_rules' },
                                                                      unmounting_filesystems => { enter => '_unmount_filesystems' } ] },

                                  os_fs           => { enter => '_start_os_fs',
                                                       transitions => { _on_error   => 'stopping/os_fs' } },

                                  heavy           => { enter => '_heavy_down',
                                                       transitions => { _on_error    => 'stopping/os_fs',
                                                                        _on_cmd_stop => 'stopping/os_fs' } },

                                  setup           => { transitions => { _on_error   => 'stopping/cleanup' },
                                                       substates => [ allocating_home_fs      => { enter => '_allocate_home_fs' },
                                                                      configuring_dhcpd       => { enter => '_add_to_dhcpd' },
                                                                      configuring_usbip       => { enter => '_request_vhci_hub' },
                                                                      running_prestart_hook   => { enter => '_run_prestart_hook' },
                                                                      creating_lxc            => { enter => '_create_lxc' },
                                                                      dynamic_lxc             => { enter => '_dynamic_lxc' },
                                                                      setting_fw_rules        => { enter => '_set_fw_rules' },
                                                                      launching               => { enter => '_start_lxc' } ] },

                                  waiting_for_vma => { enter => '_start_vma_monitor',
                                                       transitions => { _on_alive      => 'running',
                                                                        _on_dead       => 'stopping/stop',
                                                                        _on_cmd_stop   => 'stopping/stop',
                                                                        _on_lxc_done   => 'stopping/cleanup',
                                                                        on_hkd_kill    => 'stopping/stop',
                                                                        _on_goto_debug => 'debugging' } } ] },

    running   => { advance => '_on_done',
                   delay => [qw(_on_lxc_done)],
                   transitions => { _on_error => 'stopping/stop' },
                   substates => [ saving_state           => { enter => '_save_state' },
                                  updating_stats         => { enter => '_incr_run_ok' },
                                  running_poststart_hook => { enter => '_run_poststart_hook' },
                                  unheavy                => { enter => '_heavy_up' },
                                  monitoring             => { enter => '_start_vma_monitor',
                                                              ignore => [qw(_on_alive)],
                                                              transitions => { _on_dead       => 'stopping/stop',
                                                                               _on_cmd_stop   => 'stopping/shutdown',
                                                                               _on_lxc_done   => 'stopping/cleanup',
                                                                               on_hkd_kill    => 'stopping/stop',
                                                                               _on_goto_debug => 'debugging',
                                                                               on_expired     => 'expiring' } },
                                  '(expiring)'           => { enter => '_expire',
                                                              transitions => { _on_done => 'monitoring' } } ] },

    debugging => { advance => '_on_done',
                   delay => [qw(_on_lxc_done)],
                   transitions => { _on_error => 'stopping/stop' },
                   substates => [ saving_state => { enter => '_save_state' },
                                  unheavy      => { enter => '_heavy_up' },
                                  monitoring   => { enter => '_start_vma_monitor',
                                                    ignore => [qw(_on_dead
                                                                  _on_goto_debug)],
                                                    transitions => { _on_alive    => 'running',
                                                                     _on_cmd_stop => 'stopping/stop',
                                                                     _on_lxc_done => 'stopping/cleanup',
                                                                     on_hkd_kill  => 'stopping/stop' } } ] },

    stopping  => { advance => '_on_done',
                   transitions => { _on_error => 'zombie/reap' },
                   delay => [qw(_on_lxc_done)],
                   substates => [ shutdown => { transitions => { on_hkd_kill => 'stop' },
                                                substates => [ saving_state    => { enter => '_save_state' },
                                                               heavy           => { enter => '_heavy_down' },
                                                               shuttingdown    => { enter => '_shutdown',
                                                                                    transitions => { _on_error    => 'stop',
                                                                                                     _on_lxc_done => 'cleanup' } },
                                                               waiting_for_lxc => { enter => '_set_state_timer',
                                                                                    transitions => { _on_lxc_done      => 'cleanup',
                                                                                                     _on_state_timeout => 'stop' } } ] },
                                  stop     => { substates => [ saving_state    => { enter => '_save_state' },
                                                               heavy           => { enter => '_heavy_down' },
                                                               running_stop    => { enter => '_stop_lxc' },
                                                               waiting_for_lxc => { enter => '_set_state_timer',
                                                                                    transitions => { _on_lxc_done      => 'cleanup',
                                                                                                     _on_state_timeout => 'cleanup' } } ] },
                                  cleanup  => { ignore => [qw(_on_lxc_done)], # FIXME: is there really a reason for that?
                                                substates => [ saving_state           => { enter => '_save_state' },
                                                               checking_dirty         => { enter => '_check_dirty_flag' },
                                                               heavy                  => { enter => '_heavy_down' },
                                                               killing_lxc            => { enter => '_kill_lxc' },
                                                               releasing_cpuset       => { enter => '_release_cpuset' },
                                                               unlinking_iface        => { enter => '_unlink_iface' },
                                                               removing_fw_rules      => { enter => '_remove_fw_rules' },
                                                               running_poststop_hook  => { enter => '_run_poststop_hook',
                                                                                           transitions => { _on_error => 'destroying_lxc' } },
                                                               destroying_lxc         => { enter => '_destroy_lxc' },
                                                               configuring_dhcpd      => { enter => '_rm_from_dhcpd' },
                                                               configuring_usbip      => { enter => '_return_vhci_hub' } ] },

                                  os_fs    => { enter => '_unmount_filesystems' },

                                  db       => { enter => '_clear_runtime_row',
                                                transitions => { _on_error => 'zombie/db',
                                                                 _on_done  => 'stopped' } } ] },

    stopped => { enter => '_on_stopped' },

    zombie  => { advance => '_on_done',
                 delay => [qw(_on_lxc_done)],
                 ignore => [qw(on_hkd_stop)],
                 transitions => { on_hkd_kill => 'stopped' },
                 substates => [ config => { transitions => { _on_error => 'delaying' },
                                            substates => [ saving_state      => { enter => '_save_state',
                                                                                  on => { _on_error => '_on_done' } },
                                                           loading_row       => { enter => '_load_row' },
                                                           calculating_attrs => { enter => '_calculate_attrs',
                                                                                  transitions => { _on_error => 'delaying' } },
                                                           '(delaying)'      => { enter => '_set_state_timer',
                                                                                  transitions => { _on_timeout => 'config' } } ] },

                                reap   => { transitions => { _on_error => 'delaying' },
                                            substates => [ saving_state           => { enter => '_save_state',
                                                                                       on => { _on_error => '_on_done' } },
                                                           checking_dirty         => { enter => '_check_dirty_flag',
                                                                                       transitions => { _on_error => '/dirty' } },
                                                           heavy                  => { enter => '_heavy_down' },
                                                           checking_lxc           => { enter => '_check_lxc',
                                                                                      transitions => { _on_error => 'killing_lxc' } },
                                                           stopping_lxc           => { enter => '_stop_lxc' },
                                                           waiting_for_lxc        => { enter => '_set_state_timer',
                                                                                       transitions => { _on_lxc_done      => 'killing_lxc',
                                                                                                        _on_state_timeout => 'killing_lxc'} },
                                                           killing_lxc            => { enter => '_kill_lxc' },
                                                           releasing_cpuset       => { enter => '_release_cpuset' },
                                                           unlinking_iface        => { enter => '_unlink_iface' },
                                                           removing_fw_rules      => { enter => '_remove_fw_rules' },
                                                           destroying_lxc         => { enter => '_destroy_lxc',
                                                                                       transitions => { _on_error => 'unmounting_filesystems'  } },
                                                           unmounting_filesystems => { enter => '_unmount_filesystems' },
                                                           running_zombie_hook    => { enter => '_run_zombie_hook' },
                                                           unheavy                => { enter => '_heavy_up' },
                                                           configuring_dhcpd      => { enter => '_rm_from_dhcpd' },
                                                           configuring_usbip      => { enter => '_return_vhci_hub' },
                                                           '(delaying)'           => { enter => '_set_state_timer',
                                                                                       transitions => { _on_state_timeout => 'reap'} } ] },

                                db     => { transitions => { _on_error => 'delaying' },
                                            substates => [ clearing_runtime_row => { enter => '_clear_runtime_row',
                                                                                     transitions => { _on_done => 'stopped' } },
                                                           '(delaying)'         => { enter => '_set_state_timer',
                                                                                     transitions => { _on_state_timeout => 'db'} } ] } ] },

    dirty  => { ignore => [qw(on_hkd_stop)],
                transitions => { on_hkd_kill => 'stopped' } };

sub _calculate_attrs {
    my $self = shift;

    $self->SUPER::_calculate_attrs;

    $self->{lxc_name} = "qvd-$self->{vm_id}";
    my $rootfs_parent = $self->_cfg('path.storage.rootfs');
    $rootfs_parent =~ s|/*$|/|;
    $self->{os_rootfs_parent} = $rootfs_parent;
    $self->{os_rootfs} = "$rootfs_parent$self->{vm_id}-fs";

    if (defined(my $di_path = $self->{di_path})) {
        # this sub is called with just the vm_id loaded into the
        # object when reaping zombie containers
        $self->{os_image_path} = $self->_cfg('path.storage.images') .'/'. $di_path;
        my $base_dir = $di_path;
        $base_dir =~ s/\.(?:tar(?:\.(?:gz|bz2|xz))?|tgz|tbz|txz)$//;
        my $basefs_parent = $self->_cfg('path.storage.basefs');
        $basefs_parent =~ s|/*$|/|;
        # note that os_basefs may be changed later from
        # _detect_os_image_type!
        $self->{os_basefs} = "$basefs_parent/$base_dir";
        $self->{os_basefs_lockfn} = "$basefs_parent/lock.$base_dir";

        # FIXME: use a better policy for overlay allocation
        my $overlays_parent = $self->_cfg('path.storage.overlayfs');
        $overlays_parent =~ s|/*$|/|;
        $self->{os_overlayfs} = $overlays_parent . join('-', $self->{di_id}, $self->{vm_id}, 'overlayfs');
        my $junk = join('-', $$, rand(1_000_000));
        unless ($self->_cfg('vm.overlay.persistent')) {
            $self->{os_overlayfs_old} = $overlays_parent . join('-',
                                                                'deleteme', $self->{di_id}, $self->{vm_id},
                                                                $junk);
        }
        $self->{os_workdir} = $overlays_parent . join('-', $self->{vm_id}, 'overlayfs-work');
        $self->{os_workdir_old} = $overlays_parent . join('-', 'deleteme-work', $self->{vm_id}, $junk);
    }

    if ($self->{user_storage_size}) {
        my $homefs_parent = $self->_cfg('path.storage.homefs');
        $homefs_parent =~ s|/*$|/|;
        if ($self->_cfg('vm.lxc.home.per.user')) {
            if($self->_cfg('vm.lxc.home.mirror')) {
               $self->{home_fs} = "$self->{user_home}";
               $self->{home_fs_mnt} = "$self->{os_rootfs}$self->{user_home}";
            }
            else {
               $self->{home_fs} = "$homefs_parent$self->{login}";
               $self->{home_fs_mnt} = "$self->{os_rootfs}/home/$self->{login}";
            }
        }
        else {
            $self->{home_fs} = "$homefs_parent$self->{vm_id}-fs";
            $self->{home_fs_mnt} = "$self->{os_rootfs}/home";
        }
    }

    my $iface = $self->{iface} =
        $self->_cfg('internal.vm.network.device.prefix') . $self->{vm_id};

    DEBUG("attributes for VM $self->{vm_id}: "
          . join(', ', map($_ . '=' . ($self->{$_} // '<undef>'),
                           qw(di_path os_image_path os_basefs os_overlayfs
                              os_overlayfs_old os_rootfs_parent os_rootfs
                              home_fs home_fs_mnt iface netmask_len gateway) ) ) );

    $self->_on_done;
}

sub _start_os_fs {
    my $self = shift;
    my $fs = QVD::HKD::VMHandler::LXC::FS->new(vm_id         => $self->{vm_id},
                                               config        => $self->{config},
                                               heavy         => $self->{heavy},
                                               on_error      => weak_method_callback($self, '_on_error'),
                                               on_running    => weak_method_callback($self, '_on_done'),
                                               image_path    => $self->{os_image_path},
                                               basefs        => $self->{os_basefs},
                                               basefs_lockfn => $self->{os_basefs_lockfn},
                                               overlayfs     => $self->{os_overlayfs},
                                               overlayfs_old => $self->{os_overlayfs_old},
                                               workdir       => $self->{os_workdir},
                                               workdir_old   => $self->{os_workdir_old},
                                               rootfs        => $self->{os_rootfs});
    $self->{os_fs} = $fs;
    $fs->run;
}

sub _allocate_home_fs {
    my $self = shift;

    my $homefs = $self->{home_fs};
    defined $homefs or return $self->_on_done;

    unless (mkpath $homefs) {
        ERROR "Unable to create directory '$homefs'";
        return $self->_on_error;
    }
    my $mount_point = $self->{home_fs_mnt};
    unless (mkpath $mount_point) {
        ERROR "Unable to create directory '$mount_point'";
        return $self->_on_error;
    }

    # let lxc mount the home file system for us
    DEBUG "Setting up homefs fstab entry as '$homefs $mount_point none defaults,bind'";
    $self->{home_fstab} = "$homefs $mount_point none defaults,bind";

    $self->_on_done
}

sub _create_lxc {
    my $self = shift;
    my $lxc_name = $self->{lxc_name};

    my $lxc_root = $self->_cfg('path.run.lxc');
    unless (-d $lxc_root or mkdir $lxc_root) {
        ERROR "Unable to create directory $lxc_root: $!";
        return $self->_on_error;
    }

    my $lxc_dir = "$lxc_root/$lxc_name";
    unless (-d $lxc_dir or mkdir $lxc_dir) {
        ERROR "Unable to create directory '$lxc_dir': $!";
        return $self->_on_error;
    }

    my $fn = "$lxc_dir/config";
    DEBUG "Saving lxc configuration to '$fn'";
    open my $cfg_fh, '>', $fn;
    unless ($cfg_fh) {
        ERROR "Unable to create file '$fn': $!";
        return $self->_on_error;
    }

    my $bridge = $self->_cfg('vm.network.bridge');
    my $console;
    if ($self->_cfg('vm.serial.capture')) {
        my $captures_dir = $self->_cfg('path.serial.captures');
        mkdir $captures_dir, 0700;
        my $err = $!;
        if (-d $captures_dir) {
            my @t = gmtime; $t[5] += 1900; $t[4] += 1;
            my $ts = sprintf("%04d-%02d-%02d-%02d:%02d:%2d-GMT0", @t[5,4,3,2,1,0]);
            $console = "$captures_dir/capture-$self->{name}-$ts.txt";
            DEBUG "Console output will be saved in '$console'";
        }
        else {
            ERROR "Captures directory '$captures_dir' does not exist and can not be created: $!";
            return $self->_on_error;
        }
    }
    else {
        $console = 'none';
        DEBUG 'Console output will not be saved';
    }

    my $iface = $self->{iface};
    DEBUG "Local endpoint of the network device, connected to the bridge '$bridge': '$iface'";

    my $lxc_version = $self->_cfg('command.version.lxc');
    my $qvd_lxc_autodev = $self->_cfg('command.qvd-lxc-autodev');
    my $lxc_network_type = $self->_cfg('vm.lxc.net.type');

    my $cgroup2 = ($self->{hypervisor}->cgroup_version eq 'cgroup2');
    my $swap_accounting;
    if ($cgroup2) {
        my $memcg = $self->{hypervisor}->cgroup_control_path('memory');
        $swap_accounting = -e "$memcg/memory.swap.max"
            or WARN "$memcg/memory.swap.max not found (swap accounting disabled?): " .
                    "the swap of container $self->{lxc_name} will not be limited";
    }
    my $memory_limits = _memory_limits($self->{memory}, $cgroup2, $swap_accounting);

    my $cpuset_size = $self->_cfg('vm.lxc.cpuset.size');
    my @cpus = $self->{hypervisor}->reserve_cpuset($cpuset_size);
    $self->{cpus} = \@cpus;

    my $cpuset_cpus = join ',', @cpus;

    my $vhci_mounts;
    if ( $self->_cfg("vm.lxc.use_vhci_hubs") ){
        $vhci_mounts->{directory} = $self->{vhci_directory};
        $vhci_mounts->{hub} = $self->{vhci_hub};
    }

    my $extra_lines;

    if ( $self->_cfg('vm.network.firewall.nat.iface') ) {
        my $br = IO::Interface::Simple->new($self->_cfg('vm.network.bridge'));
        my $br_ip = $br->address;
        $self->{gateway} = $br_ip;
    }

    # LXC Network configs
    my $lxc_network_type = $self->_cfg('vm.lxc.net.type');
    my $lxc_network_type_options;

    unless ($lxc_network_type eq "ipvlan") {
        $extra_lines .= "lxc.net.0.hwaddr= " . $self->{mac} . "\n";
    }

    if ($lxc_network_type eq "veth") {
        $lxc_network_type_options = "lxc.net.0.veth.pair=${iface}";
    } elsif ($lxc_network_type eq "macvlan") {
        $lxc_network_type_options = "lxc.net.0.macvlan.mode=bridge";
    } elsif ($lxc_network_type eq "ipvlan") {
        $lxc_network_type_options .= "lxc.net.0.ipvlan.mode=l2\n";
        $lxc_network_type_options .= "lxc.net.0.ipvlan.isolation=bridge";
    }

    if (!$self->_cfg('vm.network.use_dhcp')) {
         $extra_lines .= "lxc.net.0.ipv4.address = " . $self->{ip} . "/" . $self->{netmask_len} . "\n";
         $extra_lines .= "lxc.net.0.ipv4.gateway = " . $self->{gateway} . "\n";
    }

    my $meta = $self->{os_fs}->image_metadata_dir;
    if (defined $meta) {
	my $config_extra = "$meta/lxc/config-extra";
	if (-f $config_extra) {
	    $extra_lines .= "lxc.extra=$config_extra\n"
	}
	my $fstab = "$meta/lxc/fstab";
	if (-f $fstab) {
	    $extra_lines .= "lxc.mount=$fstab\n";
	}
    }

    $extra_lines .= $self->_cfg('internal.vm.lxc.conf.extra')."\n";

    # Fill in all values
    # In Mojo::Template with vars=1, every key from the $args array-ref will be converted into a full variable
    # So, you have to use key names that can be converted to variable names (no dots)
    # Also, if you're not sure if one of the keys will have a value (and you want to check it inside the
    # template), then you should use a sub-hash like down here ( so you can use defined($extra->{lines}) ).
    my $args = {
        lxc_version => $lxc_version,
        lxc_hook_autodev => $qvd_lxc_autodev,
        lxc_utsname => $self->{name},
        lxc_network_type => $lxc_network_type,
        lxc_network_type_options => $lxc_network_type_options,
        lxc_network_link => $bridge,
        lxc_console => $console,
        lxc_rootfs => $self->{os_rootfs},
        lxc_mount_entry => $self->{home_fstab},
	lxc_cgroup_cpuset_cpus => $cpuset_cpus,
	memory_limits => $memory_limits,
        # lxc.cgroup2.* keys only on unified cgroup2 hosts: the lxc 3.0 of
        # Rocky 8 (cgroup v1) refuses to start with them
        cgroup2 => $cgroup2,
        # lxc.apparmor.profile only where the host kernel runs AppArmor
        apparmor => _apparmor_enabled(),
        # This is the extras sub-hash
        extra => { lines => $extra_lines,
                   vhci => $vhci_mounts
                 }
    };

    my $mt = Mojo::Template->new(vars=>1);
    my $output = $mt->render_file($self->_cfg('vm.lxc.conf_template'),$args);

    print $cfg_fh $output;
    close $cfg_fh;

    $self->_on_done;
}

# Memory limit of the container, in MB. The lxc.cgroup.* (v1) keys are
# the ones lxc 3.0 applies on cgroup v1 hosts (Rocky 8). On a unified
# cgroup2 hierarchy lxc 4.x ignores them and only applies lxc.cgroup2.*
# keys (issue #6193), and lxc >= 7 (qvd-lxc 7.0, Rocky 10 and Ubuntu
# 24.04) refuses the whole config with "Unsupported config key", so there
# only the lxc.cgroup2.* keys are written.
# memsw.limit_in_bytes is memory + swap: being equal to the memory limit
# it means "no swap at all", which in cgroup2 (where memory.swap.max
# counts only swap) is memory.swap.max=0. Without swap accounting the
# kernel has no memory.swap.max and lxc would abort writing it.
sub _memory_limits {
    my ($memory, $cgroup2, $swap_accounting) = @_;
    if ($cgroup2) {
        my $limits = "lxc.cgroup2.memory.max=${memory}M\n";
        $limits .= "lxc.cgroup2.memory.swap.max=0\n" if $swap_accounting;
        return $limits;
    }
    return <<EOML;
lxc.cgroup.memory.limit_in_bytes=${memory}M
lxc.cgroup.memory.memsw.limit_in_bytes=${memory}M
EOML
}

# AppArmor is only enabled on Ubuntu hosts. The kernels of Rocky/RHEL do
# not have it and their lxc is built without it, so an lxc.apparmor.*
# key makes lxc-start reject the whole config ("Built without AppArmor
# support") and the VM never starts.
sub _apparmor_enabled {
    open my $fh, '<', '/sys/module/apparmor/parameters/enabled' or return 0;
    my $enabled = <$fh> // '';
    return $enabled =~ /^Y/ ? 1 : 0;
}

sub _dynamic_lxc {
    my $self = shift;
    my $lxc_name = $self->{lxc_name};
    my $lxc_root = $self->_cfg('path.run.lxc');
    my $lxc_dir = "$lxc_root/$lxc_name";
    my $qvd_lxc_conf_extra_dynamic = "$lxc_dir/dynamic_lxc";

    my $fn = "$lxc_dir/config";
    DEBUG "Writing extra lxc configuration to '$fn'";
    open my $cfg_fh, '>>', $fn;
    unless ($cfg_fh) {
        ERROR "Unable to read file '$fn': $!";
        return $self->_on_error;
    }

    my $lxc_extra_lines;
    if ( -f $qvd_lxc_conf_extra_dynamic ) {
        open(my $lxc_dynamic, '<', "$qvd_lxc_conf_extra_dynamic") or die "Unable to open file $qvd_lxc_conf_extra_dynamic: $!";
        $lxc_extra_lines = join("", <$lxc_dynamic>);
        close $lxc_dynamic;
    }

    print $cfg_fh <<EOC;
$lxc_extra_lines
EOC

    close $cfg_fh;

    $self->_on_done;
}

sub _start_lxc {
    my $self = shift;

    my $lxc_version = $self->_cfg('command.version.lxc');
    my @lxc_cmd = ('lxc-start', -n => $self->{lxc_name}, -P => $self->_cfg('path.run.lxc'));
    push @lxc_cmd, '-F' if $lxc_version >= 1.1;

    my $hv_out = $self->_hypervisor_output_redirection;

    $self->_run_cmd( { save_pid_to => 'vm_pid',
                       ignore_errors => 1,
                       outlives_state => 1,
                       on_done => weak_method_callback($self, '_on_lxc_done'),
                       '<' => '/dev/null',
                       '>' => $hv_out,
                       '2>' => $hv_out,
                     },
                     @lxc_cmd);
    $self->_on_done;
}

sub _check_lxc {
    my $self = shift;
    if ($self->{vm_pid}) {
        $self->_on_done;
    }
    else {
        $self->_on_error;
    }
}

sub _stop_lxc {
    my $self = shift;
    if (defined $self->{vm_pid}) {
        $self->_run_cmd( { kill_after => $self->_cfg('internal.hkd.command.timeout.lxc-stop'),
                           run_and_forget => 1 },
                         'lxc-stop', -n => $self->{lxc_name}, -P => $self->_cfg('path.run.lxc'));
    }
    $self->_on_done;
}

sub _check_dirty_flag {
    my $self = shift;
    if ($self->_cfg("internal.hkd.lxc.does.not.cleanup")) {
        $debug and $self->_debug("going dirty because internal.hkd.lxc.does.not.cleanup is set");
        return $self->_on_error;
    }
    return $self->_on_done;
}

sub _kill_lxc {
    my $self = shift;
    my $cgroup_cpu_lxc = $self->{hypervisor}->cgroup_control_path('cpu');
    unless (defined $cgroup_cpu_lxc) {
        ERROR "Can't clean container processes because cgroup is missconfigured";
        return $self->_on_error;
    }

    return $self->_kill_lxc_v1("$cgroup_cpu_lxc/$self->{lxc_name}")
        unless $self->{hypervisor}->cgroup_version eq 'cgroup2';

    my $fn = "$cgroup_cpu_lxc/$self->{lxc_name}/cgroup.kill";
    if (open my $fh, '>', $fn) {
	INFO "Killing container $self->{lxc_name} ...";
        say $fh "1" or DEBUG "Cgroup couldn't kill container $self->{lxc_name}'s processes: $!";
        DEBUG "All processes killed";
    }
    else {
        $debug and $self->_debug("unable to open $fn: $!");
        INFO "Unable to open '$fn': $!, container $self->{lxc_name} does not exist yet!!";
    }   	    
    return $self->_on_done;
}

# cgroup v1 (Rocky 8, kernel 4.18) has no cgroup.kill (Linux >= 5.14):
# SIGKILL every task of the container cgroup and its children and check
# again after 2 seconds until it is empty (this was the v1 code of QVD
# 4.2). Killing the container init tears down its whole PID namespace,
# the retries catch anything forked meanwhile.
sub _kill_lxc_v1 {
    my ($self, $cgroup) = @_;
    my @pids = _cgroup_tree_pids($cgroup);
    unless (@pids) {
        DEBUG "All processes killed";
        delete $self->{killer_count};
        return $self->_on_done;
    }
    if ($self->{killer_count}++ > $self->_cfg('internal.hkd.lxc.killer.retries')) {
        WARN "Too many retries when killing container processes: @pids";
        delete $self->{killer_count};
        return $self->_on_error;
    }
    INFO "Killing container $self->{lxc_name} processes: @pids";
    kill KILL => @pids;
    $self->_call_after(2 => '_kill_lxc');
}

sub _cgroup_tree_pids {
    my $dir = shift;
    my @pids;
    if (open my $fh, '<', "$dir/cgroup.procs") {
        chomp(@pids = <$fh>);
        close $fh;
    }
    if (opendir my $dh, $dir) {
        push @pids, _cgroup_tree_pids("$dir/$_")
            for grep { !/^\.\.?$/ and -d "$dir/$_" } readdir $dh;
        closedir $dh;
    }
    @pids;
}

sub _release_cpuset {
    my $self = shift;
    if (my $cpus = delete $self->{cpus}) {
        $self->{hypervisor}->release_cpuset(@$cpus);
    }
    return $self->_on_done
}

sub _destroy_lxc {
    my $self = shift;
    my $lxc_name = $self->{lxc_name};
    my $lxc_dir = $self->_cfg('path.run.lxc'). "/$lxc_name";
    unlink "$lxc_dir/config" if -e "$lxc_dir/config" or DEBUG "unable to unlink '$lxc_dir/config': $!";
    unlink "$lxc_dir/dynamic_lxc" if -e "$lxc_dir/dynamic_lxc" or DEBUG "unable to unlink '$lxc_dir/dynamic_lxc': $!";
    rmdir $lxc_dir or DEBUG "unable to delete '$lxc_dir': $!";
    # On cgroup2 lxc 4.x leaves the empty <pattern>/<name> cgroup behind
    # when the container stops (issue #6193). Its processes were killed in
    # killing_lxc, so it can be removed now (rmdir only removes empty
    # cgroups; anything still running keeps it).
    if ($self->{hypervisor}->cgroup_version eq 'cgroup2') {
        my $cgroup = $self->{hypervisor}->cgroup_control_path('cpu');
        _rmdir_cgroup_tree("$cgroup/$lxc_name") if defined $cgroup;
    }
    $self->_on_done;
}

sub _rmdir_cgroup_tree {
    my $dir = shift;
    -d $dir or return;
    if (opendir my $dh, $dir) {
        _rmdir_cgroup_tree("$dir/$_")
            for grep { !/^\.\.?$/ and -d "$dir/$_" } readdir $dh;
        closedir $dh;
    }
    rmdir $dir or DEBUG "unable to remove cgroup '$dir': $!";
}

sub _unlink_iface {
    my $self = shift;
    # FIXME: check that the interface has been really removed or return error
    $self->_run_cmd( { ignore_errors => 1 },
                     'ip', 'link', 'del', $self->{iface});
}

sub _unmount_filesystems {
    my $self = shift;
    $self->{unmounted} //= {};
    my $rootfs = $self->{os_rootfs};
    my $mi = Linux::Proc::Mountinfo->read;
    DEBUG "Unmounting filesystems under '$rootfs'";
    if (my $at = $mi->at($rootfs)) {
        my @mnts = map $_->mount_point, @{$at->flatten};
        $debug and $self->_debug("mnts behind $rootfs: @mnts");
        my @remaining = grep !$self->{unmounted}{$_}, @mnts;
        if (@remaining) {
            my $next = $remaining[-1];
            $self->{unmounted}{$next} = 1;
            return $self->__unmount_filesystem($next);
        }
        else {
            $debug and $self->_debug("Some filesystems could not be unmounted: @mnts");
            ERROR sprintf 'Some filesystems could not be unmounted: %s', join ', ', @mnts;
            delete $self->{unmounted};
            return $self->_on_error;
        }
    }
    else {
        $debug and $self->_debug("No filesystem mounted at $rootfs found");
        DEBUG "No filesystem mounted at '$rootfs' found";
    }
    delete $self->{unmounted};
    $self->_on_done
}

sub __unmount_filesystem {
    my ($self, $mnt) = @_;
    $self->_run_cmd( { timeout => $self->_cfg('internal.hkd.lxc.killer.umount.timeout'),
                       ignore_errors => 1,
                       on_done => '_unmount_filesystems' },
                     umount => $mnt);
}

sub _hook_args {
    my $self = shift;
    map { $_ => $self->{$_} } qw( use_overlay
                                  mac
                                  name
                                  ip
                                  os_rootfs
                                  os_overlayfs
                                  lxc_name );
}

sub _run_hook {
    my ($self, $name) = @_;
    my $meta = $self->{os_fs}->image_metadata_dir;
    if (defined $meta) {
        my $hook = "$meta/hooks/$name";
        if (-f $hook) {
            if ($self->_cfg("vm.lxc.hooks.allow")) {
            my @args = ( id      => $self->{vm_id},
                         hook    => $name,
                         state   => $self->_main_state,
                         os_meta => $meta,
                         $self->_hook_args );

            $debug and $self->_debug("running hook $hook for $name");
            DEBUG "Running hook '$hook' for '$name'";
            $self->_run_cmd( { skip_cmd_lookup => 1 },
                             $hook => @args);
            return;
            }
            else {
                WARN "Hook execution administratively disabled. Skipping hook '$hook' for '$name'";
            }
        }
    }
    DEBUG "No hooks for '$name'";
    $self->_on_done;
}

sub _run {
	my @cmd = @_;
	my $cmd_str = join(" ", @cmd);

	DEBUG "Running command:  $cmd_str\n";

	my $ret = system(@cmd);

	if ( $? == -1 ) {
		ERROR "Failed to execute '$cmd_str': $!";
		return undef;
	} elsif ( $? & 127 ) {
		ERROR sprintf("Command '$cmd_str' died with signal %d, %s coredump\n", ($? & 127),  ($? & 128) ? 'with' : 'without');
		return undef;
	} elsif ( ($? >> 8) > 0 )  {
		ERROR sprintf("Command '$cmd_str' exited with signal %d", $? >> 8);
		return undef;
	} else {
		DEBUG "Command executed successfully";
	}

	return $ret;
}

sub _request_vhci_hub {
    my $self = shift;

    eval {
        if (my $vhci_handler = $self->{vhci_handler}) {
            ($self->{vhci_directory}, $self->{vhci_hub})= $vhci_handler->reserve_vhci_hub($self->{vm_id});

            my $dm = QVD::HKD::VMHandler::LXC::DeviceMonitor->get_instance(
                qvd_devicefs_path => $self->_cfg('path.storage.devicefs'),
                lxc_path          => $self->_cfg('path.run.lxc'),
            );
            $dm->add_vhci_to_vm_mapping( $self->{vhci_hub}, $self->{vm_id} );
        } else {
            WARN "No VHCI handler!";
        }
    };
    if ($@) {
        # USB redirection is enabled on this node (the vhci handler only
        # exists when vm.lxc.use_vhci_hubs is on), so failing to reserve a
        # hub must abort the VM start instead of silently starting the VM
        # without USB support
        ERROR "Unable to reserve vhci hub for VM $self->{vm_id}: $@";
        return $self->_on_error;
    }

    $self->_on_done;
}

sub _return_vhci_hub {
    my $self = shift;

    eval {
        if (my $vhci_handler = $self->{vhci_handler}) {
            $vhci_handler->release_vhci_hub($self->{vm_id});

            my $dm = QVD::HKD::VMHandler::LXC::DeviceMonitor->get_instance(
                qvd_devicefs_path => $self->_cfg('path.storage.devicefs'),
                lxc_path          => $self->_cfg('path.run.lxc'),
            );
            $dm->del_vhci_to_vm_mapping( $self->{vhci_hub} );
        } else {
            WARN "No VHCI handler!";
        }
    };
    ERROR $@ if ($@);

    $self->_on_done;
}


1;
