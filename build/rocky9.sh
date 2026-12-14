#!/bin/bash
# Script de compilación para XC_VM en Rocky Linux 9 / AlmaLinux 9 / RHEL 9
# Autor: melcocha14@gmail.com  – adaptado Rocky 9
# Versión: 1.9-r9
# Fecha: 2025-12-22

set -e

source "$(dirname "${BASH_SOURCE[0]}")/components.sh"

# Colores
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'

# Variables
XC_VM_DIR="/home/xc_vm"
BUILD_DIR="/tmp/xc_vm_build"
LOG_FILE="/tmp/xc_vm_build.log"
VERSIONS_FILE="/build/versions.json"

# Version variables (loaded from versions.json in load_versions)
V_NGINX=""
V_OPENSSL=""
V_ZLIB=""
V_PCRE=""
V_PHP=""
V_FLV_MODULE=""
V_LIBSSH2=""

# Load versions from versions.json
load_versions() {
    local vfile="/build/versions.json"
    if [[ ! -f "$vfile" ]]; then
        error "versions.json not found at $vfile"
    fi

    # Parse JSON with grep/sed (no python3 needed in minimal containers)
    _json_ver() {
        grep -A2 "\"${1}\"" "$2" | grep '"version"' | head -1 | sed 's/.*"version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/'
    }

    V_NGINX=$(_json_ver nginx "$vfile")
    V_OPENSSL=$(_json_ver openssl "$vfile")
    V_ZLIB=$(_json_ver zlib "$vfile")
    V_PCRE=$(_json_ver pcre "$vfile")
    V_PHP=$(_json_ver php "$vfile")
    V_FLV_MODULE=$(_json_ver nginx_http_flv_module "$vfile")
    V_LIBSSH2=$(_json_ver libssh2 "$vfile")

    for var in V_NGINX V_OPENSSL V_ZLIB V_PCRE V_PHP V_FLV_MODULE V_LIBSSH2; do
        if [[ -z "${!var}" ]]; then
            error "Failed to parse $var from versions.json"
        fi
    done

    log "Loaded versions: nginx=$V_NGINX openssl=$V_OPENSSL zlib=$V_ZLIB pcre=$V_PCRE php=$V_PHP flv=$V_FLV_MODULE libssh2=$V_LIBSSH2"
}

# Logging
log()   { echo -e "${GREEN}[$(date '+%F %T')] $1${NC}"; echo "[$(date '+%F %T')] $1" >> "$LOG_FILE"; }
error() { echo -e "${RED}[ERROR] $1${NC}"; echo "[ERROR] $1" >> "$LOG_FILE"; exit 1; }
warn()  { echo -e "${YELLOW}[WARN] $1${NC}"; echo "[WARN] $1" >> "$LOG_FILE"; }
info()  { echo -e "${BLUE}[INFO] $1${NC}"; echo "[INFO] $1" >> "$LOG_FILE"; }

# fetch_cached <filename> <url> [mirror...] — prefer the host-mounted cache
# (build_all.sh pre-downloads into ./downloads, mounted read-only at /build/downloads).
# Falls back to the network, trying each URL in turn. Writes to "$filename" in cwd.
fetch_cached() {
    local filename="$1"; shift
    local cache="/build/downloads/$filename"
    if [[ -f "$cache" && $(stat -c%s "$cache" 2>/dev/null || echo 0) -ge 1024 ]]; then
        cp -f "$cache" "$filename"
        log "✓ ${filename}: from /build/downloads (cached)"
        return 0
    fi
    local url
    for url in "$@"; do
        if wget -q --timeout=30 --connect-timeout=15 --tries=2 -O "$filename" "$url" &&
            [[ $(stat -c%s "$filename" 2>/dev/null || echo 0) -ge 1024 ]]; then
            return 0
        fi
        rm -f "$filename"
    done
    return 1
}

# Print the download URLs for a versions.json key (one per line), substituting
# {VERSION} and {ARCH}. All links live in versions.json so they can be edited
# there without touching this script.
#   $1 = json key, $2 = version (optional), $3 = arch (optional)
_json_urls() {
    sed -n "/\"$1\"[[:space:]]*:[[:space:]]*{/,/]/p" "$VERSIONS_FILE" |
        grep -oE 'https?://[^"]+' |
        sed -e "s/{VERSION}/${2:-}/g" -e "s/{ARCH}/${3:-}/g"
}

