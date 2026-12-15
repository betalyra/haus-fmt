#!/usr/bin/env bash
# Runs bench/run.sh on a fresh Hetzner Cloud server with dedicated vCPUs, copies
# the results into bench/results/, and deletes the server again, also when a
# step fails or the script is interrupted. Started by hand, from a checkout:
#
#   op run --env-file=bench/remote.env -- bench/remote.sh             # one round
#   op run --env-file=bench/remote.env -- bench/remote.sh --rounds 2  # twice: the noise between rounds
#
# Needs hcloud, ssh and git, and HCLOUD_TOKEN (a Hetzner Cloud API token with
# read and write access, e.g. from 1Password through `op run`, with
# bench/remote.env, git-ignored, holding its secret reference:
# HCLOUD_TOKEN="op://<vault>/<item>/<field>"). What is
# measured is the commit HEAD points to (git archive): uncommitted changes are
# not shipped. Servers and SSH keys carry the label bench=haus; leftovers of an
# earlier run are deleted first. A run takes about 30 minutes per round plus
# about 10 for the server, the image and the builds.
#
# Options: --type (default ccx23), --location (fsn1), --image (ubuntu-24.04),
# --rounds (1), --sources (run.sh's default), --langs (run.sh's BENCH_LANGS, e.g.
# python: only these languages), --quick (each harness's quick
# mode, about 15 minutes in all: checks the whole pipeline on a fresh server
# before a real run; its results go to bench/.out/remote-quick/, not
# bench/results/), --keep (leave the server running, to look at it; delete it
# by hand with `hcloud server delete <name>`).
set -euo pipefail

# The whole script is one function, called on the last line: bash reads all of it before it
# runs anything, so editing or checking out this file during a run (it takes hours) can't
# change what the run does. Without it, bash reads on from the changed file and fails.
main() {
cd "$(dirname "$0")/.."

type=ccx23
location=fsn1
image=ubuntu-24.04
rounds=1
sources=
langs=
quick=
keep=
while [ $# -gt 0 ]; do
  case $1 in
    --quick) quick=1; shift ;;
    --type) type=$2; shift 2 ;;
    --location) location=$2; shift 2 ;;
    --image) image=$2; shift 2 ;;
    --rounds) rounds=$2; shift 2 ;;
    --sources) sources=$2; shift 2 ;;
    --langs) langs=$2; shift 2 ;;
    --keep) keep=1; shift ;;
    *) echo "unknown option $1 (see the comment at the top of $0)" >&2; exit 2 ;;
  esac
done
: "${HCLOUD_TOKEN:?HCLOUD_TOKEN is not set: run through op run (see the top of this script)}"
command -v hcloud >/dev/null || { echo "hcloud is not installed (brew install hcloud)" >&2; exit 1; }

commit=$(git rev-parse HEAD)
if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  echo "note: uncommitted changes are not measured; the run measures $commit" >&2
fi
name=haus-bench-$(date -u +%Y%m%d-%H%M%S)
label=bench=haus
state=bench/.remote
mkdir -p "$state"
key=$state/id_ed25519
[ -f "$key" ] || ssh-keygen -q -t ed25519 -N '' -C haus-bench -f "$key"
known=$state/known_hosts-$name

say() { printf '\n== %s (%s)\n' "$*" "$(date -u +%H:%M:%S)"; }

# Deletes every server and SSH key labelled bench=haus: this run's, or ones an
# interrupted run left behind.
cleanup() {
  local id
  for id in $(hcloud server list -l "$label" -o noheader -o columns=id); do
    say "deleting server $id"
    hcloud server delete "$id" || true
  done
  for id in $(hcloud ssh-key list -l "$label" -o noheader -o columns=id); do
    hcloud ssh-key delete "$id" || true
  done
}

say "leftovers of earlier runs"
cleanup
if [ -z "$keep" ]; then
  trap 'say "cleaning up"; cleanup' EXIT
  trap 'exit 130' INT TERM
fi

say "server $name ($type, $location, $image), commit $commit"
hcloud ssh-key create --name "$name" --public-key-from-file "$key.pub" --label "$label" >/dev/null
hcloud server create --name "$name" --type "$type" --location "$location" --image "$image" \
  --ssh-key "$name" --label "$label" --user-data-from-file bench/cloud-init.yaml >/dev/null
ip=$(hcloud server ip "$name")
ssh_opts=(-i "$key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$known"
  -o ConnectTimeout=5 -o ServerAliveInterval=30 -o BatchMode=yes)
remote() { ssh "${ssh_opts[@]}" "root@$ip" "$@"; }

say "waiting for $ip"
for _ in $(seq 1 60); do
  remote true 2>/dev/null && break
  sleep 5
done
remote 'cloud-init status --wait >/dev/null; docker --version'

say "shipping $commit"
git archive --format=tar "$commit" | remote 'mkdir -p /work && tar -x -C /work'

say "building the image"
remote 'docker build -q -t haus-bench - < /work/bench/Dockerfile'

say "running bench/run.sh ($rounds round(s))"
remote "docker run --rm -v /work:/work -w /work \
  -e BENCH_COMMIT=$commit -e BENCH_ROUNDS=$rounds -e BENCH_MACHINE='hetzner $type $location' \
  ${sources:+-e BENCH_SOURCES=$sources} ${langs:+-e BENCH_LANGS=$langs} ${quick:+-e BENCH_QUICK=1} haus-bench bench/run.sh"

say "copying the results"
if [ -n "$quick" ]; then
  mkdir -p bench/.out/remote-quick
  remote 'tar -c -C /work/bench/.out/run-quick .' | tar -x -C bench/.out/remote-quick
  ls -d bench/.out/remote-quick
else
  remote 'tar -c -C /work bench/results' | tar -x -C .
  ls -d bench/results/*-"$(printf %.12s "$commit")"
fi
[ -z "$keep" ] || say "the server is kept: ssh -i $key root@$ip; delete it with hcloud server delete $name"
}

main "$@"
exit
