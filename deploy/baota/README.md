# Baota deployment for Sharkode Cloud

This deployment keeps the gateway in its own systemd units and state directory. Baota is used only to add a new virtual host for `cloud.lanccyan.cn`; existing site files and services are not edited.

## Layout

- Binaries: `/opt/sharkode-cloud/bin/`
- Static admin assets: `/opt/sharkode-cloud/web/`
- Runtime state: `/var/lib/sharkode-cloud/`
- Environment file: `/etc/sharkode-cloud/cloud.env`
- Units: `sharkode-cloud.service` and `sharkode-stun.service`
- Public HTTPS URL: `https://cloud.lanccyan.cn:8443`
- Cloud API/admin upstreams: `127.0.0.1:48700` and `127.0.0.1:48701`

The selected port is `8443`: the server's local listener table showed it unused for both TCP and UDP. Recheck immediately before starting the services. A successful TCP handshake from outside is not enough to identify a listener.

## Install sequence

1. Read the current listener table and confirm the selected port is unused for TCP and UDP. Also confirm no Baota site already owns `cloud.lanccyan.cn`. Stop if either check finds a conflict; do not stop or reconfigure the other service.
2. Create the dedicated `sharkode-cloud` system account and the directories listed above. Copy only this release's two binaries and `Web/admin-style.css`, `Web/console-kit/`, and `Web/media/` into the dedicated paths.
3. Create `/etc/sharkode-cloud/cloud.env` from `cloud.env.example`. Keep this file root-readable only. It may later hold optional service credentials; do not put secrets in this repository.
4. Create the admin credential interactively on the server before starting the public service. Do not send it in chat. As root, use a hidden terminal prompt and pipe it to `sharkode-cloud add-admin admin`; the command rejects passwords shorter than 14 bytes and will not overwrite an existing credential file:

   ```sh
   read -r -s -p '后台密码: ' SHARKODE_ADMIN_PASSWORD
   printf '\n'
   printf '%s\n' "$SHARKODE_ADMIN_PASSWORD" | runuser -u sharkode-cloud -- env PULSE_STATE=/var/lib/sharkode-cloud /opt/sharkode-cloud/bin/sharkode-cloud add-admin admin
   unset SHARKODE_ADMIN_PASSWORD
   ```

5. Install the two unit files and run `systemctl daemon-reload`. Keep both units stopped until the new certificate and vhost are ready and public exposure has been confirmed. These units avoid `ReadWritePaths`, which CentOS 7's systemd 219 does not support; `ProtectSystem=full` still leaves the dedicated state directory under `/var` writable.
6. Obtain a certificate for `cloud.lanccyan.cn` without changing another vhost. Add a new Baota site/vhost for `cloud.lanccyan.cn:8443`, using `nginx-cloud.conf.template` after substituting the certificate paths. Do not edit another vhost. Run `nginx -t` before any graceful Nginx reload.
7. At the public exposure step, start only `sharkode-cloud.service` and `sharkode-stun.service`, add only TCP 8443 and UDP 8443 to the server firewall and, if applicable, the Tencent Cloud security group, then reload Nginx gracefully. Keep all existing rules. Verify external HTTPS `/health` returns 204 and STUN works on UDP 8443.

## Non-impact checks

- Do not change SSH, Baota panel, database, or existing web-site configuration.
- Do not bind the Go API or admin server to a public interface; they must remain on loopback.
- Do not run firewall flush/reset commands or stop the firewall.
- If a unit, domain, Nginx server name, or selected TCP/UDP port already exists, stop and inspect it before proceeding.
- Nginx configuration changes are additive: one new vhost file only. Validate with `nginx -t`; if validation fails, remove only the new file and leave Nginx running with its current configuration.

## Optional features

Email verification, payment callbacks, speech integrations, store notifications, and the public marketing/invite pages need separate service credentials or site routing. The gateway health endpoint and core gateway process do not require those integrations. Configure them only after the core service is healthy.
