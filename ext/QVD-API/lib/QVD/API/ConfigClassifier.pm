package QVD::API::ConfigClassifier;
use  5.010;
use strict;
use warnings;

use Exporter qw(import);
our @EXPORT = qw(is_hidden_config is_password_config);

# This class provides a classifier for the default configuration

my @hidden_regex = ("vma\.", "internal\.", "client\.", "database\.");

my $HIDDEN_TOKENS = sprintf('^(%s)', join("|", (@hidden_regex)));
my $EVERY_TOKEN = '.*'; # Matches everything
my $NO_TOKEN = 'a^'; # Matches nothing

# Returns 1 if the configuration key is a hidden token or
# 0 otherwise
sub is_hidden_config {
    my ($key) = @_;

    my $regex = $HIDDEN_TOKENS;

    return ($key =~ /$regex/) ? 1 : 0;
}

# Issue #17: concepto de "clave de configuracion de tipo password" -
# claves cuyo valor no debe mostrarse en claro al administrador (usado
# por #20 para enmascarar en el WAT/qa4). Misma lista de patrones que
# QVD::Config::Crypto::is_sensitive_key (issue #16, cifrado en BD) -
# duplicada deliberadamente para no acoplar esta rama a la de #16
# mientras esa MR no este en master; unificar en un solo sitio cuando
# #16 se fusione.
my @password_regex = ('\.bindpass$', 'password', '\.secret$');
my $PASSWORD_TOKENS = join("|", @password_regex);

# Returns 1 if the configuration key should be treated as a password
# (masked in admin-facing listings) or 0 otherwise
sub is_password_config {
    my ($key) = @_;
    return 0 unless defined $key;

    return ($key =~ /$PASSWORD_TOKENS/i) ? 1 : 0;
}

1;
