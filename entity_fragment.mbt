///|
/// A reusable view of one normalized object, independent of the query that
/// first loaded it. The id passed to read_fragment is the configured entity key.
pub struct EntityFragment {
  priv types : Array[String]
  priv selections : SelectionPlan
}

///|
/// Prepare a named fragment from a fragment-only document. Additional
/// definitions in the document can be referenced by the selected fragment.
pub fn prepare_fragment(
  document : String,
  name : String,
  schema? : FragmentSchema,
  variables~ : Map[String, Json] = Map([]),
) -> EntityFragment raise CacheError {
  let doc = @parser.parse(document) catch {
    err => raise InvalidOperation(Show::to_string(err))
  }
  for definition in doc.definitions {
    guard definition is Fragment(_) else {
      raise InvalidOperation("expected a fragment-only document")
    }
  }
  let types = schema.unwrap_or_else(() => FragmentSchema::new())
  let compiler = FragmentCompiler::new(
    doc.fragments(),
    variables,
    types.possible_types,
  )
  guard compiler.definitions.get(name) is Some(fragment) else {
    raise InvalidOperation("unknown fragment " + name)
  }
  guard fragment.directives.is_empty() else {
    raise InvalidOperation("unsupported directive on fragment " + name)
  }
  let active : Map[String, Bool] = Map([])
  active[name] = true
  compiler.validate(fragment.selections, active, Map([]))
  let condition = fragment.type_condition
  {
    types: types.possible_types.get_or_default(condition, [condition]).copy(),
    selections: compiler.compile(fragment.selections),
  }
}

///|
fn entity_record(type_name : String, id : String) -> String {
  Json::array([Json(type_name), Json(id)]).stringify()
}

///|
/// None means that the object is absent or its type does not match. If only
/// some fields are absent, the result includes their paths relative to the entity.
pub fn Cache::read_fragment(
  self : Cache,
  fragment : EntityFragment,
  type_name~ : String,
  id~ : String,
) -> ReadResult? {
  if !fragment.types.contains(type_name) {
    return None
  }
  let record = entity_record(type_name, id)
  guard self.lookup({ record, field: "__typename", })
    is Some(Scalar(String(actual))) &&
    actual == type_name else {
    return None
  }
  let missing = []
  let data = project_fields(fragment.selections, Link(record), "", missing, slot => {
    self.lookup(slot)
  })
  Some({ data, missing, })
}
