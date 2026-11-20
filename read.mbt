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
  )
  { data, missing, }
}

///|
fn project_fields(
  plan : Array[Field],
  object : Cell,
  path : String,
  missing : Array[String],
  lookup : (Slot) -> Cell?,
) -> Json {
  let output : Map[String, Json] = Map([])
  for field in plan {
    let next = path + "/" + field.response_key
    let cell = match object {
      Link(record) => lookup({ record, field: field.storage_key, })
      Embedded(fields) => fields.get(field.storage_key)
      _ => None
    }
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
  Json::object(output)
}

///|
fn project_value(
  children : Array[Field]?,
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
