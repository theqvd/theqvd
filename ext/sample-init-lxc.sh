#!/bin/sh

export PERL5OPT='-Mlib::glob=*/lib'

for i in QVD*/bin; do PATH=$i:$PATH; done
export PATH

echo PATH=$PATH

set -x

# clean directories:
rm -Rf /var/lib/qvd/storage/*fs/*

mkdir -p /var/lib/qvd/storage
mkdir -p /var/lib/qvd/storage/basefs/

mkdir -p /var/log/qvd
mkdir -p /etc/qvd

mkdir -p /tmp/qvd/run
mkdir -p /tmp/qvd/log
mkdir -p /tmp/qvd/tmp

perl -S qvd-deploy-db.pl --force >/tmp/sample-init.log 2>&1|| exit 1;

# Certificado autofirmado de prueba, generado al vuelo
SSL_DIR=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 60 -subj "/CN=QVD Test" \
	-keyout "$SSL_DIR/server-key.pem" -out "$SSL_DIR/server-cert.pem" 2>/dev/null || exit 1
perl -S qvd-admin.pl config ssl key=$SSL_DIR/server-key.pem cert=$SSL_DIR/server-cert.pem
perl -S qvd-admin.pl config set vm.network.ip.start=10.1.0.30
perl -S qvd-admin.pl config set vm.network.netmask=255.255.0.0
perl -S qvd-admin.pl config set vm.network.gateway=10.1.0.1

perl -S qvd-admin.pl config set vm.hypervisor=lxc

perl -S qvd-admin.pl host add name=node1 address=10.1.0.2

perl -S qvd-admin.pl osf  add name=foo1
perl -S qvd-admin.pl di   add osf_id=1 path=/var/lib/qvd/storage/staging/container-good.tgz
perl -S qvd-admin.pl user add login=demo password=foo
perl -S qvd-admin.pl vm   add name=demo-1 user=demo osf=foo1
