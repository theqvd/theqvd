#!/usr/lib/qvd/bin/perl 
package QVD::HKD::VMHandler::LXC::DeviceMonitor;


use strict;
use warnings;
use utf8;
use Socket;
use Socket::Netlink qw( :DEFAULT  pack_nlmsghdr unpack_nlmsghdr );
use IO::Socket::Netlink;
use Linux::Inotify2;
use IO::Select;
use File::Spec;
use Carp;
use QVD::Log;
use Moo;
use AnyEvent;
use AnyEvent::Util;

$| =  1;


my $instance = undef;


use constant NETLINK_KOBJECT_UEVENT => 15 ;
use constant SELECT_TIMEOUT         => 1;



has qvd_devicefs_path   => ( is => 'rw', default => '/var/lib/qvd/storage/devicefs' );
has lxc_path            => ( is => 'rw', default => '/var/run/qvd/lxc' );
has cgroup_mode         => ( is => 'lazy' );
has cgroup_devices_path => ( is => 'lazy' );

# On a unified cgroup2 host (Rocky 9/10, Ubuntu; Rocky 8 is cgroup v1)
# there is no "devices" cgroup controller at all: LXC applies
# device filtering with an eBPF program (BPF_CGROUP_DEVICE) attached to
# the container cgroup, which can be updated at runtime through
# lxc-cgroup.  Only on a legacy/hybrid host does the v1 "devices"
# hierarchy exist and get used by LXC.  Note that a stray v1 devices
# mount may exist even on a unified host, so the decision must be made
# on the hierarchy type, not on the presence of such a mount.
sub _build_cgroup_mode {
    return ( -f "/sys/fs/cgroup/cgroup.controllers" ) ? "cgroup2" : "cgroup1";
}

# Only used (and thus only required to exist) in cgroup1 mode
sub _build_cgroup_devices_path {
    return _find_cgroup_dir('devices');
}


sub get_instance {
    my ($class, @args) = @_;
    $instance = $class->new( @args ) unless ($instance);
    return $instance;
}

sub BUILD {
    my ($self) = @_;

    $self->{vhci_to_vm} = {};

    $self->{inotify}      = Linux::Inotify2->new();

    $self->{inotify}->watch($self->qvd_devicefs_path, IN_MODIFY | IN_CREATE | IN_DELETE, $self->_make_callback( \&watch_devicefs_dir ) )
        or die "inotify watch on " . $self->qvd_devicefs_path . " failed: $!";

    opendir(my $dir, $self->qvd_devicefs_path) or die "opendir " . $self->qvd_devicefs_path . " failed: $!";

    while(my $d = readdir($dir)) {
        my $path = $self->qvd_devicefs_path . "/$d";

        next if ( $d eq "." || $d eq ".." );

        if ( -d $path ) {
            DEBUG "Watching $path\n";
            # The watch must use the absolute path: a relative one is
            # resolved against the current working directory and (silently)
            # fails, leaving pre-existing VM directories unwatched after a
            # HKD restart
            $self->{inotify}->watch($path, IN_MODIFY | IN_CREATE | IN_DELETE, $self->_make_callback( \&watch_vm_dir ) )
                or ERROR "inotify watch on $path failed: $!";

            opendir(my $vm_dir, $path) or die "opendir $path failed: $!";

            while(my $vd = readdir($vm_dir)) {
                next if ( $vd eq "." || $vd eq "..");
                $self->_add_vm_mapping_dir($self->qvd_devicefs_path . "/$d/$vd");
            }

            closedir $vm_dir;
        }
    }

    closedir($dir);

    $self->{netlink_sock} = IO::Socket::Netlink->new( Protocol => NETLINK_KOBJECT_UEVENT, Pid => 0, Groups => 1 );

    $self->{ev_netlink} = AnyEvent->io( fh => $self->{netlink_sock}, poll => 'r', cb => sub { $self->process_netlink() } );
    $self->{ev_inofity} = AnyEvent->io( fh => $self->{inotify}->fileno, poll => 'r', cb => sub { $self->process_inotify() } );

    INFO "Initialized device watcher, waiting for events";

}

