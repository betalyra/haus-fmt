package schema

// markJSONNull decides, for every Maybe of a schema, whether its
// schema-based JSON writes None as null (spec §16.3): when its item's JSON
// can't be null, and it doesn't reach itself through Maybe, Secret and names
// only (type T = Maybe T). Each Maybe is looked at once.
func markJSONNull(maybes []*typ) {
	const (
		busy = iota + 1
		done
	)
	state := make(map[*typ]int, len(maybes))
	for _, m := range maybes {
		var way []*typ
		at := m
		for at != nil && state[at] == 0 {
			state[at] = busy
			way = append(way, at)
			at = itemMaybe(at)
		}
		if at != nil && state[at] == busy {
			// It reaches itself, and so do all from it on.
			for {
				last := way[len(way)-1]
				way = way[:len(way)-1]
				state[last] = done
				if last == at {
					break
				}
			}
		}
		for i := len(way) - 1; i >= 0; i-- {
			way[i].jsonNull = at == nil || !at.jsonNull
			state[way[i]] = done
			at = way[i]
		}
	}
}

// itemMaybe is the Maybe that the item of m is, directly or through names
// and Secret, or nil.
func itemMaybe(m *typ) *typ {
	t := resolve(m.elem)
	for t.kind == kSecret { // at most maxSecrets
		t = resolve(t.elem)
	}
	if t.kind == kMaybe {
		return t
	}
	return nil
}
