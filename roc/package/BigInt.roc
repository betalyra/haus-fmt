## Integers of any size, for a rule that measures a text longer than the
## default text limit under a raised one: there the 64-bit check of rules.md
## §6.5 no longer bounds what `len` and the arithmetic on it give. Internal:
## `Rules` uses them for what leaves 64 bits.
BigInt := [].{

	## A sign, and limbs of 32 bits, the lowest first and the last of them not
	## 0. Zero has none, and isn't negative.
	Big : { neg : Bool, limbs : List(U64) }

	from : I128 -> Big
	from = |n| {
		var $left = if (n < 0) -n else n
		var $limbs = []
		while $left > 0 {
			$limbs = $limbs.append(($left % 0x1_0000_0000).to_u64_wrap())
			$left = $left // 0x1_0000_0000
		}
		{ neg: n < 0, limbs: $limbs }
	}

	## The number, if it has at most 64 bits.
	small : Big -> Try(I128, [TooBig])
	small = |x| {
		if x.limbs.len() > 2 {
			return Err(TooBig)
		}
		size = at(x.limbs, 1).to_i128() * 0x1_0000_0000 + at(x.limbs, 0).to_i128()
		n = if (x.neg) -size else size
		if (fits(n)) Ok(n) else Err(TooBig)
	}

	## Whether a number has at most 64 bits.
	fits : I128 -> Bool
	fits = |n| n >= -9_223_372_036_854_775_808 and n <= 9_223_372_036_854_775_807

	neg : Big -> Big
	neg = |x| made(!x.neg, x.limbs)

	add : Big, Big -> Big
	add = |x, y|
		if x.neg == y.neg {
			made(x.neg, sum(x.limbs, y.limbs))
		} else if compare_limbs(x.limbs, y.limbs) == Less {
			made(y.neg, difference(y.limbs, x.limbs))
		} else {
			made(x.neg, difference(x.limbs, y.limbs))
		}

	sub : Big, Big -> Big
	sub = |x, y| add(x, neg(y))

	mul : Big, Big -> Big
	mul = |x, y| {
		var $out = List.repeat(0, x.limbs.len() + y.limbs.len())
		var $i = 0
		for a in x.limbs {
			var $carry = 0
			var $at = $i
			for b in y.limbs {
				n = at($out, $at) + a * b + $carry
				$out = $out.set($at, n % 0x1_0000_0000) ?? $out
				$carry = n // 0x1_0000_0000
				$at = $at + 1
			}
			$out = $out.set($at, $carry) ?? $out
			$i = $i + 1
		}
		made(x.neg != y.neg, $out)
	}

	## Division by a positive `k` of 64 bits, rounding down, and what is left.
	div_mod : Big, I128 -> (Big, I128)
	div_mod = |x, k| {
		var $out = x.limbs
		var $left = 0.I128
		var $i = x.limbs.len()
		while $i > 0 {
			$i = $i - 1
			n = $left * 0x1_0000_0000 + at(x.limbs, $i).to_i128()
			$out = $out.set($i, (n // k).to_u64_wrap()) ?? $out
			$left = n % k
		}
		quotient = made(x.neg, $out)
		if (x.neg and $left > 0) (sub(quotient, from(1)), k - $left) else (quotient, $left)
	}

	compare : Big, Big -> [Less, Equal, Greater]
	compare = |x, y| match (x.neg, y.neg) {
		(Bool.False, Bool.False) => compare_limbs(x.limbs, y.limbs)
		(Bool.True, Bool.True) => compare_limbs(y.limbs, x.limbs)
		(Bool.True, Bool.False) => Less
		(Bool.False, Bool.True) => Greater
	}
}

at : List(U64), U64 -> U64
at = |limbs, i| limbs.get(i) ?? 0

## The number of a sign and limbs that may have zeros at the top.
made : Bool, List(U64) -> BigInt.Big
made = |negative, limbs| {
	kept = limbs.take_first(limbs.find_last_index(|l| l != 0).map_ok(|i| i + 1) ?? 0)
	{ neg: negative and !kept.is_empty(), limbs: kept }
}

sum : List(U64), List(U64) -> List(U64)
sum = |x, y| {
	n = if (x.len() > y.len()) x.len() else y.len()
	var $out = []
	var $carry = 0
	while $out.len() < n {
		s = at(x, $out.len()) + at(y, $out.len()) + $carry
		$out = $out.append(s % 0x1_0000_0000)
		$carry = s // 0x1_0000_0000
	}
	$out.append($carry)
}

## x - y, which isn't below 0.
difference : List(U64), List(U64) -> List(U64)
difference = |x, y| {
	var $out = []
	var $borrow = 0
	for limb in x {
		take = at(y, $out.len()) + $borrow
		$borrow = if (limb < take) 1 else 0
		$out = $out.append(limb + $borrow * 0x1_0000_0000 - take)
	}
	$out
}

compare_limbs : List(U64), List(U64) -> [Less, Equal, Greater]
compare_limbs = |x, y| {
	if x.len() != y.len() {
		return if (x.len() < y.len()) Less else Greater
	}
	var $i = x.len()
	while $i > 0 {
		$i = $i - 1
		(a, b) = (at(x, $i), at(y, $i))
		if a != b {
			return if (a < b) Less else Greater
		}
	}
	Equal
}