# fetch_json <key> <filename> [version] [arch] — resolve the mirror list from
# versions.json and fetch (cache-aware via fetch_cached).
fetch_json() {
    local key="$1" filename="$2" version="${3:-}" arch="${4:-}"
    local urls=()
    mapfile -t urls < <(_json_urls "$key" "$version" "$arch")
    if [[ ${#urls[@]} -eq 0 ]]; then
        return 1
    fi
    fetch_cached "$filename" "${urls[@]}"
}

# Verificar root
check_root() {
    [[ $EUID -eq 0 ]] || error "Ejecuta este script como root: sudo $0"
    log "Ejecutándose como root - ✓"
}

# Verificar sistema compatible
check_system() {
    . /etc/os-release
    case "$ID" in
        rocky|almalinux|rhel) [[ "${VERSION_ID%%.*}" -ge 9 ]] || error "Se requiere Rocky/Alma/RHEL 9+" ;;
        *) error "Sistema no soportado" ;;
    esac
    log "Sistema compatible: $ID $VERSION_ID"
}

# Crear directorios
setup_directories() {
    log "Configurando directorios..."
    mkdir -p "$XC_VM_DIR/bin"
    [[ -n "$SUDO_USER" ]] && chown -R "$SUDO_USER:$SUDO_USER" "$XC_VM_DIR"
    mkdir -p "$BUILD_DIR"
    cd "$BUILD_DIR"
    log "Directorios configurados"
}

# Descargar dependencias NGINX
download_nginx_deps() {
    log "Descargando dependencias NGINX..."
    cd "$BUILD_DIR"

    if [[ ! -d "nginx-${V_NGINX}" ]]; then
        fetch_json nginx "nginx-${V_NGINX}.tar.gz" "$V_NGINX" \
            || error "Error downloading NGINX"
        tar -xzf nginx-${V_NGINX}.tar.gz
    fi

    if [[ ! -d "openssl-${V_OPENSSL}" ]]; then
        log "Descargando OpenSSL ${V_OPENSSL}..."
        fetch_json openssl "openssl-${V_OPENSSL}.tar.gz" "$V_OPENSSL" \
            || error "Failed to download OpenSSL ${V_OPENSSL}"
        tar -xzf openssl-${V_OPENSSL}.tar.gz
    fi

    if builds_component nginx && [[ ! -d "zlib-${V_ZLIB}" ]]; then
        log "Descargando Zlib ${V_ZLIB}..."
        fetch_json zlib "zlib-${V_ZLIB}.tar.gz" "$V_ZLIB" \
            || error "Failed to download Zlib ${V_ZLIB}"
        tar -xzf zlib-${V_ZLIB}.tar.gz
    fi

    if [[ ! -d "pcre-${V_PCRE}" ]]; then
        log "Descargando PCRE ${V_PCRE}..."
        fetch_json pcre "pcre-${V_PCRE}.tar.gz" "$V_PCRE" \
            || error "Failed to download PCRE ${V_PCRE} from all sources"
        tar -xzf pcre-${V_PCRE}.tar.gz
    fi
    log "Dependencias NGINX descargadas"
}

# Descargar módulos NGINX
download_nginx_modules() {
    log "Descargando módulos NGINX..."
    cd "$BUILD_DIR"

    if [[ ! -d "nginx-http-flv-module-${V_FLV_MODULE}" ]]; then
        fetch_json nginx_http_flv_module "nginx-http-flv-module-${V_FLV_MODULE}.zip" "$V_FLV_MODULE" \
            || error "Error downloading HTTP-FLV module"
        unzip -q nginx-http-flv-module-${V_FLV_MODULE}.zip
    fi

    log "Módulos NGINX descargados"
}

# OpenSSL, built ONCE into a static prefix that both nginx builds link against
# (--with-openssl=<src> made each nginx rebuild it from scratch). Same options
# nginx itself used: no-shared no-threads, lib/ libdir. See build/all.sh.
OPENSSL_PREFIX="$BUILD_DIR/openssl-static"

build_openssl() {
    log "Compilando OpenSSL ${V_OPENSSL} estático..."
    cd "$BUILD_DIR/openssl-${V_OPENSSL}"
    ./Configure linux-x86_64 no-shared no-threads no-tests -fPIC --prefix="$OPENSSL_PREFIX" --libdir=lib
    make -j$(nproc)
    make install_sw
    log "OpenSSL ${V_OPENSSL} listo"
}

# _check_nginx_openssl <nginx-binary> — fail unless it carries build_openssl's
# OpenSSL linked in, not the system openssl-devel one (see build/all.sh).
_check_nginx_openssl() {
    local bin="$1"
    "$bin" -V 2>&1 | grep -q "built with OpenSSL ${V_OPENSSL} " \
        || error "$bin is not built with OpenSSL ${V_OPENSSL}"
    if readelf -d "$bin" | grep -qE 'NEEDED.*lib(ssl|crypto)'; then
        error "$bin links the system OpenSSL dynamically"
    fi
    log "✓ $(basename "$bin") links OpenSSL ${V_OPENSSL} statically"
}

# NGINX estándar
build_nginx() {
    log "Compilando NGINX estándar..."
    cd "$BUILD_DIR/nginx-${V_NGINX}"

    ./configure \
        --prefix="$XC_VM_DIR/bin/nginx" \
        --with-compat \
        --with-http_auth_request_module \
        --with-file-aio \
        --with-threads \
        --with-http_gzip_static_module \
        --with-http_realip_module \
        --with-http_flv_module \
        --with-http_mp4_module \
        --with-http_secure_link_module \
        --with-http_slice_module \
        --with-http_ssl_module \
        --with-http_stub_status_module \
        --with-http_sub_module \
        --with-http_v2_module \
        --with-cc-opt="-static -static-libgcc -O2 -g -pipe -Wall -U_FORTIFY_SOURCE -fexceptions -fstack-protector --param=ssp-buffer-size=4 -m64 -mtune=generic -fPIC -I$OPENSSL_PREFIX/include" \
        --with-ld-opt="-static -Wl,-z,relro -Wl,-z,now -pie -lpthread -ldl -L$OPENSSL_PREFIX/lib" \
        --with-pcre=../pcre-${V_PCRE} \
        --with-pcre-jit \
        --with-zlib=../zlib-${V_ZLIB}

    make -j$(nproc)
    make install
    _check_nginx_openssl "$XC_VM_DIR/bin/nginx/sbin/nginx"
    log "NGINX estándar listo"
}

# NGINX + RTMP
build_nginx_rtmp() {
    log "Compilando NGINX con RTMP..."
    cd "$BUILD_DIR/nginx-${V_NGINX}"
    [[ ! -f Makefile ]] || make clean || true

    # nginx 1.31.8 removed the win32 IOCP module and its NGX_USE_IOCP_EVENT flag,
    # which nginx-http-flv-module still tests. IOCP never applies on Linux, so 0 is exact.
    local rtmp_compat=""
    grep -q NGX_USE_IOCP_EVENT src/event/ngx_event.h || rtmp_compat="-DNGX_USE_IOCP_EVENT=0"

    ./configure \
        --prefix="$XC_VM_DIR/bin/nginx_rtmp" \
        --add-module=../nginx-http-flv-module-${V_FLV_MODULE} \
        --with-compat \
        --with-http_auth_request_module \
        --with-file-aio \
        --with-threads \
        --with-http_gzip_static_module \
        --with-http_realip_module \
        --with-http_flv_module \
        --with-http_mp4_module \
        --with-http_secure_link_module \
        --with-http_slice_module \
        --with-http_ssl_module \
        --with-http_stub_status_module \
        --with-http_sub_module \
        --with-http_v2_module \
        --with-cc-opt="-static -static-libgcc -O2 -g -pipe -Wall -U_FORTIFY_SOURCE -fexceptions -fstack-protector --param=ssp-buffer-size=4 -m64 -mtune=generic -fPIC $rtmp_compat -I$OPENSSL_PREFIX/include" \
        --with-ld-opt="-static -Wl,-z,relro -Wl,-z,now -L$OPENSSL_PREFIX/lib"

    make -j$(nproc)
    make install
    mv "$XC_VM_DIR/bin/nginx_rtmp/sbin/nginx" "$XC_VM_DIR/bin/nginx_rtmp/sbin/nginx_rtmp"
    _check_nginx_openssl "$XC_VM_DIR/bin/nginx_rtmp/sbin/nginx_rtmp"
    log "NGINX-RTMP listo"
}

# PHP-FPM
build_php() {
    log "Compilando PHP-FPM ${V_PHP}..."
    cd "$BUILD_DIR"

    [[ -d php-${V_PHP} ]] || {
        fetch_json php "php-${V_PHP}.tar.gz" "$V_PHP" \
            || error "Error downloading PHP"
        tar -xzf php-${V_PHP}.tar.gz
    }
    cd php-${V_PHP}

    ./configure \
        --prefix="$XC_VM_DIR/bin/php" \
        --enable-fpm \
        --with-fpm-user=xc_vm \
        --with-fpm-group=xc_vm \
        --with-openssl \
        --with-zlib \
        --with-curl \
        --enable-mbstring \
        --with-pdo-mysql \
        --with-mysqli \
        --enable-gd \
        --with-jpeg \
        --with-freetype \
        --enable-static \
        --disable-shared \
        --enable-opcache \
        --without-sqlite3 \
        --without-pdo-sqlite \
        --enable-mysqlnd \
        --disable-cgi \
        --enable-sockets \
        --enable-shmop \
        --enable-sysvsem \
        --enable-sysvshm \
        --enable-sysvmsg \
        --enable-calendar \
        --disable-rpath \
        --enable-inline-optimization \
        --enable-pcntl \
        --enable-mbregex \
        --enable-exif \
        --enable-bcmath \
        --with-mhash \
        --with-gettext \
        --with-xmlrpc \
        --with-xsl \
        --with-libxml \
        --disable-mbregex \
        --with-sodium \
        --with-pear

    make -j$(nproc)
    make install
    cp php.ini-development "$XC_VM_DIR/bin/php/lib/php.ini"
    cp sapi/fpm/php-fpm.conf "$XC_VM_DIR/bin/php/etc/php-fpm.conf.default"
    cp sapi/fpm/www.conf "$XC_VM_DIR/bin/php/etc/php-fpm.d/www.conf.default"
    log "PHP-FPM listo"
}

# Install the ionCube Loader. Required at runtime for ioncube_v1 modules
# (IonCube-encoded PHP). The loader is a Zend extension and MUST load BEFORE the
# separately-delivered xcvm_core.so — registered here right after build_php so it is
# the first (zend_)extension line in php.ini.
install_ioncube_loader() {
    log "Installing ionCube Loader..."
    cd "$BUILD_DIR"

    # PHP major.minor (e.g. 8.3 from 8.3.36) selects the matching loader .so.
    local php_mm="${V_PHP%.*}"

    local arch arch_tag loader_pkg
    arch="$(uname -m)"
    case "$arch" in
        x86_64|amd64)  arch_tag="x86-64" ;;
        aarch64|arm64) arch_tag="aarch64" ;;
        *) warn "ionCube: unsupported architecture '$arch' — skipping loader"; return 0 ;;
    esac
    loader_pkg="ioncube_loaders_lin_${arch_tag}.tar.gz"

    if ! fetch_json ioncube "$loader_pkg" "" "$arch_tag"; then
        warn "ionCube: download failed — skipping loader"; return 0
    fi

    rm -rf ioncube
    tar -xzf "$loader_pkg" || { warn "ionCube: extract failed — skipping loader"; return 0; }

    # PHP-FPM here is non-thread-safe, so use the non-_ts loader for this PHP.
    local loader_so="ioncube/ioncube_loader_lin_${php_mm}.so"
    if [[ ! -f "$loader_so" ]]; then
        warn "ionCube: no loader for PHP ${php_mm} in bundle ($loader_so) — skipping"; return 0
    fi

    local ext_dir
    ext_dir="$("$XC_VM_DIR/bin/php/bin/php-config" --extension-dir)"
    mkdir -p "$ext_dir"
    cp "$loader_so" "$ext_dir/ioncube_loader_lin_${php_mm}.so"
    chmod 0755 "$ext_dir/ioncube_loader_lin_${php_mm}.so"

    echo "zend_extension=$ext_dir/ioncube_loader_lin_${php_mm}.so" >> "$XC_VM_DIR/bin/php/lib/php.ini"

    if "$XC_VM_DIR/bin/php/bin/php" -v 2>/dev/null | grep -qi 'ionCube'; then
        log "✓ ionCube Loader ${php_mm} installed and active ($ext_dir)"
    else
        warn "ionCube Loader installed but not detected by 'php -v' — check php.ini ordering"
    fi
}

