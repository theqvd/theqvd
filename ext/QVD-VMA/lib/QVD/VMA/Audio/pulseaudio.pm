package QVD::VMA::Audio::pulseaudio;

use QVD::Log;
use QVD::Config qw(cfg);
use File::Pid;
use IO::Socket::INET;
use strict;
use warnings;

use parent qw(QVD::VMA);

sub start {
    my ($self) = @_;
    DEBUG "Starting PulseAudio service";
    my $pid = $self->setup($self->{port}, $self->{user}, $self->{compression}) or
       ERROR "Failed to set up PulseAudio";

    return $pid;
}

sub setup {
    my ($self, $port, $user, $compression) = @_;
    my $proc;
    my $pulse_conf = cfg('internal.vma.pulseaudio.config');

    INFO "Starting PulseAudio on port $port, user $user";

    # Make sure that we don't break the session if something goes wrong here.
    eval {
        my ($buf, $ofh, $ifh);
        my $packaged_pulse_conf = cfg('path.qvd.etc') . "/pulse/default.pa";
        
        DEBUG "Reading $packaged_pulse_conf";
        if (!open($ifh, '<', $packaged_pulse_conf) ) {
            ERROR "Failed to open $packaged_pulse_conf: $!";
            return undef;
        }

        local $/;
        undef $/;
        $buf = <$ifh>;
        close $ifh;

        # qvd-pulseaudio 12.1 trae "load-module module-loopback" sin origen ni destino: une la fuente por
        # defecto (el microfono del cliente) con la salida por defecto (sus altavoces) y el usuario se oye.
        $buf =~ s/^(\s*load-module\s+module-loopback\b.*)$/# $1  (desactivado por la VMA: eco del microfono)/mg;

        DEBUG "Writing $pulse_conf";
        if (!open($ofh, '>', $pulse_conf)) {
            ERROR "Failed to create $pulse_conf: $!";
            return undef;
        }

        print $ofh "$buf\n";
        print $ofh "load-module module-tunnel-sink-new sink_name=QVD_Audio " .
                   "server=tcp:127.0.0.1:$port sink=\@DEFAULT_SINK\@";
        if ( $compression ) {
            print $ofh " compression=opus";
            DEBUG "Audio compression enabled";
        }

        # Load pulseaudio module for input sound (microphone).
        print $ofh "\n";
        print $ofh "load-module module-tunnel-source-new source_name=QVD_Microphone " .
                   "server=tcp:127.0.0.1:$port";

        print $ofh "\n";
        close $ofh;

        my @cmd = (cfg('path.qvd.bin') . "/pulseaudio",
                   "-vv", "--log-target=file:/tmp/qvd-pulseaudio-$user.log",
                   "-n", "-F", $pulse_conf, "--exit-idle-time", "-1");

        INFO "Executing PulseAudio";
        DEBUG "Arguments: " . join(' ', @cmd);

        $proc = _bgrun({ user => $user }, @cmd);

        if (!$proc) {
            ERROR "Failed to start pulseaudio: $!";
            return undef;
        } else {
           my $file = cfg('path.qvd.etc') . "/pulse/pid";
           my $pidfile = File::Pid->new({ 
               file => $file,
               pid => $proc, 
            });
            $pidfile->write or ERROR "Failed to write PulseAudio PID file: $!";
            DEBUG "PulseAudio started with PID $proc, PID file created at $file";
	    }
    };

    if ( $@ ) {
        ERROR "Error while starting PulseAudio: $@";
        return undef;
    }

    return $proc;
}

sub stop {
    my ($self) = @_;
    DEBUG "Stopping PulseAudio service";
    my $file = cfg('path.qvd.etc') . "/pulse/pid";
    my $pidfile = File::Pid->new({ file => $file });

    if (my $pid = $pidfile->running) {
        DEBUG "Killing PulseAudio process with pid: $pid";
        kill 'TERM', $pid;
        $pidfile->remove or ERROR "Failed to remove PulseAudio PID file: $!";
        DEBUG "PulseAudio stopped and PID file removed";
    } else {
        DEBUG "PulseAudio process is not running.";
    }
}

sub suspend {
    my ($self) = @_;
    my $state = $self->status();
    my $user = $self->{user};

    if ( $state eq "running" ) {
        DEBUG "Suspending PulseAudio for user $user";
        _bgrun({user => $user}, "pacmd", "unload-module", "module-tunnel-sink-new");
        _bgrun({user => $user}, "pacmd", "unload-module", "module-tunnel-source-new");
    } else {
        DEBUG "PulseAudio is not running, not suspending";
	}
}

sub resume {
    my ($self) = @_;
    my $state = $self->status();
    my $user = $self->{user};
    my $port = $self->{port};
    my $compression = $self->{compression};

    if ( $state eq "running" ) {
        DEBUG "Resuming PulseAudio for user $user";
        my @sink_args = ("sink_name=QVD_Audio", "server=tcp:127.0.0.1:$port");
        my @source_args = ("source_name=QVD_Microphone", "server=tcp:127.0.0.1:$port");
        
        if ( $compression ) {
             DEBUG "Audio compression enabled, using compression for the audio sink";
             push @sink_args, "compression=opus";
        }

        DEBUG "PulseAudio already running, reestablishing channel";
        _bgrun({user => $user}, "pacmd", "load-module", "module-tunnel-sink-new", @sink_args);
        _bgrun({user => $user}, "pacmd", "load-module", "module-tunnel-source-new", @source_args);
    } else {
        DEBUG "PulseAudio is not running, starting it";
        $self->start();
    }
}

sub status {
    my ($self) = @_;
    my $file = cfg('path.qvd.etc') . "/pulse/pid";
    my $pidfile = File::Pid->new({ file => $file });
    my $status = "stopped";
    
    if (-e $file) {
        if (my $pid = $pidfile->running)  {
            DEBUG "PulseAudio process with pid: $pid is still alive.";
            $status = "running";
        } else {
            DEBUG "PulseAudio process is dead.";
        }
    } else {
        DEBUG "PulseAudio PID file does not exist.";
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

__END__

=head1 NAME

QVD::VMA::Audio::PulseAudio - The QVD Virtual Machine Agent's PulseAudio backend implementation.
=head1 SYNOPSIS

    use QVD::VMA::Audio::PulseAudio;

    my $audio = QVD::VMA::Audio->new(
                                port        => 7100, 
                                user        => 'usuario', 
                                compression => 1,
                                backend     => 'pulseaudio',
                            );
    $audio->start();
    $audio->suspend();
    $audio->resume();
    $audio->stop();

=head1 DESCRIPTION

The VMA runs on virtual machines and implements an RPC interface to control
audio services via PulseAudio.

=over

=item start

Starts the PulseAudio service.

=item stop

Stops the PulseAudio service.

=item suspend

Suspends the PulseAudio service.

=item resume

Resumes the PulseAudio service. If the service is not running, it will be started.

=item status

Returns the current status of the PulseAudio service, either "running" or "stopped".

=back

=head1 AUTHORS

The QVD Team E<lt>qvd@qindel.comE<gt>

=head1 COPYRIGHT

Copyright 2009-2026 by Qindel Formacion y Servicios S.L.
