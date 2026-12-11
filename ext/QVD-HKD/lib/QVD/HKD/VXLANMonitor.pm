package QVD::HKD::VXLANMonitor;

use strict;
use warnings;
use Carp;
use QVD::Log;
use QVD::HKD::Helpers qw(boolean_db2perl);

use parent qw(QVD::HKD::Agent);

use Class::StateMachine::Declarative
    __any__ => { advance => '_on_done',
                 transitions => { _on_error => 'idle',
                                  on_hkd_stop => 'stopped' } },

    new     => { transitions => { _on_run => 'idle' } },

    running => { enter => '_get_vxlan_peers',
	         before => { _on_done => '_update_vxlan_peers' } },

    idle    => { enter => '_set_timer',
                 transitions => { _on_timeout => 'running' } },

    stopped => { enter => '_on_stopped' };

sub new {
    my $class = shift;
    my $self = $class->SUPER::new(@_);
    $self;
}

sub _get_vxlan_peers {
    my $self = shift;
    DEBUG "Getting vxlan peers to be updated";
    $self->_query({save_to => 'peers'},
	          <<'EOQ', $self->{node_id}); 
select h.nat_address 
    from hosts as h, host_runtimes as hr 
    where h.id = hr.host_id 
      and hr.state='running' 
      and h.id != $1
EOQ
}

sub _update_vxlan_peers {
    my $self = shift;
    my $bridge = $self->_cfg('command.bridge');
    my $nat_iface = ($self->_cfg('vm.network.firewall.nat.iface'));
    my $vxlan_iface = $self->_cfg('vm.network.vxlan.iface');

    if (my $vxlan_peers = delete $self->{peers}) {
        foreach my $peer (@$vxlan_peers) {
            DEBUG "Updating vxlan peer address: $peer->{nat_address}";
            my @args_bridge = ("$bridge", "fdb", "append", "to", "00:00:00:00:00:00", "dst",  $peer->{nat_address}, "via", $nat_iface, "dev", $vxlan_iface);
            system(@args_bridge) == 0 or die "system @args_bridge failed: $?";
        }
    }
}

sub _set_timer {
    my $self = shift;
    my $delay = $self->_cfg('internal.hkd.agent.vxlan_monitor.delay');
    $self->_call_after($delay, '_on_timeout');
}

1;
