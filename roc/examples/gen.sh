#!/bin/sh
# Regenerate the Roc modules of the examples and the schema packages from
# their schemas. haus-gen is part of haus-fmt-build, so this needs Rust (cargo).
set -e
cd "$(dirname "$0")"
gen() { cargo run -q --manifest-path ../../rust/Cargo.toml -p haus-fmt-build --bin haus-gen -- "$@"; }

# The standard modules' modules of the haus package: std/time's rules
# (StdTime, which Decode.time checks with) and std/uuid's types (StdUuid).
gen roc-std std/time --out ../package/StdTime.roc
gen roc-std std/uuid --out ../package/StdUuid.roc

# The official schema packages, as Roc packages, with their rules.
gen roc-package ../../extensions/money --out ../../extensions/money/roc/HausFmtMoney.roc
gen roc-package ../../extensions/geo --out ../../extensions/geo/roc/HausFmtGeo.roc
gen roc-package ../../extensions/net --out ../../extensions/net/roc/HausFmtNet.roc

# The examples, from the shared files in ../../examples.
gen roc ../../examples/thread.schema.haus --module Thread --out quickstart/Thread.roc
gen roc ../../examples/logs.schema.haus --module Logs --out logs/Logs.roc
gen roc ../../examples/order.schema.haus --module Order --out order/Order.roc \
  --package ../../extensions/money=money --package ../../extensions/geo=geo
gen roc ../../examples/order.schema.haus --module Typed --out order/Typed.roc \
  --package ../../extensions/money=money --package ../../extensions/geo=geo \
  --codec "@haus-fmt/money@1#Money=Cents" --codec "@haus-fmt/geo@1#LatLng=GeoJson" --codec "std/time#Date=CivilDate"

# The codec closure (spec §13.4): the packages of rust/haus-build-tests and
# its shop.schema.haus, with a codec for Money that applies inside the
# packages' types (../closure-test, `roc test main.roc` there).
packages=../../rust/haus-build-tests/packages
closure=../closure-test
gen roc-package $packages/money --json --out $closure/money/HausTestMoney.roc
gen roc-package $packages/ledger --json --package $packages/money=money --out $closure/ledger/HausTestLedger.roc
gen roc-package $packages/orders --json --package $packages/ledger=ledger --package $packages/money=money \
  --out $closure/orders/HausTestOrders.roc
gen roc ../../rust/haus-build-tests/shop.schema.haus --module Shop --json --out $closure/Shop.roc \
  --package $packages/orders=orders --package $packages/ledger=ledger --package $packages/money=money \
  --codec "@haus-test/money@1#Money=Cents"

for f in $closure/money/HausTestMoney.roc $closure/ledger/HausTestLedger.roc $closure/orders/HausTestOrders.roc \
  $closure/Shop.roc $closure/ShopHausTestOrders.roc $closure/ShopHausTestLedger.roc; do
  roc fmt "$f" >/dev/null
done
# The official packages' rules, checked by their generated modules, also
# inside the types of a package that uses the official packages:
# rust/haus-build-tests/travel.schema.haus (../rules-test, `roc test main.roc` there).
rules=../rules-test
official="--package ../../extensions/money=money --package ../../extensions/geo=geo"
gen roc-package $packages/travel $official --out $rules/travel/HausTestTravel.roc
gen roc ../../rust/haus-build-tests/travel.schema.haus --module Travel --out $rules/Travel.roc \
  --package $packages/travel=travel $official
for f in $rules/travel/HausTestTravel.roc $rules/Travel.roc; do
  roc fmt "$f" >/dev/null
done

# Types with rules in the rule language (spec/rules.md), checked by
# haus.Rules (../rule-language-test, `roc test main.roc` there).
lang=../rule-language-test
gen roc $lang/ruled.schema.haus --module Ruled --json --out $lang/Ruled.roc
gen roc $lang/hostile.schema.haus --module Hostile --json --out $lang/Hostile.roc
gen roc ../../test-suite/rules/schemas/geo.schema.haus --module Geo --json --out $lang/Geo.roc
gen roc ../../test-suite/rules/schemas/std-time.schema.haus --module StdTime --out $lang/StdTime.roc
# Every way a value holds another one: LevelsTest reads JSON at the depth limit with it.
gen roc ../../rust/haus-build-tests/levels.schema.haus --module Levels --json --out $lang/Levels.roc
for f in $lang/Ruled.roc $lang/Hostile.roc $lang/Geo.roc $lang/StdTime.roc $lang/Levels.roc; do
  roc fmt "$f" >/dev/null
done

for f in ../package/StdTime.roc ../package/StdUuid.roc ../../extensions/money/roc/HausFmtMoney.roc ../../extensions/geo/roc/HausFmtGeo.roc ../../extensions/net/roc/HausFmtNet.roc quickstart/Thread.roc logs/Logs.roc order/Order.roc order/Typed.roc; do
  roc fmt "$f" >/dev/null
done
