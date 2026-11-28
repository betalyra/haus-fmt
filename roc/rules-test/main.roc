## The official rules' codecs (spec/packages.md §6, spec §13.4): money.Iso,
## money.IsoCurrency, geo.Wgs84, geo.Wgs84BBox and uuid.Rfc9562. RulesTest checks every
## test vector of extensions/*/rules/*.vectors.haus, the rules' edge cases,
## and the codecs inside the types of a package that uses the official ones
## (rust/haus-build-tests/travel.schema.haus). Travel*.roc and travel/ are
## generated (../examples/gen.sh); run with `roc test main.roc`.
package
	[RulesTest, Travel, TravelHausTestTravel]
	{
		geo: "../../extensions/geo/roc/main.roc",
		haus: "../package/main.roc",
		money: "../../extensions/money/roc/main.roc",
		travel: "travel/main.roc",
		uuid: "../../extensions/uuid/roc/main.roc",
	}