# Enable Zend OPcache in php.ini.
# OPcache is a Zend extension: --enable-opcache builds opcache.so into the
# extension dir, but PHP never loads it unless php.ini carries an explicit
# 'zend_extension=...opcache.so' line. The copied php.ini-development keeps that
# line commented, so without this step 'php -m' omits "Zend OPcache" and
# verify_php_extensions hard-fails. Registered AFTER install_ioncube_loader so
# the ionCube loader stays the first zend_extension in php.ini.
enable_opcache() {
    log "Enabling Zend OPcache..."

    local php_ini="$XC_VM_DIR/bin/php/lib/php.ini"
    local ext_dir
    ext_dir="$("$XC_VM_DIR/bin/php/bin/php-config" --extension-dir)"

    if [[ ! -f "$ext_dir/opcache.so" ]]; then
        warn "opcache.so not found in $ext_dir — was PHP built with --enable-opcache?"
        return 0
    fi

    echo "zend_extension=$ext_dir/opcache.so" >> "$php_ini"

    if "$XC_VM_DIR/bin/php/bin/php" -v 2>/dev/null | grep -qi 'Zend OPcache'; then
        log "✓ Zend OPcache enabled ($ext_dir/opcache.so)"
    else
        warn "opcache.so registered but not detected by 'php -v' — check php.ini ordering"
    fi
}

