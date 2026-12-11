[English](README.md) · Español

# QVD (Quality Virtual Desktop)

QVD es una solución de VDI (infraestructura de escritorios virtuales) de código abierto para Linux. Los usuarios disponen de escritorios Linux que se ejecutan en contenedores LXC en el servidor y se conectan a ellos desde clientes nativos (Linux, Windows, macOS) o desde un navegador web.

Esta rama, `QVD-4.5`, contiene el código fuente del servidor de QVD de la **serie 4.x**. La versión actual es la **4.5.2** («Virtual Tyrell»).

## Plataformas compatibles (servidor 4.5.2)

- Rocky Linux 8, 9 y 10
- Ubuntu 22.04 LTS, 24.04 LTS y 26.04 LTS
- Red Hat Enterprise Linux 10 (paquetes para clientes con suscripción de soporte)

## Instalación y documentación

- Descargas y repositorios de paquetes: <https://www.theqvd.com/download>
- Guía de instalación de QVD 4.5.2 (en inglés): <https://docs.theqvd.com/docs/en/4.5/QVDInstallationGuide452.html>
- Código fuente del cliente: <https://github.com/theqvd/qvd-client-qt>
- Notas de la versión: <https://www.theqvd.com/blog/qvd-4-5-virtual-tyrell-released>

QVD está pensado para instalarse a partir de los paquetes firmados. Este repositorio es el código fuente con el que se construyen esos paquetes.

## Estructura del repositorio

| Directorio | Contenido |
|------------|-----------|
| `ext`      | Módulos Perl y herramientas del núcleo de QVD (HKD, L7R, VMA, API, administración) |
| `wat`      | Herramienta de administración web (WAT) |
| `up`       | Portal de usuario |
| `helpers`  | Componentes auxiliares del cliente y de la VMA (USB/IP) |
| `nx`       | Parches del protocolo NX |
| `cups`     | Soporte de impresión |
| `windows`  | Utilidades del cliente de Windows e instalador |
| `misc`     | Herramientas de pruebas de carga |
| `doc`      | Notas de documentación |

## Ramas

- `QVD-4.5`: servidor 4.5.x (predeterminada).
- `QVD-4.3`, `QVD-4.2`, `QVD-3`: series anteriores.

Desde la 4.5.1, cada versión de QVD se publica como un único commit sobre el anterior, con su propia etiqueta (por ejemplo `QVD-4.5.2`) y una release en GitHub.

## Licencia

QVD es software libre, publicado bajo la [Licencia Pública General de GNU versión 3](LICENSE). Los componentes de terceros conservan sus propias licencias.

## Soporte

Soporte comercial, suscripciones y formación: <https://www.theqvd.com>. Para comunicar un problema de seguridad, consulta [SECURITY.md](SECURITY.md). Para contribuir, consulta [CONTRIBUTING.md](CONTRIBUTING.md).
