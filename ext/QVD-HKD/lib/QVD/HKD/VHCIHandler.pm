package QVD::HKD::VHCIHandler;

use strict;
use warnings;

use AnyEvent;
use AnyEvent::Util;
use File::Path;
use Carp;

use Data::Dumper;

use QVD::Log;

BEGIN { *debug = \$QVD::HKD::debug }
our $debug;

use parent qw(QVD::HKD::Agent);

use Class::StateMachine::Declarative
    __any__  => {},

    new      => { transitions => { _on_run      => 'running'  } },

    running  => { transitions => { on_hkd_stop => 'stopping' } },

    stopping => { jump => 'stopped',
                  transitions => { _on_done => 'stopped' },
                  ignore => [qw(on_hkd_stop)] },

    stopped  => { enter => '_on_stopped' };

sub new {
    my ($class, %opts) = @_;
    my $self = $class->SUPER::new(%opts);

    my $sysfs_root = delete $opts{sysfs_root} // '/sys';
    $sysfs_root =~ s|(?<=.)/+||; # remove any trailing slashes
    DEBUG "sysfs_root = ".$sysfs_root;
    $sysfs_root =~ /^\// or croak "sysfs_root must point to an absolute directory";
  
    my $platform_path = "$sysfs_root/devices/platform";

    opendir my $vhci , $platform_path or croak "Can't open vhci_hcd platform directory";
    my %hubs = map { $_ => -1 } grep { /vhci_hcd.(\d+)/ } readdir( $vhci );

    my $devicefs = $self->_cfg('path.storage.devicefs');
    unless ( -d $devicefs ){
      mkdir $devicefs or croak "Can't create directory structure: $devicefs";
    }

    # Rebuild hub assignments from devicefs so that a HKD restart with VMs
    # still running does not hand out a hub that is already bind-mounted
    # into a running container (same pattern as DeviceMonitor::BUILD).
    opendir my $dfs, $devicefs or croak "Can't open devicefs directory: $devicefs";
    foreach my $entry ( readdir($dfs) ) {
        my ($vm_id) = $entry =~ /^QVD-(\d+)$/ or next;
        opendir my $vm_dir, "$devicefs/$entry" or next;
        foreach my $hub ( readdir($vm_dir) ) {
            next unless exists $hubs{$hub};
            if ( $hubs{$hub} != -1 ) {
                WARN "Hub $hub claimed by both VM $hubs{$hub} and VM $vm_id in $devicefs, keeping VM $vm_id";
            }
            INFO "Recovered assignment of hub $hub to VM $vm_id from $devicefs";
            $hubs{$hub} = $vm_id;
        }
        closedir $vm_dir;
    }
    closedir $dfs;

    DEBUG "VHCI Handler launched with: " . ( keys %hubs ) . " hubs";
    $self->{hubs} = \%hubs;

    $self;
}

sub reserve_vhci_hub {
    my ($self, $vm_id ) = @_;
    my $dir = $self->_cfg('path.storage.devicefs') . "/QVD-$vm_id";
    my $pick;

    # If this VM already holds a hub (e.g. a stale assignment recovered
    # from devicefs at startup), release it first so it can be reassigned
    # cleanly: a VM cannot be starting twice, so the old assignment is
    # necessarily stale at this point
    foreach my $hub ( keys %{$self->{hubs}} ){
        if ($self->{hubs}->{$hub} == $vm_id){
            DEBUG "Releasing stale assignment of hub $hub to vm $vm_id before reassigning";
            $self->{hubs}->{$hub} = -1;
        }
    }

    # find free port
    foreach my $hub ( keys %{$self->{hubs}} ){
        if ($self->{hubs}->{$hub} == -1){
            $pick = $hub;
            last;
        }
    }

    unless (defined $pick) {
        croak "No free vhci hub available for VM $vm_id (all " . ( keys %{$self->{hubs}} ) . " hubs in use)";
    }

    # Clean just in case
    if (-d $dir) {
        rmtree $dir;
        -d $dir and croak "Can't clean directory structure: $dir";
    }

    # Create directory (the hub is not marked as assigned yet, so a
    # failure here does not leak it)
    mkdir $dir or croak "Can't create directory structure: $dir: $!";
    mkdir $dir."/".$pick or croak "Can't create directory structure: $dir/$pick: $!";

    # Assign port to vm
    $self->{hubs}->{$pick} = $vm_id;
    DEBUG "Assigned $pick to vm $vm_id";

    return ($dir,$pick);
}

sub release_vhci_hub {
    my ($self, $vm_id) = @_;
    my $dir = $self->_cfg('path.storage.devicefs') . "/QVD-$vm_id";
    my $pick;

    # Find assigned hub and release it first: the logical release must not
    # be skipped because of a filesystem cleanup error, otherwise the hub
    # stays marked as busy forever
    foreach my $hub ( keys %{$self->{hubs}} ){
        if ($self->{hubs}->{$hub} == $vm_id){
            $pick = $hub;
            last;
        }
    }

    if (defined $pick) {
        $self->{hubs}->{$pick} = -1;
        DEBUG "Released $pick from vm $vm_id";
    }
    else {
        DEBUG "No vhci hub was assigned to vm $vm_id, nothing to release";
    }

    # Cleanup
    if (-d $dir) {
        rmtree $dir;
        -d $dir and croak "Can't clean directory structure: $dir";
    }

    return 1;

}

1;
