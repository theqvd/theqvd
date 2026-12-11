package QVD::HKD::Hypervisor::LXC;

BEGIN { *debug = \$QVD::HKD::debug }
our $debug;

use strict;
use warnings;

use Linux::Proc::Mountinfo;
use Cwd qw(realpath);

use QVD::Log;
use QVD::HKD::VMHandler::LXC;

use parent qw(QVD::HKD::Hypervisor);

sub new_vm_handler {
    my $self = shift;
    QVD::HKD::VMHandler::LXC->new(@_, hypervisor => $self);
}

sub new {
    my $class = shift;
    my $self = $class->SUPER::new(@_);
    $self->_setup_cgroups;
    INFO "Detected cgroups version: $self->{cgroup_version}";
    $self
}

sub on_config_changed {
    my $self = shift;
    $self->_setup_cgroups;
}

# Unified cgroup2 hosts (Rocky 9/10, Ubuntu 22.04+) are handled as
# before. Legacy cgroup v1 hosts (Rocky 8: kernel 4.18 and the lxc 3.0.4
# of EPEL 8, which can not run QVD containers on cgroup2: no eBPF device
# controller) and hybrid ones (v1 controllers plus an empty cgroup2
# mount at <path.cgroup>/unified) use the v1 controllers.
sub _setup_cgroups {
    my $self = shift;
    my $path = $self->_cfg('path.cgroup');
    my $fs_type = $self->_cgroups_version;
    if ($fs_type eq 'cgroup2') {
        $self->{cgroup_version} = 'cgroup2';
        return $self->_config_cgroups;
    }
    if ($fs_type eq 'tmpfs' and %{_cgroup_v1_mounts()}) {
        $self->{cgroup_version} = 'cgroup1';
        return $self->_config_cgroups_v1;
    }
    LOGDIE "The filesystem mounted at $path is neither a cgroup v2 filesystem nor a cgroup v1 hierarchy";
}

sub cgroup_version { shift->{cgroup_version} }

sub cgroup_control_path {
    my ($self, $control) = @_;
    my $paths = $self->{cgroup_control_paths} // return;
    $paths->{$control};
}

sub ok {
    my $self = shift;
    $self->{cgroup_control_paths} and $self->SUPER::ok
}

sub _recreate_lxc_cpuset_cpus {
    my $self = shift;
    DEBUG "checking lxc cpuset.cpus";

    my $cpuset_path = $self->{cgroup_control_paths}{cpuset};
    my $available = $self->_cfg_optional('vm.lxc.cpuset.available');
    my $fn = ($self->{cgroup_version} eq 'cgroup2')
        ? "$cpuset_path/cpuset.cpus.effective"
        : "$cpuset_path/cpuset.cpus";

    unless (defined $available) {
        # Workaround for SLES not filling /sys/fs/cgroup/cpuset/lxc/cpuset.cpus correctly:
        if (open my $fh, '<', $fn) {
            DEBUG "cpuset.cpus fileno: ".fileno($fh);
            while (<$fh>) {
                # If a specific set of cpus has not been given an the file /is not empty we don't touch it!
                if (/\d/) {
                    close $fh;
                    return;
                }
            }
        }
        INFO "$fn was empty, recreating it!";
        $available = join(",", sort { $a <=> $b } keys %{$self->{cpus}});
    }

    if (open my $fh, '>', $fn) {
        DEBUG "cpuset.cpus fileno: ".fileno($fh);
        print $fh "$available\n";
        close $fh and return;
    }
    ERROR "Unable to recreate $fn: $!";
}

sub _cgroups_version {
    my $self = shift;
    my $mnts = Linux::Proc::Mountinfo->read;
    my $cgroups_path = $self->_cfg("path.cgroup");
    my $cgroups_mnt = $mnts->at($cgroups_path);
    my $cgroups_version = $cgroups_mnt->fs_type;

    INFO $cgroups_mnt->mount_source . " is mounted at " . $cgroups_mnt->mount_point . " as " . $cgroups_mnt->fs_type;

    return $cgroups_version;
}

