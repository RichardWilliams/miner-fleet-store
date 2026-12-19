# DECISIONS

Permanent decisions for this repo. Each entry carries Statement / Why /
Revisit-if. Entries are appended as part of the originating PR that makes the
decision, atomic with the structural change that implements it (codespace
CLAUDE.md RULE #0).

Entries 1-3 transcribe decisions the operator settled while scoping the store
work, recorded in `miner-fleet-store#1`'s issue body; they were captured by the
bootstrap PR ahead of the structural change that implements them. Entries 4-5
are decisions made by `#1` itself — the PR that landed the manifests, the compose
file and the directory layout — and are appended by that PR, atomic with the
change, per codespace CLAUDE.md RULE #0. Entry 6's ownership claim was corrected,
and entry 8 appended, by the PR closing `#8` — the fix for a fresh-install
crash loop caused by that entry's original, unverified claim about who creates
and owns the bind-mount source. That same PR appended entry 9, recording the
gate it added to enforce the `server` service's hardening mechanically.

Entries 10-17 are appended by the PR closing `#11` — the PR that added the
release driver `scripts/release.sh` and the fail-closed gates beside it
(`scripts/check-release-notes-drift.sh`, `scripts/check-deploy-contract.sh`,
`scripts/check-secret-leak.sh`). They record, in order: where the listing's
release notes come from, how they are spelled, which direction the
compose-versus-contract relationship runs in, the single policy that keeps the
networked gates off the network, why the release-PR review exemption named in
`#11`'s scope is not built in this repo, where the credential-leak control
lives and what it deliberately does not refuse, where the driver stops — at
the commit, with the push left to the operator — and the duplicate-block
waiver every future release bump re-trips and clears.

Entry 18 is appended by the PR closing `#26`, which decoupled the test fixtures
from the store's real release versions. That coupling had blocked a release
commit at the pre-commit dangling-reference check. Entry 16's paragraph on the
gate classification was rewritten by the PR closing `#25`, which made the
driver's `--repo` required and asserted.

Entry 19 is appended by the PR closing `#33`, which moved the release into its
own worktree and took branch creation out of the driver. That PR also amended
entry 16's statement where it named the release branch; the rest of entry 16
is unchanged.

Entry 20 is appended by the PR closing `#40`, which renamed the release driver
from `scripts/release.sh` to `scripts/prepare-release.sh`, because the codespace
reserves the basename `release.sh` for release drivers that push. That PR also
amended entry 16 and entry 19 where they named the driver. In entry 16 it
superseded the paragraph that rejected the rename, keeping the account of what
happened before it, and restated the reason `--repo` is kept now that no push
gate reads it. Every other path in an earlier entry that named the driver was
updated to its new name; the paragraph above that records `#11` adding it keeps
the name it was added under.

---

## 1. Store id `pipfox`, app id `pipfox-miner-fleet`, app directory name equal to the app id, compose service named `server`

**Statement.** The store id is `pipfox`. The app id is `pipfox-miner-fleet`. The
app directory at the repo root is named `pipfox-miner-fleet` — byte-for-byte the
app id, with no suffix, no variation, and no separate display slug. The
application service in `docker-compose.yml` is named `server`, and `app_proxy`'s
`APP_HOST` is `pipfox-miner-fleet_server_1`. These four names are one identifier
chain: each derives from the one before it, so changing any name requires
updating everything downstream of it in the same commit — a store-id change
reaches all four, a service rename reaches only `APP_HOST`.

**Why.** umbrelOS imposes the first two links. An app id must be
prefixed with the id of the store that ships it, so the app cannot be called
`miner-fleet` while the store is called `pipfox` — umbreld will not resolve it.
And the app is located on disk by its id, so the directory name must equal the
app id exactly; a mismatch makes the app invisible to the store scan rather than
producing a diagnosable error. Because the store id feeds the app id and the app
id feeds the directory name, a partial rename leaves the store in a state that
looks correct in the diff and silently fails to install.

The service name is the fourth link in that same chain, and fails the same way.
Umbrel injects `app_proxy` — the reverse proxy and authentication layer in front
of the app — and it locates the application container by the compose-generated
name in `APP_HOST`. Compose derives that name from the project (the app id) and
the service, so `pipfox-miner-fleet_server_1` is only correct while the service
is literally named `server`. Rename the service, or change the app id without
updating `APP_HOST`, and the container starts healthy while the proxy in front of
it resolves nothing: the operator sees a gateway error in the browser and no
indication anywhere that the configuration is wrong.

**Revisit if.** umbrelOS drops the store-id prefix requirement, the
id-equals-directory-name requirement, or `app_proxy`'s `<app-id>_server_1`
host-resolution convention; or the operator retires the `pipfox` store identity
in favour of a different one. A store-identity change sits at the head of the
chain, so it moves all four names in a single commit.

---

## 2. The app runs on bridge networking, not `network_mode: host`

**Statement.** The app's compose service uses standard Docker bridge networking.
`network_mode: host` is not used.

**Why.** The functional requirement is that the container can reach arbitrary
miners on the operator's LAN over TCP/HTTP. A bridge-networked container already
does this — outbound connections to LAN addresses are routed normally, so a
sweep over the miners' HTTP API works without host networking. `network_mode:
host` buys exactly one additional capability: receiving broadcast and mDNS
traffic, which matters only for discovery-by-announcement. The fleet is
enumerated by sweeping a known address range instead, so that capability is not
needed. The cost of taking it anyway is concrete: Umbrel's `app_proxy` — which
provides the app's authentication layer and its reverse proxy — does not work for
a host-networked service, so choosing `network_mode: host` means giving up
authentication in front of the app.

**Revisit if.** Discovery genuinely requires broadcast or mDNS (a sweep over the
known range proves insufficient in practice), AND an authentication path that
does not depend on `app_proxy` is designed first. Both conditions must hold —
the second is not optional, because dropping `app_proxy` without a replacement
removes the only thing standing in front of the app.

---

## 3. The image is pinned by semver tag AND sha256 digest together

**Statement.** The image reference in the compose file carries both a semver tag
and a sha256 digest, in the form `<image>:<semver>@sha256:<digest>`. Three forms
are banned: `latest` (or any moving tag), a bare commit SHA as the tag, and a
digest with no tag beside it.

**Why.** The two identifiers do different jobs and neither substitutes for the
other. The digest is what makes a deployment reproducible — it names exactly one
image, so what umbreld pulls is what was tested, and a re-tagged upstream cannot
silently change what runs. The tag is what makes the deployment legible — a human
reading the compose file, or an operator deciding whether to accept an update,
needs to know which release this is; a bare digest is unreadable and a bare
commit SHA carries no ordering, so neither answers "is this newer than what I am
running". `latest` fails both jobs at once: it is neither reproducible nor
informative, and it turns every unrelated upstream push into an unrequested
deployment change. Together, tag-plus-digest gives a reference that a human can
read and a machine cannot misresolve.

**Revisit if.** umbrelOS's manifest format stops accepting a combined
tag-and-digest reference, or a release process is adopted that provides an
equally reproducible and equally legible identifier — the requirement is the pair
of properties, not this particular syntax.

---

## 4. The pinned digest is the multi-arch INDEX digest, not a per-platform manifest digest

**Statement.** The `@sha256:` value in `docker-compose.yml` is the digest of the
multi-arch image INDEX — the value on the `Digest:` line of
`docker buildx imagetools inspect ghcr.io/richardwilliams/miner-fleet:X.Y.Z`. It
is NOT any of the per-platform manifest digests listed underneath it in that
command's `Manifests:` section. DEPLOY.md § 3 step 1 states which line to read.

**Why.** Both values are valid 64-hex digests and both are immutable, so nothing
about the syntax distinguishes them and no check catches the wrong one: a
per-platform digest is *silently correct today and silently wrong the moment the
index changes*. umbreld resolves the index and selects the platform entry from
it, so pinning an inner manifest bypasses that selection and couples the store to
one specific platform build. Today the index contains exactly one real platform
(`linux/amd64`, entry 4) plus an attestation manifest, which is precisely what
makes the mistake invisible — the wrong pin would deploy correctly right up until
the release that adds or changes a platform, at which point it breaks with no
diff to explain it.

The distinction is a CORRECTNESS property, not a security one. Both forms are
equally immutable content-addressable pins; the security review confirmed the
supply-chain guarantee is identical either way. What differs is whether umbreld
can still resolve the right artefact after the index changes.

**Revisit if.** umbreld changes how it resolves image references (verify against
its source, not by observing that a deployment happened to work), or the image
stops being published as a multi-arch index, or miner-fleet's runtime image stops
carrying `node` with a global `fetch` — the compose healthcheck shells out to
both, an assumption that lives in the sibling repo's Dockerfile and nothing here
guards.

---

## 5. The app icon is self-hosted in this repo and referenced by its raw URL

**Statement.** The icon asset is committed at `pipfox-miner-fleet/icon.svg` and
`umbrel-app.yml`'s `icon:` field points at this repo's own
`raw.githubusercontent.com` URL on the `main` ref. It is NOT hosted on a
third-party image host such as svgur or imgur, and the URL is deliberately NOT
pinned to a commit SHA.

**Why.** Umbrel renders the tile from an https URL, and a community-store app
directory holds only the two YAML files, so the icon must be hosted somewhere.
Self-hosting keeps it versioned with the manifest that references it and puts no
third party in the dashboard's render path.

The `main` ref is a deliberate exception to entry 3's pinning discipline, on
mechanical grounds: a commit-SHA-pinned icon URL cannot be authored in the commit
that introduces the icon, and squash-merge destroys the branch SHA, so it could
only be set by a post-merge edit. The risk it would remove — a hostile icon
force-pushed over `main` — already requires write access to this repo, at which
point the `icon:` field is equally rewritable. Entry 3's digest pin is different
in kind: it defends against a compromised registry credential with no git access.
`gallery` entries follow this same rule.

**Revisit if.** Umbrel supports a directory-relative icon path, or this repo
takes external contributors — at which point `main` is no longer operator-only
and the trade-off changes shape.

---

## 6. Persistent state is a `${APP_DATA_DIR}/data:/data` bind mount, declared with the release that writes to it

**Statement.** The `server` service mounts `${APP_DATA_DIR}/data` onto the
container's `/data` — the app's default `MINER_FLEET_DATA_DIR`. The mount is
declared in the same store release that pins the first image which writes to
disk (miner-fleet `0.2.0`), never before and never after it.

**Why.** miner-fleet `0.2.0` persists its discovered inventory and telemetry
samples to a SQLite database under its data directory; without a declared volume
umbreld replaces the container on every version bump and that state is destroyed,
with the symptom (inventory empties after an update) sitting far from the cause
(no volume). `${APP_DATA_DIR}/data:/data` is the documented, shipped Umbrel
pattern — `${APP_DATA_DIR}` is the host-side app-data directory umbreld exports
into the compose environment. That contract — the `export APP_DATA_DIR`, its
`${UMBREL_ROOT}/app-data/${app}` value, and the `MINER_FLEET_DATA_DIR` = `/data`
default it feeds — is established and cited in the SIBLING repo (miner-fleet
`DECISIONS.md` entry 12 and `src/config/runtimeConfig.ts`), which owns it. This
store relies on that citation rather than re-deriving a second set of upstream
`file:line`s: those line numbers drift with every upstream commit (the
`legacy-compat/app-script` export/build lines have already moved across umbreld
releases), so pinning them here only creates a third copy to rot. The directory
**survives app updates and is removed only on uninstall**: umbreld's update copies
the app files (including this `docker-compose.yml`, so a new `volumes:` / `env_file:`
lands) over an explicit whitelist that never includes the `data/` subdirectory, and
uninstall removes the whole data directory via `app.ts`'s
`fse.remove(this.dataDirectory)`. The shipped precedent is vaultwarden's
`${APP_DATA_DIR}/data:/data`. An earlier version of this entry cited
vaultwarden's `user: "1000:1000"` line as the reason that mount is writable —
that was wrong and shipped a fresh-install crash loop (`#8`): `user:` governs
which uid the CONTAINER runs as and has no bearing on how Docker creates a
MISSING bind-mount source on the HOST side. What actually makes vaultwarden's
mount (and this app's) writable on a fresh install, the falsification-sweep
evidence behind it, and the mechanical check that now enforces it are recorded
once, in full, in DECISIONS.md entry 8 — this entry defers to it rather than
re-deriving the same mechanism a second time.

The ORDERING is the load-bearing half: the volume and the disk-writing image ship
together. Volume-first (before the writing image) declares storage nothing uses;
image-first (before the volume) resets the operator's data on every update until
the volume lands. So both move in one release.

**Revisit if.** umbrelOS changes where app-data lives or how it is preserved
across updates (verify against its source, not by observing a deployment), or the
app's container-side data directory moves off `/data`.

---

## 7. Operator runtime configuration is read from a data-volume env file the operator creates, never committed here

**Statement.** Per-install runtime configuration whose value is environment- or
operator-specific — first and foremost `MINER_FLEET_SUBNETS`, the LAN range(s) to
sweep — is delivered to the container via
`env_file: [{ path: ${APP_DATA_DIR}/data/config.env, required: false }]` on the
`server` service. The file is created BY THE OPERATOR on the box, inside the
persistent data volume. This repo commits the `env_file` REFERENCE only; it never
commits a real subnet, IP, hostname, MAC, or any other environment-specific value.

**Why.** This repo is PUBLIC and umbreld clones it unauthenticated, so a real LAN
range in any committed file is a codespace RULE #1 leak. The value must therefore
come from the box — and it must SURVIVE app updates, or the operator re-enters it
every release. Three facts force this exact shape:

- The app reads `MINER_FLEET_SUBNETS` from its process environment
  (miner-fleet `src/config/runtimeConfig.ts`), and when it is unset auto-derives
  the range from the container's own address — which on Umbrel is the docker
  app-network, not the operator's LAN, so the fleet is empty until it is set.
- umbreld passes a community-app compose NO `--env-file` and exports no custom
  vars (`getumbrel/umbrel` legacy-compat/app-script — the `docker compose`
  invocation carries no `--env-file`; only `APP_DATA_DIR`/`APP_ID`-class vars are
  exported). So a value reaches the container only as a literal in this compose
  or via an `env_file` this compose names.
- A literal here either commits the range (RULE #1) or is wiped on every update,
  because umbreld replaces this compose file on update while preserving the data
  directory (entry 6).

`env_file` pointing INTO the data volume satisfies all three: `${APP_DATA_DIR}` is
interpolated by compose from umbreld's exported environment, the file lives in the
update-surviving data dir, and nothing real is committed. `required: false` lets a
fresh install with no file yet start cleanly (empty fleet) rather than failing on
a missing env file.

The long-form `env_file` entry carrying a `required:` key is a Docker Compose
Specification feature added in **Docker Compose v2.24.0 (2024-01)**. This is a hard
REQUIREMENT of the mechanism, not a nicety: an older Compose rejects the syntax and
the container fails to start on every install and update — strictly worse than the
"empty fleet until configured" state `required: false` exists to avoid. It is
stated here as a checkable requirement, NOT an assumption about what umbrelOS
bundles: current umbrelOS (1.x) ships a Docker Compose well past 2.24, and
DEPLOY.md § 6 has the operator confirm `docker compose version` ≥ 2.24 on their own
box before relying on it (the failure, if their Compose is older, is a loud
install-time parse error, not a silent empty fleet). No shipped `getumbrel/umbrel-apps`
app was found using this long-form syntax, so the version floor is asserted from
the Compose changelog, not from an in-ecosystem precedent.

This supersedes the configuration-surface approach originally scoped in `#5`'s
issue body (an in-app settings UI persisted to the volume): the shipped `0.2.0`
image has no such UI and reads configuration only from the environment, so the
env-file mechanism is what actually works against the image being released.

**Revisit if.** miner-fleet gains an in-app settings surface that persists
configuration to the data volume and reads it at runtime (at which point the
subnet moves there and this entry is reconsidered), or umbrelOS gains a native
per-app settings mechanism that survives updates, or umbreld begins passing a
persistent `--env-file` to community-app compose.

---

## 8. The app template ships `data/.gitkeep`; the bind-mount source is never created by an on-box hook

**Statement.** `pipfox-miner-fleet/data/.gitkeep` is a committed, empty file. Its
sole purpose is to force git — and, downstream, this repo's rsync-based app
template — to carry a `data/` directory alongside `docker-compose.yml`, so that
`${APP_DATA_DIR}/data` (entry 6's bind-mount source) exists, owned `1000:1000`,
before the `server` container ever starts. No on-box script, hook, or chown is
used to create or fix the ownership of this directory.

**Why.** `getumbrel/umbrel` apps.ts `install()` materialises a fresh install's
app-data directory by `rsync --archive --exclude ".gitkeep" <template>/.
<app-data-dir>` and does nothing else to it — it does not pre-create arbitrary
subdirectories, and it has no chown for this app's data path. So a subdirectory
a compose file declares as a bind-mount source exists after install if and only
if the store repo ships it inside the app template; otherwise Docker creates it
`root:root` at `compose up`, and the hardened container (uid 1000, `cap_drop:
ALL`, `no-new-privileges:true`) cannot write into it — `SQLITE_CANTOPEN`
(errcode 14), crash loop, on every fresh install. This was verified, not
assumed: a falsification sweep of `getumbrel/umbrel-apps` found 332 of 333 apps
mounting `${APP_DATA_DIR}/data` ship a committed `data/.gitkeep`, matching this
mechanism. Re-derivable method, run 2026-08-02: shallow-clone
`getumbrel/umbrel-apps`, select every app directory whose `docker-compose.yml`
declares an `${APP_DATA_DIR}/data` bind mount, and check whether that same app
directory ships a committed `data/` directory. `scripts/check-bind-mount-dirs.sh`
now enforces the invariant mechanically — this entry records the choice among
the alternatives that mechanism forecloses:

- **(a) Mount `${APP_DATA_DIR}` itself as `/data`, rather than the `data`
  subdirectory beneath it — REJECTED.** It would work: the app-data root is the
  directory umbreld itself creates and owns, so it is writable with no
  extra step. It is rejected because `${APP_DATA_DIR}` also holds
  `docker-compose.yml` and `umbrel-app.yml` — the exact files umbreld reads to
  run this app — so mounting the root exposes umbreld's own control files to a
  writable mount inside the container. A compromised container could rewrite
  its own compose file or manifest and escalate on the app's next restart. The
  `data` subdirectory carries no such file, so mounting only it keeps the
  container's write access scoped to state it actually owns.
- **(b) A `hooks/pre-start` script doing `mkdir -p` + `chown -R 1000:1000` on
  the box — REJECTED.** This is a real, shipped upstream pattern — the single
  exception in the 333-app sweep (`file-drop`) uses exactly this — and it has a
  genuine advantage a committed directory does not: it would SELF-HEAL an
  existing box already caught by this bug, where a static `data/.gitkeep`
  cannot retroactively fix a `root:root` directory Docker already created. It
  is rejected anyway because it hands umbreld a host-side script that this
  PUBLIC repo would run AS ROOT on every app start, which cuts directly against
  the hardening posture the rest of this file establishes (digest pinning,
  `cap_drop: ALL`, `no-new-privileges:true`) — for the sake of repairing an
  install base of roughly one box, which a documented one-off `chown`
  (DEPLOY.md § 4) already recovers without any code running on the box at all.

No `version` bump accompanies this fix. `data/` is not in umbreld's
`legacy-compat/app-script` update whitelist
(`UPDATE_FILES_WHITELIST_PRE`/`_POST`), so an app UPDATE never touches it —
bumping `version` would deliver nothing to an already-broken box, while also
obligating a content-identical `0.2.1` miner-fleet image re-release purely to
keep `scripts/check-version-drift.sh` green. A fresh install or a reinstall
rsyncs whatever this repo currently holds, so it gets the fix with no version
change at all; an already-broken box is repaired by the manual `chown` in
DEPLOY.md § 4, not by an update. The `chown` and a reinstall are not
equivalent-cost recoveries for a box that already has state: `chown` preserves
it, while `reinstall` runs `uninstall` first, and `uninstall` removes the whole
app-data directory (`app.ts`: `fse.remove(this.dataDirectory)`) — destroying the
inventory/telemetry SQLite history and the operator's `config.env` (entry 7)
before `install` re-creates it from the template. DEPLOY.md § 4 states this.

**Revisit if.** umbreld starts pre-creating declared bind-mount sources itself
(verify against its source, not by observing a deployment that happened to
work), or the install base grows past the point where a documented one-off
`chown` is a reasonable recovery for an already-broken box, or umbrelOS gains a
first-class per-app data-permission mechanism that makes either rejected option
above safe to adopt.

---

## 9. The `server` service's hardening is enforced mechanically, not by inspection

**Statement.** `scripts/check-compose-hardening.sh` asserts, on the `server`
service alone, that `cap_drop:` contains `ALL`, that `security_opt:` contains
`no-new-privileges:true`, that no `network_mode: host` is declared, and that no
host `ports:` are published. It is a `.local-ci.yml` step, so CI runs it, and
the push gate requires a pass marker that only the codespace producer writes,
after it builds and runs this SAME image with the SAME steps over a clean clone
of HEAD (cs#1823). It fails closed on anything it cannot parse.

**Why.** Entries 2 and 6 already record this hardening as a decision, but a
decision recorded in prose is only checked when someone reads the file. The PR
that added this gate verified the property by inspection — every compose line it
changed was a comment, so nothing about the `server` service moved — and that
inspection covers exactly one reading of one diff. It does not survive the next
one. A later edit that drops `cap_drop:` while rewording the prose around it
produces a container that still starts, still passes the version-drift and
bind-mount gates, and silently runs with full capabilities on the operator's box.
The assertion is scoped to `server` because `app_proxy` is Umbrel's injected
reverse-proxy: a directive found there says nothing about the container that runs
the app, so a whole-file match would report safety it never established.

**Revisit if.** umbrelOS stops fronting community apps with `app_proxy` (which is
what makes a published host port unnecessary), or the app acquires a genuine need
for host networking or a retained capability. In either case entries 1, 2 or 6
change first and this gate follows them — the gate is downstream of those
decisions, never the reason to keep one.

---

## 10. `releaseNotes` is the upstream GitHub Release body, never authored here

**Statement.** `pipfox-miner-fleet/umbrel-app.yml`'s `releaseNotes` is a copy of
the `RichardWilliams/miner-fleet` GitHub Release body for the version being
pinned. It is fetched by `scripts/prepare-release.sh`, vendored at
`upstream/vX.Y.Z/release-notes.txt`, and written into the manifest from that
file. It is never composed here, never edited here, and never partially
rewritten here. A missing Release, an empty body, or a `gh` failure stops the
release; there is no fall-through to hand-written text.

**Why.** The narrative an operator reads has exactly one author, upstream, where
the change was actually made. Writing it a second time in a packaging manifest
produces two copies of the same operator-facing text with nothing tying them
together — and the copy drifts silently, because nothing about a stale listing
looks wrong. The hard failure is the load-bearing half: a release that could
quietly proceed on hand-written notes would restore exactly the second-original
problem the first sentence removes, on precisely the releases where somebody was
in a hurry. `scripts/check-release-notes-drift.sh` makes the copy checkable at
push time, so the rule survives the next release rather than resting on whoever
cuts it remembering this entry.

**Revisit if.** umbrelOS gains a listing field whose content genuinely has no
upstream equivalent — packaging-only guidance an application Release could not
sensibly carry — at which point that field is a NEW field with its own source,
and `releaseNotes` still comes from the Release. Or miner-fleet stops publishing
GitHub Releases, in which case the authoritative home for the narrative moves and
this entry names its new location before any listing text is written by hand.

---

## 11. `releaseNotes` is plain prose with no markdown

**Statement.** The release-notes text carries no markdown syntax: no `**`, no
`[text](url)` links, and no line beginning with `#`. URLs are spelled out in
prose and lists are written as literal indented `  - ` lines.
`scripts/prepare-release.sh` refuses a body containing any of the three, naming
the reason, rather than writing it into the manifest.

**Why.** This is a verified property of umbrelOS, not a style preference.
`getumbrel/umbrel`'s `packages/ui/src/components/markdown.tsx` short-circuits
when the current path starts with `/community-app-store`: it returns the raw
string in a plain `whitespace-pre-line` div and bypasses react-markdown
entirely. A community app's detail page is served under exactly that path, so on
this app's own store page `**bold**` renders as literal asterisks, a link
renders as literal brackets and parens, and `## H` renders as literal hashes.

The split is what forces the rule rather than merely suggesting it.
`packages/ui/src/modules/app-store/updates-dialog.tsx` renders `releaseNotes`
through the SAME component, but the branch keys on the CURRENT route — so opened
from outside `/community-app-store` the same string DOES render as markdown. One
string, two surfaces, two results. Plain prose is the only spelling that is
correct on both, and it is what the shipped first-party manifests (immich, n8n,
home-assistant, vaultwarden, transmission, jellyfin, nextcloud) all use.

The corollary is worth stating because it is what makes plain prose readable
rather than a compromise: `whitespace-pre-line` PRESERVES newlines, so a `>-`
folded scalar's blank-line-separated paragraphs and more-indented bullet lines
render as intended on both surfaces.

**Revisit if.** The `isInCommunityAppStore` short-circuit is removed from
`markdown.tsx` upstream, or the community-store route stops matching it —
verified by reading that component's source, not by observing that one string
happened to render acceptably on one screen.

---

## 12. This repo ASSERTS the compose against the upstream deployment contract; it never generates it

**Statement.** `miner-fleet` publishes a generated `deploy/contract.json`
declaring the container port, the health path, the data-directory environment key
and its default, and the required environment keys.
`scripts/check-deploy-contract.sh` reads that contract at the PINNED tag and
asserts that `pipfox-miner-fleet/docker-compose.yml` still satisfies it. The
compose is never generated, templated, rewritten or emitted from the contract.
That direction is permanent, and it is checked rather than merely stated:
`tests/test-check-deploy-contract.sh` snapshots the compose, runs the gate, and
re-compares the bytes, on a PASSING run and on a FAILING one — a gate that
rewrote the compose while asserting against it would fail whichever of those two
cases it touched.

The gate's unknown-field rule is scoped to the `packagingAffecting` subtree,
deliberately: an unrecognised field there is a failure naming the field, while
`documentation.*` and `nonPackagingAffecting.*` are ignored. That is not an
omission — a non-packaging-affecting fact never requires a coordinated store
bump, which is precisely what the upstream structural split exists to express,
and an unscoped reading would fail the gate on every run against the shipped
contract.

**Why.** The compose file is only half a description of the application. The
other half is Umbrel packaging contract: the injected `app_proxy` service, the
`<app-id>_server_1` `APP_HOST` naming rule (entry 1), `${APP_DATA_DIR}`
interpolation (entries 6 and 7), and the hardening entry 9 enforces. A generator
fed by an application-side contract cannot know any of that, so generating would
either drop it or require the contract to grow packaging knowledge that belongs
here. It would also flatten this file's explanatory comments, which are load-
bearing: they are the only place the `.gitkeep` mechanism, the digest-pinning
rule and the env-file reasoning are stated at the point of use.

Asserting keeps each fact owned where it is decided and still catches the drift.
Before the gate, three values upstream owns were hardcoded here with nothing
tying them to their source: an upstream rename of the health route, a container
port change, or a move of the data directory would have kept shipping stale
values and surfaced as a crash loop on the operator's box, with nothing in this
repo's diff to explain it — the same failure shape `#8` produced once already.

**Revisit if.** The Umbrel packaging surface this file carries moves somewhere
else entirely (umbrelOS stops injecting `app_proxy`, or gains a first-class
manifest field for the mount and the health probe), so that the compose file
becomes a pure restatement of application facts with no packaging knowledge of
its own. Generation is worth reconsidering at that point and not before.

---

## 13. Both networked gates read artefacts vendored at bump time, at the repo root

**Statement.** The two facts the new gates check — the upstream Release body and
the upstream deployment contract — are fetched ONCE, by
`scripts/prepare-release.sh`, on the machine cutting the release, and committed
to this repo under `upstream/vX.Y.Z/release-notes.txt` and
`upstream/vX.Y.Z/contract.json`. Both
push-time gates are then purely textual comparisons against those committed
copies: no `gh`, no `docker`, no network call, at gate time, ever. This is ONE
policy covering BOTH gates, not two independent answers to the same question.

The vendored artefacts live at the REPO ROOT, deliberately not inside
`pipfox-miner-fleet/`. That directory is the Umbrel app template umbreld rsyncs
onto the operator's box; provenance artefacts have no business shipping there.

The directory name encodes the version, and the drift gate requires EXACTLY ONE
directory under `upstream/` whose name matches the manifest's own `version`.
That is the staleness guard, and it is what makes "fetched at the pinned tag,
never at main" mechanically checkable with no network at all:
`scripts/prepare-release.sh` removes the previous version's directory when it
writes the new one, so a bump that forgot to re-vendor, or a stale copy left
beside a current one, fails the gates closed.

**Why.** `scripts/check-version-drift.sh`'s header already states this repo's
convention: a push-time gate stays purely textual so it never fails on an
unavailable network. Both new gates needed a network read, so the convention had
to be honoured or abandoned — once, for both, rather than twice with two
different answers.

Vendoring honours it without weakening fail-closed. The alternative — calling the
network at gate time with a fail-closed network policy — is not available here,
and that is a fact rather than a preference: the pinned CI image (the node-ci
base on `docker/Dockerfile.ci`'s `FROM` line) carries bash, git, grep, sed, node and
python3, and carries neither `gh` nor `docker` nor a guaranteed network. A gate
built on a live fetch could only fail open in that container or block every run
in it. Vendoring moves the one networked read to the one place where the network
is genuinely available: the operator's machine, at bump time.

**What this does and does not buy — stated plainly.** The live verification
happens ONCE, in the driver, against the real Release and the real tagged tree.
Thereafter the gates assert that the committed copies and the manifest agree.
That is a WEAKER claim than a live re-fetch: it cannot detect an upstream Release
body edited after the bump, and it trusts that the vendored bytes were fetched by
the driver rather than hand-written. It is the deliberate price of a gate that
can never fail on an unavailable network, and the staleness guard above is what
keeps the weaker claim from decaying into no claim at all.

**Revisit if.** The pinned CI image gains `gh` and a guaranteed network AND a
live-fetch gate can be shown to fail closed on every network failure mode without
false-blocking correct work — both conditions, because either alone reintroduces
the failure this entry avoids. Or an upstream Release body is edited after a bump
and the divergence causes a real operator-visible problem, which would be the
receipt that the weaker claim above is not enough.

---

## 14. The release-PR review exemption gate is not built in this repo

**Statement.** `scripts/check-release-pr-scope.sh` — the mechanical, diff-derived
release-PR review exemption named in `#11`'s scope — is deliberately NOT built
here, and neither is `tests/test-check-release-pr-scope.sh`. The rule the
exemption was to express still holds and is recorded by this entry: a release-PR
review exemption is DIFF-DERIVED, never trust-based. No label, commit-message
marker, PR-body phrase or environment variable may ever grant one. The decision
this entry records is about WHERE that rule can be enforced, and the answer is
not "in this repo's tree".

**Why.** The gate would have no consumer. Reviewer-panel composition is resolved
entirely in the codespace estate, from the PR body and the closing issues, and
never from the managed repo's own files: `codespace/hook/reviewer_gate.py` and
`codespace/scan/reviewer_clean_push.py` read the expected panel exclusively from
the `## Review config` include lists on the PR body and on the issues it closes.
Neither reads this repo's tree at all. The codespace's own
`docs/architecture.md:106` states the same fact from the other side — "There is
no trigger config, canonical or local."

Composition is additive-only by the cs#1788 decision: a name is added to the
panel by a rule or by a named signal, and there is no subtractive counterpart for
a repo-local file to drive. So a gate shipped here would compute a correct
verdict that nothing reads, on every release PR, forever. That is a speculative
abstraction — a mechanism built for a consumer that does not exist — and
codespace `CLAUDE.md` RULE #5 refuses it. Building it and describing the gap in
the PR body instead would be the same refusal dressed as delivery.

This entry is the FIFTH of the five permanent decisions `#11`'s exp-119 requires
this PR to record; entries 10-13 carry the other four. What is not built is the
gate, not the rule — the diff-derived-never-trust-based statement above is the
record exp-119 asks for, and it is in the diff rather than in a PR body.

**Revisit if.** The codespace estate grows a consumer that reads a repo-local
exemption signal — a reviewer-gate path that consults the managed repo's tree
when composing or narrowing the panel. That is a change to the codespace
reviewer-gate composition model, so it is decided and built THERE; this entry is
what a future session reads to know that the store-side half was considered,
scoped, and left unbuilt for a stated reason rather than missed.

---

## 15. The credential-leak control lives in BOTH the release driver and the push-time gates, and refuses shapes rather than addresses

**Statement.** Four vendor-prefixed credential shapes are refused before anything
is published from this repo: AWS access-key IDs, GitHub tokens (`ghp_`, `gho_`,
`ghu_`, `ghs_`, `ghr_` and the fine-grained `github_pat_` prefix), PEM
private-key headers, and `sk-` style API keys. Those four were chosen because
they catch the likeliest accidental paste into operator-facing text; a secret
carrying none of their prefixes is not covered, and this entry claims no more
than the four. They are declared ONCE, in `scripts/lib/secret-patterns.sh`,
together with the one function that looks for them.

Two consumers share that one declaration:

- `scripts/prepare-release.sh` checks both fetched artefacts — the Release body
  and the deployment contract — while they are still staged, before a byte is
  written, so a refusal leaves the working tree exactly as it was.
- `scripts/check-secret-leak.sh` checks the files a release bump writes (the app
  manifest, the compose file, and everything vendored under `upstream/`) at push
  time, as a `.local-ci.yml` step.

Every refusal names the CATEGORY and never the matched text.

Both halves of that are tested on both consumers, so this entry records a
checked property rather than a promise. `tests/test-prepare-release.sh` plants a
known credential-shaped value in each fetched artefact and greps the driver's
whole failure output for it, and separately snapshots the tree before and after
every refusal to hold the untouched-tree half; `tests/test-check-secret-leak.sh`
does the echo half for the push-time gate.

Private-range and loopback IP literals are deliberately NOT refused.

**Why — both places, not one.** The driver is where upstream text ENTERS the
tree; the push is where it becomes PUBLIC. Those are different events, and a
control at only one of them leaves the other open. A driver-only check misses
every hand edit: DEPLOY.md § 3.1 documents the hand path as the supported
recovery for a machine without `docker` or an authenticated `gh`, and an edit
that changes the manifest's `releaseNotes` and the vendored copy TOGETHER
satisfies `check-release-notes-drift.sh` — that gate compares the two against
each other, not against the Release. A gate-only check would let the driver
fetch, write, and only then refuse, leaving the credential in the checkout and
breaking the tree-untouched-on-refusal property the staging design exists for.
So the control is in both places over one definition of the shapes
(`INVARIANTS.md` § Encapsulation), covering two different entry points rather
than restating one check twice.

**Why — the category and never the match.** Printing the matched text would
disclose the credential a second time, into the operator's terminal, their shell
history, and the CI log of every run that reproduced the failure. The category
name is enough to act on and discloses nothing.

**Why — shapes, not addresses.** A private-range or loopback IP check was
proposed and refused. This application's entire purpose is sweeping the
operator's own LAN, so its operator-facing text legitimately carries values like
`MINER_FLEET_SUBNETS=192.168.1.0/24` — the shipped `0.2.0` `releaseNotes` and
DEPLOY.md § 6 both do. A gate refusing private-range literals would have blocked
the last release and would block the next one that explains subnet
configuration. Those addresses are necessary prose in this repo, not a leak, and
entry 7 already keeps the operator's REAL subnet out of the tree by keeping the
setting on the box. `tests/test-check-secret-leak.sh` pins the non-refusal with a
case built on the shipped guidance, so the check cannot be "tightened" into
blocking correct releases without a red test.

**Revisit if.** A credential shape not in the four above is found in a published
artefact, upstream or here — the remedy is a new row in
`scripts/lib/secret-patterns.sh`, which extends both consumers at once, never a
second scanner. Or the operator-facing text stops being copied from a private
repo, which would remove the asymmetry this entry exists for; the gate would
still be worth its cost, so it would need a new reason rather than an automatic
removal.

---

## 16. The release driver prepares and commits the bump; the operator pushes it

**Statement.** `scripts/prepare-release.sh` resolves the digest, fetches and
vendors both upstream artefacts, rewrites the manifest and the compose, re-runs
every gate in `RELEASE_GATES` against what it wrote, commits the result on the
release branch its worktree is already on — a branch the driver neither creates
nor switches to, named by `release_branch_name` (entry 19) — and STOPS. It does
not run `git push` and it does not run
`gh pr create`. It ends by printing the exact push command and, when no PR is
open for the branch yet, the exact `gh pr create` command with the body composed
from the run that just happened. The operator runs both. DEPLOY.md § 3 documents
the procedure in that shape.

**Why.** A push issued from inside the driver carries a commit that nothing has
validated at its own SHA. The push-time gates are PreToolUse gates: they fire
when a command is INVOKED, and they evaluate HEAD as it stands at that moment. A
push buried inside the driver is not a command they see. At most they see the
driver's own invocation, before the bump exists, and since entry 20 no push
gate fires on that invocation at all. A NEW commit made and pushed from inside
the driver would therefore reach the remote with no gate having evaluated it.
No local-CI marker covers it, no in-container run has seen it, and of the
steps in `.local-ci.yml` only the gates in `RELEASE_GATES` have run
against it, none of them a test suite. Handing the push back puts the commit
through the ordinary gated path, where every gate evaluates the commit that is
actually being pushed. `INVARIANTS.md` § Local CI Equivalence — every command any
workflow runs must have run locally, successfully, AT THE EXACT COMMIT BEING
PUSHED — is the rule that decides this, and it is system-wide.

**Why this knowingly does not deliver `#11`'s exp-108 as written.** That
acceptance criterion asks for a driver that "then opens the PR", and exp-109 that
a re-run not open a duplicate. An issue-level acceptance criterion does not
outrank a system-wide invariant; when the two collide, the criterion is the thing
that is wrong. What exp-109 was protecting is kept, and is stronger than it was:
the driver cannot open a duplicate PR because it opens none at all, and a re-run
still detects the work already done by READING real artefacts rather than a state
file — the index against HEAD decides whether a second commit is needed, and
GitHub's own open-PR list decides whether the hand-off prints the create command
or names the PR that is already open.

**The rejected alternative.** Have the driver run the full `.local-ci.yml`
in-container validation itself, then push. It is refused twice over, either half
sufficient. It would copy the codespace producer's `docker build` plus
`docker run` recipe into a repo
that cannot reach the codespace helper owning it — the duplicate-derivation leak
`INVARIANTS.md` § Encapsulation names. And it would still leave every OTHER
push-time gate evaluating the pre-commit state, so it would not fix the thing it
was built for.

**The gate classification, how the driver satisfied it, and why it left it.**
The codespace estate classifies any `*/release.sh` invocation as a push
obligation (its cs#1790 decision), because the two drivers that motivated that
rule push from inside themselves. This one did not, but while it carried that
name an agent-run invocation was gated all the same: the gates read the
command's target from its own `--repo <abs-path>` argument, blocked a command
that named none (codespace INVARIANTS.md § Gate-context from arguments), and
required the local-CI marker for the checkout's HEAD. cs#1790's revisit clause
offers two resolutions for a driver
that pushes nothing: accept the block, or rename the script. This entry first
accepted the block, on the ground that it carried its own resolution message.
That ground was false for this driver. The resolution the block names is
`--repo`, and the driver's one-argument check refused it, so no Claude session
could run the release procedure without a bypass (`#25`).

The driver then satisfied the gate instead. It took a REQUIRED `--repo
<abs-path>`, the resolution miner-fleet DECISIONS.md entry 18 finding 3 adopted
for its own release driver (cs#1611, cs#1618). The marker was produced the
ordinary way before the driver was invoked, so no bypass was involved. This
entry rejected the rename at that point, on the ground that it would take the
driver out of the gates' view rather than satisfy them.

That rejection is superseded by entry 20, and the ground it stood on no longer
holds. Since entry 19 the release branch closes an issue, so the codespace
reviewer gate (cs#1727) also fired on the invocation and asked for reviewer
markers on a diff the driver had not yet made. Those cannot be honestly
produced, so the gate could no longer be satisfied, only bypassed. A driver
that does not push owes the push gates nothing at its own invocation: every
gate still evaluates the bump at the operator's `git -C <worktree> push`, which
is the commit actually being published. The cost the rejection named — every
reference to the script in this repo's docs, tests and CI step set — was paid
by the PR that renamed it (`#40`).

`--repo` carries no authority of its own. The driver's repo root stays derived
from the driver's own `BASH_SOURCE`, and `--repo` is only asserted against that
root after both are resolved with `cd -P`. A later change keeps all three
properties. No push gate reads the flag since entry 20; these properties are
what it is kept for. The flag stays required, so the operator's command and a
Claude session's are the same command. It stays asserted, because an
unasserted flag could name one checkout in the command while the driver wrote
to another. And the root stays derived from `BASH_SOURCE`, because a driver
that took its root from the flag would run one checkout's code against another
checkout's tree.

**Revisit if.** The push-time gates gain a way to evaluate a commit created
DURING the invocation that triggered them — the driver could then push what it
had just made and still be gated on it, and exp-108 could be delivered as
written. Or this repo's release stops being a two-file bump verified by a handful
of gates and grows a sequence long enough that handing the operator two commands
costs more than it buys; the answer then is a gated push step of the driver's
own, not a push buried inside the step that creates the commit. Either way a
driver that pushes takes the reserved name back, and entry 20 says what that
costs.

---

## 17. The recurring duplicate-block waiver is a permanent, accepted cost of the packaging format

**Statement.** `scan-duplicate-code-blocks` reports the English release-notes
prose as duplicated between `pipfox-miner-fleet/umbrel-app.yml`'s
`releaseNotes` and the vendored `upstream/vX.Y.Z/release-notes.txt`. It is
correct: the two are the same text, deliberately. The recurrence is WIDER than
a release cadence, and stating it as "every bump" understated it: the scanner
reads the branch's diff against `main`, so it re-trips on EVERY commit made
while the branch carries the duplication, whether or not that commit touches
either duplicated file. Observed directly on this PR's own branch — the commit
that added the working-tree guard changed neither the manifest nor the vendored
body and still tripped it. So the waiver is spent once per pre-review run and
once per push, not once per release, and it is cleared with a per-use
`--allow-bypass scan-duplicate-code-blocks --reason "…"` waiver each time. That
recurrence is
the accepted, permanent cost of packaging an upstream Release body into an
Umbrel manifest. It is not a defect carried forward and it is not awaiting a
fix; it is recorded here so the operator cutting the next bump recognises the
finding as expected rather than rediscovering it as a surprise and reaching for
a structural change that is not available.

**Why the duplication cannot be removed.** That identity IS the invariant
`scripts/check-release-notes-drift.sh` asserts — the gate exists precisely
because the manifest field and the vendored artefact must carry the same text,
and it fails when they do not. Removing the duplication removes the thing being
checked. A YAML manifest field cannot call a shared helper, and umbreld reads
the literal manifest off the box, so there is no include mechanism to route the
one copy through — the deduplication move available in code has no counterpart
here. Dropping the vendored copy instead leaves the gate comparing the manifest
to itself, which asserts nothing. Vendoring a hash of the body rather than the
body breaks `#11`'s exp-110, which requires the failure message to name BOTH
values so a drift is diagnosable from the message alone, and it hides the prose
from the diff — which is the surface `privacy-reviewer` inspects before text
copied out of a PRIVATE repo reaches a PUBLIC listing.

**Why the obvious remedy is foreclosed.** A path-scoped exemption for
`upstream/**` in `codespace/scan/duplicate_block.py` was proposed by
`devils-advocate` at round 1 and refused. Codespace `CLAUDE.md` RULE #4 bans
excluding files or directories from analysis via config, without exception. It
would also be the wrong shape even if it were permitted: the scanner is
codespace-wide, so the exemption would be a permanent GLOBAL exclusion applying
to every managed repo's `upstream/` path, where the per-use waiver is narrower —
scoped to one invocation, carrying a written reason, and appending one line to
`<codespace>/.runtime/scan-duplicate-code-blocks-bypass.log` on each use. The
recurrence is that logging doing its job, not the waiver failing.

**Receipt.** The waiver was used six times on this PR's own branch by the commit
that added this entry — once per HEAD-moving fix, since every fix invalidates
the SHA-pinned pre-review marker and forces the producer to re-run over the same
two files. Each use is recorded in that bypass log, which is what makes the rate
visible rather than assumed.

**Revisit if.** umbrel's manifest format gains an include mechanism, so the
listing can reference the vendored body instead of restating it. Or the drift
gate can compare the listing against something other than a committed copy
without losing the fail-closed, zero-network property entry 13 records — at
which point the vendored artefact, and the duplication with it, has a
replacement rather than merely a critic.

---

## 18. Test suite sources never spell a real store release

**Statement.** No test suite's source spells a real store release version or a
real image digest. The stand-in pins the suites share are declared once, in
the shared test harness, as `FIXTURE_VERSION`, `FIXTURE_OTHER_VERSION`,
`FIXTURE_DIGEST` and `FIXTURE_OTHER_DIGEST`: versions in `0.0.x`, below the
store's first release, and digests that name no image. Each suite derives the
pins, vendored paths, fixture bodies and expected messages built on a shared
pin from those names. A value only one case needs, such as a third version or
a per-platform digest, is spelled in that suite as another `0.0.x` version or
another digest that names no image. One suite, `tests/test-release-commit.sh`,
exists to act on the real release history: it reads the current version from
the tree at run time, derives the next one, and spells neither.

**Why.** `scripts/prepare-release.sh` deletes the outgoing release's vendored
directory. The pre-commit dangling-reference check then searches the tracked
tree for each deleted file's shortest unique path suffix, as a literal string.
That check is a canonical codespace file, and the search is correct for real
references. A suite spelled the outgoing version's vendored release-notes path
inside a scratch fixture path, and the check read it as a reference to the
deleted file. So the miner-fleet 0.4.0 bump could not be committed (`#26`).
Every release whose outgoing version a fixture named would be blocked the same
way.

The fix removes the coupling where it starts. Changing the checker would
weaken it for real references. Committing with `--no-verify` would skip every
pre-commit step, not just this one. Declaring the shared values once gives a
later suite one place to take a pin from. And `tests/test-release-commit.sh`
makes a release-shaped commit through the real hook on every local-CI and CI
run, so a regression turns a step red instead of surfacing at the next bump.

**How to apply.** A new or edited suite builds a shared pin from the harness
declarations, and gives any value only one case needs a `0.0.x` version or a
digest that names no image. No suite source spells a version the store has
released or could plausibly release, or a digest copied from a real image. A
suite that must exercise the real release history reads it from the tree at
run time instead of naming it. Prose that records release history, such as
this file and `DEPLOY.md`, is not a suite source, and this entry does not
touch it.

**Revisit if.** The store ever publishes a `0.0.x` version. Or the
dangling-reference check stops reading a literal path suffix as a reference: a
fixture that names a real release would then block nothing, but the single
declaration would still keep the suites from drifting apart.

---

## 19. A release is cut in its own worktree, on a branch that carries its tracking issue, and the driver never moves a branch

**Statement.** A store release is cut in a linked worktree, created on the
release branch BEFORE `scripts/prepare-release.sh` runs, and the driver runs
from inside that worktree. The driver contains no invocation that creates,
deletes or switches a branch or a worktree. Before it fetches or writes anything
it refuses two checkouts: the repo's main checkout, whose git dir is the common
git dir, and any checkout whose branch is not the release branch derived from
its `--issue` and version. The release branch's name is derived ONCE, by
`release_branch_name` in `scripts/lib/release-context.sh`, and it carries the
release's tracking issue number (`--issue`, a required positive integer). The
driver's branch check, its hand-off and the test suite all read it from that one
function. This repo's tracked code never reads codespace state, such as the
cs#1407 context stamp, and never calls a codespace script. Codespace scripts
appear only in DEPLOY.md and in the text of the driver's refusal, as the step
the operator runs.

**Why the release left the main checkout.** The driver used to cut the release
branch by switching the checkout it ran in, normally the main checkout, onto it.
The codespace estate treats a managed repo's main checkout as read-only and
stamped for its default branch, and its gates take the branch identity from
that stamp rather than from the live checkout. During the 0.5.0 bump (PR #32,
`#31`) the gates therefore disagreed about the branch: the local-CI producer and
the push gate filed their markers under `main`, the pre-review scan wrote its
marker under the release branch, and the reviewer-dispatch gate looked for a
`main` marker and blocked the panel at a SHA that had a clean scan. The main
checkout was also left off its default branch afterwards. The operator recovered
by hand: they switched the main checkout back, created a worktree for the branch,
stamped it, and dispatched the reviewers against it. That is the procedure this
entry makes the only one. A worktree created by the codespace worktree creator
records its own branch in its own stamp, so every gate keyed on (slug, branch,
HEAD) agrees about a release worktree. The main checkout is refused outright,
which is what keeps it on its default branch: the driver cannot run there.

**Why the branch carries the issue number.** The codespace worktree creator
refuses a branch that does not start with a conventional-commit type and an issue
number, or that contains a `.` (cs#1012). The old name, `release-X.Y.Z`, fails
that three ways. Keeping it would need the creator's branch-check bypass baked
into the procedure, and a procedure must not depend on a bypass. Every release
already has a tracking issue that its PR closes (`#26` for 0.4.0, `#31` for
0.5.0), so the number costs nothing new. With `--issue` the hand-off can also
print the PR title with `(#N)` and a body opening with `Closes #N`, which PR #32
needed added by hand. The commit subject stays without the number, because the
squash merge takes its subject from the PR title.

**Why the driver refuses a branch rather than creating one.** A driver that
switched to the derived branch, or created it, would bring back the property this
entry removes: a run that moves the checkout under the gates. It would also need
to know which base to branch from, which the worktree creator already decides
from the remote. Refusing keeps the driver's root, the tree it writes and the
branch it commits on in one checkout. That is entry 16's one-checkout property,
because the driver's root is still derived from its own `BASH_SOURCE`, and
`--repo` is still asserted against it.

**Rejected alternatives.**

- *The driver creates the worktree itself,* finding the codespace worktree
  creator through the main checkout's context stamp. That would couple this
  repo's tracked driver to a codespace file format. It would also break entry
  16's one-checkout property, because the driver would run from the main
  checkout and write into the worktree. Restoring the property would need an
  extra guard whose only purpose is to repair that design.
- *Keep `release-X.Y.Z`, and create the worktree with plain `git worktree add`
  plus the codespace realign and stamp scripts.* That keeps the old name only by
  repeating half of the worktree creator's sequence while skipping its bootstrap
  and settings sync.

**How to apply.** The release branch's name has exactly one declaration, and
every code consumer reads it from there: the driver and the suites never spell
it a second time. Operator documentation may show the name's shape, and names
that declaration as its source. The driver never moves a branch. A new
release step that needs a branch or a worktree belongs to the procedure step
that runs before the driver, and never to the driver itself. (That step is
currently the first step of DEPLOY.md § 3.) Any refusal the driver adds
for its checkout fires before the first fetch, like the two above. This repo's
tracked code reads no codespace state, and a codespace script is named only as
a step the operator runs.

**Revisit if.** The codespace worktree creator accepts a branch name with no
issue number. Or this repo's releases stop having a tracking issue each. Or the
codespace gates stop taking the branch from a stamp, so a checkout that changes
branch no longer splits them.

---

## 20. A release driver that does not push is never named `release.sh`; this repo's is `scripts/prepare-release.sh`

**Statement.** This repo's release driver is `scripts/prepare-release.sh`. It
was `scripts/release.sh` until the PR closing `#40`. The basename `release.sh`
is reserved, across the codespace estate, for release drivers that push:
codespace cs#1790 classifies any `*/release.sh` in command position as a push
obligation, and the operator's ruling on RichardWilliams/codespace#2136
(option 3) keeps that classification and reserves the name. A release driver in
this repo that does not push is therefore never named `release.sh`. The driver
never gains a push under a name outside that basename. Two behavioural cases in
the driver's test suite pin that: a full successful run leaves the complete ref
listing of the fixture's bare remote byte-identical, and a `git` wrapper on the
fixture's PATH records and refuses any invocation carrying a `push` argument,
and its log is empty after that run.

**Why.** Under the old name the driver's invocation was a push obligation, so
every codespace push gate fired on it; entry 16 records how `--repo` and the
local-CI marker satisfied them. Entry 19 then put the release on a branch that
closes its tracking issue, and from that point the codespace reviewer gate
(cs#1727) fired on the invocation too. It asked for reviewer markers at a HEAD
whose diff against the default branch was empty, because the commit the
reviewers would review is the one the driver had not yet made. Those markers
cannot be honestly produced, so the 0.8.0 bump (`#39`) could not be cut without
a bypass. cs#1790's own revisit clause names two resolutions for a tracked
`release.sh` that does not push: accept the block, or rename the script.
Accepting a block that can only be bypassed is not a resolution, so the script
is renamed. Nothing goes ungated by it: the driver pushes nothing, and every
gate evaluates the bump at the operator's `git -C <worktree> push`, which is
the commit actually being published.

**What keeps the rename safe.** Outside the reserved name, no codespace gate
fires on the driver's invocation. A push added inside it would reach the remote
with no gate in front of it at all — the buried-push class (cs#1618) that
cs#1790 exists to close. So the guard is behavioural, and it lives in this repo
and runs on every local-CI and CI run. The two cases observe what the driver
does rather than grepping its source for the word, which a reworded or indirect
push would pass. They cover each other's gap: the ref comparison catches a push
to the fixture's remote however it is spelled, including one that bypasses
`PATH`, and the wrapper catches an attempted push through the `git` on `PATH`
to any remote, including one that fails.

**The converse.** A driver that came to push would take the reserved name back,
and cs#1790's classification with it. It would then meet the constraint
codespace#2136 adds to cs#1790: a pushing release driver must not run on a
branch that closes an issue, because the reviewer gate would fire before the
driver had committed anything. That conflicts with entry 19, whose release
branch closes its tracking issue. A pushing driver is therefore not a rename
away; it reopens entry 19 as well.

**`--repo` is kept, unchanged.** It stays required and asserted (entry 16). No
push gate reads it now. It is kept because the operator's command and a Claude
session's command stay one command, and because its assertion against the
driver's `BASH_SOURCE`-derived root means it can never point the driver at
another checkout. Dropping it would change the invocation contract, every
driver test case and DEPLOY.md's procedure, which is not part of a rename.

**How to apply.** A script in this repo that prepares a release without pushing
it takes a name whose basename is not `release.sh`. The driver contains no
push. The two no-push cases stay in the driver's suite, and a change that makes
either fail does not land. A driver that is to push is not added under any name
until entry 19 and this entry are amended for it.

**Revisit if.** cs#1790's classifier stops keying on the basename `release.sh` —
for example, it comes to read a declaration of whether a driver pushes. The name
then no longer carries the contract, and this entry's reservation has nothing
to follow.
