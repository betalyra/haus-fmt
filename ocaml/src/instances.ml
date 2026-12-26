(* From the types as they are written ([Graph]) to those of the compiled
   schema ([Types]): the definitions without parameters, and the instances
   of the others that they reach (spec §14, "The compiled schema").

   An instance has the nodes of its definition again, with the arguments in
   place of the parameters, and pays for them before it is made. A member
   that a spread copies is the same member; nothing else is copied. Two
   arguments are the same type when they have the same number: a type written
   in an argument is looked up, by the numbers of its parts, among those
   there are. *)

module G = Graph
module Tbl = Ptbl

module Ids = Map.Make (struct
  type t = int list

  let compare = List.compare Int.compare
end)

type state = {
  g : G.t;
  cost : Load_cost.t;
  paid : int array;  (** by definition, the entries paid for, those of its instances included *)
  mutable next_id : int;
  mutable types : Types.ty list;
  mutable insts : Types.inst list;  (** those without the templates *)
  todo : Types.inst Queue.t;  (** the instances whose bodies are to be made *)
  own : Types.ty array;  (** by definition: the type that names it; of a generic one, its template *)
  mutable terms : Types.ty Ids.t;  (** the types written in arguments, and the instances *)
  around : (int, int) Tbl.t;  (** by type in an argument, the Secrets directly around one another at its top *)
  basics : (string, Types.ty) Tbl.t;
  in_argument : bool array;
      (** per node, whether it stands in an argument of a definition, not
          below a record or variant there *)
  occurs : int list array;  (** for such a record or variant, the parameters that occur in it *)
  seen : int array;  (** per name, the record or variant it was last seen in *)
  mutable shapes : int;
}

let new_id st =
  st.next_id <- st.next_id + 1;
  st.next_id - 1

let ty st shape =
  let t = { Types.tid = new_id st; shape; secret_inside = false } in
  st.types <- t :: st.types;
  t

(* The body of an instance until it is made, and what stands for a type that
   nothing reads. *)
let unmade : Types.ty = { tid = -1; shape = Builtin BAny; secret_inside = false }

let new_inst st def args : Types.inst =
  let iid = new_id st in
  let rec inst = { Types.iid; def; args; body = unmade; last = inst; led = false } in
  inst

(* A closed variant of the prelude. *)
let prelude_variant st cases =
  let case (tag, payload) : Types.case = { tag = Names.add st.g.names tag; cdeprecated = None; payload; cid = new_id st } in
  ty st (Variant (Types.make_variant ~closed:true ~tags:st.g.names (Array.of_list (List.map case cases))))

(* What the instances need to know of the nodes. *)
let facts cost (g : G.t) =
  let n = Array.length g.nodes in
  let in_argument = Array.make n false and occurs = Array.make n [] in
  let mark = List.iter (fun a -> in_argument.(a) <- true) in
  Load_cost.step cost n;
  for i = n - 1 downto 0 do
    match g.nodes.(i).kind with
    | G.Named (_, args) -> mark args
    | (Wrap _ | Result _) as k when in_argument.(i) -> mark (G.parts k)
    | _ -> ()
  done;
  (* the nodes of an expression are one run, which starts at [start] *)
  let start = Array.init n Fun.id in
  Array.iteri
    (fun i (x : G.node) ->
      List.iter (fun a -> start.(i) <- min start.(i) start.(a)) (G.parts x.kind);
      match x.kind with
      | (Record _ | Variant _) when in_argument.(i) && g.defs.(x.def).info.arity > 0 ->
          let there = Tbl.create 4 in
          Load_cost.step cost (i - start.(i));
          for k = start.(i) to i - 1 do
            match g.nodes.(k).kind with
            | Param p when not (Tbl.mem there p) ->
                Tbl.replace there p ();
                occurs.(i) <- p :: occurs.(i)
            | _ -> ()
          done
      | _ -> ())
    g.nodes;
  (in_argument, occurs)

(* Pays for the entries of the definition [d], used in the definition [at]. *)
let pay st d ~at pos =
  let info = st.g.defs.(d).info in
  if not info.standard then begin
    Load_cost.enter st.cost info.name ~of_type:d ~before:Load_cost.(per_entry *! st.paid.(d));
    (try Load_cost.pay st.cost pos st.g.entries.(d) with Error.Haus_error error -> raise (G.Rejected { def = at; error }));
    st.paid.(d) <- st.paid.(d) + st.g.entries.(d)
  end

let ids = List.map (fun (t : Types.ty) -> t.tid)

