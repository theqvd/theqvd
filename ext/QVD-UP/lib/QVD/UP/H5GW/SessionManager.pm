package QVD::UP::H5GW::SessionManager;
use Moo;
use MooX::Types::MooseLike::Base qw(:all);
use QVD::UP::H5GW::LocalSessionManager;
use QVD::Config;
use Mojo::IOLoop;
use Mojo::Log;
use Session::Token;

our $log = Mojo::Log->new(path => cfg('log.up.api.filename'));

has 'host'    => (is => 'ro', isa => Str, required => 1);
has 'port'    => (is => 'ro', isa => Int, required => 1);
has 'id'      => (is => 'rw', isa => AnyOf[Undef, Str], default => sub { return undef; } );

my $manager = 'QVD::UP::H5GW::LocalSessionManager';

# Arranca la sesión y llama a $cb->() cuando el socket VNC está listo, o a
# $cb->($error) si no se puede arrancar o no está listo a tiempo.
sub start_tunnel {
    my $self = shift;
    my $options = shift;
    my $cb = shift // sub {};

    # 16 caracteres: el usuario dinámico de la unit es h5gw-<id> (máx. 31)
    my $id = Session::Token->new(alphabet => ['0'..'9', 'a'..'f'], length => 16)->get;
    my $timeout = cfg('up.api.h5gw.timeout');

    my %env = (
        QVDHOST         => $self->host,
        QVDPORT         => $self->port,
        QVDVMID         => $options->{vm_id},
        QVDBEARER       => $options->{token},
        H5GW_RESOLUTION => $options->{resolution},
        H5GW_KB_LAYOUT  => $options->{kb_layout},
        H5GW_TIMEOUT    => $timeout,
    );

    $log->info("Starting HTML5 session $id for VM $options->{vm_id}");
    if (defined(my $err = $manager->start($id, \%env))) {
        $log->error("Cannot start HTML5 session $id: $err");
        return $cb->($err);
    }
    $self->id($id);

    my $socket = $manager->socket_path($id);
    # El script puede tardar hasta 10 s en tener Xvfb antes de esperar al
    # cliente $timeout s: margen para que el error venga de la sesión
    my $deadline = time + $timeout + 15;
    my $ticks = 0;
    my $timer;
    $timer = Mojo::IOLoop->recurring(0.5 => sub {
        my $loop = shift;
        my $err;
        if (!defined $self->id) {
            $err = "Session closed while starting";
        } elsif (-S $socket) {
            $log->debug("HTML5 session $id ready");
        } elsif (time > $deadline) {
            $err = "Timeout waiting for the session";
        } elsif (++$ticks % 4 == 0 and !$manager->is_active($id)) {
            $err = "Session ended while starting";
        } else {
            return;
        }
        $loop->remove($timer);
        if (defined $err) {
            $log->error("HTML5 session $id: $err");
            $self->stop_tunnel;
        }
        $cb->($err);
    });

    return 1;
}

sub stop_tunnel {
    my $self = shift;
    my $id = $self->id // return 1;
    $self->id(undef);
    $manager->stop($id);
    $log->debug("HTML5 session $id stopped");
    return 1;
}

sub socket_path {
    my $self = shift;
    return $manager->socket_path($self->id);
}

1;
