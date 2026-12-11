package QVD::VMA::Audio;

use strict;
use warnings;
use File::Spec;
use QVD::Log;

our $VERSION = '0.01';

sub new {
    my ($class, %params) = @_;
    my $self = {
        port        => $params{port},
        user        => $params{user},
        user_id     => $params{user_id},
        compression => $params{compression},
        backend     => $params{backend},
    };

    my $backend = $self->{backend};
    $backend =~ s/^\s+|\s+$//g;

    my $subclass .= "${class}::$backend";

    eval {
        if ($backend eq "pulseaudio") {
            require QVD::VMA::Audio::pulseaudio;
        }
        elsif ($backend eq "pipewire") {
            require QVD::VMA::Audio::pipewire;
        }
        else {
            DEBUG "Unknown backend: $backend";
        }

        bless $self, $subclass;
        DEBUG "Audio backend set to $backend";
    };

    if ($@) {
        DEBUG "Failed to load audio backend $subclass: $@";
        bless $self, $class;
    }

    return $self;
}

sub start {
    my ($self) = @_;
    INFO "Starting from Audio.pm";
}

sub resume {
    my ($self) = @_;
    INFO "Resuming from Audio.pm";
}

sub stop {
    my ($self) = @_;
    INFO "Stopping from Audio.pm";
}

sub suspend {
    my ($self) = @_;
    INFO "Suspending from Audio.pm";
}

sub status {
    my ($self) = @_;
    INFO "Status from Audio.pm";
}

1;