sub process_inotify {
    my ($self) = @_;
    $self->{inotify}->poll;
}

sub process_netlink {
    my ($self) = @_;

    my $message = " " x 65536;

    my $msg;
    my $ret = $self->{netlink_sock}->recv($msg, 65536);


    my @lines = split(/\0/, $msg);
    my $event = shift @lines;
    my %kv = map { split(/=/, $_, 2) } @lines;


    DEBUG "=== $event ===\n";
    foreach my $k (keys %kv) {
        DEBUG "$k => $kv{$k}\n";
    }

    eval {
        $self->handle_new_device($event, \%kv);
    };

    ERROR "Failed to handle new device: $@" if ($@);
}

sub _get_device_type {
    my ($subsystem, $major) = @_;

    my $section = "c";

    open(my $fh, '<', "/proc/devices") or die "Can't open /proc/devices: $!";

    while(my $line = <$fh>) {
        chomp $line;

        $line =~ s/^\s+//;

        next if ( $line eq "" );

        if ( $line =~ /^Character devices/) {
            $section = "c";
            next;
        } elsif ( $line =~ /^Block devices/ ) {
            $section = "b";
            next;
        }

        my ($num, $type) = split(/\s+/, $line);

        if ( $num == $major && $type eq $subsystem) {
            DEBUG "Found device type $section for subsystem $subsystem, major $major";
            close $fh;
            return $section;
        }

    }
    close $fh;

    # We didn't find anything -- odd. However there's no doubt there's a
    # device of some sort. Default to "c" explicitly: $section cannot be
    # used here because after a full scan it holds the last section seen
    # ("b", as "Block devices" comes last in /proc/devices), which used to
    # generate a wrong "b <major>:<minor>" rule for unlisted character
    # devices such as usbmisc.
    ERROR "Failed to find device type for subsystem $subsystem, major $major, assuming character device";
    return "c";
}


# Deal with the issue that inotify callbacks don't allow for additional
# data to be passed like $self
sub _make_callback {
    my ( $self, $function ) = @_;

    return sub {
        $function->($self, @_);
    }
}

sub handle_new_device {
    my ($self, $event_str, $args) = @_;

    my ($event, $path) = split(/@/, $event_str);

    return unless ($event eq "bind" || $event eq "unbind" || $event eq "add" || $event eq "remove");

    # Only devices hanging from a vhci hub (USBIP) are our business.
    # Without this filter every hotplug event of the host itself gets
    # processed (and used to end up as a bogus rule for an empty VM id).
    return unless ( defined $args->{DEVPATH} && $args->{DEVPATH} =~ m{^/devices/platform/vhci_hcd\.} );

    if ( !exists $args->{MAJOR} ) {
        DEBUG "No MAJOR, skipping";
        return;
    }

    if ( !exists $args->{MINOR} ) {
        DEBUG "No MINOR, skipping";
        return;
    }

    if ( !exists $args->{DEVTYPE} && !exists $args->{SUBSYSTEM} ) {
        DEBUG "No DEVTYPE, skipping";
        return;
    }


    my $driver = $args->{DEVTYPE} // $args->{SUBSYSTEM};

    DEBUG "Processing event $event: path=$path; major=$args->{MAJOR}; minor=$args->{MINOR}; driver=$driver";

    my @devpath_parts = File::Spec->splitdir($args->{DEVPATH});

    my (undef, undef, undef, $vhci) = (@devpath_parts);
    my $dev_file;
    my $vm_id = $self->{vhci_to_vm}->{ $vhci };
    my $permission = "";

    unless ( defined $vm_id ) {
        WARN "No VM mapping for vhci hub '$vhci' (DEVPATH $args->{DEVPATH}), ignoring device event";
        return;
    }

    if ( $event eq "bind" || $event eq "add") {
        INFO "Connecting $args->{MAJOR}:$args->{MINOR} to VM $vm_id\n";
        $permission = "allow";
    } elsif ( $event eq "unbind" || $event eq "remove" ) {
        INFO "Disconnecting $args->{MAJOR}:$args->{MINOR} from VM $vm_id\n";
        $permission = "deny";
    }

    my $dev_type = _get_device_type($driver, $args->{MAJOR});

    if ( $self->cgroup_mode eq "cgroup2" ) {
        $self->_set_device_permission_bpf( $vm_id, $permission,
                                           $dev_type, $args->{MAJOR}, $args->{MINOR} );
    }
    else {
        # "qvd/" is the lxc.cgroup.pattern ("qvd/%n") of the lxc.conf
        # shipped with QVD-HKD
        $self->_set_device_permission_recursive( $self->cgroup_devices_path . "/qvd/qvd-$vm_id",
                                                 $permission,
                                                 $dev_type, $args->{MAJOR}, $args->{MINOR} );
    }

    DEBUG "Done.\n";
}

