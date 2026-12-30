import logsData from "../../../../examples/logs.haus?raw";
import logsSchema from "../../../../examples/logs.schema.haus?raw";
import { heroHaus, schemaHaus, threadHaus } from "@/content/samples";

export interface Preset {
  readonly name: string;
  readonly data: string;
  readonly schema: string;
}

const trim = (s: string) => s.trim() + "\n";

/** One idea each, without a schema. */
const basics: readonly Preset[] = [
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
    name: "From JSON: fix the errors",
    data: trim(`
// This is JSON. Two values need to change:
// true is True, and null is None (or leave the field out).
{
  "id": 1042,
  "paid": true,
  "note": null,
  "tags": ["gift", "express"]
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
];

/** One idea each, with a schema. */
const withSchema: readonly Preset[] = [
  {
    name: "A config file",
    data: trim(`
// Closed: write prot instead of port, and the typo is caught.
{
  port: 8080,
  logLevel: Info,
  limits: { uploads: 100, "api-calls": 5_000 },
  welcome: """
    Hello!
    Good to see you.
    """,
}`),
    schema: trim(`
type Level = closed < Debug | Info | Warn | Error >

type Root = closed {
  port: UInt16,
  logLevel: Level,
  limits: Map UInt32,   // any names, each with a number
  welcome?: String,
}`),
  },
  {
    name: "Missing values",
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
    name: "Newer data, older schema",
    data: trim(`
// This data is newer than its schema. It still passes:
// a new field is ignored, a new tag is kept as unknown.
{
  name: "Ada",
  contact: Matrix("@ada:example.org"),
  timezone: "Europe/London",
}`),
    schema: trim(`
type Person = {
  @deprecated("use displayName") name?: String,
  displayName?: String,
  contact: < Email String | Phone String >,
}

type Root = Person`),
  },
  {
    name: "A type you can reuse",
    data: trim(`
// One type for every list that comes in pages.
{
  items: [
    { id: 1, name: "Ada" },
    { id: 2, name: "Alan" },
  ],
  next: "cursor-2",
}`),
    schema: trim(`
type Page a = { items: Array a, next?: String }

type User = { id: Int, name: String }

type Root = Page User`),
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
];

/** Values that a rule judges. */
const rulesAndPackages: readonly Preset[] = [
  {
    name: "A rule on one field",
    data: trim(`
// A field with a rule gets a type of its own.
// This name is too short: make it longer.
{
  user: Username("al"),
  born: 1815,
}`),
    schema: trim(`
type Username = closed < Username String >
  by "our sign-up form"
  where Username(s): len(s) in 3..20  otherwise "a username has 3 to 20 characters"
  ok  Username("ada"), Username("lovelace")
  bad Username("al")

type Root = { user: Username, born: Int }`),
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
    name: "Money and places",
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
];

/** The bigger examples of the repo. */
const biggerFiles: readonly Preset[] = [
  { name: "An order", data: trim(heroHaus), schema: "" },
  { name: "A comment thread", data: trim(threadHaus), schema: trim(schemaHaus) },
  { name: "A log stream", data: trim(logsData), schema: trim(logsSchema) },
];

/** The examples as the page lists them, by group. */
export const presetGroups: readonly { readonly label: string; readonly presets: readonly Preset[] }[] = [
  { label: "Basics", presets: basics },
  { label: "With a schema", presets: withSchema },
  { label: "Rules and packages", presets: rulesAndPackages },
  { label: "Bigger files", presets: biggerFiles },
];

export const presets: readonly Preset[] = presetGroups.flatMap((g) => g.presets);
