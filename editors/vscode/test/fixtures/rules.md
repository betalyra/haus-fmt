# Rules in Markdown

```haus-schema
pattern date = {year: digit*4 in 0..9999} "-" {month: digit*2 in 1..12}
type Date = closed < Date String >
  by "RFC 3339"
  where Date(s): s is date otherwise "not a date"
  ok  Date("2024-02-29")
  bad Date("2025-02-29")
```

After the block, `where` and `ok` are prose again.
