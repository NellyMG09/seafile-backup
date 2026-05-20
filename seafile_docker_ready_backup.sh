#!/usr/bin/env bash
set -euo pipefail

# ====== CONFIG ======
BACKUP_BASE="/backups/seafile"
KEEP_DAYS=14

LOG_DIR="/var/log/seafile-backup"
LOG_FILE="${LOG_DIR}/nightly_$(date +%F).log"
LOCK_FILE="/var/lock/seafile_backup.lock"

# Manual install paths (origen real)
SRC_SEAFILE_DATA="/srv/seafile-data"
SRC_SEAHUB_DATA="/srv/seahub-data"
SRC_CONF="/srv/conf"

# Services
SVC_SEAFILE="seafile"
SVC_SEAHUB="seahub"

# DB — credenciales leídas desde variable de entorno o /root/.my.cnf
DB_HOST="127.0.0.1"
DB_PORT="3306"
DB_USER="${SEAFILE_DB_USER:-seafile}"
DB_PASS="${SEAFILE_DB_PASS:-}"
DBS=( "ccnet_server" "seafile_server" "seahub_server" )

# Para evitar auto-setup en Docker
DOCKER_DB_HOSTNAME="db"

# ====== PREP ======
mkdir -p "$LOG_DIR"
touch "$LOG_FILE"
chmod 640 "$LOG_FILE"

exec >>"$LOG_FILE" 2>&1
echo "===== $(date -Is) START Seafile docker-ready backup ====="

# Lock anti-paralelo
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  echo "$(date -Is) Another backup is already running. Exiting."
  exit 0
fi

ts="$(date +%Y%m%d_%H%M%S)"
dest="${BACKUP_BASE}/${ts}"
mkdir -p "$dest"

cleanup() {
  echo "$(date -Is) Cleanup: Starting services (best effort)..."
  systemctl start "$SVC_SEAFILE" || true
  sleep 2
  systemctl start "$SVC_SEAHUB" || true
  echo "===== $(date -Is) END Seafile docker-ready backup ====="
}
trap cleanup EXIT

echo "$(date -Is) Stopping services..."
systemctl stop "$SVC_SEAHUB" || true
systemctl stop "$SVC_SEAFILE" || true

# ====== DB DUMPS ======
mkdir -p "${dest}/db"
echo "$(date -Is) Dumping databases..."

# Construir opciones de autenticación
# Si DB_PASS está definida, se usa directamente.
# Si no, mysqldump intentará leer /root/.my.cnf automáticamente.
db_auth_opts=( --host="${DB_HOST}" --port="${DB_PORT}" -u"${DB_USER}" )
[[ -n "${DB_PASS}" ]] && db_auth_opts+=( "-p${DB_PASS}" )

for db in "${DBS[@]}"; do
  out="${dest}/db/${db}.sql.gz"
  echo "$(date -Is) Dumping ${db} -> ${out}"
  mysqldump "${db_auth_opts[@]}" \
    --single-transaction --quick --routines --triggers --events \
    --default-character-set=utf8mb4 \
    "${db}" | gzip -1 > "${out}"
done

# ====== BUILD docker-ready /shared tree ======
echo "$(date -Is) Building docker-ready shared/ tree..."
mkdir -p "${dest}/shared/seafile-data" \
         "${dest}/shared/seahub-data" \
         "${dest}/shared/ccnet" \
         "${dest}/shared/seafile/conf"

# Copia data
rsync -aH --no-acls --no-xattrs "${SRC_SEAFILE_DATA}/" "${dest}/shared/seafile-data/"
rsync -aH --no-acls --no-xattrs "${SRC_SEAHUB_DATA}/"  "${dest}/shared/seahub-data/"

# Config: /srv/conf como fuente de verdad
cp -f "${SRC_CONF}/ccnet.conf"           "${dest}/shared/ccnet/ccnet.conf"
cp -f "${SRC_CONF}/seafile.conf"         "${dest}/shared/seafile/conf/seafile.conf"
cp -f "${SRC_CONF}/seahub_settings.py"   "${dest}/shared/seafile/conf/seahub_settings.py"
cp -f "${SRC_CONF}/seafdav.conf"         "${dest}/shared/seafile/conf/seafdav.conf" || true

# Parchar DB host para docker
sed -i "s/^HOST *= *.*/HOST = ${DOCKER_DB_HOSTNAME}/" "${dest}/shared/ccnet/ccnet.conf"
sed -i "s/^host *= *.*/host = ${DOCKER_DB_HOSTNAME}/" "${dest}/shared/seafile/conf/seafile.conf"
sed -i "s/'HOST': *'[^']*'/'HOST': '${DOCKER_DB_HOSTNAME}'/" \
  "${dest}/shared/seafile/conf/seahub_settings.py" || true

# Asegura lectura
chmod -R u+rwX "${dest}/shared" || true

# Empaqueta shared.tar.gz
echo "$(date -Is) Packaging shared.tar.gz..."
tar -C "${dest}" -czf "${dest}/shared.tar.gz" shared
rm -rf "${dest}/shared"

# Manifest + checksums
echo "$(date -Is) Writing manifest + checksums..."
{
  echo "timestamp=${ts}"
  echo "host=$(hostname)"
  echo "src_seafile_data=${SRC_SEAFILE_DATA}"
  echo "src_seahub_data=${SRC_SEAHUB_DATA}"
  echo "src_conf=${SRC_CONF}"
  echo "docker_db_hostname=${DOCKER_DB_HOSTNAME}"
  printf "dbs=%s\n" "${DBS[*]}"
} > "${dest}/MANIFEST.txt"

( cd "${dest}" && sha256sum shared.tar.gz MANIFEST.txt db/*.sql.gz > SHA256SUMS.txt )

# Retención
echo "$(date -Is) Cleanup old backups > ${KEEP_DAYS} days..."
find "${BACKUP_BASE}" -mindepth 1 -maxdepth 1 -type d -mtime +"${KEEP_DAYS}" -print0 \
  | xargs -0r rm -rf

echo "$(date -Is) Backup OK -> ${dest}"
ls -lh "${dest}"