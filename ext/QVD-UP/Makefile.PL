use strict;
use warnings;
use ExtUtils::MakeMaker;
# See lib/ExtUtils/MakeMaker.pm for details of how to influence
# the contents of the Makefile that is written.
WriteMakefile(
    NAME              => 'QVD::UP',
    AUTHOR            => 'The QVD Team <qvd@qindel.com>',
    VERSION	          => '4.0'.$ENV{BUILD_NUMBER},
    ABSTRACT          => 'QVD::UP',
    EXE_FILES         => [
        'bin/qvd-up-api.debrc.pl',
        'bin/qvd-up-api.initrc.pl',
        'bin/qvd-up-api.pl',
        'bin/qvd-h5gw-session'
    ],
    # #6103: etc/systemd/system/qvd-h5gw@.service y qvd-h5gw.slice se
    # instalan en /usr/lib/systemd/system (ver MY::postamble, #6250).
    # #6104: qvd-up-api.service se elimina (ver bin/system/) — deja de ser un
    # servicio systemd propio, se monta bajo /up en el proceso de qvd-api.pl.
    PREREQ_PM         => {
        'HTTP::BrowserDetect' => 0,
        'Mojo::ByteStream' => 0,
        'Mojo::JSON' => 0,
        'Mojo::Log' => 0,
        'Mojo::Pg' => 0,
        'Mojo::URL' => 0,
        'Mojo::UserAgent' => 0,
        'Mojolicious::Lite' => 0,
        'Mojolicious::Plugin::SetUserGroup' => 0,
        'MojoX::Session' => 0,
        'Moo' => 0,
        'MooX::Types::MooseLike::Base' => 0,
        'Session::Token' => 0,
        'Try::Tiny' => 0,
        'QVD::Config' => 0,
        'QVD::DB::Common' => 0,
        'QVD::DB::Simple' => 0,
        'QVD::UP::H5GW::LocalSessionManager' => 0,
        'QVD::UP::H5GW::SessionManager' => 0,
        'QVD::VMProxy' => 0,
        'List::MoreUtils' => 0,
    },
);

# #6250: en 4.5 el paquete (rpm y deb) se genera con lo que deja "make
# install" en DESTDIR, así que las units de la sesión HTML5 tienen que
# instalarse aquí para ir dentro de perl-QVD-UP.
sub MY::postamble {
    return <<'MAKE';
QVD_SYSTEMD_UNIT_DIR = /usr/lib/systemd/system
QVD_H5GW_UNITS = etc/systemd/system/qvd-h5gw@.service etc/systemd/system/qvd-h5gw.slice

install :: install_h5gw_units

install_h5gw_units :
	$(MKPATH) $(DESTDIR)$(QVD_SYSTEMD_UNIT_DIR)
	$(CP) $(QVD_H5GW_UNITS) $(DESTDIR)$(QVD_SYSTEMD_UNIT_DIR)/
	$(CHMOD) 644 $(DESTDIR)$(QVD_SYSTEMD_UNIT_DIR)/qvd-h5gw@.service $(DESTDIR)$(QVD_SYSTEMD_UNIT_DIR)/qvd-h5gw.slice
MAKE
}
