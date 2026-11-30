#!/bin/bash
# Hytale server entrypoint.
#
# The game files need a Hytale account, so they are downloaded here, where the console can show the
# downloader's login code, rather than in the installer. The downloader keeps its credentials in
# .hytale-downloader-credentials.json, so the browser login is only needed once.
#
# With a Hytale account linked in the panel (the Hytale Auth extension), the panel passes the
# current build of the patchline instead: a presigned link to its zip, valid for hours and without
# any account credential, plus its version and SHA-256. Then no downloader login is needed. When the
# server's node has that build in its cache, the panel also passes a single-use link to the node's
# copy, which is tried first; the copy must match the same SHA-256, or the zip comes from Hytale.
#
# Environment:
#   STARTUP                    startup command from the panel; {{VAR}} is replaced with ${VAR} (required)
#   AUTO_UPDATE                1 (default) checks for a new server version on start, 0 skips it
#   HYTALE_PATCHLINE           release (default) or pre-release
#   HYTALE_DOWNLOAD_URL        set by the panel: link to the build's zip
#   HYTALE_DOWNLOAD_VERSION    set by the panel: the build's version
#   HYTALE_DOWNLOAD_SHA256     set by the panel: the zip's SHA-256
#   HYTALE_DOWNLOAD_PATCHLINE  set by the panel: the patchline it resolved
#   HYTALE_CACHE_URL           set by the panel when the node has the build: link to its copy
#
# The download variables are unset once the download is done, and the server replaces this shell
# (exec), so neither the server nor its plugins can read them. The image runs this script as PID 1
# (no tini), so after the exec no process is left holding the original environment. The panel's
# HYTALE_SERVER_SESSION_TOKEN and HYTALE_SERVER_IDENTITY_TOKEN stay: HytaleServer.jar reads them
# from its environment, so they are readable by code running in the server.

cd /home/container || exit 1

export TZ="${TZ:-UTC}"
INTERNAL_IP=$(ip route get 1 2>/dev/null | awk '{print $(NF-2); exit}')
export INTERNAL_IP

DOWNLOADER=./hytale-downloader/hytale-downloader-linux
PATCHLINE="${HYTALE_PATCHLINE:-release}"

# Downloaded next to the server: the container /tmp is a small tmpfs.
install_zip() {
    if unzip -q -o .hytale-server.zip -d .; then
        echo "$1" > .hytale-version
        echo "[hytale] Installed server $1 (${PATCHLINE})."
    else
        echo "[hytale] Download failed."
    fi
    rm -f .hytale-server.zip
}

# Fetches $1 into .hytale-server.zip (more curl options after it); fails unless the zip arrived and
# matches HYTALE_DOWNLOAD_SHA256.
fetch_zip() {
    if ! curl -fsSL "${@:2}" -o .hytale-server.zip "$1"; then
        echo "[hytale] Download failed."
    elif ! echo "${HYTALE_DOWNLOAD_SHA256}  .hytale-server.zip" | sha256sum -c --status; then
        echo "[hytale] Download failed: checksum mismatch."
    else
        return 0
    fi
    rm -f .hytale-server.zip
    return 1
}

if [[ -f Server/HytaleServer.jar && -n "${AUTO_UPDATE}" && "${AUTO_UPDATE}" != "1" ]]; then
    :
elif [[ -n "${HYTALE_DOWNLOAD_URL}" && -n "${HYTALE_DOWNLOAD_VERSION}" && -n "${HYTALE_DOWNLOAD_SHA256}" \
    && "${HYTALE_DOWNLOAD_PATCHLINE}" == "${PATCHLINE}" ]]; then
    installed=$(cat .hytale-version 2>/dev/null)
    if [[ -f Server/HytaleServer.jar && "${HYTALE_DOWNLOAD_VERSION}" == "${installed}" ]]; then
        echo "[hytale] Server ${installed} (${PATCHLINE}) is up to date."
    else
        fetched=
        if [[ -n "${HYTALE_CACHE_URL}" ]]; then
            echo "[hytale] Installing server ${HYTALE_DOWNLOAD_VERSION} (${PATCHLINE}) from this node's build cache."
            # single-use link: no retries
            if fetch_zip "${HYTALE_CACHE_URL}" --connect-timeout 10; then
                fetched=1
            else
                echo "[hytale] The node's build cache did not deliver it; downloading from Hytale instead."
            fi
        fi
        if [[ -z "${fetched}" ]]; then
            echo "[hytale] Downloading server ${HYTALE_DOWNLOAD_VERSION} (${PATCHLINE}) with the Hytale account linked in the panel."
            fetch_zip "${HYTALE_DOWNLOAD_URL}" --retry 3 && fetched=1
        fi
        [[ -n "${fetched}" ]] && install_zip "${HYTALE_DOWNLOAD_VERSION}"
    fi
else
    if [[ ! -x "${DOWNLOADER}" ]]; then
        echo "The Hytale downloader is missing. Reinstall the server."
        exit 1
    fi
    [[ -f Server/HytaleServer.jar ]] || echo "[hytale] First start: downloading the server. Log in with the code below if asked."
    # tee: the downloader's login prompt must reach the console, not just the captured version.
    available=$("${DOWNLOADER}" -skip-update-check -patchline "${PATCHLINE}" -print-version 2>&1 | tee /dev/stderr | tail -n 1)
    installed=$(cat .hytale-version 2>/dev/null)

    if [[ -f Server/HytaleServer.jar && -n "${installed}" && "${available}" == "${installed}" ]]; then
        echo "[hytale] Server ${installed} (${PATCHLINE}) is up to date."
    elif "${DOWNLOADER}" -skip-update-check -patchline "${PATCHLINE}" -download-path .hytale-server.zip; then
        install_zip "$("${DOWNLOADER}" -skip-update-check -patchline "${PATCHLINE}" -print-version 2>&1 | tail -n 1)"
    else
        echo "[hytale] Download failed."
        rm -f .hytale-server.zip
    fi
fi
unset HYTALE_DOWNLOAD_URL HYTALE_DOWNLOAD_VERSION HYTALE_DOWNLOAD_SHA256 HYTALE_DOWNLOAD_PATCHLINE HYTALE_CACHE_URL

if [[ ! -f Server/HytaleServer.jar || ! -f Assets.zip ]]; then
    echo "Server/HytaleServer.jar or Assets.zip is missing: the download did not complete. Check the log in above and restart."
    exit 1
fi

java -version

MODIFIED_STARTUP=$(printf '%s' "${STARTUP}" | sed -e 's/{{/${/g' -e 's/}}/}/g')
echo ":/home/container$ ${MODIFIED_STARTUP}"

eval "exec ${MODIFIED_STARTUP}"
