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
# earlier run are deleted first. A run takes about 40 minutes per round plus
# about 20 for the server, the image (OCaml is compiled for it) and the builds.
#
# Options: --type (default ccx23), --location (fsn1), --image (ubuntu-24.04),
# --rounds (1), --sources (run.sh's default), --langs (run.sh's BENCH_LANGS, e.g.
# python or swift,ocaml,roc: only these languages), --before COMMIT (measure that commit first, on
# the same server, to compare: another round's time), --worst (bench/worst.sh
# after the speed benchmark, at HEAD: the dearest inputs, about 30 minutes),
# --only-worst (that alone), --quick (each harness's quick
# mode, about 25 minutes in all: checks the whole pipeline on a fresh server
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
before=
speed=1
worst=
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
    --before) before=$(git rev-parse --verify "$2^{commit}"); shift 2 ;;
    --worst) worst=1; shift ;;
    --only-worst) worst=1; speed=; shift ;;
    --keep) keep=1; shift ;;
    *) echo "unknown option $1 (see the comment at the top of $0)" >&2; exit 2 ;;
  esac
done

# Swift, Roc and Blood are only installed with a checksum in bench/Dockerfile: checked before a server is rented.
case $type in cax*) arch=ARM64 ;; *) arch=AMD64 ;; esac
for tool in swift:SWIFT roc:ROC blood:BLOOD; do
  lang=${tool%%:*} sum=${tool#*:}_SHA256_$arch
  case ,${langs:-swift,roc,blood}, in *,"$lang",*) ;; *) continue ;; esac
  git show HEAD:bench/Dockerfile | grep -E "^ARG $sum=[0-9a-f]{64}\$" >/dev/null || {
    echo "bench/Dockerfile (as committed) has no $sum: see \"Swift, OCaml and Roc in the image\" in bench/README.md, or leave $lang out with --langs" >&2
    exit 1
  }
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

say "building the image (10 to 15 minutes; each step as it starts and ends)"
# Of the build's output only the steps, and what couldn't be installed; the end of it if the build
# fails. In the words of both of Docker's builders: "Step 5/40 : RUN …", and BuildKit's "#5 [2/9] RUN …".
git show "$commit:bench/Dockerfile" | remote 'cat > /Dockerfile
  set -o pipefail
  step="^(Step [0-9]+/|#[0-9]+ (\[|DONE|ERROR)|(#[0-9]+ [0-9.]+ )?bench/Dockerfile:)"
  docker build -t haus-bench - < /Dockerfile 2>&1 | tee /build.log | while IFS= read -r line; do
    if [[ $line =~ $step ]]; then printf "%(%H:%M:%S)T %s\n" -1 "${line:0:110}"; fi
  done || { tail -n 100 /build.log; exit 1; }'

# A commit's checkout on the server: /work/<commit>.
ship() {
  say "shipping $1"
  git archive --format=tar "$1" | remote "mkdir -p /work/$1 && tar -x -C /work/$1"
}
# in_image COMMIT SCRIPT [docker options]: a script of that commit in the image, in its checkout.
in_image() {
  local at=$1 script=$2
  shift 2
  remote "docker run --rm -v /work/$at:/work -w /work -e BENCH_COMMIT=$at -e BENCH_MACHINE='hetzner $type $location' \
    ${langs:+-e BENCH_LANGS=$langs} ${quick:+-e BENCH_QUICK=1} $* haus-bench bash $script"
}
# copy COMMIT NAME: the results of that commit's quick run (bench/.out/NAME), or of its real one.
copy() {
  if [ -n "$quick" ]; then
    mkdir -p "bench/.out/remote-quick/$2-$(printf %.12s "$1")"
    remote "tar -c -C /work/$1/bench/.out/$2 ." | tar -x -C "bench/.out/remote-quick/$2-$(printf %.12s "$1")"
  else
    # Only what the run made: the checkout holds the results of earlier runs too.
    remote "cd /work/$1 && find bench/results -mindepth 1 -maxdepth 1 -newer /Dockerfile -print0 | tar -c --null -T -" | tar -x -C .
  fi
}

for at in ${before:+"$before"} "$commit"; do
  ship "$at"
  if [ -n "$speed" ]; then
    say "running bench/run.sh of $at ($rounds round(s))"
    in_image "$at" bench/run.sh "-e BENCH_ROUNDS=$rounds" ${sources:+"-e BENCH_SOURCES=$sources"}
    copy "$at" run-quick
  fi
done
if [ -n "$worst" ]; then
  say "running bench/worst.sh of $commit"
  in_image "$commit" bench/worst.sh
  copy "$commit" worst-quick
fi
say "the results"
if [ -n "$quick" ]; then ls -d bench/.out/remote-quick/*; else git status --short bench/results; fi
[ -z "$keep" ] || say "the server is kept: ssh -i $key root@$ip; delete it with hcloud server delete $name"
}

main "$@"
exit
