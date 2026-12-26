package haus

import (
	"hash/maphash"
	"math/bits"
)

// indexFrom is the number of fields from which a Record keeps a hash index;
// smaller records are searched in order.
const indexFrom = 17

// keyIndex finds the fields of a record by their keys: an open-addressing
// hash table, whose size follows from the number of fields.
type keyIndex struct {
	// slots has the places of the fields plus one, and 0 where there is
	// none. Its length is a power of two, at least twice the number of fields.
	slots []uint32
}

// keySeed seeds the hashes at random, as spec §7 asks of duplicate-key checks.
var keySeed = maphash.MakeSeed()

// newKeyIndex is the index of the fields, whose keys are distinct; nil if
// they are few.
func newKeyIndex(fields []Field) *keyIndex {
	if len(fields) < indexFrom {
		return nil
	}
	x := &keyIndex{slots: make([]uint32, 1<<bits.Len(uint(2*len(fields)-1)))}
	for i := range fields {
		_, slot := x.lookUp(fields, fields[i].Key)
		x.slots[slot] = uint32(i + 1)
	}
	return x
}

// add returns the index of the fields, given x, the index of all but the
// last, and slot, the one that x has for the last's key.
func (x *keyIndex) add(fields []Field, slot int) *keyIndex {
	if x == nil && len(fields) < indexFrom {
		return nil
	}
	return x.put(fields, slot)
}

// put is add where there are fields enough for an index.
func (x *keyIndex) put(fields []Field, slot int) *keyIndex {
	if x == nil || 2*len(fields) > len(x.slots) {
		return newKeyIndex(fields)
	}
	x.slots[slot] = uint32(len(fields))
	return x
}

// find returns the place of the field with the key, or -1, and the slot for
// the key. x is the index of the fields, or nil.
func (x *keyIndex) find(fields []Field, key string) (at, slot int) {
	if x != nil {
		return x.lookUp(fields, key)
	}
	for i := range fields {
		if fields[i].Key == key {
			return i, 0
		}
	}
	return -1, 0
}

// lookUp is find with an index.
func (x *keyIndex) lookUp(fields []Field, key string) (at, slot int) {
	last := len(x.slots) - 1
	for slot = int(maphash.String(keySeed, key)) & last; ; slot = (slot + 1) & last {
		at = int(x.slots[slot]) - 1
		if at < 0 || fields[at].Key == key {
			return at, slot
		}
	}
}