sub _config_cgroups {
    my $self = shift;
    my %path;
    my $path = $self->_cfg("path.cgroup");

    delete $self->{cgroup_control_paths};

    my $pattern = $self->_lxc_cgroup_pattern;

    if (! -d "$path/$pattern") { 
        mkdir("$path/$pattern") or die "Unable to create cgroup subcontrol $pattern: $!";
	DEBUG "Cgroup subcontrol $pattern created.";
    }

    INFO "Searching cgroup controllers...";
    my $loaded_controllers = "$path/cgroup.controllers";
    open (my $fh, $loaded_controllers) or die "Couldn't open file: $loaded_controllers: $!";
    my @controllers = <$fh>;
    close $fh;
    
    my $loaded_subcontrollers = "$path/$pattern/cgroup.controllers";
    open (my $fi, $loaded_subcontrollers) or die "Couldn't open file: $loaded_subcontrollers: $!";
    my @subcontrollers = <$fi>;
    close $fi;

    for my $control (qw(memory cpu cpuset)) {
        if (/$control/ ~~ @controllers) {
            INFO "Controller $control is loaded into cgroup filesystem.";
	    if (/$control/ ~~ @subcontrollers) {
               INFO "Controller $control is loaded for $pattern subcontrol.";
	    } else {   
               INFO "Controller $control is not loaded for $pattern subcontrol, loading...";
	       open(FH, '>', "$path/cgroup.subtree_control") or die $!;
               say FH "+$control";
	       close(FH);
	    } 
        } else {
            die "Controller $control is not loaded into cgroup filesystem.";
        }

	$path{$control} = "$path/$pattern";
    }

    $self->{cgroup_control_paths} = \%path;
    $self->_load_lxc_cpuset_cpus;

    1;
}

# First component of lxc.cgroup.pattern in lxc.conf.file ("qvd" for the
# "qvd/%n" shipped with QVD): the cgroup under which LXC creates the
# containers.
sub _lxc_cgroup_pattern {
    my $self = shift;
    my $lxc_conf_file = $self->_cfg("lxc.conf.file");
    open (my $lxc_conf, "<", $lxc_conf_file) or die "Couldn't open $lxc_conf_file file: $!";

    my ($pattern);
    while (<$lxc_conf>) {
        chomp;
        if ($_ =~ /^lxc.cgroup.pattern/) {
            my ($key, $value) = split(/=/, $_);
	    $value =~ s/ //g;
            DEBUG "Load from lxc config: $key= $value";
	    ($pattern) = $value =~ /(.*)?\//;
        }
    }
    close $lxc_conf;
    $pattern;
}

# controller => mount point of every cgroup v1 hierarchy (/proc/mounts
# lists the controllers of each one in its options; cpu and cpuacct
# usually share "cpu,cpuacct").
sub _cgroup_v1_mounts {
    my %mnt;
    open my $fh, '<', '/proc/mounts' or return \%mnt;
    while (<$fh>) {
        my (undef, $mount_point, $fs_type, $opts) = split;
        next unless $fs_type eq 'cgroup';
        $mnt{$_} //= $mount_point for split /,/, $opts;
    }
    close $fh;
    \%mnt;
}

sub _config_cgroups_v1 {
    my $self = shift;
    my %path;

    delete $self->{cgroup_control_paths};

    my $pattern = $self->_lxc_cgroup_pattern;
    my $mnt = _cgroup_v1_mounts();

    for my $control (qw(memory cpu cpuset)) {
        my $base = $mnt->{$control} // LOGDIE "Controller $control is not mounted as a cgroup v1 hierarchy";
        my $path = "$base/$pattern";
        # LXC creates the per container cgroups below this one; for cpuset,
        # lxc copies cpuset.cpus/mems from the parent when they are empty
        unless (-d $path or mkdir $path) {
            LOGDIE "Unable to create cgroup $path: $!";
        }
        INFO "Controller $control (cgroup v1) at $path";
        $path{$control} = $path;
    }

    $self->{cgroup_control_paths} = \%path;
    $self->_load_lxc_cpuset_cpus;

    1;
}