# On cgroup2 the device filter is an eBPF program managed by LXC and
# attached to the container cgroup; LXC exposes runtime updates of it
# through the emulated devices.allow/devices.deny keys of lxc-cgroup.
# The rule applies to the whole container subtree, so no recursion into
# child cgroups is needed.
sub _set_device_permission_bpf {
    my ($self, $vm_id, $permission, $dev_type, $major, $minor) = @_;

    if ($permission !~ /^(allow|deny)$/) {
        ERROR "Internal error: bad permission value";
        return;
    }

    my $rule = "$dev_type $major:$minor rwm";
    my @cmd  = ( 'lxc-cgroup', '-n', "qvd-$vm_id", '-P', $self->lxc_path,
                 "devices.$permission", $rule );

    DEBUG "Trying to set rule '$rule' via '@cmd'";

    # run_cmd instead of system(): the HKD runs an AnyEvent loop whose
    # child reaper can steal the exit status of synchronously spawned
    # children, making system() report rc -1 for commands that worked
    my $cv = run_cmd \@cmd;
    $cv->cb( sub {
        my $rc = shift->recv;
        if ($rc) {
            ERROR "Failed to set rule '$rule' for VM $vm_id via lxc-cgroup, rc: $rc";
        }
    });
}

sub _set_device_permission_recursive {
    my ($self, $basedir, $permission, $dev_type, $major, $minor) = @_;
    DEBUG "_set_device_permission_recursive( basedir = '$basedir', permission = '$permission', dev_type = $dev_type, major = $major, minor = $minor)";

    if ($permission !~ /^(allow|deny)$/) {
        ERROR "Internal error: bad permission value";
        return;
    }

    my $filename = "$basedir/devices.$permission";
    my $rule     = "$dev_type $major:$minor rwm";

    DEBUG "Trying to set rule '$rule' in '$filename'";

    if ( open(my $dev_fh, '>', $filename) ) {
        if ( ! print $dev_fh "$rule\n" ) {
            ERROR "Failed to write rule '$rule' to '$filename': $!";
        }
        close $dev_fh;
    } else {
        ERROR "Failed to open '$filename' for writing rule '$rule': $!";
    }

    # deny permissions automatically propagate, so no need to recurse
    # in that case.
    return if ( $permission eq "deny" );

    # allow permissions only affect the direct cgroup, and allow optionally
    # to add an allow rule to its children. We want the rule to propagate
    # fully, so we recurse into any children there are.
    DEBUG "Applying allow rule recursively starting from '$basedir'";

    if ( opendir(my $dh, $basedir) ) {
        my @subdirs = grep { !/^\.{1,2}$/ && -d "$basedir/$_" } readdir( $dh );
        closedir $dh;

        foreach my $subdir ( @subdirs ) {
            DEBUG "Recursing into '$basedir/$subdir'";
            $self->_set_device_permission_recursive("$basedir/$subdir", $permission, $dev_type, $major, $minor);
        }
    } else {
        ERROR "Failed to open dir '$basedir': $!";
    }

}
sub watch_devicefs_dir {
    my ($self, $e) = @_;
    DEBUG "devicefs handler triggered";
    _dump_inotify($e);

    if ( $e->IN_CREATE ) {
        $self->{inotify}->watch($e->fullname, IN_MODIFY | IN_CREATE | IN_DELETE, $self->_make_callback( \&watch_vm_dir ) )
            or ERROR "inotify watch on " . $e->fullname . " failed: $!";
    }
}

