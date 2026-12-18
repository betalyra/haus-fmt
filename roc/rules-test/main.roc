## The official packages' rules and std/uuid's, written in their schemas in
## the rule language and checked by the generated modules (spec/rules.md,
## packages.md §6): RulesTest checks the schemas' examples and the rules
## inside the types of a package that uses the official ones
## (rust/haus-build-tests/travel.schema.haus). Travel.roc and travel/ are
## generated (../examples/gen.sh); run with `roc test main.roc`.
package
	[RulesTest, Travel]
	{
		geo: "../../extensions/geo/roc/main.roc",
		haus: "../package/main.roc",
		money: "../../extensions/money/roc/main.roc",
		net: "../../extensions/net/roc/main.roc",
		travel: "travel/main.roc",
	}
