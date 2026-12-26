# Deployment

GoodBones needs a place to run one container image, one Postgres database and a
mail provider. There are two suggested paths:

| Path | Choose it when |
| --- | --- |
| [Fly.io and Neon](#flyio-and-neon) | You want to start. There is little to operate, and nodes get a private network and DNS. |
| [Terraform and Kubernetes on AWS or GCP](#terraform-and-kubernetes) | You already operate Kubernetes, or you need your own network, access controls or cloud contract. |

Start with the first path if you are not sure. The image and the settings are the
same on both paths, so you can move later. The app does not depend on either one.

These files were checked with local releases and containers, without a cloud
account. Try your configuration in a staging environment first.

## Prepare the application

1. Add a [mail adapter](accounts.md#mail) for production in
   `config/prod.exs`. A release does not start without one. Read its
   credentials from the environment in `config/runtime.exs`.
2. Set [the client address source](#client-address). A header source also needs
   trusted proxy ranges. The `peer` source uses the direct connection.
3. Create the secrets once and put them in the secret store of your platform:

   ```sh
   openssl rand -base64 48              # SECRET_KEY_BASE
   openssl rand -hex 32                 # RELEASE_COOKIE
   (umask 077; openssl rand 32 > vault.key)   # the file for VAULT_KEY_FILE
   ```

   Keep a copy of the vault key apart from the database backups. If you lose it,
   you cannot read the encrypted secrets. Do not commit any of these values.

| Variable | Value |
| --- | --- |
| `DATABASE_URL` | A **direct** Postgres connection. See [database](#database). |
| `PHX_HOST` | The public host name. The app expects HTTPS in front of it. |
| `SECRET_KEY_BASE`, `RELEASE_COOKIE` | The same values on all nodes |
| `VAULT_KEY_FILE` | The path of a file with exactly 32 bytes, the same on all nodes |
| `LOGIN_FROM` | The sender address of sign-in codes |
| `CLIENT_IP_SOURCE`, `TRUSTED_PROXIES` | See [client address](#client-address). |
| `DNS_CLUSTER_QUERY` | Optional. A DNS name that returns the private address of each node |
| `NODE_IP` | The private address of this node. Fly.io supplies it as `FLY_PRIVATE_IP`. |
| `DATABASE_CA_FILE` | Optional. The CA file, if the database does not use a public CA |
| `VAULT_READ_KEY_FILE` | Optional. The second key during a [rotation](settings-and-secrets.md#vault-key-rotation) |
| `PORT`, `POOL_SIZE`, `ECTO_IPV6`, `DIST_PORT` | Optional. The defaults are 4000, 10, off and 4370. |

## Fly.io and Neon

1. In Neon, create a project in a region near your Fly.io region. Copy the
   **direct** connection string, not the pooled one. Turn off **Connection
   pooling** in the connection dialog. The host name must not contain `-pooler`.
   See [why](#database).
   Turn off scale to zero for production. Oban polls the database, so an idle
   app still keeps it active.
2. Create the app with `fly apps create`, and save this as `fly.toml`. Replace
   the example names.

   ```toml
   app = "your-app"
   primary_region = "iad"
   kill_signal = "SIGTERM"
   kill_timeout = 90

   [deploy]
     release_command = "/app/bin/good_bones eval GoodBones.Release.migrate"
     strategy = "rolling"

   [env]
     PHX_HOST = "app.example.com"
     LOGIN_FROM = "sign-in@example.com"
     VAULT_KEY_FILE = "/run/keys/vault"
     DNS_CLUSTER_QUERY = "your-app.internal"
     CLIENT_IP_SOURCE = "fly-client-ip"
     TRUSTED_PROXIES = "172.16.0.0/12"   # EXAMPLE. Confirm first: "Client address"

   [[files]]
     guest_path = "/run/keys/vault"
     secret_name = "VAULT_KEY"

   [http_service]
     internal_port = 4000
     force_https = true
     auto_stop_machines = "off"
     auto_start_machines = false

     [[http_service.checks]]
       path = "/readyz"
       interval = "15s"
       timeout = "3s"
       grace_period = "20s"

   [[vm]]
     size = "shared-cpu-1x"
     memory = "1gb"
   ```

3. Put `DATABASE_URL`, `SECRET_KEY_BASE`, `RELEASE_COOKIE`, `VAULT_KEY` and your
   mail credentials in Fly.io secrets. `VAULT_KEY` is the Base64 form of
   `vault.key`, because Fly.io decodes it into the file. Use
   `fly secrets import`, which reads standard input, to keep the values out of
   your shell history.
4. Run `fly deploy`, then `fly scale count 2`. The release command applies the
   migrations before any machine changes. If it fails, the deploy stops.
5. Add your domain with `fly certs add`, then [check the
   deployment](#check-the-deployment).

Do not let Fly.io stop idle machines. They also run the jobs.

## Terraform and Kubernetes

Use Terraform for the slow-changing parts and your usual deploy tool for the
application. Then a release does not need permission to change the network.

| Terraform manages | AWS | GCP |
| --- | --- | --- |
| Private network and cluster | VPC, EKS | VPC, GKE |
| Postgres, with backups and high availability | RDS for PostgreSQL | Cloud SQL for PostgreSQL, private IP |
| Database certificate | Put the RDS CA bundle in `DATABASE_CA_FILE` | Use a CA mode and DNS name that support host name checks, and supply the CA file |
| Image registry | ECR | Artifact Registry |
| Secret store | Secrets Manager | Secret Manager |
| HTTPS entry | Application Load Balancer | Application Load Balancer |

Keep Terraform state in an encrypted, access-controlled remote backend with
locking. State can contain secrets, so let Terraform create the empty secret
entries and add the values separately. Use a tool such as External Secrets to
copy them into Kubernetes.

The part that matters to GoodBones is below. It expects two Kubernetes secrets:
`good-bones-env` with the secret variables, and `good-bones-keys` with the key
file `vault`.

```yaml
apiVersion: v1
kind: Service
metadata: {name: good-bones-nodes}
spec:
  clusterIP: None                  # DNS returns the address of each pod
  publishNotReadyAddresses: true   # nodes connect before they are ready
  selector: {app: good-bones}
  ports: [{name: epmd, port: 4369}]
---
apiVersion: v1
kind: Service
metadata: {name: good-bones}
spec:
  selector: {app: good-bones}
  ports: [{name: http, port: 80, targetPort: http}]
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: good-bones}
spec:
  replicas: 2
  strategy: {rollingUpdate: {maxUnavailable: 0, maxSurge: 1}}
  selector: {matchLabels: {app: good-bones}}
  template:
    metadata: {labels: {app: good-bones}}
    spec:
      terminationGracePeriodSeconds: 90
      securityContext: {runAsNonRoot: true, runAsUser: 10001, fsGroup: 10001}
      containers:
        - name: app
          image: registry.example.com/good-bones:COMMIT
          ports: [{name: http, containerPort: 4000}]
          envFrom: [{secretRef: {name: good-bones-env}}]
          env:
            - {name: PHX_HOST, value: app.example.com}
            - {name: LOGIN_FROM, value: sign-in@example.com}
            - {name: VAULT_KEY_FILE, value: /run/keys/vault}
            - {name: DNS_CLUSTER_QUERY, value: good-bones-nodes.default.svc.cluster.local}
            # Example for AWS. Use the subnets of your load balancer here and in the
            # NetworkPolicy. For GCP, see "Client address".
            - {name: CLIENT_IP_SOURCE, value: "x-forwarded-for:-1"}
            - {name: TRUSTED_PROXIES, value: "10.0.1.0/24,10.0.2.0/24"}
            - name: NODE_IP
              valueFrom: {fieldRef: {fieldPath: status.podIP}}
          volumeMounts: [{name: keys, mountPath: /run/keys, readOnly: true}]
          startupProbe: {httpGet: {path: /livez, port: http}, periodSeconds: 2, failureThreshold: 60}
          livenessProbe: {httpGet: {path: /livez, port: http}, periodSeconds: 10}
          readinessProbe: {httpGet: {path: /readyz, port: http}, periodSeconds: 10, timeoutSeconds: 3}
          # Give the load balancer time to stop sending new requests.
          lifecycle: {preStop: {sleep: {seconds: 15}}}
          resources: {requests: {cpu: 250m, memory: 512Mi}, limits: {memory: 1Gi}}
      volumes:
        - name: keys
          secret: {secretName: good-bones-keys, defaultMode: 0440}
---
# Allow web traffic only from the load balancer, and node traffic only from other
# nodes. Your cluster must enforce network policies.
apiVersion: networking.k8s.io/v1
kind: NetworkPolicy
metadata: {name: good-bones}
spec:
  podSelector: {matchLabels: {app: good-bones}}
  policyTypes: [Ingress]
  ingress:
    - from: [{ipBlock: {cidr: 10.0.1.0/24}}, {ipBlock: {cidr: 10.0.2.0/24}}]
      ports: [{port: 4000}]
    - from: [{podSelector: {matchLabels: {app: good-bones}}}]
      ports: [{port: 4369}, {port: 4370}]
```

For each deploy:

1. Build the image once and give it the commit as its tag.
2. Run a Kubernetes Job with the new image, the same environment and keys, and
   the command `/app/bin/good_bones eval GoodBones.Release.migrate`. Stop if it
   fails.
3. Update the image in the Deployment and wait for the rollout.

Let the load balancer send traffic directly to the pods: target type `ip` on AWS, and
container-native load balancing on GCP. Otherwise the pods see the address of a
cluster node. Point its health check at `/readyz` and redirect HTTP to HTTPS there.
Kubernetes sends the probes from the node itself, and most network plugins always
allow those. Check this with yours.

## Erlang and Elixir

[`.tool-versions`](../.tool-versions), the [`Dockerfile`](../Dockerfile) and CI use one
exact pair. Change them together. `mix runtime.check` and the build enforce these
version floors. The dates show which advisories the review covered.

| Series | First accepted release | Advisories reviewed through |
| --- | --- | --- |
| Erlang/OTP 27 | 27.3.4.21 | [9 December 2026](https://github.com/erlang/otp/security/advisories) |
| Erlang/OTP 28 | 28.5.0.10 | the same |
| Erlang/OTP 29 | 29.2 | the same |
| Elixir 1.19 | 1.19.7 | [29 October 2026](https://github.com/elixir-lang/elixir/security/advisories) |
| Elixir 1.20 | 1.20.5 | the same |

The following pairs passed the full suite, including the hot patch and
LiveView tests, on 26 December 2026. CI tests the pinned pair.

| | OTP 27.3.4.21 | OTP 28.5.0.11 | OTP 29.2.1 |
| --- | --- | --- | --- |
| Elixir 1.19.7 | Yes, the default | Yes | [Not supported by Elixir](https://hexdocs.pm/elixir/compatibility-and-deprecations.html) |
| Elixir 1.20.5 | Yes | Yes | Yes |

A later series is allowed, but we did not test it. Run the full suite with it first. After
a new advisory, raise the numbers in `mix.exs` and this table. On Elixir 1.20, some
dependencies, such as Cloak, show warnings of their own.

## How it works

### Database

**Use the direct Postgres endpoint, not a transaction pooler.** On Neon, this is
the host without `-pooler`. The app does not need an external pooler, because
Ecto already keeps a pool of open connections on each node and reuses them.

A direct connection keeps normal Postgres session behavior. Oban needs it for
`LISTEN` and `NOTIFY`, and session settings, session locks and migrations work as
usual. A transaction pooler can move each transaction to a different session, so
these can fail. This also applies to PgBouncer in transaction mode.

`POOL_SIZE` limits the Ecto pool of each node. Oban adds one connection to listen,
so plan for:

```text
(POOL_SIZE + 1) x (nodes + extra nodes during a deploy) + migrations and consoles
```

With the default of 10, two nodes use 22 connections, and 33 while a third node
starts. Keep the total below the `max_connections` of the database, with some to
spare. If you add nodes, reduce `POOL_SIZE` or use a larger database.

The app always uses TLS and verifies the certificate and the host name. It
ignores `sslmode` in the URL.

### Migrations

Run them once before the new nodes start, not from each node. A lock makes a second
run wait, so an accidental overlap is safe. Old nodes keep
running while the schema changes, so first add, then deploy code that uses the
addition, and remove old columns in a later deploy.

### Clustering

One node works without discovery. Connected nodes share Knob notifications,
[profile notices](profile-notices.md) and live page disconnects. A node that
misses a Knob notification checks Postgres once a minute. Jobs coordinate through
Postgres without a cluster. [Hot patches](hot-patches.md) reach only the node
that receives the request and its connected peers.

Each node takes the name `good_bones@NODE_IP`. Every five seconds it looks up
`DNS_CLUSTER_QUERY` and connects to the addresses that it finds. IPv4 and IPv6
both work, but use one of them for all nodes.

- `RELEASE_COOKIE` must be the same on all nodes. To change it, restart them all.
- **Anyone who has the cookie and can reach the node ports can run code on your
  servers.** Traffic between nodes is not encrypted. Keep ports 4369 and 4370 on
  a private network.
- Old and new releases connect to each other during a rolling deploy. Keep
  messages between nodes compatible for one release.

### Health and shutdown

- `/livez` shows that the web server answers. Use it to restart a node.
- `/readyz` also needs the database. Use it to route traffic, never to restart a
  node, because a restart does not repair a database.

At `SIGTERM`, a node asks live pages to reconnect elsewhere, finishes open
requests, and then finishes running jobs. This takes at most about 60 seconds.
The examples allow 90, which includes the wait for the load balancer. Oban can
[rescue interrupted jobs](conventions.md#background-jobs) with attempts left.

### HTTPS

The proxy ends HTTPS and must set `X-Forwarded-Proto`. The app redirects other
requests to HTTPS and sends an HSTS header, which tells browsers to use only HTTPS for
this host for a year. `/livez` and `/readyz` also answer over HTTP. See
`config/prod.exs`.

### Client address

Sign-in limits use the client address. Behind a proxy, the app sees only the address
of the proxy, and clients can write a header such as `X-Forwarded-For` themselves. So
you say which header to use and which proxies to trust:

| Traffic arrives directly from | `CLIENT_IP_SOURCE` | `TRUSTED_PROXIES` |
| --- | --- | --- |
| Fly.io | `fly-client-ip` | Confirm it first. `172.16.0.0/12` is only an example. |
| AWS Application Load Balancer | `x-forwarded-for:-1` | The subnets of the load balancer |
| GCP external Application Load Balancer | `x-forwarded-for:-2` | `35.191.0.0/16,130.211.0.0/22` |
| The clients, without a proxy | `peer` | Not used |

The number counts from the end of the list, because the proxy adds its values there.
If you add a CDN or another proxy, choose the header, the position and the addresses
again.

A request from any other address keeps that address, and the app logs the first one:
`Ignored fly-client-ip from 10.0.0.9, which is not in TRUSTED_PROXIES`. Look for this
line after the first deploy. If the range is too narrow, all users share one limit. If
it is too wide, another machine in it can forge an address.

**Fly.io: confirm the range before you deploy for real use.** We found no official
range for its proxy, and we did not verify the example. In a staging app, set
`TRUSTED_PROXIES` to `192.0.2.1`, which matches no machine, and open the sign-in page.
The log line shows the address that the proxy uses. Ask Fly.io which range is stable,
and use the narrowest one that it confirms. For AWS and GCP, check the current
documentation of the provider in the same way.

`TRUSTED_PROXIES` must not contain addresses that other workloads use. Also restrict
port 4000 to the proxy where your platform can do so, as the network policy above does.

## Check the deployment

Run the release commands on a node with `fly ssh console` or `kubectl exec`.

1. `curl https://app.example.com/readyz` returns `ok`.
2. `/app/bin/good_bones rpc 'IO.inspect Node.list()'` shows the other nodes.
3. Create the first admin. Choose someone you trust to deploy code. Every admin
   can apply [hot patches](hot-patches.md). The address appears in your shell history.

   ```sh
   /app/bin/good_bones rpc '{:ok, _} = GoodBones.Accounts.create_user("you@example.com", admin: true)'
   ```

4. Sign in with that address. This checks mail, jobs, cookies and the database.
5. Open **Runtime settings** and check that the page stays connected.
6. Check that the log has no `Ignored ... TRUSTED_PROXIES` line, and that
   `SELECT count(DISTINCT source_hash) FROM login_codes` grows when you request a code
   from another network.
7. Deploy again while you use the app. No request should fail.
8. Restore a database backup in staging, with the copy of the vault key.

To go back, deploy the previous image and leave the database as it is. This works only
if the previous version can use the new schema, so keep each migration compatible with
the version before it. During a vault key rotation, keep the current key files.