(* The type there is for a key, or a new one. *)
let shared st key make =
  match Ids.find_opt key st.terms with
  | Some t -> t
  | None ->
      let t = make () in
      st.terms <- Ids.add key t st.terms;
      t

(* The instance of the definition [d] for the arguments: the one there is, or
   a new one, paid first, whose body is made later. *)
let apply st d (args : Types.ty list) ~at pos =
  shared st (-1 :: d :: ids args) (fun () ->
      pay st d ~at pos;
      let inst = new_inst st st.g.defs.(d).info args in
      Queue.add inst st.todo;
      st.insts <- inst :: st.insts;
      ty st (Named inst))

(* The members of a record or variant: its own, and at the place of each
   spread those of the type it names, made before. *)
let members st d n ~own ~copied ~name ~code ~what =
  st.shapes <- st.shapes + 1;
  Load_cost.step st.cost st.g.shapes.(n).members;
  let check pos m =
    let n : Names.name = name m in
    if st.seen.(n.number) = st.shapes then G.reject d pos code (Printf.sprintf "the %s %s twice" what (Error.quote n.text));
    st.seen.(n.number) <- st.shapes
  in
  st.g.copying.(n)
  |> List.map (fun m ->
         let pos, there =
           match m with
           | G.Spread s -> (s.pos, copied (Types.resolve st.own.(s.def)).shape)
           | Field { pos; _ } | Case { pos; _ } -> (pos, [| own m |])
         in
         Array.iter (check pos) there;
         there)
  |> Array.concat

let builtin_key : Types.builtin -> string = function
  | BString -> "String"
  | BBytes -> "Bytes"
  | BInt k -> k.iname
  | BFloat64 -> "Float64"
  | BFloat32 -> "Float32"
  | BDecimal -> "Decimal"
  | BAny -> "Any"
  | BTime (tag, _) -> "std/time#" ^ tag

(* Makes the body of an instance: a type for each node of its definition, in
   order. In the [template] of a generic definition, of which only the errors
   matter, an application stands for any type. *)
let make_body ?(template = false) st (inst : Types.inst) =
  let g = st.g in
  let d = inst.def.number in
  let x = g.defs.(d) in
  Load_cost.at st.cost d x.src.typos;
  Load_cost.step st.cost (x.root_end - x.first);
  let args = Array.of_list inst.args in
  let made = Array.make (x.root_end - x.first) unmade in
  let at n = made.(n - x.first) in
  let around (t : Types.ty) = Option.value (Tbl.find_opt st.around t.tid) ~default:0 in
  let make n (node : G.node) =
    (* in an argument, equal types are one *)
    let once key make = if st.in_argument.(n) && not template then shared st key make else make () in
    let given l = List.map (fun p -> args.(p).Types.tid) l in
    match node.kind with
    | G.Basic b -> (
        let key = builtin_key b in
        match Tbl.find_opt st.basics key with
        | Some t -> t
        | None ->
            let t = ty st (Builtin b) in
            Tbl.replace st.basics key t;
            t)
    | Bool -> shared st [ -2 ] (fun () -> prelude_variant st [ ("False", Nothing); ("True", Nothing) ])
    | Param i -> args.(i)
    | Stream -> unmade
    | Named (e, _) when g.defs.(e).info.arity = 0 -> st.own.(e)
    | Named _ when template -> unmade
    | Named (e, l) -> apply st e (List.map at l) ~at:d node.pos
    | Wrap (w, a) -> (
        let inner = at a in
        match w with
        | Array -> once [ -3; inner.tid ] (fun () -> ty st (Array inner))
        | Map -> once [ -4; inner.tid ] (fun () -> ty st (Map inner))
        | Secret -> once [ -5; inner.tid ] (fun () -> ty st (Secret inner))
        | Maybe -> once [ -6; inner.tid ] (fun () -> prelude_variant st [ ("None", Nothing); ("Some", Args [| inner |]) ]))
    | Result (a, b) ->
        once [ -7; (at a).tid; (at b).tid ] (fun () -> prelude_variant st [ ("Err", Args [| at a |]); ("Ok", Args [| at b |]) ])
    | Record (closed, _) ->
        once (-8 :: n :: given st.occurs.(n)) (fun () ->
            let own = function
              | G.Field f -> { Types.key = f.key; optional = f.optional; fdeprecated = f.dep; fty = at f.ty }
              | Case _ | Spread _ -> assert false
            in
            members st d n ~own ~name:Types.field_name ~code:"duplicate-field" ~what:"field"
              ~copied:(function Types.Record r -> r.fields | _ -> [||])
            |> fun fields -> ty st (Record (Types.make_record ~closed ~keys:g.names fields)))
    | Variant (closed, _) ->
        once (-9 :: n :: given st.occurs.(n)) (fun () ->
            let own = function
              | G.Case c ->
                  let payload =
                    match c.args with
                    | [] -> Types.Nothing
                    | [ a ] when G.is_record g a -> Fields (at a)
                    | l -> Args (Array.of_list (List.map at l))
                  in
                  { Types.tag = c.tag; cdeprecated = c.dep; payload; cid = new_id st }
              | Field _ | Spread _ -> assert false
            in
            members st d n ~own ~name:Types.case_name ~code:"duplicate-tag" ~what:"tag"
              ~copied:(function Types.Variant v -> v.cases | _ -> [||])
            |> fun cases -> ty st (Variant (Types.make_variant ~closed ~tags:g.names cases)))
  in
  for n = x.first to x.root_end - 1 do
    let t = make n g.nodes.(n) in
    made.(n - x.first) <- t;
    (* the Secrets directly around one another, through names and what a
       parameter stands for (spec §14) *)
    if not template then begin
      let e = g.secrets.(n) in
      let secrets = e.secrets + match e.param with Some i -> around args.(i) | None -> 0 in
      if secrets > G.max_secrets then
        G.reject d x.src.typos "type-too-deep" (Printf.sprintf "more than %d Secrets directly around one another" G.max_secrets);
      if secrets > 0 && st.in_argument.(n) then Tbl.replace st.around t.tid secrets
    end
  done;
  inst.body <- at x.root

