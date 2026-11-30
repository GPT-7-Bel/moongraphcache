///|
priv struct Slot {
  record : String
  field : String
}

///|
impl Eq for Slot with fn equal(a, b) {
  a.record == b.record && a.field == b.field
}

///|
impl Hash for Slot with fn hash_combine(self, hasher) {
  hasher.combine_string(self.record)
  hasher.combine_string(self.field)
}

///|
priv enum Cell {
  Scalar(Json)
  Link(String)
  Items(Array[Cell])
  Embedded(Map[String, Cell])
}

///|
priv struct Entry {
  revision : Int64
  value : Cell
}

///|
/// A cache belongs to one GraphQL endpoint and one signed-in user.
pub struct Cache {
  priv key_fields : Map[String, String]
  priv base : Map[Slot, Entry]
  priv layers : Map[Int64, Map[Slot, Cell]]
  priv mut revision : Int64
  priv watchers : Map[Int64, Observer]
  priv mut next_watch : Int64
  priv mut dispatching : Bool
  priv mut dirty : Map[Slot, Bool]
}

///|
/// Object identity uses __typename and id. Override the id field per type.
pub fn Cache::new(key_fields~ : Map[String, String] = Map([])) -> Cache {
  {
    key_fields: key_fields.copy(),
    base: Map([]),
    layers: Map([]),
    revision: 0L,
    watchers: Map([]),
    next_watch: 0L,
    dispatching: false,
    dirty: Map([]),
  }
}

///|
/// A handle ties a network request to its operation and its start order.
pub struct Request {
  priv cache : Cache
  priv operation : Operation
  priv revision : Int64
  priv mut closed : Bool
}

///|
pub fn Cache::begin(self : Cache, operation : Operation) -> Request {
  self.revision += 1L
  { cache: self, operation, revision: self.revision, closed: false, }
}

///|
/// Write the data object of a completed GraphQL response.
pub fn Cache::write(
  self : Cache,
  operation : Operation,
  data : Json,
) -> Unit raise CacheError {
  self.begin(operation).resolve(data)
}

///|
/// Publish a speculative data object. A second call replaces this request's layer.
pub fn Request::optimistic(
  self : Request,
  data : Json,
) -> Unit raise CacheError {
  guard !self.closed else { raise ClosedRequest }
  let patch = self.cache.stage(self.operation, data)
  let dirty = self.clear_layer()
  self.cache.layers[self.revision] = patch
  for slot in patch.keys() {
    dirty[slot] = true
  }
  self.cache.notify(dirty)
}

///|
/// Apply the response atomically, then remove this request's speculative layer.
/// A newer confirmed value for the same field wins over a late response.
pub fn Request::resolve(self : Request, data : Json) -> Unit raise CacheError {
  guard !self.closed else { raise ClosedRequest }
  let patch = self.cache.stage(self.operation, data)
  let dirty = self.clear_layer()
  for slot, value in patch {
    if self.cache.base.get(slot) is Some(old) && old.revision > self.revision {
      continue
    }
    self.cache.base[slot] = { revision: self.revision, value, }
    dirty[slot] = true
  }
  self.closed = true
  self.cache.notify(dirty)
}

///|
/// Discard this request's speculative values while preserving other edits.
pub fn Request::reject(self : Request) -> Unit raise CacheError {
  guard !self.closed else { raise ClosedRequest }
  self.closed = true
  self.cache.notify(self.clear_layer())
}

///|
fn Request::clear_layer(self : Request) -> Map[Slot, Bool] {
  let dirty : Map[Slot, Bool] = Map([])
  if self.cache.layers.remove_and_get(self.revision) is Some(layer) {
    for key in layer.keys() {
      dirty[key] = true
    }
  }
  dirty
}

///|
fn Cache::lookup(self : Cache, slot : Slot) -> Cell? {
  let entry = self.base.get(slot)
  let mut revision = match entry {
    Some(e) => e.revision
    None => 0L
  }
  let mut value = entry.map(fn(e) { e.value })
  for id, layer in self.layers {
    if id > revision && layer.get(slot) is Some(candidate) {
      revision = id
      value = Some(candidate)
    }
  }
  value
}

///|
/// Build a patch before touching visible state. Missing fields are not writes.
fn Cache::stage(
  self : Cache,
  operation : Operation,
  data : Json,
) -> Map[Slot, Cell] raise CacheError {
  guard data is Object(obj) else {
    raise InvalidData("response data must be an object")
  }
  let patch : Map[Slot, Cell] = Map([])
  let fields = self.encode_fields(
    operation.selections,
    obj,
    patch,
    "",
    root_type=operation.root_type,
  )
  for key, value in fields {
    patch[{ record: operation.root, field: key, }] = value
  }
  patch
}

///|
fn Cache::encode_fields(
  self : Cache,
  plan : SelectionPlan,
  object : Map[String, Json],
  patch : Map[Slot, Cell],
  path : String,
  root_type? : String,
) -> Map[String, Cell] raise CacheError {
  let fields : Map[String, Cell] = Map([])
  let kind = if plan.by_type.is_empty() {
    None
  } else {
    match plan.response_type(object) {
      Some(name) => Some(name)
      None => root_type
    }
  }
  guard plan.by_type.is_empty() || kind is Some(_) else {
    raise InvalidData(path + " requires __typename for fragment matching")
  }
  for field in plan.fields(kind) {
    if object.get(field.response_key) is Some(value) {
      fields[field.storage_key] = self.encode(
        field.children,
        value,
        patch,
        path + "/" + field.response_key,
      )
    }
  }
  fields
}

///|
fn Cache::encode(
  self : Cache,
  children : SelectionPlan?,
  input : Json,
  patch : Map[Slot, Cell],
  path : String,
) -> Cell raise CacheError {
  guard children is Some(plan) else { return Scalar(copy_json(input)) }
  match input {
    Null => Scalar(Json::null())
    Array(items) => {
      let result : Array[Cell] = []
      for i, item in items {
        result.push(
          self.encode(children, item, patch, path + "/" + i.to_string()),
        )
      }
      Items(result)
    }
    Object(obj) => {
      let fields = self.encode_fields(plan, obj, patch, path)
      guard fields.get("__typename") is Some(Scalar(String(kind))) else {
        return Embedded(fields)
      }
      let id_field = self.key_fields.get_or_default(kind, "id")
      let id = match fields.get(id_field) {
        Some(Scalar(String(s))) => s
        // GraphQL IDs are normally serialized as strings. Accept a 32-bit integer
        // for servers returning an Int key while keeping distinct string IDs intact.
        Some(Scalar(Number(n, ..))) if n >= -2147483648.0 &&
          n <= 2147483647.0 &&
          n.to_int().to_double() == n => n.to_int().to_string()
        _ => return Embedded(fields)
      }
      let record = entity_record(kind, id)
      for key, value in fields {
        patch[{ record, field: key, }] = value
      }
      Link(record)
    }
    _ => raise InvalidData(path + " expects an object, list or null")
  }
}
