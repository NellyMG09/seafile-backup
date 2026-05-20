# Seafile Backup — Docker-Ready

Script Bash para respaldo nocturno de Seafile instalado de forma manual
(sin Docker), generando una estructura compatible con despliegue en Docker.

## ¿Qué hace?

1. Detiene los servicios `seafile` y `seahub`
2. Hace dump de las 3 bases de datos (`ccnet_server`, `seafile_server`, `seahub_db`)
3. Copia datos, seahub-data y configuración en una estructura `/shared`
   compatible con la imagen Docker oficial de Seafile
4. Parchea automáticamente los archivos de configuración para apuntar
   al hostname `db` (nombre del contenedor MariaDB en Docker Compose)
5. Empaqueta todo en `shared.tar.gz` con checksums SHA256
6. Elimina respaldos con más de 14 días
7. Reinicia los servicios al finalizar (incluso si ocurre un error)

## Estructura del respaldo generado

```
/backups/seafile/YYYYMMDD_HHMMSS/
├── db/
│   ├── ccnet_server.sql.gz
│   ├── seafile_server.sql.gz
│   └── seahub_server.sql.gz
├── shared.tar.gz        # árbol /shared listo para volumen Docker
├── MANIFEST.txt         # metadatos del respaldo
└── SHA256SUMS.txt       # checksums de verificación
```

## Requisitos

- Bash 4+
- `mysqldump`, `rsync`, `tar`, `gzip`, `flock`
- Acceso a los servicios `seafile` y `seahub` vía `systemctl`
- Usuario con permisos de lectura en `/srv/seafile-data`, `/srv/seahub-data` y `/srv/conf`

## Configuración

Editar la sección `CONFIG` al inicio del script:

| Variable | Descripción | Default |
|---|---|---|
| `BACKUP_BASE` | Directorio raíz de respaldos | `/backups/seafile` |
| `KEEP_DAYS` | Días de retención | `14` |
| `SRC_SEAFILE_DATA` | Ruta de datos de Seafile | `/srv/seafile-data` |
| `SRC_SEAHUB_DATA` | Ruta de datos de Seahub | `/srv/seahub-data` |
| `SRC_CONF` | Ruta de configuración | `/srv/conf` |
| `DOCKER_DB_HOSTNAME` | Hostname DB en Docker | `db` |

### Credenciales de base de datos

El script lee la contraseña desde la variable de entorno `SEAFILE_DB_PASS`
o desde `/root/.my.cnf` si la variable no está definida.

Crear `/root/.my.cnf` en el servidor:

```ini
[mysqldump]
user=seafile
password=tu_password
host=127.0.0.1
port=3306
```

```bash
chmod 600 /root/.my.cnf
```

## Instalación

```bash
# Copiar el script
cp seafile_docker_ready_backup.sh /usr/local/sbin/
chmod 750 /usr/local/sbin/seafile_docker_ready_backup.sh

# Programar ejecución nocturna con cron
crontab -e
```

Agregar la línea:
```
0 2 * * * /usr/local/sbin/seafile_docker_ready_backup.sh
```

## Logs

Los logs se guardan en `/var/log/seafile-backup/nightly_YYYY-MM-DD.log`.

Para monitorear la última ejecución:
```bash
tail -f /var/log/seafile-backup/nightly_$(date +%F).log
```

## Restauración con Docker

```bash
# 1. Extraer shared.tar.gz al volumen de Docker
tar -xzf shared.tar.gz -C /ruta/al/volumen/

# 2. Restaurar bases de datos
zcat db/ccnet_server.sql.gz    | mysql -u root -p ccnet_server
zcat db/seafile_server.sql.gz  | mysql -u root -p seafile_server
zcat db/seahub_server.sql.gz   | mysql -u root -p seahub_server

# 3. Levantar el stack
docker compose up -d
```

## Seguridad

- Lock con `flock` para evitar ejecuciones paralelas
- Servicios reiniciados automáticamente aunque el script falle (`trap EXIT`)
- Credenciales leídas desde variable de entorno o archivo protegido, nunca hardcodeadas
- Logs con permisos `640` (solo root y grupo pueden leer)