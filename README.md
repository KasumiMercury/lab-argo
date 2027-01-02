# lab-argo

Argo CD configuration for the Talos cluster built by [lab-proxmox](https://github.com/KasumiMercury/lab-proxmox).
lab-proxmox bootstraps the cluster, Cilium and Argo CD; from then on everything is managed from this repository.

## Layout
- `bootstrap/root.yaml`: root Application (app-of-apps). Applied once by hand
- `apps/`: Helm chart that renders one Application per component (`values.yaml` lists them under `platform` and `services` with namespace, release name for Helm charts, sync wave)
- `platform/<component>/`: cluster-wide infrastructure the services rely on (GitOps, secrets, storage, networking, observability)
- `services/<component>/`: applications that run on the platform
- A component that deploys an upstream chart is an umbrella Helm chart. `Chart.yaml` + `Chart.lock` pin the upstream chart, `values.yaml` configures it under the dependency name, `templates/` holds extra manifests (SealedSecrets)
- A component made of our own manifests only is a kustomization (`kustomization.yaml`). It sets the namespace and the common labels `app.kubernetes.io/part-of: <component>` and `app.kubernetes.io/managed-by: argocd` (metadata only, never selectors), pins the images under `images`, and builds ConfigMaps from `files/` and `dashboards/` with `configMapGenerator`
- A Grafana dashboard is a ConfigMap labelled `grafana_dashboard: "1"` (any namespace) and annotated `grafana_folder: <folder>`; the Grafana of victoria-metrics files it in that folder. The folders are `Kubernetes` (the dashboards of victoria-metrics-k8s-stack), `Cilium` (from `cilium/values.yaml`), `Logging` (Loki and the logs overview) and one per service
- Every manifest of our own, in a kustomization or under `templates/` of a Helm chart, is one resource per file, named `<name>.<kind>.yaml` after its `metadata.name` (for example `vaultwarden.statefulset.yaml`; a Helm template leaves out the release-name prefix)
- `cilium/`: git submodule of [lab-cilium](https://github.com/KasumiMercury/lab-cilium), the Cilium chart pin (`version.yaml`) and values shared with the lab-proxmox bootstrap; see `cilium/README.md`. `apps/cilium` is a symlink to it so the app-of-apps chart can read the pin. Clone with `git clone --recurse-submodules` (or run `git submodule update --init`)

Versions are not listed here: each component pins them in its `Chart.yaml`/`Chart.lock` (images in `values.yaml`) or `kustomization.yaml` (`images`), Cilium and the Gateway API CRDs in `cilium/`.

### Platform

| Application | Contents | Namespace | Wave |
|---|---|---|---|
| gateway-api | Gateway API CRDs (from `cilium/gateway-api.yaml`) | (cluster) | -4 |
| cilium | cilium (from `cilium/version.yaml`) | kube-system | -3 |
| argocd | argo-cd | argocd | -2 |
| sealed-secrets | sealed-secrets | kube-system | -1 |
| snapshot-controller | snapshot-controller (piraeus; external-snapshotter CRDs and controller) | kube-system | -2 |
| csi-driver-nfs | csi-driver-nfs + StorageClass `nfs-csi`, VolumeSnapshotClass `nfs-csi` | kube-system | -1 |
| tailscale | tailscale-operator | tailscale | 0 |
| prometheus-operator-crds | Prometheus Operator CRDs (ServiceMonitor, PodMonitor, PrometheusRule, ...) for the VictoriaMetrics operator to convert; no resources finalizer, so deleting the Application keeps the CRDs | monitoring | 0 |
| victoria-metrics | victoria-metrics-k8s-stack: VictoriaMetrics operator (converts ServiceMonitors, PodMonitors and PrometheusRules), VMSingle `k8s` (20Gi `ceph-rbd` volume, 15-day retention, Grafana datasource `VictoriaMetrics`), VMAgent `k8s`, VMAlert `k8s`, VMAlertmanager `k8s`, Grafana, kube-state-metrics, node-exporter, default rules and dashboards (fetched by the sync-job at each sync); VMAlertmanager sends the Loki ruler alerts and every warning/critical vmalert alert to Slack #k8s-alert | monitoring | 1 |
| loki | loki (grafana-community; monolithic, filesystem on a 10Gi `ceph-rbd` volume, 14-day retention), Grafana datasource `Loki`, dashboard `Logs overview`, ruler alerts on error spikes of the Kubernetes components and Cilium (`rules/k8s-alerts.yaml`); Loki has no authentication, so CiliumNetworkPolicy `loki` admits only Alloy, Grafana, vmagent and the nodes (alloy-talos runs on the host network) | logging | 1 |
| alloy | alloy (one replica reading Pod logs through the API and Kubernetes events, job `kubernetes-events`; drops recurring lines that never need action); OTLP over HTTP on the tailnet at `https://otel.<tailnet>.ts.net` (Claude Code telemetry; drops `user.email`, metrics to VictoriaMetrics' OTLP endpoint, events to Loki's OTLP endpoint, where `service_name=~"claude-code.*"` is kept 400 days), dashboards `Claude Code` and `Arcane` (`dashboards/arcane.json`: grafana.com 25894 with its Prometheus labels replaced by the ones VictoriaMetrics makes from the OTLP resource attributes: `job` → `service_name`, `instance` → `host_name`, the `target_info` join → `arcane_mode`, and `resource.host.name` in the Tempo queries; its ConfigMap is applied server-side, being too large for the last-applied annotation); OTLP metrics in the cluster at `alloy.logging.svc:9090` on Prometheus' path `/api/v1/otlp/v1/metrics`, with `service.name` copied to `job` as Prometheus does, for the services written against Prometheus' OTLP receiver (primind); OTLP traces received on 4318 (tailnet and `alloy.logging.svc:4318`) to Tempo | logging | 2 |
| tempo | tempo (grafana-community; single binary, local storage on a 10Gi `ceph-rbd` volume, 7-day retention), Grafana datasource `Tempo`; Tempo has no authentication, so CiliumNetworkPolicy `tempo` admits only Alloy on OTLP (4317/4318) and Grafana and vmagent on the API (3200) | tracing | 1 |
| alloy-talos | alloy (hostNetwork DaemonSet receiving the Talos service and kernel logs on 127.0.0.1:6050/6051, `namespace="talos"`, `container=<service>`) | logging | 2 |
| public-gateway | Gateway `public` (Cilium), LB IPAM pool, cloudflared | public-gateway | 0 |
| external-dns | external-dns (Cloudflare, mercuryksm.net) | external-dns | 1 |
| ceph-csi-rbd | ceph-csi-rbd + StorageClass `ceph-rbd` (default; Proxmox Ceph, pool `k8s`, Retain) and `ceph-rbd-ephemeral` (same pool, Delete), VolumeSnapshotClass `ceph-rbd` | ceph-csi-rbd | 0 |
| coredns | PodDisruptionBudget (`minAvailable: 1`) for the CoreDNS installed by Talos; its spread across nodes is set by the lab-proxmox bootstrap | kube-system | 0 |
| cilium-monitoring | PodMonitors for the Cilium agent, operator, Envoy and Hubble (dashboards come with the cilium chart), HTTP visibility policies (`l7-visibility-*.ciliumnetworkpolicy.yaml`) | kube-system | 2 |

### Services

| Application | Contents | Namespace | Wave |
|---|---|---|---|
| obsidian-livesync | CouchDB for Obsidian Self-hosted LiveSync, `talaria.mercuryksm.net`; the vault mirrored to Markdown files by the LiveSync CLI and served to AI agents by an MCP server (mcpvault behind supergateway) at `https://talaria-mcp.mercuryksm.net/mcp`, behind the Cloudflare Access application `talaria-mcp` with Managed OAuth; cloudflared checks its Access JWT | obsidian-livesync | 2 |
| vaultwarden | Vaultwarden (SQLite on a 2Gi `ceph-rbd` volume), tailnet only at `https://vault.<tailnet>.ts.net`; daily backup to the NAS (`vaultwarden-backup` on `/nfs/k8s`, 30 days) | vaultwarden | 2 |
| tolo | TOLO verification environment: the base of [tolo-manifest](https://github.com/pj-hoakari/tolo-manifest) pinned by commit, plus the cluster component `services/tolo/cluster` (Secrets, HTTPRoutes, CiliumNetworkPolicies, Firebase, hostname and OTLP trace patches). web is published at `tolo.mercuryksm.net` and `*.tolo.mercuryksm.net`, edge-bridge at `edge.tolo.mercuryksm.net` for the ESP cameras, and the public port of service-gateway at `api.tolo.mercuryksm.net` for the staff app; the environment is operated through web only | tolo | 2 |
| tolo-previews | ApplicationSet of the TOLO preview environments, one Application `tolo-s<k>` per open tolo-manifest pull request labelled `preview` (see [TOLO previews](#tolo-previews)) | argocd | 3 |
| primind | Backend of primind (the services of `compose.prod.yaml` in primind-root except web, which runs on Cloudflare Workers, and its Prometheus and Grafana, replaced by VictoriaMetrics and the cluster's Grafana), published at `primind-api.mercuryksm.net` by its own remotely-managed tunnel (see [primind](#primind)) | primind | 2 |

- `argocd` and `cilium` have no resources finalizer: deleting their Application leaves Argo CD and the CNI running
- `argocd` adopts the release installed by the lab-proxmox bootstrap, so its chart version must match `version` in lab-proxmox `kubernetes/argocd.yaml`
- The Argo CD UI/API is on the tailnet at `https://argocd.<tailnet>.ts.net` (`platform/argocd/templates/argocd-server-tailscale.ingress.yaml`). The Tailscale proxy terminates TLS, so argocd-server runs with `server.insecure` (also set in the lab-proxmox bootstrap values). CLI: `argocd login argocd.<tailnet>.ts.net --grpc-web`
- Argo CD reports Application health (custom health check in `platform/argocd/values.yaml`), so later waves wait for earlier ones

## Bootstrap
1. Build the cluster with [lab-proxmox](https://github.com/KasumiMercury/lab-proxmox/blob/main/terraform/environments/k8s/README.md) (`task k8s:apply` and `task k8s:bootstrap`). The kubeconfig lands in `../lab-proxmox/ansible/artifacts/k8s.kubeconfig`, which the Taskfile uses by default (override with `KUBECONFIG=...`)
2. `task bootstrap` (applies `bootstrap/root.yaml` to the cluster in `KUBECONFIG`)
3. Once `sealed-secrets` is healthy, seal the credentials with the new cluster's key, commit and push. With a key backup from `task backup:sealed-secrets`, run `task restore:sealed-secrets FILE=<backup>` instead and the committed SealedSecrets decrypt as they are:
   - `task seal:tailscale` → `platform/tailscale/templates/operator-oauth.sealedsecret.yaml` (OAuth client with the scopes and tag `tag:k8s-operator` described in the Tailscale operator docs)
   - `task seal:grafana` → `platform/victoria-metrics/templates/grafana-admin.sealedsecret.yaml`
   - `task seal:slack` → `platform/victoria-metrics/templates/alertmanager-slack.sealedsecret.yaml` (bot token of the Slack App shared with lab-proxmox, `vault_slack_bot_token`; the bot must be invited to #k8s-alert)

   Until then the Tailscale operator, Grafana and Alertmanager pods wait for their Secrets
4. To publish services on the internet (see [Publishing a service](#publishing-a-service)):
   - Create a tunnel dedicated to this cluster: `cloudflared tunnel login` and `cloudflared tunnel create <name>` (writes `~/.cloudflared/<tunnel-id>.json`). Do not route DNS to it by hand; external-dns does that
   - `task seal:cloudflared` → `platform/public-gateway/cloudflared-credentials.sealedsecret.yaml`, and sets the tunnel ID in `platform/public-gateway/files/cloudflared.yaml` and in the external-dns target of `platform/public-gateway/public.gateway.yaml`
   - `task seal:external-dns` → `platform/external-dns/templates/cloudflare-api-token.sealedsecret.yaml` (API token with Zone:Zone:Read and Zone:DNS:Edit on mercuryksm.net)
   - Commit and push
5. Ceph RBD volumes (`ceph-rbd`): on a Proxmox host create the pool and the client once (commands in `platform/ceph-csi-rbd/values.yaml`), then `task seal:ceph-csi` (`CEPH_USER_KEY=$(ssh root@<host> ceph auth get-key client.k8s)`). The k8s nodes must reach the mons and OSDs (192.168.20.0/24, TCP 3300/6789/6800-7300)
6. `task seal:couchdb` → `services/obsidian-livesync/couchdb-admin.sealedsecret.yaml` (CouchDB admin for LiveSync), then `task seal:livesync-cli` → `services/obsidian-livesync/livesync-cli.sealedsecret.yaml` (a setup URI copied from an Obsidian device with its passphrase). For the MCP server, create the Cloudflare Access application for `talaria-mcp.mercuryksm.net` with Managed OAuth (dynamic client registration allowing `https://claude.ai/api/mcp/auth_callback`) and set its AUD tag in `platform/public-gateway/files/cloudflared.yaml`; the Cloudflare custom rule that allows only JP must leave `talaria-mcp.mercuryksm.net` out, or the agents' requests are blocked
7. Vaultwarden (see [Vaultwarden](#vaultwarden)):
   - In the tailnet policy, let the operator own `tag:vaultwarden` (`"tag:vaultwarden": ["tag:k8s-operator"]` in `tagOwners`) and grant `tcp:443` on it to the users who need the vault only
   - `docker run --rm -it vaultwarden/server /vaultwarden hash --preset owasp`, then `task seal:vaultwarden` with the printed `ADMIN_TOKEN` → `services/vaultwarden/vaultwarden-admin.sealedsecret.yaml` (also updates the `checksum/admin-token` annotation in `vaultwarden.statefulset.yaml`, which restarts Vaultwarden once synced). Until then `/admin` is disabled
8. TOLO (see [TOLO](#tolo)):
   - `task seal:tolo` → `services/tolo/cluster/tolo.sealedsecret.yaml` (generates every value of the Secret `tolo`: the signing keys, the client secrets, the database passwords and the seed users `owner` and `staff`, whose passwords are `OWNER_PASSWORD` and `STAFF_PASSWORD`, or random when unset). `KEYS=<key>,...` seals only those keys into the existing file, and `task check:tolo-secrets` (run by `task lint`) checks that the keys the services read, the keys the task generates and the sealed keys are the same
   - `task seal:tolo-firebase` with the web app settings and the edge-bridge service account key of the Firebase test project → `services/tolo/cluster/tolo-firebase.sealedsecret.yaml`
   - `task seal:tolo-fcm` with the key of the notification service account of the same project, which needs `cloudmessaging.messages.create` → `services/tolo/cluster/tolo-fcm.sealedsecret.yaml`
   - Put the model of the crowd detection on the NAS as `/nfs/k8s/tolo-models/yolo26n.onnx`, readable by everyone (export it as in tolo-web `docs/setup-for-detection-model.md`)
9. `task seal:primind` with the `.env` of the primind Compose and the FCM service account key → `services/primind/primind.sealedsecret.yaml`, `services/primind/primind-gcp-credentials.sealedsecret.yaml`

## Reproducing what Argo CD renders
Tools are pinned in `mise.toml` (`mise install`).
Helm repositories are registered in `.helm/` of this repository, not in the user's global Helm config (`HELM_REPOSITORY_CONFIG`/`HELM_REPOSITORY_CACHE` in `mise.toml` and `Taskfile.yml`); `task repos` fills it. Dependencies from OCI registries (`oci://`) need no repository; prefer them when the upstream publishes one.
- `task render APP=<component>`: `helm template` of a Helm component with the same release name and namespace as its Application, `kustomize build` of a kustomization
- `task render:cilium`: Cilium with the pin and values from `cilium/`
- `task render:apps`: the Applications generated by the root app
- `task lint`: lint and render everything (run before pushing)

## Upgrading a component
1. Change the dependency `version` in `platform/<component>/Chart.yaml` (or `services/<component>/Chart.yaml`)
2. `task deps:update APP=<component>` to rewrite `Chart.lock`
3. `task render APP=<component>` to review the result, then commit

The image of a kustomization is pinned by `newTag` under `images` in its `kustomization.yaml`.

kustomize in `mise.toml` follows the version Argo CD builds with, so Renovate does not update it on its own. On a PR that changes the argo-cd chart, the `kustomize-version` workflow commits the matching version (the chart's Argo CD release, `KUSTOMIZE_VERSION` in its `hack/tool-versions.sh`); `task check:kustomize` (part of `task lint`) checks it locally, `FIX=true` rewrites it.

Cilium is changed in lab-cilium (bump `version.yaml` one minor version at a time, see `cilium/README.md`). Push it there, then move the pointer here: `git submodule update --remote cilium` and commit `cilium`.

## Publishing a service
Services are published on the internet through the Gateway `public` (namespace `public-gateway`): Cloudflare terminates TLS, the tunnel (cloudflared) forwards every hostname to the Gateway over HTTP, and the Gateway picks the HTTPRoute by hostname.

1. If the service needs authentication, create its Cloudflare Access application for the hostname first. Nothing enforces this: a hostname without an Access application is public as soon as its record exists
2. Add an HTTPRoute next to the service:
   ```yaml
   apiVersion: gateway.networking.k8s.io/v1
   kind: HTTPRoute
   metadata:
     name: foo
     namespace: foo
   spec:
     parentRefs:
       - name: public
         namespace: public-gateway
     hostnames:
       - foo.mercuryksm.net
     rules:
       - backendRefs:
           - name: foo
             port: 80
   ```
3. external-dns creates the proxied CNAME `foo.mercuryksm.net` → `<tunnel-id>.cfargotunnel.com` plus its TXT ownership record, and deletes them with the HTTPRoute

external-dns only touches records that carry its TXT ownership entry (owner `lab-k8s`), so subdomains served by other tunnels are never changed; an HTTPRoute for a name that already exists is skipped (see the external-dns logs). It manages CNAME records only. Pick hostnames directly under `mercuryksm.net`: the free Universal SSL certificate does not cover deeper levels.

## Storage
`ceph-rbd` provisions RBD images in the Proxmox Ceph pool `k8s` through the Ceph user `client.k8s`, which can only use that pool. Its reclaim policy is Retain: deleting a PVC keeps the image (`rbd -p k8s ls` on a Proxmox host, remove it by hand).
`ceph-rbd-ephemeral` is the same but with the reclaim policy Delete, for data that should go with its PVC (the databases of the TOLO verification environment).

`nfs-csi` provisions volumes on the NAS export `192.168.110.5:/nfs/k8s`, each in `<namespace>-<pvc>-<pv>`.
The export must allow the k8s VMs (`192.168.110.0/24`) and let root create directories (`no_root_squash`).
The Proxmox storage `strix0` (`/nfs/proxmox`) is a different export, reachable from the Proxmox hosts (`192.168.20.0/24`) only.
VictoriaMetrics keeps its data on `ceph-rbd` (20Gi, 15 days).

## Vaultwarden
`https://vault.<tailnet>.ts.net` is served by a Tailscale Ingress without Funnel, so only tailnet devices that the policy grants reach it; there is no HTTPRoute on the public Gateway. Clients (browser extension, mobile app) need Tailscale connected to sync; the offline cache keeps the vault readable.

- Signups are closed. Invite an address from `/admin` (Users → Invite); without SMTP the invited address can register directly
- No SMTP and no mobile push (the apps sync on open and periodically)
- Backup: the CronJob `vaultwarden-backup` runs at 03:30 JST next to the Vaultwarden Pod (the RBD volume is ReadWriteOnce), takes a consistent SQLite copy with `vaultwarden backup` and writes `vaultwarden-<UTC time>.tar.gz` (db.sqlite3, attachments, sends, RSA key) to `192.168.110.5:/nfs/k8s/vaultwarden-backup`, deleting archives older than 30 days. The PV is static with Retain, so the archives outlive the PVC and the Application. A failed run fires KubeJobFailed. Run one now: `kubectl -n vaultwarden create job --from=cronjob/vaultwarden-backup backup-manual`
- Restore: scale the StatefulSet to 0, extract the archive into the data volume (remove `db.sqlite3-wal` and `db.sqlite3-shm` first), `chown -R 1000:1000`, scale back to 1

## TOLO
`services/tolo/kustomization.yaml` takes the base of tolo-manifest at a fixed commit (`ref`) and adds the component `services/tolo/cluster`, which holds everything specific to this cluster. It also adds the component `components/idp` of tolo-manifest at the same commit, which replaces fakeidp with the real IdP (tolo-idp), and `services/tolo/idp`, which gives it its issuer `https://auth.tolo.mercuryksm.net`, its HTTPRoute and its network policies; its keys are in the Secret `tolo`. Preview environments keep fakeidp. A preview environment for a tolo-manifest pull request can reuse the component on top of the base of the pull request, in its own namespace: both Secrets are sealed cluster-wide, and the hostnames sit in the HTTPRoutes and `ROOT_DOMAIN` of web.

- The initContainer `models` of web copies the model of the crowd detection from the NAS (`/nfs/k8s/tolo-models/yolo26n.onnx`, the static PV `tolo-models`) to the `models` volume of the base at every start, so the NAS is needed only when web starts. To change the model, replace the file and restart web. A preview environment needs a PV of its own with the same share, since a PV binds to one PVC
- The databases use `ceph-rbd-ephemeral` and delete their PVCs with the StatefulSet, so deleting the Application or a database StatefulSet deletes the data and the RBD image. Argo CD recreates a deleted StatefulSet with an empty database; restart the service that uses it (`kubectl -n tolo rollout restart deploy/<service>`) to migrate again (and, for tenant-management, to seed the fixed tenant)
- The namespace denies all traffic except within itself and to DNS; each workload accepts only its callers, and only web, edge-bridge and the public port 8080 of service-gateway accept the public Gateway (the databases their service, the internal port 8090 of service-gateway the backends, flow-control observation). Only edge-bridge, realtime and notification reach outside the cluster, to `*.googleapis.com`, and service-gateway and web, to the issuer `auth.tolo.mercuryksm.net`: the issuer has to be the same URL for browsers and Pods, so they reach tolo-idp back through Cloudflare and the public Gateway
- notification sends pushes through FCM in the Firebase test project, with the service account key in the Secret `tolo-fcm`; the staff app must be built with the same project. Previews send for real too, to the devices registered in them
- Traces: every service that exports OTLP (all but flow-control, fakeidp and tolo-idp) gets `OTEL_EXPORTER_OTLP_ENDPOINT=http://alloy.logging.svc:4318` and `k8s.namespace.name` in `OTEL_RESOURCE_ATTRIBUTES` (`otel.deployment.patch.yaml`), so its spans go to Tempo through Alloy under its default `service.name` (`tolo-<service>`, `jetstream-http-push` for push-relay), and a preview is told apart by its namespace. CiliumNetworkPolicy `alloy` lets every Pod reach Alloy on 4318
- The Job `seed` of the base, an Argo CD PostSync hook, fills the fixed event with the mock data of tolo-web through tolo-idp and service-gateway, so both accept it: it logs in as the seed user and exchanges the token for the event. It runs only while the event has never been published and publishes it last, so a later sync keeps what was edited in the console
- The seed user `owner` owns the fixed tenant, and `staff` is a staff member of it without a role on any event until the owner grants one (`staff-sub` and `tenant-staff.sql` in `services/tolo/idp`). Both log in at `https://tolo.mercuryksm.net`, and their passwords are in the Secret: `kubectl -n tolo get secret tolo -o jsonpath='{.data.seed-users\.json}' | base64 -d`. tolo-idp reads the seed users at startup only and refuses to start when they disagree with its database, so sealing `seed-users.json` again with a new password means deleting the StatefulSet `tolo-idp-db` too; to add a user, seal it with the current passwords and restart tolo-idp. A new database password likewise needs its database StatefulSet deleted, since PostgreSQL keeps the password it was created with
- No hostname of TOLO is behind Cloudflare Access: web requires a login at tolo-idp, and edge-bridge and service-gateway verify the tokens of their callers. Anyone can sign up and register a tenant of their own
- Tenant hosts (`<tenant_id>.tolo.mercuryksm.net`) are one level below the zone, which Universal SSL does not cover: they need an Advanced Certificate Manager certificate for `*.tolo.mercuryksm.net`, and external-dns has to create the wildcard record

### TOLO previews
A comment `/preview` on a pull request of a TOLO service repository publishes an amd64 image of its head and asks tolo-manifest for a preview environment; tolo-manifest opens a pull request on `preview/<repo>-<number>` that sets the image tag, labelled `preview` and `slot-<k>` (`/preview stop`, closing the pull request, or 7 days without a push or `/preview` closes it). The ApplicationSet `services/tolo-previews` polls the open `preview` pull requests every 2 minutes (as the GitHub App of Argo CD Notifications, Secret `argocd-notifications-github`: the unauthenticated limit of 60 requests an hour is shared by the whole LAN) and renders each as the Application and namespace `tolo-s<k>`:

- The source is the base of the pull request head, plus the components `services/tolo/cluster` and `services/tolo/preview` of this repository's `main` (the latter adds the namespace with its labels, so deleting the Application deletes the namespace, its databases and their RBD images). A change of the components reaches a running preview on its next push or a hard refresh, since Argo CD caches the rendering per source revision
- Patches per preview: the HTTPRoute hostnames `s<k>.tolo.mercuryksm.net` and `*.s<k>.tolo.mercuryksm.net`, `ROOT_DOMAIN` of web, the PV `tolo-models-tolo-s<k>` (a PV binds to one PVC) and the fixed tenant and event of the ConfigMap `tolo-fixture`, derived from the tolo-manifest pull request number so that a slot used again starts with a fresh tenant in Firestore
- Argo CD Notifications reports each preview to the source pull request in two steps: it sets the commit status `argocd/tolo-preview` on the head of the tolo-manifest pull request once that revision is Synced and Healthy, or failed to sync or start (`notifications` in `platform/argocd/values.yaml`), and the workflow `preview-status.yml` of tolo-manifest comments on the source pull request. The GitHub App whose key is in the cluster only needs Commit statuses: Read and write on tolo-manifest (`task seal:argocd-notifications`)
- Slots `s1` to `s5` are covered by an Advanced Certificate Manager certificate for `*.s1.tolo.mercuryksm.net` to `*.s5.tolo.mercuryksm.net`; more slots need it extended first
- Previews have no Cloudflare Access and mock the login, so anyone who opens one acts as the owner of its tenant: keep real data out of them, and do not leave personal devices registered for pushes

## Secrets
- Only SealedSecrets are committed (`*.sealedsecret.yaml`); plaintext `*secret.yaml` files are gitignored
- The `seal:*` tasks build the Secret in memory from environment variables or a prompt and pipe it to `kubeseal`, so plaintext never touches the disk
- SealedSecrets can only be decrypted by the cluster that sealed them. Rebuilding the cluster means sealing again, or restoring the controller key: export it from the old cluster (`kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml`) and pass the file to the lab-proxmox bootstrap (`task k8s:bootstrap SEALED_SECRETS_KEY=<file>`), which applies it before the controller starts

## Sealed Secrets key backup
- `task backup:sealed-secrets` writes every controller key to `~/sealed-secrets-keys-<date>.sops.yaml`, encrypted with sops to the age keys in `../lab-proxmox/.sops.yaml` (only `data` is encrypted, so the key names stay readable). Keep it offline and in Vaultwarden
- The controller adds a new key every 30 days and keeps the old ones, so take a new backup after each renewal
- `task restore:sealed-secrets FILE=<backup>` applies the keys and restarts the controller

## primind
`services/primind` runs the backend of primind as it ran with `compose.prod.yaml` on the VM `primind`: the same images, the same Service names, and every key of its `.env` in the Secret `primind` (loaded with `envFrom` by the services that read the `.env`). Migrations run with atlas as an initContainer of central-backend and time-mgmt from `files/migrations`.

- `cloudflared-api` connects to the remotely-managed tunnel of `CLOUDFLARE_TUNNEL_TOKEN_API`, whose ingress (in the Cloudflare dashboard) sends `primind-api.mercuryksm.net` to `http://central-backend:8080`. Only one environment may run a connector of this tunnel, or Cloudflare balances requests across two databases
- The databases, Redis and NATS keep their data on `ceph-rbd` (`data-<statefulset>-0`)
- Metrics go to VictoriaMetrics through the Prometheus-path OTLP receiver of Alloy (`OTEL_EXPORTER_OTLP_METRICS_ENDPOINT=alloy.logging.svc:9090`; the services fix the path `/api/v1/otlp/v1/metrics`). The dashboards `Services Overview` and `Throttle Overview` (`dashboards/`) are in the Grafana of victoria-metrics
- Traces go to Tempo through the OTLP receiver of Alloy (`OTEL_EXPORTER_OTLP_ENDPOINT=alloy.logging.svc:4318`) and are searched in Grafana with the datasource `Tempo`
- asynqmon has a ClusterIP Service only: `kubectl -n primind port-forward svc/asynqmon 8080`