# Function to create network.py if it does not exist
create_network_py() {
    # Prefer the host-mounted cache, fall back to GitHub.
    if [[ -f /build/downloads/network.py ]]; then
        log "Using cached network.py from /build/downloads"
        cp -f /build/downloads/network.py "$XC_VM_DIR/bin/network.py"
        return 0
    fi

    log "Downloading network.py..."

    # URL(s) come from versions.json (network_py).
    local u
    for u in $(_json_urls network_py); do
        if curl -fsSL "$u" -o "$XC_VM_DIR/bin/network.py"; then
            log "network.py successfully downloaded to $XC_VM_DIR/bin/network.py"
            return 0
        fi
    done

    log "Failed to download network.py"
    return 1
}

build_network_binary() {
    log "Compiling network binary..."

    # Ensure PyInstaller exists
    if ! command -v pyinstaller &>/dev/null; then
        error "PyInstaller is not available. Install dependencies first."
    fi

    # Ensure bin directory exists
    mkdir -p "$XC_VM_DIR/bin"
    cd "$XC_VM_DIR/bin"

    # Always download fresh network.py
    create_network_py

    if [[ ! -f "network.py" ]]; then
        error "network.py is missing after download"
    fi

    log "Compiling network.py with PyInstaller..."

    export PATH="$HOME/.local/bin:$PATH"

    if pyinstaller --onefile --name network --strip network.py; then
        if [[ -f "dist/network" ]]; then
            mv dist/network ./network
            chmod +x network
            rm -rf build dist network.spec __pycache__

            log "✓ Binary network compiled: $XC_VM_DIR/bin/network"

            # Verify the binary
            if [[ -f "./network" ]]; then
                log "Verifying binary..."
                ./network --version || log "Binary network created (without version verification)"
            fi
        else
            error "Binary network was not generated"
        fi
    else
        error "PyInstaller compilation failed"
    fi
}

