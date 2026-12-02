#!/bin/sh
# Moves the machine from star-racer to project-racing, once (docs/deploy.md#renamed-project-racing-2026-12-02).
# Run as root by the Deploy workflow just before install.sh, from the unpacked archive; once the
# move is done it says so and does nothing, so every later deployment runs it for nothing.
#
# What moves: the service (stopped, its unit copied under the new name, the old one put aside),
# the system user and its home with everything in it (accounts, ladder, progress, feedback,
# mail.netrc), the web directory, and the Apache configuration, which is checked with
# `apache2ctl configtest` and put back as it was if it fails. The old address keeps working: its
# WebSocket still reaches the server, since the first Android APK plays there, and its pages lead
# to the new one.
set -eu

OLD=star-racer
NEW=project-racing
STAMP=$(date +%Y%m%d-%H%M%S)

say() {
    echo "==> $1"
}

if id "$NEW" >/dev/null 2>&1 && [ -d "/home/$NEW" ]; then
    say "the machine is already set up for $NEW"
    exit 0
fi
id "$OLD" >/dev/null 2>&1 && [ -d "/home/$OLD" ] \
    || { echo "error: neither $NEW nor $OLD is set up on this machine (docs/deploy.md)" >&2; exit 1; }

# Apache first, since it is the one step that can take the other site on this machine down: the
# new configuration is written beside the old, the Include lines that name the old are pointed at
# the new, and nothing is reloaded unless the whole configuration checks out.
say "writing the Apache configuration for /$NEW"
CONF_OLD=/etc/apache2/$OLD.conf
CONF_NEW=/etc/apache2/$NEW.conf
[ -f "$CONF_OLD" ] || { echo "error: no $CONF_OLD to start from" >&2; exit 1; }
{
    echo "# $NEW, renamed from $OLD on 2026-12-02 by deploy/migrate.sh."
    echo "# The old address: its WebSocket still reaches the server (the first Android APK plays"
    echo "# there; a WebSocket does not follow a redirect), and its pages lead to the new one."
    echo "ProxyPass /$OLD/ws http://127.0.0.1:8081/ws upgrade=websocket"
    echo "ProxyPass /$OLD !"
    echo "RedirectMatch permanent \"^/$OLD(?!/ws)(/.*)?\$\" \"/$NEW/\""
    echo
    sed "s#$OLD#$NEW#g" "$CONF_OLD"
} > "$CONF_NEW"

including=$(grep -rlF "$CONF_OLD" /etc/apache2/apache2.conf /etc/apache2/sites-available \
    /etc/apache2/conf-available 2>/dev/null || true)
[ -n "$including" ] || { rm -f "$CONF_NEW"; echo "error: nothing includes $CONF_OLD" >&2; exit 1; }
for file in $including; do
    cp -p "$file" "$file.before-$NEW.$STAMP"
    sed -i "s#$CONF_OLD#$CONF_NEW#g" "$file"
done

mkdir -p "/var/www/html/$NEW"
if [ -d "/var/www/html/$OLD" ]; then
    cp -a "/var/www/html/$OLD/." "/var/www/html/$NEW/"
fi

if ! apache2ctl configtest; then
    echo "error: the new Apache configuration does not check out; putting the old one back" >&2
    for file in $including; do
        mv -f "$file.before-$NEW.$STAMP" "$file"
    done
    rm -f "$CONF_NEW"
    exit 1
fi

say "moving the service, its user and its home"
systemctl stop "$OLD.service" || true
systemctl disable "$OLD.service" || true
useradd --system --no-create-home --home-dir "/home/$NEW" --shell /usr/sbin/nologin "$NEW"
mv "/home/$OLD" "/home/$NEW"
if [ -f "/home/$NEW/$OLD-server" ]; then
    mv "/home/$NEW/$OLD-server" "/home/$NEW/$NEW-server"
fi
chown -R "$NEW:$NEW" "/home/$NEW"
sed "s#$OLD#$NEW#g" "/etc/systemd/system/$OLD.service" > "/etc/systemd/system/$NEW.service"
mv "/etc/systemd/system/$OLD.service" "/root/$OLD.service.before-$NEW.$STAMP"
systemctl daemon-reload
systemctl enable "$NEW.service"
systemctl start "$NEW.service"

say "reloading Apache"
systemctl reload apache2

say "moved: the old user $OLD is left in place, unused; its unit is kept in /root"
