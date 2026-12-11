#!/bin/sh

export PERL5OPT='-Mlib::glob=*/lib'

for i in */bin; do PATH=$i:$PATH; done
export PATH

set -x

qvd-deploy-db.pl --force >/tmp/sample-init.log 2>&1|| exit 1;

# Certificado autofirmado de prueba, generado al vuelo
SSL_DIR=$(mktemp -d)
openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 60 -subj "/CN=QVD Test" \
	-keyout "$SSL_DIR/server-key.pem" -out "$SSL_DIR/server-cert.pem" 2>/dev/null || exit 1
qvd-admin.pl config ssl key=$SSL_DIR/server-key.pem cert=$SSL_DIR/server-cert.pem
qvd-admin.pl config set vm.network.ip.start=10.1.0.30

qvd-admin.pl host add name=node1 address=127.0.0.1

qvd-admin.pl osf  add name=foo1
qvd-admin.pl di   add osf_id=1 path=/var/lib/qvd/storage/staging/demo-ubuntu-gnome.img
qvd-admin.pl user add login=demo password=foo
qvd-admin.pl vm   add name=demo-1 user=demo osf=foo1