# NOTE: the private PHP extension (xcvm_core) is NOT built here. It is compiled and
# released from the XC_VM_CoreExtention repo and delivered separately (bin/xcvm_extention/,
# see CLAUDE.md). This runtime build only provides the PHP toolchain the extension is
# later compiled against.

# _pecl_ext <pecl-package> <so-filename> — build/install one PECL extension and
# register it in php.ini ONLY if its .so was actually produced. A failed build
# must not leave a dangling "extension=" line: that triggers a PHP startup
# warning on every run (e.g. "Unable to load dynamic library 'maxminddb.so'").
# Missing extensions are surfaced loudly here and hard-failed by
# verify_php_extensions. Relies on $pecl and $ext_dir set by the caller.
# Version pinned in versions.json (pecl_<pkg>); pecl installs the cached local
# tarball and never asks pecl.php.net (see build/all.sh).
_pecl_ext() {
    local pkg="$1" so="$2"
    local ver tgz
    ver=$(_json_ver "pecl_$pkg" "$VERSIONS_FILE")
    tgz="${pkg}-${ver}.tgz"
    log "Installing PHP extension: $pkg $ver"
    if fetch_json "pecl_$pkg" "$tgz" "$ver"; then
        echo "yes" | "$pecl" install "$BUILD_DIR/$tgz" || warn "pecl install $pkg reported an error"
    else
        warn "Error downloading $tgz"
    fi
    if [[ -f "$ext_dir/$so" ]]; then
        echo "extension=$so" >> "$XC_VM_DIR/bin/php/lib/php.ini"
        log "✓ $pkg installed ($ext_dir/$so)"
    else
        warn "✗ $pkg: $so not built/installed in $ext_dir — not adding to php.ini"
    fi
}