sub watch_vm_dir {
    my ($self, $e) = @_;
    DEBUG "vmdir handler triggered";
    _dump_inotify($e);

    if ( $e->IN_DELETE_SELF ) {
        $e->w->cancel;
    }

    if ( $e->IN_CREATE ) {
        $self->_add_vm_mapping_dir($e->fullname);
    }

    if ( $e->IN_DELETE ) {
        $self->_del_vm_mapping_dir($e->fullname);
    }
}

sub _dump_inotify {
    my ($e) = @_;
    if ( !defined($e)) {
        confess("Argument is undefined");
        return;
    }
    
    DEBUG "Name: " . $e->fullname . ": ";
    DEBUG "accessed, "     if ( $e->IN_ACCESS );
    DEBUG "gone, "         if ( $e->IN_IGNORED );
    DEBUG "deleted, "      if ( $e->IN_DELETE );
    DEBUG "created, "      if ( $e->IN_CREATE );
    DEBUG "self-deleted, " if ( $e->IN_DELETE_SELF );
    DEBUG "attributes, "   if ( $e->IN_ATTRIB );
    DEBUG "modified, "     if ( $e->IN_MODIFY );
    DEBUG "open, "         if ( $e->IN_OPEN );
    DEBUG "close/w, "      if ( $e->IN_CLOSE_NOWRITE );
    DEBUG "close/ro, "     if ( $e->IN_CLOSE_WRITE );  
    DEBUG "moved_to, "     if ( $e->IN_MOVED_TO );
    DEBUG "moved_from, "   if ( $e->IN_MOVED_FROM );
    DEBUG "moved_self, "   if ( $e->IN_MOVE_SELF );
}

sub _get_vm_data {
    my ($dir) = @_;
    my @parts = File::Spec->splitdir($dir);

    my $vhci_dir = pop @parts;
    my $vm_dir   = pop @parts;

    my ($vm_id) = ($vm_dir =~ /^QVD-(\d+)$/);

    if ( !$vm_id ) {
        die "Bad path '$dir'";
    }

    return ($vhci_dir, $vm_id);
}

sub add_vhci_to_vm_mapping {
    my ($self, $vhci, $vm_id) = @_;
    DEBUG "Mapping $vhci => $vm_id";
    $self->{vhci_to_vm}->{ $vhci } = $vm_id;
}

sub del_vhci_to_vm_mapping {
    my ($self, $vhci) = @_;
    DEBUG "Unmapping $vhci";
    delete $self->{vhci_to_vm}->{ $vhci };
}

sub _add_vm_mapping_dir {
    my ($self, $dir) = @_;
    my ($vhci_dir, $vm_id) = _get_vm_data($dir);
    $self->add_vhci_to_vm_mapping( $vhci_dir, $vm_id );
}

sub _del_vm_mapping_dir {
    my ($self, $dir) = @_;
    my ($vhci_dir, $vm_id) = _get_vm_data($dir);
    $self->del_vhci_to_vm_mapping( $vhci_dir );
}


sub _find_cgroup_dir {
    my ($dir) = @_;
    open(my $mounts, '<', "/proc/mounts") or die "Can't read /proc/mounts: $!";
    while(my $line = <$mounts>) {
        chomp $line;
        my ($device, $mountpoint, $filesystem, $opts) = split(/\s+/, $line);
        if ( $filesystem eq "cgroup" ) {
            my @opts = split(/,/, $opts);
            if ( grep { /$dir/ } @opts ) {
                return $mountpoint;
            }
        }
    }
    close $mounts;

    die "Failed to find mountpoint for cgroups $dir";
}


1;

