package haus

import (
	"fmt"
	"strconv"
	"strings"
	"unicode/utf8"
)

// CheckValue checks a value against limits (spec §7): that a reader with
// those limits reads it back when it is written. A value is always within
// the limits it was built with: those of its parser, or the default limits
// for a value built by constructors, so this matters only for a value
// parsed with larger limits and written for a reader with smaller ones
// ("Portability"). It checks the length of each string, key, tag and byte
// string (string-too-long, key-too-long, tag-too-long), each number
// (number-too-long, exponent-too-large), the depth (nesting-too-deep, a
// record payload counting one level) and the size (too-many-nodes, at $).
// Fields left at zero in limits take their defaults.
//
// The error's Path says where the problem is, such as $.items[2].
func CheckValue(v Value, limits Limits) error {
	mustBeValue(v)
	lim, err := limits.resolve()
	if err != nil {
		return err
	}
	if sizeOf(v) > uint32(min(lim.MaxNodes, 1<<32-1)) {
		return tooManyNodes(lim.MaxNodes, "$")
	}
	c := valueChecker{lim: lim}
	return c.value(v, 0)
}

func tooManyNodes(limit int, path string) *Error {
	return &Error{Code: CodeTooManyNodes, Path: path,
		Message: fmt.Sprintf("the value is written as more than %d values, the node limit: its parts share one another", limit)}
}

// step is one step of a path (spec §15): a key, or an index.
type step struct {
	key   string
	index int // -1 for a key
}

// pathString writes a path from $ (spec §15): .key for an identifier,
// ["key"] with the key in canonical form otherwise, [i] for an index.
func pathString(steps []step) string {
	var b strings.Builder
	b.WriteByte('$')
	for _, s := range steps {
		if s.index >= 0 {
			b.WriteByte('[')
			b.WriteString(strconv.Itoa(s.index))
			b.WriteByte(']')
			continue
		}
		b.WriteString(pathKey(s.key))
	}
	return b.String()
}

// valueChecker walks a value for [CheckValue].
type valueChecker struct {
	lim  Limits
	path []step
}

func (c *valueChecker) fail(code ErrorCode, format string, args ...any) error {
	return &Error{Code: code, Message: fmt.Sprintf(format, args...), Path: pathString(c.path)}
}

func (c *valueChecker) value(v Value, depth int) error {
	switch v := v.(type) {
	case Number:
		if code, msg := numberLimits(v.String(), c.lim); code != "" {
			return c.fail(code, "%s", msg)
		}
	case String:
		if len(v.s) > c.lim.MaxStringLength {
			if n := utf8.RuneCountInString(v.s); n > c.lim.MaxStringLength {
				return c.fail(CodeStringTooLong, "a string of %d characters, more than the limit of %d", n, c.lim.MaxStringLength)
			}
		}
	case Bytes:
		if 2*len(v.s) > c.lim.MaxStringLength {
			return c.fail(CodeStringTooLong, "a byte string of %d bytes, more than the limit of %d characters", len(v.s), c.lim.MaxStringLength)
		}
	case Array:
		if err := c.enter(depth); err != nil {
			return err
		}
		return c.items(v.items, depth)
	case Record:
		if err := c.enter(depth); err != nil {
			return err
		}
		return c.fields(v, depth)
	case Variant:
		if len(v.tag.name) > c.lim.MaxStringLength {
			return c.fail(CodeTagTooLong, "a tag longer than the limit of %d characters", c.lim.MaxStringLength)
		}
		if len(v.args) == 0 {
			return nil
		}
		if err := c.enter(depth); err != nil {
			return err
		}
		if r, ok := v.Payload(); ok {
			// Tag { … }: the record is the payload's one level.
			return c.fields(r, depth)
		}
		return c.items(v.args, depth)
	}
	return nil
}

// enter starts a container at depth, one level deeper; a container whose
// parts are all within the depth limit is not walked for it.
func (c *valueChecker) enter(depth int) error {
	if depth+1 > c.lim.MaxDepth {
		return c.fail(CodeNestingTooDeep, "nesting deeper than the limit of %d", c.lim.MaxDepth)
	}
	return nil
}

func (c *valueChecker) items(vs []Value, depth int) error {
	for i, e := range vs {
		c.path = append(c.path, step{index: i})
		if err := c.value(e, depth+1); err != nil {
			return err
		}
		c.path = c.path[:len(c.path)-1]
	}
	return nil
}

func (c *valueChecker) fields(r Record, depth int) error {
	for _, f := range r.fields {
		c.path = append(c.path, step{key: f.Key, index: -1})
		if len(f.Key) > c.lim.MaxStringLength && utf8.RuneCountInString(f.Key) > c.lim.MaxStringLength {
			return c.fail(CodeKeyTooLong, "a key longer than the limit of %d characters", c.lim.MaxStringLength)
		}
		if err := c.value(f.Value, depth+1); err != nil {
			return err
		}
		c.path = c.path[:len(c.path)-1]
	}
	return nil
}