# libssh2, static and position-independent, for the ssh2 extension: the
# distros' own is too old on most targets, and below 1.11 it signs RSA host
# keys only with ssh-rsa (SHA-1), which OpenSSH 8.8+ refuses. Linked into
# ssh2.so, it needs no libssh2 on the server (see build/all.sh).
LIBSSH2_PREFIX="$BUILD_DIR/libssh2-static"

build_libssh2() {
    log "Building libssh2 ${V_LIBSSH2} (static, for the ssh2 extension)..."
    cd "$BUILD_DIR"
    [[ -d libssh2-${V_LIBSSH2} ]] || {
        fetch_json libssh2 "libssh2-${V_LIBSSH2}.tar.gz" "$V_LIBSSH2" \
            || error "Error downloading libssh2"
        tar -xzf libssh2-${V_LIBSSH2}.tar.gz
    }
    cd libssh2-${V_LIBSSH2}
    ./configure --prefix="$LIBSSH2_PREFIX" --disable-shared --enable-static --with-pic \
        --with-crypto=openssl --disable-examples-build --disable-docker-tests
    make -j$(nproc)
    make install
    cd "$BUILD_DIR"
    log "libssh2 ${V_LIBSSH2} built into $LIBSSH2_PREFIX"
}

# _ssh2_ext — the ssh2 extension from PECL's source, built against build_libssh2's
# static libssh2, its libraries after its objects (see build/all.sh). Registered
# in php.ini only if built; verify_php_extensions hard-fails a missing or wrongly
# linked one.
_ssh2_ext() {
    local ver
    ver=$(_json_ver pecl_ssh2 "$VERSIONS_FILE")
    log "Installing PHP extension: ssh2 $ver (libssh2 ${V_LIBSSH2}, static)"
    if ! (
        set -e
        cd "$BUILD_DIR"
        fetch_json pecl_ssh2 "ssh2-${ver}.tgz" "$ver"
        tar -xzf "ssh2-${ver}.tgz"
        cd "ssh2-${ver}"
        "$XC_VM_DIR/bin/php/bin/phpize"
        # LIBS: configure's link probe against the static libssh2 needs its libraries too.
        ./configure --with-php-config="$XC_VM_DIR/bin/php/bin/php-config" --with-ssh2="$LIBSSH2_PREFIX" LIBS="-lcrypto -lz"
        make -j$(nproc) SSH2_SHARED_LIBADD="-L$LIBSSH2_PREFIX/lib -lssh2 -lcrypto -lz"
        make install
    ); then
        warn "ssh2 build reported an error"
    fi
    if [[ -f "$ext_dir/ssh2.so" ]]; then
        echo "extension=ssh2.so" >> "$XC_VM_DIR/bin/php/lib/php.ini"
        log "✓ ssh2 installed ($ext_dir/ssh2.so)"
    else
        warn "✗ ssh2: ssh2.so not built/installed in $ext_dir — not adding to php.ini"
    fi
}

