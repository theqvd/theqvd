package QVD::Client::SSO;
use QVD::Config::Core;
use QVD::Log;
use strict;
use warnings;

# Punto de extensión genérico de SSO del cliente. No incluye ningún proveedor:
# los proveedores se instalan aparte como QVD::Client::SSO::<Nombre>.

# Devuelve el objeto del proveedor configurado en client.sso.provider, o
# undef si no hay proveedor, si el nombre no es válido o si el módulo no está
# instalado (en cuyo caso el cliente sigue con el usuario y contraseña de siempre).
sub load {
    my ($class, %params) = @_;

    my $name = core_cfg('client.sso.provider', 0);
    return undef unless defined $name && length $name;

    unless ($name =~ /^[A-Za-z0-9_]+\z/) {
        ERROR "client.sso.provider tiene un nombre no válido, se ignora el SSO";
        return undef;
    }

    my $module = "QVD::Client::SSO::$name";
    unless (eval "require $module; 1") {
        ERROR "Proveedor de SSO '$name' configurado pero no se puede cargar $module ".
              "(¿está instalado el paquete del proveedor?), se ignora el SSO: $@";
        return undef;
    }

    my $obj = eval { $module->new(%params) };
    unless ($obj) {
        WARN "El proveedor de SSO '$name' no se ha podido inicializar, se ignora el SSO".
             ($@ ? ": $@" : "");
        return undef;
    }
    return $obj;
}

# Atajo: carga el proveedor y le pide las credenciales. Devuelve
# ($usuario, $password), o la lista vacía si no hay SSO o el proveedor falla.
sub credentials {
    my ($class, %params) = @_;

    my $obj = $class->load(%params) or return;
    my @cred = eval { $obj->start() };
    if ($@) {
        ERROR "El proveedor de SSO ha fallado: $@";
        return;
    }
    unless (@cred) {
        WARN "El proveedor de SSO no ha devuelto credenciales, se usa el usuario y contraseña normales";
    }
    return @cred;
}

1;

__END__

=head1 NAME

QVD::Client::SSO - Punto de extensión de SSO para el cliente QVD

=head1 DESCRIPTION

El cliente QVD no incluye ningún proveedor de SSO. Si la clave de
configuración C<client.sso.provider> está vacía (valor por defecto) el cliente
pide usuario y contraseña como siempre.

Si vale C<E<lt>NombreE<gt>> (solo C<[A-Za-z0-9_]>), se carga con C<require> el
módulo C<QVD::Client::SSO::E<lt>NombreE<gt>>. Si no está instalado, o falla al
cargarse o al construirse, se registra un error en el log y el cliente sigue
con el flujo normal de usuario y contraseña.

=head1 INTERFAZ DEL PROVEEDOR

Un proveedor es una clase C<QVD::Client::SSO::E<lt>NombreE<gt>> con:

=over

=item B<new(%params)>

Constructor. Devuelve el objeto, o un valor falso si no puede funcionar.
Lee su configuración propia con C<core_cfg($clave, 0)> (el segundo argumento
evita el C<die> si la clave no existe) y aplica él mismo sus valores por
defecto: las claves de un proveedor no se declaran en este núcleo.

=item B<start()>

Devuelve C<($usuario, $password)> si ha obtenido credenciales, o la lista
vacía si no (en ese caso el cliente muestra el formulario normal). Puede
lanzar una excepción; se captura y se trata como lista vacía.

=back

Si C<start()> devuelve credenciales, el cliente las rellena en el formulario,
deshabilita los campos y no guarda usuario ni contraseña recordados.

El fichero de usuario (C<~/.qvd/client.conf>) se carga después del de sistema
(C</etc/qvd/client.conf>) y puede sobrescribir C<client.sso.provider>.

=head1 METHODS

=over

=item QVD::Client::SSO->load(%params)

Devuelve el objeto del proveedor o C<undef>.

=item QVD::Client::SSO->credentials(%params)

Carga el proveedor y llama a C<start()>.

=back

=cut
