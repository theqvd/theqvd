#!/usr/bin/perl

use strict;
use warnings;

use IO::Socket::SSL;
use IO::Socket::Forwarder qw(forward_sockets);

# IO::Socket::SSL busca por defecto certs/server-cert.pem y certs/server-key.pem.
# Se pueden generar un par autofirmado de prueba con:
#   mkdir -p certs && openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 60 \
#       -subj /CN=localhost -keyout certs/server-key.pem -out certs/server-cert.pem
my $port = $ARGV[0] || 3333;

my $listener = IO::Socket::SSL->new(LocalPort => $port,
				    Proto => 'tcp',
				    Listen => 2,
				    ReuseAddr => 1)
    or die "unable to create socket" . IO::Socket::SSL::errstr();

while (1) {
    my $local = $listener->accept();
    my $nntp = IO::Socket::INET->new('news.gmane.org:nntp');
    forward_sockets($local, $nntp);
}


