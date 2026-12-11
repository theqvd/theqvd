# IMPORTANT: if you delete this file your app will not work as
# expected.  you have been warned
#use inc::Module::Install;
use strict;
use warnings;
use Module::Build;

my $vma_dst;
if ( -f '/etc/debian_version' ) {
    $vma_dst = '/etc/default' ;
}
else {
    $vma_dst = '/etc/sysconfig';
    my $output = `sed 's|/etc/default/qvd-vma|/etc/sysconfig/qvd-vma|' etc/systemd/system/qvd-vma.service`;
    open my $fh, '>', 'etc/systemd/system/qvd-vma.service' or die $!;
    print $fh $output;
    close $fh;
}


my $SUF_VERSION = "";
if  ( defined $ENV{BUILD_NUMBER} ) {
    $SUF_VERSION = '.' . $ENV{BUILD_NUMBER} ;
}

my $build = Module::Build->new(
    module_name      => 'QVD::VMA',
    dist_author      => 'QVD Team <qvd@qindel.com',
    dist_version     => '3.5'.$SUF_VERSION,
    dist_abstract    => 'QVD::VMA - QVD Virtual Machine Agent',
    license          => 'gpl',

    PL_files         => {},
    pl_files         => [ glob('script/*') ],

    configure_requires => {
        'Module::Build'                      => 0.38
    },

    requires => {
		'App::Daemon' => 0,
		'Config::Properties' => 0,
        'QVD::Config' => 0,
        'QVD::Config::Core' => 0,
        'QVD::Log' => 0,
        'QVD::HTTP::Headers' => 0,
		'QVD::HTTP::StatusCodes' => 0,
		'QVD::HTTPD' => 0,
        'QVD::SimpleRPC::Server' => 0,
        'Linux::USBIP' => 0,
    },
    etc_files=> {
        "etc/vma_defaults.conf"                            => "$vma_dst/qvd-vma",
        "etc/vma.conf"                                     => "/etc/qvd/vma.conf",
        "etc/udev/rules.d/05-qvd.rules"                    => "/etc/udev/rules.d/05-qvd.rules",
        "etc/polkit-1/rules.d/51-qvd.rules"                => "/etc/polkit-1/rules.d/51-qvd.rules",
        "etc/polkit-1/localauthority/50-local/52-qvd.pkla" => "/etc/polkit-1/localauthority/50-local/52-qvd.pkla",
        "etc/systemd/system/qvd-vma.service"               => "/etc/systemd/system/qvd-vma.service",
    },
    install_path => { 'etc' => '/etc' },
);


foreach my $ext (qw(fb tt png jar css gif js zip ico etc conf)) {
    $build->add_build_element($ext);
}

$build->create_build_script();
