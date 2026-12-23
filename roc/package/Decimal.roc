## `Decimal`: an exact decimal as written (prelude), kept as its normalized
## haus number literal, scale and exponent included (`19.90` is not `19.9`,
## `15e2` is not `1.5e3`, `-0` is kept).
##
##     price = Decimal.from_str("19.90")?
##     price.to_str()   # "19.90"
Decimal :: [Decimal(Str)].{

	## An exact haus number spelling (`19.90`, `-0`, `1e5`). Does not normalize:
	## `1E+05`, `1_000`, `0xFF`, `01`, `+1`, `1e+5`, `1e05`, `1e-0` are rejected.
	from_str : Str -> Try(Decimal, [BadNumStr])
	from_str = |text| {
		bytes = text.to_utf8()
		n = bytes.len()
		if n == 0 {
			return Err(BadNumStr)
		}
		var $i = 0.U64
		if bytes.get($i) == Ok('-') {
			$i = $i + 1
		}
		match bytes.get($i) {
			Ok('0') => {
				$i = $i + 1
			}
			Ok(b) if b >= '1' and b <= '9' => {
				$i = $i + 1
				while is_digit(bytes, $i) {
					$i = $i + 1
				}
			}
			_ => return Err(BadNumStr)
		}
		if bytes.get($i) == Ok('.') {
			$i = $i + 1
			if !is_digit(bytes, $i) {
				return Err(BadNumStr)
			}
			while is_digit(bytes, $i) {
				$i = $i + 1
			}
		}
		if bytes.get($i) == Ok('e') {
			$i = $i + 1
			if bytes.get($i) == Ok('-') {
				$i = $i + 1
				match bytes.get($i) {
					Ok(b) if b >= '1' and b <= '9' => {
						$i = $i + 1
						while is_digit(bytes, $i) {
							$i = $i + 1
						}
					}
					_ => return Err(BadNumStr)
				}
			} else {
				match bytes.get($i) {
					Ok('0') => {
						$i = $i + 1
					}
					Ok(b) if b >= '1' and b <= '9' => {
						$i = $i + 1
						while is_digit(bytes, $i) {
							$i = $i + 1
						}
					}
					_ => return Err(BadNumStr)
				}
			}
		}
		if $i != n {
			return Err(BadNumStr)
		}
		Ok(Decimal(text))
	}

	## Alias for `from_str`.
	make : Str -> Try(Decimal, [BadNumStr])
	make = from_str

	## The exact literal: `"19.90"`, `"-1e10"`.
	to_str : Decimal -> Str
	to_str = |d| match d {
		Decimal(text) => text
	}

	is_eq : Decimal, Decimal -> Bool
	is_eq = |a, b| a.to_str() == b.to_str()
}

is_digit : List(U8), U64 -> Bool
is_digit = |bytes, i| match bytes.get(i) {
	Ok(b) => b >= '0' and b <= '9'
	Err(_) => False
}

expect Decimal.from_str("0").map_ok(|d| d.to_str()) == Ok("0")
expect Decimal.from_str("-0").map_ok(|d| d.to_str()) == Ok("-0")
expect Decimal.from_str("19.90").map_ok(|d| d.to_str()) == Ok("19.90")
expect Decimal.make("15e2").map_ok(|d| d.to_str()) == Ok("15e2")
expect Decimal.from_str("1e0").map_ok(|d| d.to_str()) == Ok("1e0")
expect Decimal.from_str("-1.5e-10").map_ok(|d| d.to_str()) == Ok("-1.5e-10")
expect Decimal.from_str("19.90") != Decimal.from_str("19.9")
expect Decimal.from_str("15e2") != Decimal.from_str("1.5e3")
expect Decimal.from_str("-0") != Decimal.from_str("0")
expect Decimal.from_str("1E+05").is_err()
expect Decimal.from_str("1E5").is_err()
expect Decimal.from_str("1e+5").is_err()
expect Decimal.from_str("1e05").is_err()
expect Decimal.from_str("1e-0").is_err()
expect Decimal.from_str("1_000").is_err()
expect Decimal.from_str("0xFF").is_err()
expect Decimal.from_str("01").is_err()
expect Decimal.from_str("-01").is_err()
expect Decimal.from_str("+1").is_err()
expect Decimal.from_str("1.").is_err()
expect Decimal.from_str(".5").is_err()
expect Decimal.from_str("").is_err()
expect Decimal.from_str("NaN").is_err()
