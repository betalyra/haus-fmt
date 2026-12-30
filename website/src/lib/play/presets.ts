import logsData from "../../../../examples/logs.haus?raw";
import logsSchema from "../../../../examples/logs.schema.haus?raw";
import { heroHaus, schemaHaus, threadHaus } from "@/content/samples";

export interface Preset {
  readonly name: string;
  readonly data: string;
  readonly schema: string;
}

const trim = (s: string) => s.trim() + "\n";

/** Simple ones first, each showing one idea; then the bigger examples of the repo. */
export const presets: readonly Preset[] = [
  {
    name: "Hello, haus",
    data: trim(`
// Keys without quotes, comments where you need them,
// and a comma after the last item is fine.
{
  name: "Ada",
  born: 1815,
  languages: ["English", "French"],
}`),
    schema: "",
  },
  {
    name: "Tags and variants",
    data: trim(`
// A tag says which case a value is, and can carry data.
{
  status: Done,
  shape: Circle { radius: 2.5 },
  point: Point(1, 2),
  // There is no null: say None and Some(…), or leave the field out.
  note: None,
  nickname: Some("Ada"),
  done: True,
}`),
    schema: "",
  },
  {
    name: "Dates and exact numbers",
    data: trim(`
{
  placed: Date("2026-11-12"),
  at: Instant("2026-11-12T09:30:00Z"),
  within: Duration("PT48H"),
  // Decimals stay exact: 19.90 is never 19.899999…
  total: 19.90,
  // Big integers too.
  id: 9007199254740993,
}`),
    schema: "",
  },
  {
    name: "A stream of values",
    data: trim(`
// A file can hold many values, each followed by a comma.
// Append a line and the file is still valid.
UserCreated { id: 1, name: "Ada" },
UserRenamed { id: 1, to: "Ada Lovelace" },
Heartbeat,`),
    schema: "",
  },
  {
    name: "Checked by a schema",
    data: trim(`
// The schema says age is an Int: fix it and the error goes away.
{
  name: "Ada",
  age: "36",
}`),
    schema: trim(`
type Root = {
  name: String,
  age: Int,
}`),
  },
  {
    name: "Missing values, with a schema",
    data: trim(`
// bio? may be left out. A Maybe is always written: None or Some(…).
// Try leaving out email, or writing nickname: "Countess".
{
  name: "Ada",
  nickname: Some("Countess"),
  email: None,
}`),
    schema: trim(`
type Root = {
  name: String,
  bio?: String,
  nickname: Maybe String,
  email: Maybe String,
}`),
  },
  {
    name: "Variants: open and closed",
    data: trim(`
// Paused isn't in the schema: fine for the open Event,
// but try it in status, which is closed.
{
  status: Shipped { tracking: "DE-4711" },
  events: [Login { user: "ada" }, Logout, Paused],
}`),
    schema: trim(`
// closed: exactly these cases
type Status = closed <
  | Pending
  | Shipped { tracking: String }
  | Cancelled
>

// open: new cases can come later
type Event = < Login { user: String } | Logout >

type Root = { status: Status, events: Array Event }`),
  },
  {
    name: "A rule of your own",
    data: trim(`
// Severity goes from 1 to 5: the rule is in the schema.
{
  to: "Ada",
  severity: Severity(42),
  ticket: Ticket("OPS-1042"),
}`),
    schema: trim(`
type Severity = closed < Severity UInt8 >
  by "our on-call handbook"
  where Severity(n): n in 1..5  otherwise "severity goes from 1 to 5"
  ok  Severity(1), Severity(5)
  bad Severity(0), Severity(42)

pattern ticket = upper*2..5 "-" digit*1..6

type Ticket = closed < Ticket String >
  by "how our tracker writes them"
  where Ticket(s): s is ticket  otherwise "a ticket looks like OPS-1042"
  ok  Ticket("OPS-1042")
  bad Ticket("ops-1042")

type Root = { to: String, severity: Severity, ticket: Ticket }`),
  },
  {
    name: "Money and places, from packages",
    data: trim(`
// The official packages bring types and their rules.
// Try the currency Eur, or a latitude of 91.
{
  total: Money(19.90, EUR),
  deliverTo: LatLng(38.7223, -9.1393),
  receipt: Url("https://example.org/r/1042"),
}`),
    schema: trim(`
import @haus-fmt/money (Money)
import @haus-fmt/geo (LatLng)
import @haus-fmt/net (Url)

type Root = { total: Money, deliverTo: LatLng, receipt: Url }`),
  },
  {
    name: "A secret stays hidden",
    data: trim(`
// The schema marks the key as Secret. Here it stays a plain string.
// Your code gets a Secret, which logs as <redacted>.
{
  port: 8080,
  paymentsKey: "sk-example-4f9a2c7e1b",
}`),
    schema: trim(`
type Root = {
  port: UInt16,
  paymentsKey: Secret String,
}`),
  },
  { name: "An order", data: trim(heroHaus), schema: "" },
  { name: "A comment thread, with a schema", data: trim(threadHaus), schema: trim(schemaHaus) },
  { name: "A log stream, with a schema", data: trim(logsData), schema: trim(logsSchema) },
];
