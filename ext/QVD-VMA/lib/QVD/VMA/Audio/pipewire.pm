package QVD::VMA::Audio::pipewire;

use QVD::Log;
use QVD::Config qw(cfg);
use File::Pid;
use IO::Socket::INET;
use POSIX ();
use strict;
use warnings;

use parent qw(QVD::VMA);


sub pipewire_socket_path {
    my ($self) = @_;
    return "/run/user/1000/pulse/native";
}

sub start {
    my ($self) = @_;
    my $status = $self->status;

    if ($status eq "running") {
        DEBUG "PipeWire is already running.";
        return 1;
    } else {
        DEBUG "PipeWire is not running. Attempting to start.";
    }

    DEBUG "Starting PipeWire service";
    $self->setup() or ERROR "Failed to set up PipeWire";

    return 1;
}

sub setup {
    my ($self) = @_;
    my $port = $self->{port};
    my $user = $self->{user};

    INFO "Starting PipeWire on port $port, user $user";

    eval {    
        my @cmd = ("systemctl", "--machine=$user@.host", "--user", "start", "pipewire.service");

        _bgrun({ user => $user }, @cmd) or do {
            ERROR "Failed to start PipeWire service: $!";
            return undef;
        };
        
        my @pipewire_sink   = ("sink_name=QVD_Audio", "server=tcp:127.0.0.1:$port", "sink=\@DEFAULT_SINK\@");
        my @pipewire_source = ("source_name=QVD_Microphone", "server=tcp:127.0.0.1:$port", "source=\@DEFAULT_SOURCE\@");

        _bgrun({ user => $self->{user} }, "pactl", "--server=unix:" . $self->pipewire_socket_path, "load-module", "module-tunnel-sink", @pipewire_sink);
        _bgrun({ user => $self->{user} }, "pactl", "--server=unix:" . $self->pipewire_socket_path, "load-module", "module-tunnel-source", @pipewire_source);
    };

    if ( $@ ) {
        ERROR "Error while starting PipeWire: $@";
        return undef;
    }

    return 1;
}

sub stop {
    my ($self) = @_;
    my $status = $self->status;
    my $user = $self->{user};
    
    if ($status eq "running") {
        DEBUG "PipeWire is running, stopping.";
    
        eval {
            my @cmd = ("systemctl", "--machine=$user@.host", "--user", "stop", "pipewire.service");
            _bgrun({ user => $self->{user} }, @cmd) or do {
                ERROR "Failed to stop PipeWire service: $!";
                return undef;
            };
        };
    
        if ( $@ ) {
            ERROR "Error while stopping PipeWire: $@";
            return undef;
        }
    } else {
        DEBUG "PipeWire is not running, not stopping.";
    }

    return 1;
}

sub suspend {
    my ($self) = @_;
    my $status = $self->status;
    my $user = $self->{user};
    my $port = $self->{port};

    if ($status eq "running") {
        DEBUG "PipeWire is running, suspending.";
     
        eval {
            DEBUG "Suspending PipeWire service";

            my @pipewire_sink   = ("sink_name=QVD_Audio", "server=tcp:127.0.0.1:$port", "sink=\@DEFAULT_SINK\@");
            my @pipewire_source = ("source_name=QVD_Microphone", "server=tcp:127.0.0.1:$port", "source=\@DEFAULT_SOURCE\@");

            _bgrun({ user => $self->{user} }, "pactl", "--server=unix:" . $self->pipewire_socket_path, "unload-module", "module-tunnel-sink", @pipewire_sink);
            _bgrun({ user => $self->{user} }, "pactl", "--server=unix:" . $self->pipewire_socket_path, "unload-module", "module-tunnel-source", @pipewire_source);
        };
    
        if ( $@ ) {
            ERROR "Error while suspending PipeWire: $@";
            return undef;
        }
    } else {
        DEBUG "PipeWire is not running, not suspending";
    }

    return 1;
}

sub resume {
    my ($self) = @_;
    my $status = $self->status;
    my $user = $self->{user};
    my $port = $self->{port};

    if ($status eq "running") {
        DEBUG "PipeWire is running, resuming.";
     
        eval {
            DEBUG "Resuming PipeWire service";

            my @pipewire_sink   = ("sink_name=QVD_Audio", "server=tcp:127.0.0.1:$port", "sink=\@DEFAULT_SINK\@");
            my @pipewire_source = ("source_name=QVD_Microphone", "server=tcp:127.0.0.1:$port", "source=\@DEFAULT_SOURCE\@");

            _bgrun({ user => $self->{user} }, "pactl", "--server=unix:" . $self->pipewire_socket_path, "load-module", "module-tunnel-sink", @pipewire_sink);
            _bgrun({ user => $self->{user} }, "pactl", "--server=unix:" . $self->pipewire_socket_path, "load-module", "module-tunnel-source", @pipewire_source);
        };
    
        if ( $@ ) {
            ERROR "Error while resuming PipeWire: $@";
            return undef;
        }
    } else {
        DEBUG "PipeWire is not running, not resuming";
    }

    return 1;
}

sub status {
    my ($self) = @_;
    my $status;
    
     # stderr goes to the same pipe so systemctl errors reach the log
     my $output = '';
     my $pid = open(my $fh, '-|');
     unless (defined $pid) {
         ERROR "Can't run systemctl: fork failed: $!";
         return undef;
     }
     unless ($pid) {
         open STDERR, '>&', \*STDOUT;
         { exec 'systemctl', "--machine=$self->{user}\@.host", '--user', 'is-active', 'pipewire.service' }
         syswrite STDOUT, "exec systemctl failed: $!\n";
         POSIX::_exit(127);
     }
     {
         local $/;
         $output = <$fh> // '';
     }
     close $fh;
     chomp($output);
     my ($state) = $output =~ /([^\n]*)\z/;

     if ($state eq "active") {
         $status = "running";
     } elsif ($state eq "inactive") {
         $status = "stopped";
     } else {
         ERROR "Unexpected output from systemctl: $output";
         return undef;
     }

    return $status;
}

sub _bgrun {
    # Llamada como funcion: _bgrun({ user => ... }, @cmd). La envoltura anterior la pasaba como metodo a
    # QVD::VMA::Impl, que recibia el objeto en lugar de las opciones: el usuario se perdia y el servicio de
    # audio arrancaba como root, fuera del alcance de las aplicaciones de la sesion (sin sonido).
    my ($opts, @cmd) = @_;
    return QVD::VMA::Impl::_bgrun($opts, @cmd);
}


1;