sub _load_lxc_cpuset_cpus {
    my $self = shift;
    my $path = $self->cgroup_control_path('cpuset');

    DEBUG "Using cgroup path: $path to manage cpuset control.";

    $self->{cpus} //= do {
        my %cpu;
        my $custom_cpuset_range = $self->_cfg_optional("vm.lxc.cpuset.range");

        my $fn = ($self->{cgroup_version} eq 'cgroup2')
            ? "$path/../cpuset.cpus.effective"
            : "$path/../cpuset.effective_cpus";
        open my $fh, '<', $fn or LOGDIE "Unable to open file: $fn";
        my $available_cpuset_range = <$fh> // LOGDIE "Unable to read cpuset from file: $fn";
        close $fn;

        if (defined $custom_cpuset_range && $custom_cpuset_range =~ /^(\d+)(?:-(\d+))?$/) {
            my ($a1, $b1) = split /-/, $custom_cpuset_range;
            my ($a2, $b2) = split /-/, $available_cpuset_range;
            if ($a1 >= $a2 && $b1 <= $b2 && $a1 <= $b2) {
                $fn = "$path/cpuset.cpus";
                open my $fh, '>', $fn or LOGDIE "Unable to open file: $fn";
                DEBUG "Setting up custom cpuset range: $custom_cpuset_range to cgroup file: $fn";
                say $fh $_ for "$custom_cpuset_range";
                close $fh;
            } else {
                DEBUG "Invalid custom cpuset range: $custom_cpuset_range => loading all available vCPUs: $available_cpuset_range";
            }
        } else {
            DEBUG "Loading all available vCPUs: $available_cpuset_range";
        }

        open my $fh, '<', $fn or LOGDIE "Unable to open file: $fn";
        my $line = <$fh> // LOGDIE "Unable to read cpuset from file: $fn";
        for my $range (split /\s*,\s*/, $line) {
            my ($a, $b) = $range =~ /^(\d+)(?:-(\d+))?$/ or LOGDIE "Invalid cpuset range $range found";
            $b //= $a;
            DEBUG "vCPUs range: $range";
            $cpu{$_} = 0 for $a..$b;
        }
        close $fh;
        \%cpu;
    };
    $self->_recreate_lxc_cpuset_cpus;

    1;
}

sub _debug_cpus {
    if ($debug) {
        my $self = shift;
        my $header = shift;
        my $cpus = $self->{cpus};
        my %changed = map { $_ => 1 } @_;
        my $list =
            join ', ',
            map { sprintf "%s: %d%s", $_, $cpus->{$_}, ($changed{$_} ? '*' : '') }
            sort {$a <=> $b}
            keys %$cpus;
        $self->_debug("$header: $list");
    }
}

sub reserve_cpuset {
    my ($self, $n) = @_;
    my $cpus = $self->{cpus};
    my @best = (sort { $cpus->{$a} <=> $cpus->{$b} or $a <=> $b } keys %$cpus)[0..$n-1];
    $debug and $self->_debug_cpus("Assigned CPUs", @best);
    $cpus->{$_}++ for @best;
    DEBUG "CPUs assigned: @best";
    @best
}

sub release_cpuset {
    my $self = shift;
    my $cpus = $self->{cpus};
    $debug and $self->_debug_cpus("Released CPUs", @_);
    for (@_) {
        $cpus->{$_}--;
        if ($cpus->{$_} < 0) {
            ERROR "Internal error: cpuset count for CPU $_ became negative!";
            $cpus->{$_} = 0;
        }
    }
    1;
}

1;
