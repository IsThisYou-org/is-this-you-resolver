# Is This You resolver

Docker Compose for the Is This You resolver and DNS-over-HTTPS stack. It runs container images. It does not build them. The Handshake full node image is not on Docker Hub yet, so CI builds that one from its repository before the handshake live checks. The definition of `jamesstevens/is-this-you-icann-resolver` is in `is-this-you-icann-resolver/` so that directory can move into its own repository. This compose file only names the image.

| Service | Image | Profiles | Role |
| --- | --- | --- | --- |
| `is-this-you-hsd-full-node` | `jamesstevens/is-this-you-hsd-full-node` | `handshake`, `tls-handshake` | Handshake full node |
| `ethereum-dns-gateway` | `jamesstevens/ethereum-dns-gateway` | `handshake`, `tls-handshake` | ENS names, UDP port 53 |
| `handshake-volume-resolver` | `jamesstevens/handshake-volume-resolver` | `handshake`, `tls-handshake` | dnsdist, HAProxy, root_proxy, and one BIND process with two views |
| `is-this-you-icann-resolver` | `jamesstevens/is-this-you-icann-resolver` | `icann`, `tls-icann` | Local ICANN root (Unbound) |
| `json-doh-proxy` | `jamesstevens/json-doh-proxy` | `json`, `icann`, `handshake`, `tls-icann`, `tls-handshake` | JSON DoH / API |
| `easy-nginx` | `jamesstevens/easy-nginx` | `tls-handshake`, `tls-icann` | TLS termination |

BIND is not its own container. The views in the image are `recursive` (resolver) and `root` (ICANN root secondary).

`.eth` is answered by `ethereum-dns-gateway`. The Hub image must be the Python build from PR #2 (branch `cursor/python-ens-gateway-8047`, commit `55b89a7` or later). This file does not build that image.

The `json-doh-proxy` README is at <https://github.com/james-stevens/json-doh-proxy>.

## Modes

`.env` sets `COMPOSE_PROFILES=handshake`, so `docker compose up` starts the full Handshake stack. That is the same set of services a plain `docker compose up` used to start.

A `--profile` flag replaces that list. It does not add to it. `docker compose --profile json up -d` is only the json mode. The same is true of `COMPOSE_PROFILES=json docker compose up -d`. TLS is not an add-on profile. `tls-handshake` is the Handshake stack plus easy-nginx, and `tls-icann` is the icann stack plus easy-nginx.

Compose does not tell a container which `--profile` flags were used, so there is no profile-less service that can fail only when no mode was selected. The `.env` default is what keeps a plain `up` on the full stack.

| Mode | Included | Handshake | Cost | Suits | Trust |
| --- | --- | --- | --- | --- | --- |
| `json` | `json-doh-proxy` | No | Lightest. No chain and no local copy of the root | A small site that wants the JSON API for ICANN names. Not a large site: with no `LOCAL_ICANN_ROOT`, `servers=icann-root` sends `rd=0` `do=1` queries straight to the roots `d`, `f`, `j` and `k` | The client's own validation |
| `icann` | `is-this-you-icann-resolver` and `json-doh-proxy` | No | The root zone, a few tens of megabytes. No Handshake chain | Sites that want their own ICANN root and DNSSEC validation, without Handshake | DNSSEC, using the root trust anchor in `is-this-you-icann-resolver` |
| `handshake` | `is-this-you-hsd-full-node`, `ethereum-dns-gateway`, `handshake-volume-resolver` and `json-doh-proxy` | Yes | About 80 GB while the chain first synchronises, about 43 GB after compacttree | Operators who serve Handshake names | The trust anchor is the blockchain. Anyone validating independently needs their own full node / stack |
| `tls-icann` | The `icann` stack plus easy-nginx | No | Same as `icann`, plus the nginx proxy | The `icann` case, when this host should terminate TLS | Same as `icann` |
| `tls-handshake` | The `handshake` stack plus easy-nginx | Yes | Same as `handshake` | The `handshake` case, when this host should terminate TLS | Same as `handshake` |

```bash
docker compose --profile json up -d
docker compose --profile icann up -d
docker compose --profile handshake up -d
docker compose --profile tls-icann up -d
docker compose --profile tls-handshake up -d
```

