package QVD::UP::H5GW::LocalSessionManager;
use strict;
use warnings;

# #6103: cada sesión HTML5 es una instancia de qvd-h5gw@.service (Xvfb +
# qvdclient + x11vnc en un socket unix), sin motor de contenedores. Sustituye
# a QVD::UP::H5GW::DockerManager.

use Fcntl qw(O_WRONLY O_CREAT O_EXCL);
use File::Path qw(make_path);

my $UNIT     = 'qvd-h5gw';
my $ENV_DIR  = '/run/qvd/h5gw';    # parámetros (token incluido), solo root
my $RUN_DIR  = "/run/$UNIT";       # RuntimeDirectory de cada instancia

sub unit_name   { "$UNIT\@$_[1].service" }
sub socket_path { "$RUN_DIR/$_[1]/vnc.sock" }

# Escribe el EnvironmentFile de la instancia y la arranca. Devuelve undef si
# todo va bien o un mensaje de error.
sub start {
    my ($class, $id, $env) = @_;

    make_path($ENV_DIR, { mode => 0700 });
    chmod 0700, $ENV_DIR;
    my $file = "$ENV_DIR/$id.env";
    sysopen(my $fh, $file, O_WRONLY|O_CREAT|O_EXCL, 0600)
        or return "Cannot create $file: $!";
    print $fh "$_=$env->{$_}\n" for sort keys %$env;
    close $fh or return "Cannot write $file: $!";

    # Type=simple: systemctl vuelve en cuanto el proceso está lanzado
    if (system('systemctl', 'start', $class->unit_name($id)) != 0) {
        unlink $file;
        return "systemctl start " . $class->unit_name($id) . " failed ($?)";
    }
    return undef;
}

sub stop {
    my ($class, $id) = @_;
    system('systemctl', 'stop', '--no-block', $class->unit_name($id));
    unlink "$ENV_DIR/$id.env";
}

sub is_active {
    my ($class, $id) = @_;
    return system('systemctl', 'is-active', '--quiet', $class->unit_name($id)) == 0;
}

1;