(* Finds where the names of an instance lead: each hop is taken once,
   whatever chains it is in, and an instance on the way made if it isn't. *)
let lead st (inst : Types.inst) =
  let rec go way (i : Types.inst) =
    if i.led then (way, i.last)
    else begin
      Load_cost.step st.cost 1;
      if i.body == unmade then make_body st i;
      match i.body.shape with Named next -> go (i :: way) next | _ -> (i :: way, i)
    end
  in
  let way, last = go [] inst in
  List.iter
    (fun (i : Types.inst) ->
      i.last <- last;
      i.led <- true)
    way

(* A type and its parts. *)
let size (t : Types.ty) = 1 + match t.shape with Record r -> Array.length r.fields | Variant v -> Array.length v.cases | _ -> 1

(* Marks the types that a Secret stands in: from each Secret up to the types
   around it, every type once. *)
let mark_secrets st =
  let around = Array.make st.next_id [] in
  let marked = Array.make st.next_id false and by_id = Array.make st.next_id None in
  let stands_in inner outer = if inner >= 0 then around.(inner) <- outer :: around.(inner) in
  let waiting = ref [] in
  let mark id =
    if not marked.(id) then begin
      marked.(id) <- true;
      waiting := id :: !waiting
    end
  in
  let looked = Array.make st.next_id false in
  let look (t : Types.ty) =
    by_id.(t.tid) <- Some t;
    Load_cost.step st.cost (2 * size t);  (* here and on the way up *)
    match t.shape with
    | Builtin _ -> ()
    | Array x | Map x -> stands_in x.tid t.tid
    | Secret _ -> mark t.tid
    | Named i -> stands_in i.body.tid t.tid
    | Record r -> Array.iter (fun (f : Types.field) -> stands_in f.fty.tid t.tid) r.fields
    | Variant v ->
        Array.iter
          (fun (c : Types.case) ->
            stands_in c.cid t.tid;
            (* a case that spreads copy is looked at once *)
            if not looked.(c.cid) then begin
              looked.(c.cid) <- true;
              match c.payload with
              | Nothing -> ()
              | Fields x -> stands_in x.tid c.cid
              | Args l -> Array.iter (fun (x : Types.ty) -> stands_in x.tid c.cid) l
            end)
          v.cases
  in
  let rec up () =
    match !waiting with
    | [] -> ()
    | id :: rest ->
        waiting := rest;
        Option.iter (fun (t : Types.ty) -> t.secret_inside <- true) by_id.(id);
        List.iter mark around.(id);
        up ()
  in
  List.iter look st.types;
  up ()

type result = {
  insts : Types.inst list;  (** the definitions without parameters, and the instances *)
  types : Types.ty list;
  ids : int;  (** how many numbers types and cases have *)
}

(* The types of a schema. Every definition pays for its entries before
   anything is made, and every instance before it is. *)
let make (g : G.t) (cost : Load_cost.t) : result =
  let in_argument, occurs = facts cost g in
  let st =
    {
      g;
      cost;
      paid = Array.make (Array.length g.defs) 0;
      next_id = 0;
      types = [];
      insts = [];
      todo = Queue.create ();
      own = Array.make (Array.length g.defs) unmade;
      terms = Ids.empty;
      around = Tbl.create 0;
      basics = Tbl.create 0;
      in_argument;
      occurs;
      seen = Array.make (g.names.count + 6) 0;
      shapes = 0;
    }
  in
  Array.iteri (fun d (x : G.def) -> pay st d ~at:d x.src.typos) g.defs;
  let inst_of d = match st.own.(d).shape with Types.Named i -> i | _ -> assert false in
  Array.iteri
    (fun d (x : G.def) ->
      let inst = new_inst st x.info (List.init x.info.arity (fun _ -> unmade)) in
      if x.info.arity = 0 then begin
        x.info.own <- Some inst;
        st.insts <- inst :: st.insts
      end;
      st.own.(d) <- ty st (Named inst))
    g.defs;
  (* each after the types it spreads, whose members it copies *)
  List.iter
    (fun d ->
      if g.defs.(d).info.arity > 0 then make_body ~template:true st (inst_of d) else lead st (inst_of d))
    g.order;
  while not (Queue.is_empty st.todo) do
    let i = Queue.pop st.todo in
    if i.body == unmade then make_body st i
  done;
  List.iter (lead st) st.insts;
  if List.exists (fun (t : Types.ty) -> match t.shape with Secret _ -> true | _ -> false) st.types then mark_secrets st;
  { insts = List.rev st.insts; types = st.types; ids = st.next_id }

(* ── types without a value ── *)

(* The definitions without a value that lead back to themselves (spec §14,
   "Types without a value"), each once: a least fixed point, in which each
   type waits for as many others as it needs a value of, and has one when the
   last of them does. *)
let uninhabited cost (r : result) : Types.def list =
  let waits = Array.make r.ids 0 and waiting = Array.make r.ids [] and leads = Array.make r.ids [] in
  let has = Array.make r.ids false and ready = ref [] in
  let leads_to v w = leads.(v) <- w :: leads.(v) in
  let needs v w =
    waits.(v) <- waits.(v) + 1;
    waiting.(w) <- v :: waiting.(w);
    leads_to v w
  in
  (* a type of a template refers to nothing that is made *)
  let made (t : Types.ty) = t.tid >= 0 in
  let look (t : Types.ty) =
    let v = t.tid in
    Load_cost.step cost (2 * size t);  (* here and in the loop below *)
    (match t.shape with
    | Builtin _ -> ()
    | Array x | Map x -> if made x then leads_to v x.tid
    | Secret x -> if made x then needs v x.tid
    | Named i -> if made i.body then needs v i.body.tid
    | Record r ->
        Array.iter
          (fun (f : Types.field) -> if made f.fty then if f.optional then leads_to v f.fty.tid else needs v f.fty.tid)
          r.fields
    | Variant { vclosed; cases; _ } ->
        (* a value of any case; the arguments of a case are looked at once,
           however many spreads copy it *)
        let payload (c : Types.case) =
          match c.payload with
          | Nothing -> None
          | Fields t -> Some t.tid
          | Args l ->
              if leads.(c.cid) = [] then Array.iter (fun x -> if made x then needs c.cid x.Types.tid) l;
              if waits.(c.cid) = 0 then ready := c.cid :: !ready;
              Some c.cid
        in
        let payloads = List.map payload (Array.to_list cases) in
        List.iter (Option.iter (fun p -> if p >= 0 then (waiting.(p) <- v :: waiting.(p); leads_to v p))) payloads;
        if vclosed && not (List.mem None payloads) then waits.(v) <- 1);
    if waits.(v) = 0 then ready := v :: !ready
  in
  List.iter look r.types;
  while !ready <> [] do
    let v = List.hd !ready in
    ready := List.tl !ready;
    if not has.(v) then begin
      has.(v) <- true;
      List.iter
        (fun w ->
          waits.(w) <- waits.(w) - 1;
          if waits.(w) = 0 then ready := w :: !ready)
        waiting.(v)
    end
  done;
  let empty = List.filter (fun (i : Types.inst) -> i.body.tid >= 0 && not has.(i.body.tid)) r.insts in
  if empty = [] then []
  else begin
    let back = Graph.on_cycle leads (Graph.components cost leads) in
    let told = Tbl.create 8 in
    List.filter_map
      (fun (i : Types.inst) ->
        if back i.body.tid && not (Tbl.mem told i.def.number) then (Tbl.replace told i.def.number (); Some i.def) else None)
      empty
  end