`json` leaves `LOCAL_ICANN_ROOT` unset and sets `DOH_SERVERS` to `https://dns.google/dns-query,https://cloudflare-dns.com/dns-query`. Ordinary queries go to Google and Cloudflare over DoH. `servers=icann-root` is handled inside json-doh-proxy, which this repository does not build.

`icann` points json-doh-proxy at `172.30.53.60`. `DOH_SERVERS` and `LOCAL_ICANN_ROOT` are both that address. `is-this-you-icann-resolver` runs Unbound from Alpine 3.24. It holds `.` as an `auth-zone` in the RFC 8806 style: `for-downstream: no`, `for-upstream: yes`, `fallback-enabled: yes`, with `zonemd-check` and `zonemd-reject-absence`. The zone is transferred from the ICANN transfer servers `192.0.32.132` and `192.0.47.132` and from `c` and `f` root. Unbound uses that copy for its own lookups and validates with the root trust anchor (copied into the chroot at start-up). It does not serve the zone authoritatively to clients, so `rd=0` queries are not answered with `AA=1` from this copy of the root. Private-range clients have `allow_snoop`, so an `rd=0` query can return data already in the cache; an uncached `rd=0` query is typically REFUSED. Ordinary client queries use `rd=1`. Until `jamesstevens/is-this-you-icann-resolver` is published, build it locally with `is-this-you-icann-resolver/dkmk`. This repository does not push the image.

`handshake` keeps the previous environment. `DOH_SERVERS` is `172.30.53.20`. `LOCAL_ICANN_ROOT` is unset.

The JSON API container is always named `json-doh-proxy`. Compose needs a separate service key per environment. `json-doh-proxy` is in `handshake` and `tls-handshake`. `json-doh-proxy-icann` is in `icann` and `tls-icann`. `json-doh-proxy-json` is in `json`. `docker logs json-doh-proxy` follows the container, whichever mode is running.

## Traffic path

The path below is the `handshake` profile.

HTTPS arrives at optional easy-nginx, which terminates TLS and proxies plain HTTP:

- `api.isthisyou.org` → `json-doh-proxy` port 80 (JSON API)
- `doh.isthisyou.org` → `handshake-volume-resolver` port 80 (binary DoH)

`json-doh-proxy` sends the query to dnsdist over UDP/53, and over TCP/53 when the answer is truncated. Binary DoH is served by dnsdist. HAProxy sits in front of it because nginx cannot speak to dnsdist directly. HAProxy forwards to dnsdist with `proto h2` on `127.0.0.1:800`. Classic DNS on port 53 goes straight to dnsdist.

dnsdist splits on the RD flag. RD=1 goes to the BIND `recursive` view. RD=0 goes to root_proxy. Root-zone queries from the recursive view also go to root_proxy.

root_proxy asks the BIND `root` view first. When that answer is NXDOMAIN, it sends the same query to the Handshake full node and returns that answer. An NXDOMAIN for an RD=0 query on the root zone therefore carries the Handshake SOA.

## .eth

Port 53, binary DoH, and the JSON API all arrive at dnsdist.

dnsdist sends RD=1 to the BIND `recursive` view. That view has a static-stub for `eth.` when `ETH_MASTERS` is set. The stub asks `172.30.53.50` on UDP port 53. That address is `ethereum-dns-gateway`.

The gateway treats every name it is asked as an ENS name.

RD=0 does not use the gateway. Those queries go to root_proxy.

The gateway does not listen on TCP. BIND asks it over UDP. If an answer is too big, BIND may retry on TCP, and that retry fails. WALLET, PTR, URI, and TXT stay small, so they stay on UDP.

`ETH_MASTERS` is already in the volume-resolver image. No change to that image is required for `.eth`.

handshake-volume-resolver PR #15 is not on `master` yet (`60ed633` on `dev`). It deletes the `forever` zone from `etc/with_eth.inc`. Until that image is rebuilt and pushed, `ETH_MASTERS` also sends `forever.` to the gateway.

## Requirements

