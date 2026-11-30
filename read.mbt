///|
/// Data projected for an operation, with JSON Pointer paths for absent fields.
pub(all) struct ReadResult {
  data : Json
  missing : Array[String]
}

///|
pub impl Eq for ReadResult with fn equal(a, b) {
  a.data == b.data && a.missing == b.missing
}

///|
pub extend ReadResult with Eq::{equal, not_equal}

///|
pub fn ReadResult::complete(self : ReadResult) -> Bool {
  self.missing.is_empty()
}

///|
pub fn Cache::read(self : Cache, operation : Operation) -> ReadResult {
  project(operation, slot => self.lookup(slot))
}

///|
/// Read the server-confirmed fields even while edits are visible to watchers.
pub fn Cache::read_confirmed(self : Cache, operation : Operation) -> ReadResult {
  project(operation, slot => self.base.get(slot).map(entry => entry.value))
}

///|
fn project(operation : Operation, lookup : (Slot) -> Cell?) -> ReadResult {
  let missing : Array[String] = []
  let data = project_fields(
    operation.selections,
    Link(operation.root),
    "",
    missing,
    lookup,
    root_type=operation.root_type,
  )
  { data, missing, }
}

///|
fn project_fields(
  plan : SelectionPlan,
  object : Cell,
  path : String,
  missing : Array[String],
  lookup : (Slot) -> Cell?,
  root_type? : String,
) -> Json {
  let output : Map[String, Json] = Map([])
  let kind = if plan.by_type.is_empty() {
    None
  } else {
    match read_slot(object, "__typename", lookup) {
      Some(Scalar(String(name))) => Some(name)
      _ => root_type
    }
  }
  for field in plan.fields(kind) {
    let next = path + "/" + field.response_key
    let cell = read_slot(object, field.storage_key, lookup)
    if cell is Some(value) {
      output[field.response_key] = project_value(
        field.children,
        value,
        next,
        missing,
        lookup,
      )
    } else {
      missing.push(next)
    }
  }
  if !plan.by_type.is_empty() && kind is None {
    let key = plan.common.iter().find_first(f => f.storage_key == "__typename")
    let discriminator = path +
      "/" +
      key.map(f => f.response_key).unwrap_or("__typename")
    if !missing.contains(discriminator) {
      missing.push(discriminator)
    }
  }
  Json::object(output)
}

///|
fn read_slot(object : Cell, key : String, lookup : (Slot) -> Cell?) -> Cell? {
  match object {
    Link(record) => lookup({ record, field: key, })
    Embedded(fields) => fields.get(key)
    _ => None
  }
}

///|
fn project_value(
  children : SelectionPlan?,
  cell : Cell,
  path : String,
  missing : Array[String],
  lookup : (Slot) -> Cell?,
) -> Json {
  match cell {
    Scalar(value) => copy_json(value)
    Items(items) => {
      let result : Array[Json] = []
      for i, item in items {
        result.push(
          project_value(
            children,
            item,
            path + "/" + i.to_string(),
            missing,
            lookup,
          ),
        )
      }
      Json::array(result)
    }
    Link(_) | Embedded(_) =>
      match children {
        Some(plan) => project_fields(plan, cell, path, missing, lookup)
        None => {
          missing.push(path)
          Json::null()
        }
      }
  }
}

///|
priv struct Observer {
  operation : Operation
  callback : (ReadResult) -> Unit
  mut last : ReadResult
  mut dependencies : Map[Slot, Bool]
}

///|
fn Cache::observe_projection(
  self : Cache,
  operation : Operation,
  dependencies : Map[Slot, Bool],
) -> ReadResult {
  project(operation, fn(slot) {
    dependencies[slot] = true
    self.lookup(slot)
  })
}

///|
/// Delivers the initial result immediately, then visible changes. Call the
/// returned function to unsubscribe. A callback may write to the same cache.
pub fn Cache::watch(
  self : Cache,
  operation : Operation,
  callback : (ReadResult) -> Unit,
) -> () -> Unit {
  self.next_watch += 1L
  let id = self.next_watch
  let deps : Map[Slot, Bool] = Map([])
  let last = self.observe_projection(operation, deps)
  self.watchers[id] = { operation, callback, last, dependencies: deps, }
  callback(last.detached())
  fn() { self.watchers.remove(id) }
}

///|
fn ReadResult::detached(self : ReadResult) -> ReadResult {
  { data: copy_json(self.data), missing: self.missing.copy(), }
}

///|
fn Cache::notify(self : Cache, dirty : Map[Slot, Bool]) -> Unit {
  for key in dirty.keys() {
    self.dirty[key] = true
  }
  if self.dispatching {
    return
  }
  self.dispatching = true
  while !self.dirty.is_empty() {
    let batch = self.dirty
    self.dirty = Map([])
    let watchers = self.watchers.keys().to_array()
    for id in watchers {
      guard self.watchers.get(id) is Some(view) else { continue }
      guard batch.keys().any(fn(key) { view.dependencies.contains(key) }) else {
        continue
      }
      let deps : Map[Slot, Bool] = Map([])
      let result = self.observe_projection(view.operation, deps)
      view.dependencies = deps
      if result != view.last {
        view.last = result
        (view.callback)(result.detached())
      }
    }
  }
  self.dispatching = false
}