# Install PHP extensions via PECL (maxminddb, igbinary, redis) and ssh2 (_ssh2_ext).
install_php_extensions() {
    log "Installing PHP extensions..."
    cd "$BUILD_DIR"

    export PATH="$XC_VM_DIR/bin/php/bin:$PATH"

    local pecl="$XC_VM_DIR/bin/php/bin/pecl"
    if [[ ! -x "$pecl" ]]; then
        warn "PECL not found at $pecl. Skipping extension installation."
        return 0
    fi

    log "Installing extensions with PECL..."

    local ext_dir
    ext_dir="$("$XC_VM_DIR/bin/php/bin/php-config" --extension-dir)"
    mkdir -p "$ext_dir"

    _pecl_ext maxminddb maxminddb.so
    _ssh2_ext
    _pecl_ext igbinary  igbinary.so
    _pecl_ext redis     redis.so

    log "PHP extensions installed"
}

# Verify that every PHP extension we expect is actually loaded. The PECL installs
# above only warn on failure, so without this check a build can finish
# "successfully" while silently missing extensions the application needs.
verify_php_extensions() {
    log "Verifying PHP extensions..."

    local php_bin="$XC_VM_DIR/bin/php/bin/php"
    [[ -x "$php_bin" ]] || error "PHP binary not found at $php_bin — cannot verify extensions"

    # Names as printed by 'php -m' (matched case-insensitively, whole word).
    # opcache shows up as "Zend OPcache". Covers both compiled-in (configure
    # flags in build_php) and PECL-installed extensions.
    local required=(
        bcmath calendar curl exif gd gettext libxml mbstring mysqli
        mysqlnd opcache openssl pcntl pdo_mysql shmop sockets sodium
        sysvmsg sysvsem sysvshm xsl zlib
        igbinary maxminddb redis ssh2
    )

    # Snapshot loaded modules once (lowercased) instead of spawning php per check.
    local loaded
    loaded="$("$php_bin" -m 2>/dev/null | tr '[:upper:]' '[:lower:]')"

    local missing=() ext
    for ext in "${required[@]}"; do
        grep -qiw -- "$ext" <<< "$loaded" || missing+=("$ext")
    done

    if [[ ${#missing[@]} -gt 0 ]]; then
        error "Missing PHP extensions: ${missing[*]} (full module list in $LOG_FILE)"
    fi

    log "✓ All ${#required[@]} required PHP extensions present"

    # ssh2 must carry build_libssh2's libssh2 (rsa-sha2), linked in.
    local ssh2_libssh2 ssh2_so
    ssh2_libssh2="$("$php_bin" -i 2>/dev/null | sed -n 's/^libssh2 version => //p')"
    ssh2_so="$("$XC_VM_DIR/bin/php/bin/php-config" --extension-dir)/ssh2.so"
    if [[ "$ssh2_libssh2" != "$V_LIBSSH2" ]] || readelf -d "$ssh2_so" | grep -q 'libssh2'; then
        error "ssh2 must link libssh2 ${V_LIBSSH2} statically (built against '${ssh2_libssh2}'; see $LOG_FILE)"
    fi
    log "✓ ssh2 links libssh2 ${V_LIBSSH2} statically"

    # ionCube Loader is added to php.ini conditionally (per architecture);
    # report its status without failing the build.
    if grep -qw 'ioncube loader' <<< "$loaded"; then
        log "✓ ionCube Loader present"
    else
        warn "ionCube Loader not loaded — ioncube_v1 modules will not run"
    fi
}

# Main
main() {
    log "Iniciando compilación de XC_VM para Rocky Linux 9"
    load_versions
    check_root
    check_system
    # Build dependencies are preinstalled in the image (build/deps_rocky9.sh)
    setup_directories

    if builds_component nginx || builds_component nginx_rtmp; then
        download_nginx_deps
        build_openssl
    fi
    if builds_component nginx; then
        build_nginx
    fi
    if builds_component nginx_rtmp; then
        download_nginx_modules
        build_nginx_rtmp
    fi
    if builds_component php; then
        build_php
        install_ioncube_loader
        enable_opcache
        build_libssh2
        install_php_extensions
        verify_php_extensions
    fi
    if builds_component network; then
        build_network_binary
    fi

    # Free temp build directory
    rm -rf "$BUILD_DIR" 2>/dev/null || true

    log "✅ Compilación finalizada en $XC_VM_DIR/bin"
}

# Flags
case "$1" in
    -h|--help) echo "Uso: sudo $0 [-h|--help]"; exit 0 ;;
    -c|--clean) rm -rf "$BUILD_DIR" "$XC_VM_DIR/bin"; exit 0 ;;
    *) main ;;
esac