- Docker Engine with Compose v2
- For the `handshake` profile, about 80 GB free while the chain first synchronises, on the filesystem that holds the data directory (below). After `hsd-rpc compacttree` the chain is about 43 GB. The `json` and `icann` profiles use very little disk
- For the `handshake` and `icann` profiles, UDP and TCP port 53 free on the host. The `json` profile does not publish port 53
- For `handshake` or `tls-handshake`, a local `jamesstevens/is-this-you-hsd-full-node` image until that tag exists on Docker Hub. See [Handshake full node image](#handshake-full-node-image)
- For `tls-handshake` or `tls-icann`, TCP ports 80 and 443, and a PEM (below)

`handshake-volume-resolver` and `is-this-you-icann-resolver` each transfer the ICANN root zone, so the host needs outbound DNS to those servers. The full node needs outbound access to the Handshake network. The gateway needs outbound HTTPS to its Ethereum RPC host. With both RPC variables empty, that host is `ethereum.publicnode.com`. Client networks often block or intercept outbound port 53; HTTPS / DoH is the reliable way to query this service.

## Run

### Handshake full node image

`jamesstevens/is-this-you-hsd-full-node` replaces `jamesstevens/handshake-full-node`. It is not on Docker Hub yet. Compose sets `pull_policy: if_not_present`, so a local image is used when one exists, and Compose pulls when the local image is absent.

The source is <https://github.com/IsThisYou-org/is-this-you-hsd-full-node>. Until [pull request 1](https://github.com/IsThisYou-org/is-this-you-hsd-full-node/pull/1) merges, build branch `cursor/hsd-upstream-build-3923`. After it merges, build `master`. CI reads that branch from `HSD_FULL_NODE_REF` at the top of `.github/workflows/ci.yml`.

```bash
git clone --depth 1 --branch cursor/hsd-upstream-build-3923 \
  https://github.com/IsThisYou-org/is-this-you-hsd-full-node.git
cd is-this-you-hsd-full-node
date +%Y%m%d.%H%M > build.txt
docker build -t jamesstevens/is-this-you-hsd-full-node .
```

Do not commit `build.txt`. The Dockerfile copies it into the image. `./dkmk` in that repository tags the short name `is-this-you-hsd-full-node`, which this compose file does not use.

The chain stays in `data/is-this-you-hsd-full-node` (or the same directory under `DATA_DIR`).

From this directory:

```bash
docker compose up -d
```

That is the `handshake` profile, from `.env`. It starts the full node, the resolver, and json-doh-proxy. easy-nginx stays off. TLS for that stack is its own profile, because a `--profile` flag replaces the `.env` list:

```bash
docker compose --profile tls-handshake up -d
```

The other modes are in [Modes](#modes).

`handshake-volume-resolver` starts with the full node. It does not wait for that node to become healthy, so ICANN names BIND already holds can be answered while hsd is still loading the chain. Handshake names wait until the full node has caught up with the chain. ICANN answers in that profile wait until BIND has loaded the root zone. In the `icann` profile they wait until Unbound has loaded its `auth-zone`.

To stop, without deleting the chain data:

```bash
docker compose down
```

`down` stops the services in the active profile. After `--profile json` or `--profile icann`, pass that same profile (or the same `COMPOSE_PROFILES` value) so those containers are included. A plain `docker compose down` follows `.env`, which is `handshake`.

That leaves the host directories in place. Deleting `data/is-this-you-hsd-full-node` (or the same directory under `DATA_DIR`) makes the node fetch the chain again.

Host state for every container that needs a disk lives under one directory, `./data` by default:

| Host path | Container | Mounted at |
| --- | --- | --- |
| `data/is-this-you-hsd-full-node` | `is-this-you-hsd-full-node` | `/opt/data` (chain in `hsd/`, owned by uid 850) |
| `data/ethereum-dns-gateway` | `ethereum-dns-gateway` | `/opt/data` |
| `data/handshake-volume-resolver` | `handshake-volume-resolver` | `/opt/data` |
| `data/is-this-you-icann-resolver` | `is-this-you-icann-resolver` | `/opt/data` |
| `data/easy-nginx` | `easy-nginx` | `/opt/data` |

To put that whole tree on another disk, set `DATA_DIR` to an absolute host path. Compose reads it when it interpolates the bind mounts. It is not an environment variable inside a container. Copy the committed `data/` tree to the new root first, so `easy-nginx/etc/nginx.input` (or `easy-nginx/etc/nginx.yaml`, when that is your config) is still present, then add your PEMs there.

```bash
DATA_DIR=/srv/isthisyou docker compose up -d
```

Logs:

```bash
docker compose logs -f is-this-you-hsd-full-node
docker compose logs -f json-doh-proxy
```

Logs follow the active profile, same as `up`. For json or icann, pass that `--profile`, or use `docker logs json-doh-proxy`.

`handshake-volume-resolver` writes syslog to `logs/messages` inside its data directory (on the host: `data/handshake-volume-resolver/logs/messages`). `is-this-you-hsd-full-node`, `ethereum-dns-gateway`, `is-this-you-icann-resolver` and easy-nginx do the same under their own `data/` directories. `SYSLOG_STDOUT` is unset on the full node, the gateway and `is-this-you-icann-resolver`, so they match the other services.

A local check of classic DNS, once the root zone is loaded:

```bash
dig @127.0.0.1 example.com A
dig @127.0.0.1 bitsofcode.eth WALLET
```

The second check needs the Python gateway image from PR #2, and outbound HTTPS to Ethereum.

A local check of the JSON API, from inside json-doh-proxy (the image includes `curl`):

```bash
docker compose exec json-doh-proxy curl -fsS 'http://127.0.0.1/dns/api/v1.0/resolv?name=example.com'
```

## Public endpoints

- JSON API: <https://api.isthisyou.org/>. The parameters `servers` and `rd` exist only on this API. `servers` is the name used by json-doh-proxy.
- Binary DoH: <https://doh.isthisyou.org/>. Those parameters are not accepted here.
- Classic DNS on the same host names, port 53, TCP and UDP.

json-doh-proxy also answers `/dns/api/v1.0/resolv` and `/resolv`, as described in its own README.

Only the JSON API (json-doh-proxy) accepts UTF-8 names in `name=` and converts them to Punycode. Binary DoH and port 53 need Punycode first. Clients should convert the name themselves, and should not use an ICANN-strict IDN converter, because Handshake names often contain Unicode that ICANN rules reject. Emoji names are common.

## TLS profiles

`tls-handshake` and `tls-icann` each start a whole mode plus easy-nginx. Use one when this host should terminate TLS. A cloud-provider TLS shedder, or any other proxy on the instance, uses the plain HTTP ports of the matching mode instead:

- host port 8080 → `json-doh-proxy` port 80, the JSON API (every mode)
- host port 8081 → `handshake-volume-resolver` port 80, binary DoH (`handshake` and `tls-handshake`)

Both are plain HTTP. Limit them to the external shedder, with a security group or the equivalent. The shipped `doh.isthisyou.org` proxy goes to `172.30.53.20`, which is up in `handshake` and `tls-handshake`.

```bash
docker compose --profile tls-handshake up -d
docker compose --profile tls-icann up -d
```

### Config file

easy-nginx reads one file under `/opt/data/etc/`. Compose mounts `data/easy-nginx/` at `/opt/data`, so on the host the directory is `data/easy-nginx/etc/`.

It looks for `nginx.yaml` first. When that file is present, it is the config.

When `nginx.yaml` is absent, easy-nginx reads `nginx.input`. When both files are present, `nginx.yaml` is the config.

With neither file present, easy-nginx starts with no proxy host names.

This repository ships `data/easy-nginx/etc/nginx.input`. Keep that file, or put `nginx.yaml` in the same directory. The easy-nginx repository is <https://github.com/james-stevens/easy-nginx>.

`172.30.53.30` is `json-doh-proxy`. `172.30.53.20` is `handshake-volume-resolver`. Both listen on port 80. These are the static addresses in `compose.yaml`. If those addresses change, change the config to match. The name `isthisyou.org` is the basename of the PEM.

#### Flat file

Each line is space-separated:

```text
P <cert-name> <destination-URL> <host-name> [host-name...]
```

`P` means proxy. The shipped lines are:

```text
P isthisyou.org http://172.30.53.30/ api.isthisyou.org
P isthisyou.org http://172.30.53.20/ doh.isthisyou.org
```

An `http://` URL with no port uses port 80. Extra host names on the same line share that proxy.

#### YAML file

The same two proxies:

```yaml
proxy:
  isthisyou.org:
    api: 172.30.53.30
    doh: 172.30.53.20
```

`proxy` means a reverse proxy. `isthisyou.org` is the cert name and the domain suffix. It is the basename of the PEM.

A label with no dot, such as `api`, is the host name `api.isthisyou.org`. The value is the backend address. Write the address on its own. easy-nginx adds `http://`. With no port, the port is 80. With no path, the path is `/`.

Blank lines and lines starting with `#` are skipped.

- A list of addresses load-balances that host name.
- An address may include a port, for example `172.30.53.20:80`.
- `addr` is one address, or a list of addresses. It sits under the label.
- `path` is the path on the backend, for example `/dns/api/v1.0/resolv`. It sits under the label.
- `also` adds more host names, under the label.
- In `also`, `.` (a single dot) means the bare domain, `isthisyou.org`.
- In `also`, a value with no dot gets the domain suffix. A value that contains a dot is the full host name.
- A label equal to the domain is the bare domain: `isthisyou.org: 172.30.53.30`.

`websock` uses the same shape as `proxy`, and adds WebSocket headers.

### PEM

Put one file at:

```text
data/easy-nginx/pems/isthisyou.org.pem
```

Inside the container that path is `/opt/data/pems/isthisyou.org.pem`. The file holds the private key and the certificate together. easy-nginx uses that same file as both the certificate and the key. It must be valid for `api.isthisyou.org` and `doh.isthisyou.org`.

Supply `data/easy-nginx/pems/<domain>.pem` on the host. `<domain>` is the cert name in the flat file, and the domain key in YAML. Do not commit these files. Each one contains the private key. This repository ignores `data/easy-nginx/pems/*.pem` and any `*.pem` elsewhere. The `pems` directory in git contains only `.gitkeep`.

Place the file before the first start of the profile. If you add it later:

```bash
docker compose --profile tls-handshake restart easy-nginx
```

The same host directory is scratch space. The container creates directories there, including `logs` and `htdocs`.

`NGINX_PLAIN_WEB=Y` serves files from `/opt/data/htdocs` and does not load the proxy map. `dkrun` in that repository sets `NGINX_PLAIN_WEB=N`. This compose file leaves the variable unset, so the proxy map is used. No easy-nginx variables are set here, because that README lists none.

## Volumes

| Mount under `./data` (or `DATA_DIR`) | Container path | Purpose |
| --- | --- | --- |
| `is-this-you-hsd-full-node/` | `/opt/data` | Handshake chain data, in `hsd/` inside that directory. Allow about 80 GB for the first synchronisation, about 43 GB after compacttree. The container also writes `logs/` here. |
| `ethereum-dns-gateway/` | `/opt/data` | Gateway syslog, in `logs/`. |
| `handshake-volume-resolver/` | `/opt/data` | Resolver state and syslog. Optional authoritative zones go in `auth_zones/`, one file per zone, file name equal to the zone name. handshake-volume-resolver PR #13 (merge `e7ccf5b`, 11 November 2026) fixed `start_named` so an empty `/opt/data/auth_zones` no longer loads a zone named `*`. The fix reaches Docker Hub `latest` only after that image is rebuilt and pushed. Until the published image includes the fix, create `auth_zones` only when it contains zone files. |
| `is-this-you-icann-resolver/` | `/opt/data` | Chroot and zone file (`unbound/root.zone`), trust anchor, control socket, and syslog in `logs/`. Profile `icann` only. |
| `easy-nginx/` | `/opt/data` | easy-nginx scratch space, `etc/nginx.yaml` or `etc/nginx.input`, and `pems/`. Profiles `tls-handshake` and `tls-icann` only. |

`is-this-you-hsd-full-node` stores the chain in `/opt/data/hsd`. `start_hsd` creates that directory and changes its owner to user `hsd` (uid 850, gid 850), then runs hsd with `su-exec`. The container itself stays root: port 53 is bound as root, and `rd_bit_proxy` then drops to `daemon`. The root filesystem is read-only. `/run` and `/tmp` are symlinks to `/dev/shm`, so Compose sets `shm_size` to 256 MB and adds `NET_BIND_SERVICE`.

`rd_bit_proxy` listens on port 53. RD=0 goes to hsd's authoritative port 5349. RD=1 goes to the resolver port 5350. Those two ports are not published on the host. hsd's HTTP API on 12037 stays on localhost inside the container and is not published. The image defines no HEALTHCHECK. A failed start does not exit: the script sleeps, and `ps` shows `sleep 1001` (hsd), `sleep 1002` (proxy binary missing) or `sleep 1003` (log directory). Compose marks the service healthy when `dig -s 127.0.0.1 . NS` inside the container is NOERROR with the `aa` flag. That answer is returned before the chain has finished synchronising. The health check stays on the full node. `handshake-volume-resolver` does not wait for it. It starts while hsd is still loading, so BIND can answer ICANN names it already holds.

hsd in this image is v8.0.0 (`9f013c1cb7f92edf94db69fbd69daf34adf655fb`). `start_hsd` always passes `--chain-migrate=4 --wallet-migrate=7`.

## Environment

Set here, so the services can reach each other:

| Variable | Service | Value | Why |
| --- | --- | --- | --- |
| `HSD_MASTERS` | `handshake-volume-resolver` | `172.30.53.10` | Required list of Handshake nodes. `172.30.53.10` is `is-this-you-hsd-full-node`. No port is set, so root_proxy uses port 53, where `rd_bit_proxy` listens. |
| `ETH_MASTERS` | `handshake-volume-resolver` | `172.30.53.50` | ENS gateway addresses, separated by `;`. `172.30.53.50` is `ethereum-dns-gateway`. No port is set, so BIND uses UDP port 53. This builds the `eth.` static-stub. |
| `DOH_SERVERS` | `json-doh-proxy` | `172.30.53.20` in `handshake`. `172.30.53.60` in `icann`. `https://dns.google/dns-query,https://cloudflare-dns.com/dns-query` in `json` | Where ordinary queries go. In `handshake`, `172.30.53.20` is `handshake-volume-resolver`. In `icann`, `172.30.53.60` is `is-this-you-icann-resolver`. In `json`, the two values are Google and Cloudflare DoH. |
| `LOCAL_ICANN_ROOT` | `json-doh-proxy` | unset, except `172.30.53.60` in `icann` | Local root for `servers=icann-root`. Unset in `json` and `handshake`, so that parameter queries roots `d`, `f`, `j` and `k` with `rd=0` and `do=1`. Set in `icann` to the Unbound address. |
| `ETH_RPC_URL` | `ethereum-dns-gateway` | empty unless set on the host | Optional JSON-RPC URL. When set, this wins. |
| `ALCHEMY_API_CODE` | `ethereum-dns-gateway` | empty unless set on the host | Optional Alchemy key. Used when `ETH_RPC_URL` is empty. Calls go to `https://eth-mainnet.g.alchemy.com/v2/<key>`. |
| `HSD_LOG_LEVEL` | `is-this-you-hsd-full-node` | empty unless set on the host | hsd log level. Empty keeps the image default `info`. |
| `HSD_ADDITIONAL_PARAMS` | `is-this-you-hsd-full-node` | empty unless set on the host | Extra hsd arguments. Empty keeps `--no-sig0 --no-wallet`. A set value replaces that pair, so repeat either flag in the value when you still want it. `start_hsd` always adds the migrate flags as well. |
| `SYSLOG_SERVER` | `is-this-you-hsd-full-node` | empty unless set on the host | `<host[:port]>`. Checked first. Empty leaves syslog on the data volume. |
| `SYSLOG_STDOUT` | `is-this-you-hsd-full-node` | empty unless set on the host | `Y` writes syslog to stdout. Used only when `SYSLOG_SERVER` is empty. |

If `ETH_RPC_URL` and `ALCHEMY_API_CODE` are both empty, the gateway uses `https://ethereum.publicnode.com`.

The network `resolver` is `172.30.53.0/24`. root_proxy (`HSD_MASTERS`) accepts numeric IPv4 addresses with an optional `:port` only, not host names. That is why the network uses fixed addresses in this subnet, which also sits inside the image's default BIND allow list (`172.16.0.0/12`). Assigned addresses: `.10` full node, `.20` volume resolver, `.30` json-doh-proxy, `.40` easy-nginx, `.50` ethereum-dns-gateway, `.60` is-this-you-icann-resolver.

Left at the image defaults, and documented by those READMEs:

- `DOH_SESSIONS` (json-doh-proxy worker count)
- `DNSDIST_STATS_KEY` and `DNSDIST_STATS_ACL` — set both to open dnsdist metrics on port 8083. This file does not choose a password.
- `SYSLOG_STDOUT` and `SYSLOG_SERVER` on the gateway and on `is-this-you-icann-resolver`. Both stay unset, so logs go to `/opt/data/logs/messages`.

## Ports on the host

| Published | Goes to |
| --- | --- |
| `53/tcp`, `53/udp` | `handshake` and `tls-handshake`: dnsdist in `handshake-volume-resolver`. `icann` and `tls-icann`: Unbound in `is-this-you-icann-resolver`. Not published in `json` |
| `8080` | `json-doh-proxy` port 80, JSON API. Plain HTTP. Published in every mode. |
| `8081` | `handshake-volume-resolver` port 80, binary DoH. Plain HTTP. `handshake` and `tls-handshake` |
| `127.0.0.1:9119` | BIND metrics |
| `127.0.0.1:8405` | HAProxy metrics |
| `127.0.0.1:8083` | dnsdist metrics, only after the two stats variables above are set |
| `127.0.0.1:9167` | Unbound Prometheus metrics (`unbound_exporter`), `icann` and `tls-icann` |
| `80`, `443` | easy-nginx. Profiles `tls-handshake` and `tls-icann` only |

`127.0.0.1:9167` is deliberately bound to loopback, as are the other metrics ports. A Prometheus merger or proxy on the Docker host can scrape every container's loopback exporter and expose a single port, so fewer ports stay open.

- [exporter-merger](https://github.com/rebuy-de/exporter-merger) merges several `/metrics` endpoints into one.
- [exporter_exporter](https://github.com/QubitProducts/exporter_exporter) is a reverse proxy that puts several exporters behind one port (`/proxy?module=...`).

If you are not running one, change the bind address in `compose.yaml`.

The gateway's UDP port 53 is not published. Only BIND on the `resolver` network sends queries there. Client TCP to host port 53 still works. The TCP limit is the last hop, from BIND to the gateway.

Host port 8080 stays published in `tls-handshake` and `tls-icann`. Port 8081 stays published in `tls-handshake`. easy-nginx uses host ports 80 and 443. Limit 8080 and 8081 to the external TLS shedder, with a security group or the equivalent.

Handshake peer port 12038 is not published by `compose.yaml`. The node still synchronises over outbound connections. Without inbound 12038 it is a private node, not a public one. To run a public node, publish `12038/tcp` on `is-this-you-hsd-full-node` and open it in the firewall. Ports 5349 and 5350 stay inside the container. Clients reach the node through `rd_bit_proxy` on the `resolver` network, port 53.

Containers use `restart: unless-stopped`. The component `dkrun` scripts are interactive and do not set a restart policy.

## Continuous integration

GitHub Actions (`.github/workflows/ci.yml`) runs on push and on pull request. Two jobs replace `COMPOSE_PROFILES` from `.env`.

The icann job sets `COMPOSE_PROFILES=icann`. There is no Handshake node and no TLS. It pulls the published images named in `compose.yaml` and checks classic DNS on port 53, DNS-over-HTTPS on port 8080, and the Unbound Prometheus metrics on `127.0.0.1:9167`.

The handshake job sets `COMPOSE_PROFILES=handshake`. There is no TLS. `jamesstevens/is-this-you-hsd-full-node` is not on Docker Hub, so the job clones `HSD_FULL_NODE_REPO` at `HSD_FULL_NODE_REF`, writes `build.txt` with `date +%Y%m%d.%H%M` in that clone, and builds the image under the Hub name. The image stays on the runner. The job then pulls the other published images and runs live checks against the full profile: an RD=0 root NS answer from the full node, classic DNS on port 53, a signed `com` SOA, and DNS-over-HTTPS on port 8080. A validating SERVFAIL for a broken DNSSEC name stays on the icann job. Handshake names wait for a synchronised chain, so those queries are left out of CI. `HSD_FULL_NODE_REF` is `cursor/hsd-upstream-build-3923` until pull request 1 merges, then `master`.

The hosted runner's `systemd-resolved` stub holds port 53, so each job turns that stub off before publishing the port. Each other image is tested in its own repository.
