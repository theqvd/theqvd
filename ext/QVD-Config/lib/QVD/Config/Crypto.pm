package QVD::Config::Crypto;

our $VERSION = '0.01';

use warnings;
use strict;

use Crypt::AuthEnc::GCM qw(gcm_encrypt_authenticate gcm_decrypt_verify);
use Crypt::PRNG qw(random_bytes);
use MIME::Base64 qw(encode_base64 decode_base64);

use Exporter qw(import);
our @EXPORT_OK = qw(
    generate_master_key
    load_master_key
    encrypt_value
    decrypt_value
    is_encrypted
    is_sensitive_key
);

# Issue #16/#5963-cifrado: cifrado simetrico AES-256-GCM (autenticado) de
# valores sensibles de configuracion (bind password LDAP, etc.), con clave
# maestra local fuera de la base de datos. Formato versionado para permitir
# convivencia con valores en claro no migrados y evolucionar el algoritmo:
#
#   {QVDENC1}base64( nonce[12] || tag_GCM[16] || ciphertext )

use constant PREFIX      => '{QVDENC1}';
use constant NONCE_BYTES => 12;
use constant TAG_BYTES   => 16;
use constant DEFAULT_KEY_PATH => '/etc/qvd/secret.key';

# Lista estatica de patrones de "clave sensible" - claves de configuracion
# cuyo valor debe cifrarse en BD y redactarse en logs. Candidata a migrar a
# metadato de tipo cuando exista #17 (tipo de dato "password" en el modelo
# de configuracion).
my @SENSITIVE_KEY_PATTERNS = (
    qr/\.bindpass$/,
    qr/password/i,
    qr/\.secret$/,
);

sub is_sensitive_key
{
    my ($key) = @_;
    return 0 unless defined $key;
    for my $re (@SENSITIVE_KEY_PATTERNS) {
        return 1 if $key =~ $re;
    }
    return 0;
}

sub generate_master_key
{
    my (%opts) = @_;
    my $path = $opts{path} // DEFAULT_KEY_PATH;

    return if -e $path;

    my $key = random_bytes(32);
    open(my $fh, '>', $path) or die "No se pudo crear $path: $!";
    binmode $fh;
    print $fh $key;
    close $fh;
    chmod 0600, $path;
    return $key;
}

{
    my $_cached_key;
    my $_cached_path = '';

    sub load_master_key
    {
        my (%opts) = @_;
        my $path = $opts{path} // DEFAULT_KEY_PATH;

        if (defined $_cached_key && $_cached_path eq $path) {
            return $_cached_key;
        }

        open(my $fh, '<', $path) or die "No se pudo leer la clave maestra $path: $!";
        binmode $fh;
        local $/;
        my $key = <$fh>;
        close $fh;

        die "Clave maestra en $path tiene un tamano invalido (" . length($key) . " bytes, se esperaban 32)"
            unless length($key) == 32;

        $_cached_key = $key;
        $_cached_path = $path;
        return $key;
    }
}

sub is_encrypted
{
    my ($value) = @_;
    return defined($value) && index($value, PREFIX) == 0;
}

sub encrypt_value
{
    my ($plaintext, %opts) = @_;
    return $plaintext unless defined $plaintext;

    my $key   = $opts{key} // load_master_key(%opts);
    my $nonce = random_bytes(NONCE_BYTES);

    my ($ciphertext, $tag) = gcm_encrypt_authenticate('AES', $key, $nonce, '', $plaintext);

    return PREFIX . encode_base64($nonce . $tag . $ciphertext, '');
}

sub decrypt_value
{
    my ($value, %opts) = @_;
    return $value unless is_encrypted($value);

    my $key = $opts{key} // load_master_key(%opts);
    my $raw = decode_base64(substr($value, length(PREFIX)));

    my $nonce      = substr($raw, 0, NONCE_BYTES);
    my $tag        = substr($raw, NONCE_BYTES, TAG_BYTES);
    my $ciphertext = substr($raw, NONCE_BYTES + TAG_BYTES);

    my $plaintext = gcm_decrypt_verify('AES', $key, $nonce, '', $ciphertext, $tag);

    die "Fallo de autenticacion GCM al descifrar valor de configuracion (clave maestra incorrecta o valor manipulado)"
        unless defined $plaintext;

    return $plaintext;
}

1;

__END__

=head1 NAME

QVD::Config::Crypto - Cifrado de valores sensibles de configuracion QVD

=head1 SYNOPSIS

    use QVD::Config::Crypto qw(encrypt_value decrypt_value is_encrypted is_sensitive_key);

    my $encrypted = encrypt_value('s3cr3t');
    # => "{QVDENC1}base64(...)"

    is_encrypted($encrypted);        # => 1
    decrypt_value($encrypted);       # => 's3cr3t'

    is_sensitive_key('auth.ldap.bindpass'); # => 1

=head1 DESCRIPTION

Cifrado simetrico AES-256-GCM autenticado, con clave maestra local en
C</etc/qvd/secret.key> (32 bytes, permisos 0600), fuera de la base de
datos. Los valores cifrados llevan un prefijo versionado C<{QVDENC1}>
que permite convivencia con valores en claro no migrados.

No protege frente a un atacante con acceso root al nodo (quien lee
C<secret.key> descifra todo). El objetivo es proteger backups de base
de datos, replicas read-only, logs filtrados y volcados de
configuracion.

=cut
