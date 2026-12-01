# mongodb-rpi4

MongoDB 8.0 for the Raspberry Pi 4, as a Docker image and as a Gentoo binary package.

Official arm64 builds since MongoDB 5.0 require ARMv8.2-A. The Pi 4's Cortex-A72 is
ARMv8.0-A, so `mongo:5` and later die on it with `Illegal instruction`, and `mongo:4.4.18`
is the last official image that runs. This repository builds current MongoDB for the
Pi 4 instead.

```bash
docker pull ghcr.io/bassdr/mongodb-rpi4:8.0
```

## How it is built

- Gentoo's [`dev-db/mongodb`](https://packages.gentoo.org/packages/dev-db/mongodb) ebuild,
  built inside `gentoo/stage3` on GitHub's native arm64 runners. The ebuild already removes
  MongoDB's `-march` flags. This repository adds `-O2 -pipe -mcpu=cortex-a72`: only
  instructions a Pi 4 has, scheduled for its core.
- The allocator is gperftools' tcmalloc, MongoDB's allocator before 8.0. The 8.0 default,
  Google's tcmalloc, maps memory near 2^45 and aborts at startup (`MmapAligned() failed`)
  on Raspberry Pi kernels, which give processes 39-bit (512 GB) address spaces.
- Every build is tested on qemu's `cortex-a72` CPU model, limited to a 39-bit address space,
  before it is pushed. The runners'
  own cores are newer than a Pi 4's and would not catch a stray ARMv8.1+ instruction.
  The test starts `mongod` and pings it. The entrypoint is tested separately: root user
  creation, `--auth`, and a restart.
- A daily workflow builds the newest 8.0.x in the Gentoo tree, unless that tag already
  exists. A Gentoo version bump is therefore what triggers a new image.

## Image

| Tag | |
|---|---|
| `8.0` | newest 8.0.x |
| `8.0.34` etc. | one version; pin this one in production |

The image is a drop-in for the official `mongo` image on the parts deployments rely on:

- `/data/db` and `/data/configdb` volumes, port 27017, runs as user `mongodb`.
- Arguments starting with `-` are passed to `mongod`.
- `mongod` listens on all interfaces unless you pass `--bind_ip`.
- `MONGO_INITDB_ROOT_USERNAME` / `MONGO_INITDB_ROOT_PASSWORD` create a root user on first
  start and turn on `--auth`.

- On that first start, `*.js` files in `/docker-entrypoint-initdb.d` run against
  `MONGO_INITDB_DATABASE` (default `test`), and `*.sh` files are sourced. The
  [Omada controller's external MongoDB setup](https://github.com/mbentley/docker-omada-controller/tree/master/external_mongodb)
  works unchanged; CI runs its `omada.js`.

The shell is the legacy `mongo` shell (MongoDB's build still produces it), not `mongosh`:
use `mongo` in health checks and init scripts.

The image holds `mongod`, `mongos`, `mongo`, `bash` and exactly the libraries they load,
taken from the build. There is no distribution underneath.

### On a Pi, next to other services

By default WiredTiger takes half of (RAM − 1 GB) as cache: 3.5 GB on an 8 GB Pi. Size it
for your data instead:

```yaml
services:
  mongo:
    image: ghcr.io/bassdr/mongodb-rpi4:8.0.34
    restart: unless-stopped
    command: ["--wiredTigerCacheSizeGB", "0.5"]
    environment:
      MONGO_INITDB_ROOT_USERNAME: admin
      MONGO_INITDB_ROOT_PASSWORD: ${MONGO_PASSWORD}
    volumes:
      - mongo-data:/data/db
      - mongo-config:/data/configdb

volumes:
  mongo-data:
  mongo-config:
```

Upgrading an existing database follows MongoDB's rules: one major version at a time, with
`featureCompatibilityVersion` set before each step (4.4 → 5.0 → 6.0 → 7.0 → 8.0).

## Gentoo binary package

Each release has the `.gpkg.tar` the image was built from. It is built against the
official Gentoo arm64 binhost's packages (default `23.0` profile), so it needs a
compatible `openssl` and `curl`:

```bash
mkdir -p /var/cache/binpkgs/dev-db/mongodb
cp mongodb-8.0.34-1.gpkg.tar /var/cache/binpkgs/dev-db/mongodb/
emaint binhost --fix
emerge --usepkgonly --ask =dev-db/mongodb-8.0.34
```

## Building it yourself

On an arm64 machine (or with qemu-user registered for arm64):

```bash
docker buildx build --platform linux/arm64 --build-arg MONGODB_VERSION=8.0.34 -t mongodb-rpi4 .
docker buildx build --platform linux/arm64 --build-arg MONGODB_VERSION=8.0.34 \
  --target binpkg --output type=local,dest=binpkg .
```

## License

The build files here are MIT. MongoDB itself is under the
[Server Side Public License](https://www.mongodb.com/legal/licensing/server-side-public-license);
the images and packages contain MongoDB built from its upstream sources with Gentoo's patches.
This project is not affiliated with MongoDB, Inc. or Gentoo.
