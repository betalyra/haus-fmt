// Generated from results.schema.haus: node bench/to-haus.ts types
import type * as h$ from "@haus-fmt/haus";
export type Run<H$ = {}> = { readonly commit: h$.Host<H$, "prelude#String", string>; readonly started: h$.Host<H$, "std/time#Instant", h$.Instant>; readonly finished: h$.Host<H$, "std/time#Instant", h$.Instant>; readonly machine: h$.Host<H$, "prelude#String", string>; readonly sources: ReadonlyArray<h$.Host<H$, "prelude#String", string>>; readonly rounds: h$.Host<H$, "prelude#UInt32", number>; readonly quick: h$.Host<H$, "prelude#Bool", boolean>; readonly cpu?: h$.Host<H$, "prelude#String", string>; readonly cpus?: h$.Host<H$, "prelude#String", string>; readonly memory?: h$.Host<H$, "prelude#String", string>; readonly kernel?: h$.Host<H$, "prelude#String", string>; readonly toolchains: ReadonlyMap<string, h$.Host<H$, "prelude#String", string>>; readonly failed?: ReadonlyMap<string, h$.Host<H$, "prelude#String", string>> };
export interface Run$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Run", Run<this["hosts"]>> }
export declare const Run: h$.Type<Run$, "./results#Run">;
export type Round<H$ = {}> = { readonly sources: ReadonlyMap<string, h$.Host<H$, "./results#SourceSpeed", SourceSpeed<H$>>> };
export interface Round$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Round", Round<this["hosts"]>> }
export declare const Round: h$.Type<Round$, "./results#Round">;
export type SourceSpeed<H$ = {}> = { readonly documents: ReadonlyArray<h$.Host<H$, "prelude#String", string>>; readonly languages: ReadonlyMap<string, h$.Host<H$, "./results#Speed", Speed<H$>>> };
export interface SourceSpeed$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#SourceSpeed", SourceSpeed<this["hosts"]>> }
export declare const SourceSpeed: h$.Type<SourceSpeed$, "./results#SourceSpeed">;
export type Speed<H$ = {}> = { readonly harness: h$.Host<H$, "prelude#String", string>; readonly machine: h$.Host<H$, "./results#Machine", Machine<H$>>; readonly options: { readonly time_ms: h$.Host<H$, "prelude#UInt32", number>; readonly warmup_ms: h$.Host<H$, "prelude#UInt32", number>; readonly quick: h$.Host<H$, "prelude#Bool", boolean> }; readonly jsonNotStable: h$.Host<H$, "prelude#UInt32", number>; readonly typedBaselines?: h$.Host<H$, "./results#TypedBaselines", TypedBaselines<H$>>; readonly rows: ReadonlyArray<h$.Host<H$, "./results#Row", Row<H$>>>; readonly checksum: h$.Host<H$, "prelude#UInt64", bigint> };
export interface Speed$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Speed", Speed<this["hosts"]>> }
export declare const Speed: h$.Type<Speed$, "./results#Speed">;
export type Machine<H$ = {}> = { readonly cpu: h$.Host<H$, "prelude#String", string>; readonly cores: h$.Host<H$, "prelude#UInt32", number>; readonly memory_gb: h$.Host<H$, "prelude#UInt32", number>; readonly os: h$.Host<H$, "prelude#String", string>; readonly runtime: h$.Host<H$, "prelude#String", string>; readonly gc: h$.Host<H$, "prelude#Bool", boolean> };
export interface Machine$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Machine", Machine<this["hosts"]>> }
export declare const Machine: h$.Type<Machine$, "./results#Machine">;
export type TypedBaselines<H$ = {}> = { readonly versions: ReadonlyMap<string, h$.Host<H$, "prelude#String", string>>; readonly mutated?: ReadonlyMap<string, h$.Host<H$, "prelude#UInt32", number>>; readonly rejected: ReadonlyMap<string, h$.Host<H$, "prelude#UInt32", number>>; readonly typedWriteOtherText: h$.Host<H$, "prelude#UInt32", number>; readonly jsonWriterOtherText: h$.Host<H$, "prelude#UInt32", number>; readonly jsonWriterKeyedAsAny?: ReadonlyArray<h$.Host<H$, "prelude#String", string>>; readonly roundTrip?: ReadonlyMap<string, h$.Host<H$, "./results#RoundTrip", RoundTrip<H$>>> };
export interface TypedBaselines$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#TypedBaselines", TypedBaselines<this["hosts"]>> }
export declare const TypedBaselines: h$.Type<TypedBaselines$, "./results#TypedBaselines">;
export type RoundTrip<H$ = {}> = { readonly numbersRounded: h$.Host<H$, "prelude#UInt32", number>; readonly timesRespelled: h$.Host<H$, "prelude#UInt32", number>; readonly nullsDropped: h$.Host<H$, "prelude#UInt32", number>; readonly otherText: h$.Host<H$, "prelude#UInt32", number> };
export interface RoundTrip$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#RoundTrip", RoundTrip<this["hosts"]>> }
export declare const RoundTrip: h$.Type<RoundTrip$, "./results#RoundTrip">;
export type Row<H$ = {}> = { readonly group: "Parse" | "Typed" | "Write"; readonly input: "Corpus" | "PerDoc"; readonly format: "Json" | "Haus"; readonly impl: h$.Host<H$, "prelude#String", string>; readonly bytes: h$.Host<H$, "prelude#UInt32", number>; readonly docs: h$.Host<H$, "prelude#UInt32", number>; readonly hz: h$.Host<H$, "prelude#Float64", number>; readonly mean_ms: h$.Host<H$, "prelude#Float64", number>; readonly p75_ms: h$.Host<H$, "prelude#Float64", number>; readonly p99_ms: h$.Host<H$, "prelude#Float64", number>; readonly samples: h$.Host<H$, "prelude#UInt32", number>; readonly mb_s: h$.Host<H$, "prelude#Float64", number>; readonly us_per_doc: h$.Host<H$, "prelude#Float64", number>; readonly allocs?: h$.Host<H$, "prelude#Float64", number>; readonly alloc_bytes?: h$.Host<H$, "prelude#Float64", number> };
export interface Row$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Row", Row<this["hosts"]>> }
export declare const Row: h$.Type<Row$, "./results#Row">;
export type Sizes<H$ = {}> = { readonly commit: h$.Host<H$, "prelude#String", string>; readonly started: h$.Host<H$, "std/time#Instant", h$.Instant>; readonly finished: h$.Host<H$, "std/time#Instant", h$.Instant>; readonly node: h$.Host<H$, "prelude#String", string>; readonly sources: ReadonlyMap<string, h$.Host<H$, "./results#SourceSize", SourceSize<H$>>> };
export interface Sizes$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Sizes", Sizes<this["hosts"]>> }
export declare const Sizes: h$.Type<Sizes$, "./results#Sizes">;
export type SourceSize<H$ = {}> = { readonly runtime: h$.Host<H$, "prelude#String", string>; readonly codecs: ReadonlyArray<h$.Host<H$, "prelude#String", string>>; readonly bytes: ReadonlyMap<string, h$.Host<H$, "./results#FormBytes", FormBytes<H$>>>; readonly tokenizers: ReadonlyArray<h$.Host<H$, "./results#Tokenizer", Tokenizer<H$>>>; readonly streamTokens: ReadonlyMap<string, ReadonlyMap<string, h$.Host<H$, "prelude#UInt32", number>>>; readonly forms: ReadonlyArray<h$.Host<H$, "prelude#String", string>>; readonly documents: ReadonlyArray<h$.Host<H$, "./results#DocumentTokens", DocumentTokens<H$>>> };
export interface SourceSize$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#SourceSize", SourceSize<this["hosts"]>> }
export declare const SourceSize: h$.Type<SourceSize$, "./results#SourceSize">;
export type FormBytes<H$ = {}> = { readonly bytes: h$.Host<H$, "prelude#UInt32", number>; readonly streamBytes: h$.Host<H$, "prelude#UInt32", number>; readonly perDoc: ReadonlyMap<string, h$.Host<H$, "prelude#UInt32", number>>; readonly stream: ReadonlyMap<string, h$.Host<H$, "prelude#UInt32", number>> };
export interface FormBytes$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#FormBytes", FormBytes<this["hosts"]>> }
export declare const FormBytes: h$.Type<FormBytes$, "./results#FormBytes">;
export type Tokenizer<H$ = {}> = { readonly name: h$.Host<H$, "prelude#String", string>; readonly family: h$.Host<H$, "prelude#String", string>; readonly repo: h$.Host<H$, "prelude#String", string>; readonly revision: h$.Host<H$, "prelude#String", string>; readonly vocab: h$.Host<H$, "prelude#UInt32", number>; readonly seconds: h$.Host<H$, "prelude#Float64", number> };
export interface Tokenizer$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Tokenizer", Tokenizer<this["hosts"]>> }
export declare const Tokenizer: h$.Type<Tokenizer$, "./results#Tokenizer">;
export type DocumentTokens<H$ = {}> = { readonly id: h$.Host<H$, "prelude#String", string>; readonly tokens: ReadonlyMap<string, ReadonlyArray<h$.Host<H$, "prelude#UInt32", number>>> };
export interface DocumentTokens$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#DocumentTokens", DocumentTokens<this["hosts"]>> }
export declare const DocumentTokens: h$.Type<DocumentTokens$, "./results#DocumentTokens">;
export type Worst<H$ = {}> = { readonly limits: { readonly limitMs: h$.Host<H$, "prelude#UInt32", number>; readonly rssMb: h$.Host<H$, "prelude#UInt32", number>; readonly enough: h$.Host<H$, "prelude#UInt32", number> }; readonly cells: ReadonlyArray<h$.Host<H$, "./results#Cell", Cell<H$>>> };
export interface Worst$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Worst", Worst<this["hosts"]>> }
export declare const Worst: h$.Type<Worst$, "./results#Worst">;
export type Cell<H$ = {}> = { readonly name: h$.Host<H$, "prelude#String", string>; readonly about: h$.Host<H$, "prelude#String", string>; readonly runs: ReadonlyMap<string, h$.Host<H$, "./results#CellRun", CellRun<H$>>> };
export interface Cell$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#Cell", Cell<this["hosts"]>> }
export declare const Cell: h$.Type<Cell$, "./results#Cell">;
export type CellRun<H$ = {}> = { readonly size: h$.Host<H$, "prelude#UInt32", number>; readonly ms: h$.Host<H$, "prelude#Float64", number>; readonly mb: h$.Host<H$, "prelude#Float64", number>; readonly steps: h$.Host<H$, "prelude#UInt64", bigint>; readonly note?: h$.Host<H$, "prelude#String", string> };
export interface CellRun$ extends h$.TypeLambda { readonly type: h$.Host<this["hosts"], "./results#CellRun", CellRun<this["hosts"]>> }
export declare const CellRun: h$.Type<CellRun$, "./results#CellRun">;
